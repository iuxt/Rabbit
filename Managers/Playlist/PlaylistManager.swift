//
// PlaylistManager class
//
// This class handles all the Playlist operations done by the app, note that this file only
// contains core methods, the domain-specific logic is spread across extension files within this
// directory where each file is prefixed with `PM`.
//

import Foundation

/// `@MainActor` because this is an `ObservableObject` consumed by SwiftUI (its
/// `@Published` state drives views), it is created and mutated on the main thread, and
/// it calls `@MainActor PlaybackManager` methods. Its methods are also invoked from
/// `MPRemoteCommandCenter` handlers, but those already hop to the main actor (the
/// closures capture a `@MainActor` `playlistManager`), so isolating the whole class to
/// the main actor keeps those calls safe without extra hops.
@MainActor
final class PlaylistManager: ObservableObject {
    @Published var playlists: [Playlist] = []
    @Published var currentPlaylist: Playlist?
    @Published var isShuffleEnabled: Bool = false
    @Published var repeatMode: RepeatMode = .off
    @Published var currentQueue: [Track] = [] {
        didSet { queueRevision &+= 1 }
    }
    private(set) var queueRevision: UInt64 = 0
    @Published var currentQueueIndex: Int = -1
    @Published var currentQueueSource: QueueSource = .library
    @Published var showingCreatePlaylistModal = false
    @Published var tracksToAddToNewPlaylist: [Track] = []
    @Published var newPlaylistName = ""
    // Smart playlist editor: presented for both creating (toEdit == nil) and editing.
    @Published var showingSmartPlaylistEditor = false
    @Published var smartPlaylistToEdit: Playlist?
    // Regular playlist editor (name + song selection): presented for both creating
    // (toEdit == nil) and editing an existing playlist.
    @Published var showingRegularPlaylistEditor = false
    @Published var regularPlaylistToEdit: Playlist?

    enum QueueSource {
        case library
        case folder
        case playlist
    }

    // MARK: - Private/Internal Properties
    internal var libraryManager: LibraryManager?
    internal let playlistFileStore = PlaylistFileStore()
    private var filePlaylistLoadTask: Task<Void, Never>?

    // Serialize the full read/modify/publish cycle, including the main-actor
    // snapshot. A second edit must see the first edit's new backing content.
    private var fileBusy = false
    private var fileWaiters: [CheckedContinuation<Void, Never>] = []

    func acquireFileAccess() async {
        if fileBusy {
            await withCheckedContinuation { fileWaiters.append($0) }
        } else {
            fileBusy = true
        }
    }

    func releaseFileAccess() {
        if fileWaiters.isEmpty { fileBusy = false }
        else { fileWaiters.removeFirst().resume() }
    }

    func prepareForLibraryReset() async {
        invalidateFilePlaylistLoad()
        smartPlaylistLoads.removeAll()
        let writes = smartPlaylistPersistenceTasks.values.map(\.task)
        for write in writes { write.cancel() }
        for write in writes { await write.value }
        await acquireFileAccess()
    }

    func reloadAfterLibraryReset() {
        PlaylistSortManager.shared.reset()
        UserDefaults.standard.removeObject(forKey: AppPreferences.Key.playlistSidebarOrder)
        loadedSmartPlaylistIDs.removeAll()
        currentPlaylist = nil
        smartPlaylistToEdit = nil
        regularPlaylistToEdit = nil
        tracksToAddToNewPlaylist.removeAll()
        loadPlaylists()
    }

    internal func invalidateFilePlaylistLoad() {
        filePlaylistLoadTask?.cancel()
        filePlaylistLoadTask = nil
    }

    /// Smart playlists whose tracks are currently being loaded, to collapse concurrent
    /// duplicate loads (e.g. PlaylistDetailView firing onAppear + onChange together).
    /// Mutated only on the main actor.
    internal var loadedSmartPlaylistIDs = Set<UUID>()
    internal var smartPlaylistLoads: [UUID: (criteria: SmartPlaylistCriteria?, token: UUID)] = [:]

