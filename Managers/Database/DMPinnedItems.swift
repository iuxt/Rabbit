//
// DatabaseManager class extension
//
// This extension contains all the methods for managing pinned items in the Home tab sidebar view.
//

import Foundation
import GRDB

extension DatabaseManager {
    /// File-backed playlists have no row in `playlists`; update their pins directly.
    func updatePinnedPlaylistName(_ playlist: Playlist) async throws {
        _ = try await dbQueue.write { db in
            try PinnedItem.filter(PinnedItem.Columns.playlistId == playlist.id.uuidString)
                .updateAll(db, PinnedItem.Columns.displayName.set(to: playlist.name))
        }
    }

    // MARK: - Pinned Items Management
    
    /// Save a pinned item to the database
    func savePinnedItem(_ item: PinnedItem) async throws {
        try await dbQueue.write { db in
            // Check if item already exists to prevent duplicates
            if let existingItem = try self.findExistingPinnedItem(item, in: db) {
                Logger.info("Item already pinned: \(existingItem.displayName)")
                return
            }
            
            // Get the next sort order
            var newItem = item
            if item.filterType == .artists, item.artistId == nil, let name = item.filterValue {
                newItem.artistId = try Int64.fetchOne(db, sql: "SELECT id FROM artists WHERE name = ? OR normalized_name = ?", arguments: [name, ArtistParser.normalizeArtistName(name)])
            }
            let maxSortOrder = try PinnedItem
                .select(max(PinnedItem.Columns.sortOrder))
                .fetchOne(db) ?? 0
            newItem.sortOrder = maxSortOrder + 1
            
            try newItem.save(db)
            Logger.info(String(format: "Pinned item added: %@", newItem.displayName))
        }
    }
    
    /// Remove a pinned item from the database
    func removePinnedItem(_ item: PinnedItem) async throws {
        try await dbQueue.write { db in
            if let id = item.id {
                try PinnedItem.deleteOne(db, key: id)
                
                // Reorder remaining items
                try self.reorderPinnedItems(in: db)
            }
        }
    }
    
    /// Remove a pinned item by matching criteria
    func removePinnedItemMatching(filterType: LibraryFilterType?, filterValue: String?, albumId: Int64? = nil, playlistId: UUID?) async throws {
        guard playlistId != nil || (filterType != nil && filterValue != nil)
                || (filterType == .albums && albumId != nil) else { return }
        try await dbQueue.write { db in
            var request = PinnedItem.all()

            if let albumId, filterType == .albums {
                // Albums match strictly by id (legacy nil-albumId pins are backfilled on upgrade).
                request = request.filter(PinnedItem.Columns.albumId == albumId)
            } else {
                if let filterType = filterType {
                    request = request.filter(PinnedItem.Columns.filterType == filterType.rawValue)
                }
                if let filterValue = filterValue {
                    request = request.filter(PinnedItem.Columns.filterValue == filterValue)
                }
                if let playlistId = playlistId {
                    request = request.filter(PinnedItem.Columns.playlistId == playlistId.uuidString)
                }
            }

            let deletedCount = try request.deleteAll(db)
            if deletedCount > 0 {
                try self.reorderPinnedItems(in: db)
            }
        }
    }
    
    /// Get all pinned items ordered by sort order
    func getPinnedItems() async throws -> [PinnedItem] {
        try await dbQueue.read { db in
            try PinnedItem
                .order(PinnedItem.Columns.sortOrder)
                .fetchAll(db)
        }
    }
    
    /// Update the sort order of pinned items
    func updatePinnedItemsOrder(_ items: [PinnedItem]) async throws {
        try await dbQueue.write { db in
            for (index, item) in items.enumerated() {
                var updatedItem = item
                updatedItem.sortOrder = index
                try updatedItem.update(db)
            }
        }
    }
    
    /// Get tracks for a pinned item
    func getTracksForPinnedItem(_ item: PinnedItem) -> [Track] {
        switch item.itemType {
        case .library:
            guard let filterType = item.filterType,
                  let filterValue = item.filterValue else { return [] }
            
            // For artist entities, use the same method as EntityDetailView
            if filterType == .artists && item.artistId != nil {
                return getTracksForArtistEntity(filterValue)
            }
            
            // A missing or hidden release must never redirect to a same-title album.
            if filterType == .albums, let albumID = item.albumId {
                return getTracksForAlbumEntity(AlbumEntity(name: filterValue, trackCount: 0, albumId: albumID))
            }

            // Use the same dispatch as the Library sidebar so pinned-item track lists
            // match Library track lists for multi-artist filter types (artists, album
            // artists, composers).
            return filterType.usesMultiArtistParsing && filterValue != filterType.unknownPlaceholder
                ? getTracksByFilterTypeContaining(filterType, value: filterValue)
                : getTracksByFilterType(filterType, value: filterValue)

        case .folder:
            guard let path = item.filterValue else { return [] }
            return getImmediateTracksForFolderPath(path)

        case .playlist:
            // PlaylistManager resolves M3Us and smart playlist snapshots.
            return []
        }
    }

