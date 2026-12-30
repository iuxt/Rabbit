//
// DatabaseManager class extension
//
// This extension contains all the methods for managing playlists in the Playlist tab view.
//

import Foundation
import GRDB

extension DatabaseManager {
    /// Commit rules and their one-time evaluation together. A missing candidate
    /// (e.g. deleted during evaluation) rolls the entire replacement back.
    func saveSmartPlaylist(_ playlist: Playlist, snapshot: [Track]) async throws {
        try await dbQueue.write { db in
            try playlist.save(db)
            try PlaylistTrack
                .filter(PlaylistTrack.Columns.playlistId == playlist.id.uuidString)
                .deleteAll(db)
            guard playlist.smartCriteria?.autoUpdate == false else { return }
            let now = Date()
            var seenTrackIds = Set<Int64>()
            let playlistTracks = snapshot.enumerated().compactMap { index, track -> PlaylistTrack? in
                guard let trackId = track.trackId else { return nil }
                guard seenTrackIds.insert(trackId).inserted else { return nil }
                return PlaylistTrack(
                    playlistId: playlist.id.uuidString,
                    trackId: trackId,
                    position: index,
                    // Stagger timestamps so the snapshot's evaluated order is preserved
                    dateAdded: now.addingTimeInterval(TimeInterval(index))
                )
            }

            if !playlistTracks.isEmpty {
                try PlaylistTrack.insertMany(playlistTracks, db: db)
            }
            Logger.info("Saved frozen smart playlist snapshot with \(playlistTracks.count) tracks")
        }
    }

    /// Update playlist metadata (name, dateModified) and the display name of any pinned item referencing this playlist
    func updatePlaylistMetadata(_ playlist: Playlist) async throws {
        _ = try await dbQueue.write { db in
            try playlist.update(db, columns: [Playlist.Columns.name, Playlist.Columns.dateModified])

            try PinnedItem
                .filter(PinnedItem.Columns.itemType == PinnedItem.ItemType.playlist.rawValue)
                .filter(PinnedItem.Columns.playlistId == playlist.id.uuidString)
                .updateAll(db, PinnedItem.Columns.displayName.set(to: playlist.name))
        }
    }

    /// Batch-compute track counts for many smart playlists in a single read transaction,
    /// sharing one Artists/Genres fetch (and skipping it entirely when no rule needs it).
    /// Replaces N separate awaited reads (each of which previously re-fetched the full
    /// artist and genre tables) with one read for the whole set.
    func getSmartPlaylistTrackCounts(_ playlists: [Playlist]) async -> [UUID: Int] {
        let smart = playlists.filter { $0.type == .smart && $0.smartCriteria != nil }
        guard !smart.isEmpty else { return [:] }

        let criteriaList = smart.compactMap { $0.smartCriteria }
        let needArtists = criteriaList.contains { criteriaNeedsArtists($0) }
        let needGenres = criteriaList.contains { criteriaNeedsGenres($0) }

        do {
            return try await dbQueue.read { db in
                let artists = needArtists ? try Artist.fetchAll(db) : []
                let genres = needGenres ? try Genre.fetchAll(db) : []

                var counts: [UUID: Int] = [:]
                for playlist in smart {
                    guard let criteria = playlist.smartCriteria else { continue }
                    counts[playlist.id] = try self.countSmartPlaylistTracks(
                        criteria, artists: artists, genres: genres, db: db
                    )
                }
                return counts
            }
        } catch {
            Logger.error("Failed to batch smart playlist counts: \(error)")
            return [:]
        }
    }
    
    /// Load all playlists from the database
    func loadAllPlaylists() -> [Playlist] {
        do {
            return try dbQueue.read { db in
                var playlists = try Playlist.filter(Playlist.Columns.type == PlaylistType.smart.rawValue)
                    .order(Playlist.Columns.sortOrder).fetchAll(db)
                let counts = try self.snapshotCounts(in: db)
                for index in playlists.indices {
                    playlists[index].trackCount = counts[playlists[index].id.uuidString] ?? 0
                }
                return playlists
            }
        } catch {
            Logger.error("Failed to load playlists: \(error)")
            return []
        }
    }
    
    func snapshotCounts(in db: Database) throws -> [String: Int] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT p.playlist_id, COUNT(*) AS n FROM playlist_tracks p
            JOIN tracks t ON t.id = p.track_id \(AppPreferences.hideDuplicates ? "AND t.is_duplicate = 0" : "")
            GROUP BY p.playlist_id
            """)
        return Dictionary(uniqueKeysWithValues: rows.map { ($0["playlist_id"], $0["n"]) })
    }

    /// Load tracks for a specific playlist on demand
    func playbackTracksForSmartPlaylist(_ playlist: Playlist) async throws -> [Track] {
        if playlist.smartCriteria?.autoUpdate ?? true {
            return try await getTracksForSmartPlaylist(playlist)
        }
        return try await dbQueue.read { db in
            try self.snapshotTracks(for: playlist.id, in: db)
        }
    }

    func loadTracksForPlaylist(_ playlistId: UUID) -> [Track] {
        do {
            return try dbQueue.read { db in
                try self.snapshotTracks(for: playlistId, in: db)
            }
        } catch {
            Logger.error("Failed to load tracks for playlist \(playlistId): \(error)")
            return []
        }
    }
    
    private func snapshotTracks(for playlistId: UUID, in db: Database) throws -> [Track] {
        // Get playlist tracks in order with their dateAdded
        let playlistTracks = try PlaylistTrack
            .filter(PlaylistTrack.Columns.playlistId == playlistId.uuidString)
            .order(PlaylistTrack.Columns.position)
            .fetchAll(db)

        guard !playlistTracks.isEmpty else {
            return []
        }

        let trackIds = playlistTracks.map { $0.trackId }

        // Fetch tracks for this playlist only
        let tracks = try applyDuplicateFilter(Track.all())
            .filter(trackIds.contains(Track.Columns.trackId))
            .fetchAll(db)

        // Create dictionaries for quick lookup
        var trackDict: [Int64: Track] = [:]
        for track in tracks {
            if let trackId = track.trackId {
                trackDict[trackId] = track
            }
        }

        var sortedTracks: [Track] = []
        for playlistTrack in playlistTracks {
            if var track = trackDict[playlistTrack.trackId] {
                track.dateAdded = playlistTrack.dateAdded
                sortedTracks.append(track)
            }
        }

        return sortedTracks
    }

    func deletePlaylist(_ playlistId: UUID) async throws {
        try await dbQueue.write { db in
            try PinnedItem
                .filter(PinnedItem.Columns.playlistId == playlistId.uuidString)
                .deleteAll(db)
            // Use GRDB's model deletion
            if let playlist = try Playlist
                .filter(Playlist.Columns.id == playlistId.uuidString)
                .fetchOne(db) {
                try playlist.delete(db)
            }
        }
    }
}