    internal var smartPlaylistPersistenceTasks: [UUID: (token: UUID, task: Task<Void, Never>)] = [:]

    // MARK: - Dependencies
    internal weak var audioPlayer: PlaybackManager?

    // MARK: - Initialization
    init() {
        // Don't load playlists yet - wait until libraryManager is set
    }

    func setAudioPlayer(_ player: PlaybackManager) {
        self.audioPlayer = player
    }

    func setLibraryManager(_ manager: LibraryManager) {
        self.libraryManager = manager
        Logger.info("Library manager set, loading playlists...")
        loadPlaylists()
    }

    // MARK: - Convenience Methods

    /// Remove track from a specific playlist by ID
    func removeTrackFromPlaylist(track: Track, playlistID: UUID) {
        if let playlist = playlists.first(where: { $0.id == playlistID }) {
            updateTrackInPlaylist(track: track, playlist: playlist, add: false)
        }
    }
    
    func updateSmartPlaylistCounts() {
        // Only auto-updating smart playlists need their count computed from criteria.
        // Frozen playlists already carry the correct count from their persisted snapshot.
        let autoSmart = playlists.filter { $0.type == .smart && ($0.smartCriteria?.autoUpdate ?? true) }
        guard let dbManager = libraryManager?.databaseManager, !autoSmart.isEmpty else { return }

        // One batched read for all counts instead of N separate awaited reads.
        Task {
            let counts = await dbManager.getSmartPlaylistTrackCounts(autoSmart)
            await MainActor.run {
                for (id, count) in counts {
                    if let index = self.playlists.firstIndex(where: { $0.id == id }) {
                        self.playlists[index].trackCount = count
                    }
                }
            }
        }
    }
    
    func refreshDuplicateVisibility() {
        refreshSmartPlaylistMembership()
    }

    func refreshAfterTrackRemoval(_ ids: Set<Int64>) {
        guard !ids.isEmpty else { return }
        var updated = playlists
        for index in updated.indices {
            let removed = Set(updated[index].tracks.compactMap { row -> UUID? in
                guard let id = row.trackId, ids.contains(id) else { return nil }
                return row.id
            })
            guard !removed.isEmpty else { continue }
            updated[index].tracks.removeAll { removed.contains($0.id) }
            updated[index].trackCount = updated[index].tracks.count
            if var backing = updated[index].fileBacking {
                // Keep every M3U slot and its directives if an edit is requested
                // before the read-only rescan finishes resolving the file.
                for slot in backing.entries.indices {
                    let entry = backing.entries[slot]
                    if let rowID = entry.rowID, removed.contains(rowID) {
                        backing.entries[slot] = .init(path: entry.path, rowID: nil)
                    }
                }
                updated[index].fileBacking = backing
            } else if updated[index].type == .smart {
                loadedSmartPlaylistIDs.insert(updated[index].id)
            }
            if currentPlaylist?.id == updated[index].id { currentPlaylist = updated[index] }
        }
        playlists = updated
        reloadFileBackedPlaylists()
        refreshSmartPlaylistMembership()
    }

    private func refreshSmartPlaylistMembership() {
        updateSmartPlaylists()
        let frozen = playlists.filter { $0.type == .smart && $0.smartCriteria?.autoUpdate == false }
        guard !frozen.isEmpty, let database = libraryManager?.databaseManager else { return }
        Task {
            let counts = await Task.detached { database.loadAllPlaylists() }.value
            for playlist in frozen {
                if loadedSmartPlaylistIDs.contains(playlist.id) || smartPlaylistLoads[playlist.id] != nil {
                    await loadSmartPlaylistTracks(playlist, forceReload: true)
                } else if let index = playlists.firstIndex(where: { $0.id == playlist.id && $0.smartCriteria == playlist.smartCriteria }),
                          let value = counts.first(where: { $0.id == playlist.id }) {
                    playlists[index].trackCount = value.trackCount
                }
            }
        }
    }