    // Get track counts for multiple pinned playlist items in a single query.
    // Library-item counts are computed in `LibraryManager.getTrackCountForPinnedItems`
    // by reading the same `cachedLibraryCategories` the Library sidebar renders, so
    // pinned and Library counts can never diverge.
    func getTrackCountForPinnedPlaylists(_ items: [PinnedItem]) async -> [Int64: Int] {
        do {
            // One read: fetch the referenced playlists once, compute regular counts inline,
            // and collect the smart playlists (reusing the already-fetched records).
            let (counts0, smartPlaylists) = try await dbQueue.read { db -> ([Int64: Int], [Playlist]) in
                var counts: [Int64: Int] = [:]

                let playlistIds = items.compactMap { $0.playlistId?.uuidString }
                guard !playlistIds.isEmpty else { return (counts, []) }

                let playlists = try Playlist
                    .filter(playlistIds.contains(Playlist.Columns.id))
                    .fetchAll(db)
                let playlistsById = Dictionary(playlists.map { ($0.id, $0) }) { first, _ in first }

                let snapshots = try self.snapshotCounts(in: db)
                var smart: [Playlist] = []
                for item in items {
                    guard let itemId = item.id,
                          let playlistId = item.playlistId,
                          let playlist = playlistsById[playlistId] else { continue }

                    if playlist.smartCriteria?.autoUpdate == false {
                        counts[itemId] = snapshots[playlistId.uuidString] ?? 0
                    } else if playlist.type == .smart {
                        smart.append(playlist)
                    }
                }

                return (counts, smart)
            }

            var counts = counts0

            // Batch all pinned smart-playlist counts in a single read (shared artist fetch)
            // instead of a separate playlist re-fetch + count read per pinned item.
            if !smartPlaylists.isEmpty {
                let smartCounts = await getSmartPlaylistTrackCounts(smartPlaylists)
                for item in items {
                    guard let itemId = item.id, let playlistId = item.playlistId,
                          smartPlaylists.contains(where: { $0.id == playlistId }) else { continue }
                    counts[itemId] = smartCounts[playlistId] ?? 0
                }
            }

            return counts
        } catch {
            Logger.error("Failed to get batch pinned playlist counts: \(error)")
            return [:]
        }
    }

    // MARK: - Private Helpers
    
    private func findExistingPinnedItem(_ item: PinnedItem, in db: Database) throws -> PinnedItem? {
        switch item.itemType {
        case .library:
            guard let filterType = item.filterType,
                  let filterValue = item.filterValue else { return nil }

            // Albums dedupe by exact id (titles aren't unique); legacy nil falls back to title.
            if filterType == .albums, let albumId = item.albumId {
                return try PinnedItem
                    .filter(PinnedItem.Columns.itemType == PinnedItem.ItemType.library.rawValue)
                    .filter(PinnedItem.Columns.albumId == albumId)
                    .fetchOne(db)
            }

            return try PinnedItem
                .filter(PinnedItem.Columns.itemType == PinnedItem.ItemType.library.rawValue)
                .filter(PinnedItem.Columns.filterType == filterType.rawValue)
                .filter(PinnedItem.Columns.filterValue == filterValue)
                .fetchOne(db)

        case .folder:
            guard let path = item.filterValue else { return nil }
            return try PinnedItem
                .filter(PinnedItem.Columns.itemType == PinnedItem.ItemType.folder.rawValue)
                .filter(PinnedItem.Columns.filterValue == path)
                .fetchOne(db)

        case .playlist:
            guard let playlistId = item.playlistId else { return nil }
            
            return try PinnedItem
                .filter(PinnedItem.Columns.itemType == PinnedItem.ItemType.playlist.rawValue)
                .filter(PinnedItem.Columns.playlistId == playlistId.uuidString)
                .fetchOne(db)
        }
    }
    
    private func reorderPinnedItems(in db: Database) throws {
        let items = try PinnedItem
            .order(PinnedItem.Columns.sortOrder)
            .fetchAll(db)
        
        for (index, var item) in items.enumerated() {
            item.sortOrder = index
            try item.update(db)
        }
    }
}