    /// Load all playlists from database
    func loadPlaylists() {
        guard let dbManager = libraryManager?.databaseManager else {
            return
        }
        
        let savedSmartPlaylists = dbManager.loadAllPlaylists()
            .filter { $0.type == .smart }

        playlists = sortPlaylists(smart: savedSmartPlaylists, regular: [])
        
        updateSmartPlaylistCounts()
        reloadFileBackedPlaylists()
    }

    func reloadFileBackedPlaylists() {
        guard let libraryManager, libraryManager.folderLocationsReady else { return }
        invalidateFilePlaylistLoad()

        let folders = libraryManager.folders
        let dbManager = libraryManager.databaseManager

        filePlaylistLoadTask = Task {
            await acquireFileAccess()
            defer { releaseFileAccess() }
            guard !Task.isCancelled else { return }
            let result = await playlistFileStore.loadPlaylists(from: folders, databaseManager: dbManager)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled else { return }
                let smart = self.playlists.filter { $0.type == .smart }
                self.playlists = self.sortPlaylists(smart: smart, regular: result.playlists)
                if let current = self.currentPlaylist, current.type == .regular {
                    self.currentPlaylist = result.playlists.first { $0.id == current.id }
                }

                for (fileURL, missing) in result.missingEntries where !missing.isEmpty {
                    Logger.warning("Playlist \(fileURL.lastPathComponent) has \(missing.count) missing tracks")
                }
            }
        }
    }

    /// Ensure tracks are loaded for a playlist
    func loadPlaylistTracks(for playlistId: UUID) {
        guard let playlist = playlists.first(where: { $0.id == playlistId }) else { return }

        if playlist.type == .smart {
            Task { await loadSmartPlaylistTracks(playlist) }
        }
    }
    
    func loadedPlaylists() async -> [Playlist] {
        await filePlaylistLoadTask?.value
        return playlists
    }

    /// Resolve a playlist for an intent even before its detail view has been opened.
    func tracksForPlayback(playlistID: UUID) async throws -> [Track] {
        if !playlists.contains(where: { $0.id == playlistID }) {
            await filePlaylistLoadTask?.value
        }
        await smartPlaylistPersistenceTasks[playlistID]?.task.value
        guard let playlist = playlists.first(where: { $0.id == playlistID }) else {
            throw PlaylistPlaybackError.notFound
        }
        guard playlist.type == .smart else { return playlist.tracks }
        guard let database = libraryManager?.databaseManager else { throw PlaylistPlaybackError.notFound }
        let tracks = try await database.playbackTracksForSmartPlaylist(playlist)
        guard playlists.contains(where: { $0.id == playlistID && $0.smartCriteria == playlist.smartCriteria }) else {
            throw PlaylistPlaybackError.changed
        }
        return tracks
    }

    /// Keep system playlists first; user order is independent of storage type.
    func sortPlaylists(smart: [Playlist], regular: [Playlist]) -> [Playlist] {
        let saved = UserDefaults.standard.stringArray(forKey: AppPreferences.Key.playlistSidebarOrder) ?? []
        let positions = Dictionary(saved.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return (smart + regular).sorted {
            if $0.isUserEditable != $1.isUserEditable { return !$0.isUserEditable }
            let left = positions[$0.id.uuidString] ?? Int.max
            let right = positions[$1.id.uuidString] ?? Int.max
            if left != right { return left < right }
            if $0.type != $1.type { return $0.type == .smart }
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Reorder user playlists and persist the new order
    func reorderPlaylists(_ reorderedPlaylists: [Playlist]) {
        UserDefaults.standard.set(reorderedPlaylists.map { $0.id.uuidString }, forKey: AppPreferences.Key.playlistSidebarOrder)
        playlists = reorderedPlaylists
    }
}

enum PlaylistPlaybackError: LocalizedError {
    case notFound, empty, changed

    var errorDescription: String? {
        switch self {
        case .notFound: String(appLocalized: "Playlist not found")
        case .empty: String(appLocalized: "No songs in this playlist")
        case .changed: String(appLocalized: "The playlist changed. Try again.")
        }
    }
}
