//
// AppCoordinator class
//
// This class handles playback initialization & state saving and restoration based on library updates.
//

import SwiftUI

class AppCoordinator: ObservableObject {
    // MARK: - Managers
    private(set) static var shared: AppCoordinator?
    let libraryManager: LibraryManager
    let playlistManager: PlaylistManager
    let playbackManager: PlaybackManager
    let menuBarManager: MenuBarManager
    let automaticLyricsDownloader: AutomaticLyricsDownloader
    let automaticArtworkDownloader: AutomaticArtworkDownloader
    
    private var hadFoldersAtStartup: Bool = false
    private let playbackStateStore = PlaybackStateStore()
    
    // Track restoration state to prevent race conditions
    private var isRestoringPlayback = false
    private var didRegisterLibraryObserver = false
    
    // MARK: - Initialization
    
    @MainActor
    init(databaseManager: DatabaseManager = .preview, initialFolders: [Folder]? = nil) {
        // Initialize managers
        libraryManager = LibraryManager(databaseManager: databaseManager, initialFolders: initialFolders)
        let database = libraryManager.databaseManager
        PlaylistSortManager.shared.configure(database.initialPlaylistPreferences, persist: database.savePlaylistPreference)
        playlistManager = PlaylistManager()
        
        // Create audio player with dependencies
        playbackManager = PlaybackManager(libraryManager: libraryManager, playlistManager: playlistManager)
        let lyricsDatabase = libraryManager.databaseManager.dbQueue
        automaticLyricsDownloader = AutomaticLyricsDownloader(loadLocal: { track in
            let result = try await LyricsLoader.loadLyrics(for: track, using: lyricsDatabase)
            return !result.lyrics.isEmpty
        })
        automaticLyricsDownloader.connect(playbackManager: playbackManager)
        automaticArtworkDownloader = AutomaticArtworkDownloader()
        automaticArtworkDownloader.connect(playbackManager: playbackManager)
        
        // Connect managers
        playlistManager.setAudioPlayer(playbackManager)
        playlistManager.setLibraryManager(libraryManager)
        
        // Setup now playing - PlaybackManager owns the single Now Playing path
        playbackManager.connectRemoteCommandCenter()
        
        // Setup menubar
        menuBarManager = MenuBarManager(
            playbackManager: playbackManager, playlistManager: playlistManager, libraryManager: libraryManager
        )
        
        hadFoldersAtStartup = !libraryManager.folders.isEmpty
        
        Self.shared = self
        NotificationCenter.default.addObserver(self, selector: #selector(saveDuringPlayback),
                                               name: Notification.Name("SavePlaybackState"), object: nil)
        
        // Check if library is empty at startup - if so, clear any saved state
        if !hadFoldersAtStartup {
            clearAllSavedState()
        } else {
            // Only restore if we have folders
            restoreUIStateImmediately()
            
            // Schedule restoration after a minimal delay to ensure UI is ready
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                MainActor.assumeIsolated {
                    self?.restorePlaybackState()
                }
            }
        }
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self, name: Notification.Name("SavePlaybackState"), object: nil)
        // Clean up any remaining observers
        if didRegisterLibraryObserver {
            NotificationCenter.default.removeObserver(
                self,
                name: NSNotification.Name("LibraryDidLoad"),
                object: nil
            )
        }
    }
    
    // MARK: - Playback State Persistence
    
    @MainActor
    func clearAllSavedState() {
        playbackStateStore.clear()
        playbackManager.restoredUITrack = nil
        playbackManager.currentTrack = nil
    }
    
    @MainActor @objc private func saveDuringPlayback() {
        savePlaybackState()
    }

    @MainActor
    func savePlaybackState() {
        // A window can close before startup restoration completes. Never
        // replace the last usable snapshot with the /restored placeholder.
        guard playbackManager.restoredUITrack == nil else { return }
        guard let currentTrack = playbackManager.currentTrack else {
            // An older snapshot may have no UI record. Leave it untouched
            // until a queue has actually been assigned (or explicitly reset).
            guard playlistManager.queueRevision != 0 || !hadFoldersAtStartup else { return }
            clearAllSavedState()
            return
        }
        
        // Determine source identifier
        var sourceIdentifier: String?
        switch playlistManager.currentQueueSource {
        case .folder:
            if let folderId = currentTrack.folderId,
               let folder = libraryManager.folders.first(where: { $0.id == folderId }) {
                sourceIdentifier = folder.url.path
            }
        case .playlist:
            sourceIdentifier = playlistManager.currentPlaylist?.id.uuidString
        default:
            break
        }
        
        let position = playbackManager.actualCurrentTime
        let index = playlistManager.currentQueueIndex
        let source = playlistManager.currentQueueSource
        let volume = playbackManager.volume
        let shuffle = playlistManager.isShuffleEnabled
        let repeatMode = playlistManager.repeatMode
        playbackStateStore.save(
            track: currentTrack, queue: playlistManager.currentQueue, revision: playlistManager.queueRevision
        ) { [sourceIdentifier] snapshot in
            PlaybackState(
                currentTrack: currentTrack, playbackPosition: position, queue: snapshot,
                currentQueueIndex: index, queueSource: source, sourceIdentifier: sourceIdentifier,
                volume: volume, isMuted: volume < 0.01, shuffleEnabled: shuffle, repeatMode: repeatMode
            )
        }
    }

    func flushPlaybackState() {
        playbackStateStore.flush()
    }

    @MainActor
    func restoreUIStateImmediately() {
        // Try to restore UI state immediately
        guard let uiData = UserDefaults.standard.data(forKey: PlaybackStateStore.uiKey),
              let uiState = try? JSONDecoder().decode(PlaybackUIState.self, from: uiData) else {
            return
        }
        
        // Restore UI immediately
        playbackManager.restoreUIState(uiState)
    }
    
    @MainActor
    func restorePlaybackState() {
        // Prevent concurrent restorations
        guard !isRestoringPlayback, playlistManager.queueRevision == 0 else {
            return
        }
        
        isRestoringPlayback = true
        
        // Don't restore immediately, wait for library to be fully loaded
        if libraryManager.totalTrackCount == 0 || !libraryManager.folderLocationsReady {
            if libraryManager.folders.isEmpty {
                clearAllSavedState()
                isRestoringPlayback = false
                return
            }
            
            // Use a flag to ensure proper cleanup. The selector-based observer
            // avoids capturing `self` in a `@Sendable` block observer
            // (`AppCoordinator` is not `Sendable`). `LibraryDidLoad` is posted on
            // the main thread (by `loadMusicLibrary`), and `libraryDidLoad` is
            // `@MainActor @objc`, so the call lands on the main actor as required.
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(libraryDidLoad),
                name: NSNotification.Name("LibraryDidLoad"),
                object: nil
            )
            didRegisterLibraryObserver = true
            return
        }
        
        // Proceed with restoration
        performActualRestoration()
    }
    
    @MainActor
    @objc
    private func libraryDidLoad() {
        if didRegisterLibraryObserver {
            NotificationCenter.default.removeObserver(
                self,
                name: NSNotification.Name("LibraryDidLoad"),
                object: nil
            )
            didRegisterLibraryObserver = false
        }
        
        // Don't restore if we didn't have folders at startup
        if !hadFoldersAtStartup || playlistManager.queueRevision != 0 {
            isRestoringPlayback = false
            return
        }
        
        // Check if library is loaded with content
        if libraryManager.folders.isEmpty || libraryManager.totalTrackCount == 0 {
            clearAllSavedState()
            isRestoringPlayback = false
            return
        }
        
        // Now perform restoration
        performActualRestoration()
    }
    
    @MainActor
    private func performActualRestoration() {
        let database = libraryManager.databaseManager
        let store = playbackStateStore
        Task { @MainActor in
            defer { isRestoringPlayback = false }
            let restored = await Task.detached(priority: .userInitiated) {
                () -> (PlaybackState, [Track], Int, Double, FullTrack)? in
                guard let state = store.load() else { return nil }
                let available = database.getTracks(byIds: Array(Set(state.queueTrackIds)))
                guard let queue = state.restoredQueue(from: available, isReadable: {
                    FileManager.default.isReadableFile(atPath: $0.path)
                }), let full = try? await queue.tracks[queue.index].fullTrack(using: database.dbQueue) else {
                    return nil
                }
                return (state, queue.tracks, queue.index, queue.position, full)
            }.value

            // A manual selection or a library reset wins over a late startup read.
            guard playlistManager.queueRevision == 0 else { return }
            guard let (state, tracks, index, position, full) = restored else {
                clearAllSavedState()
                return
            }

            playlistManager.isShuffleEnabled = state.shuffleEnabled
            playlistManager.repeatMode = state.repeatModeEnum
            playbackManager.setVolume(state.isMuted ? 0 : state.volume)
            playlistManager.currentQueue = tracks
            playlistManager.currentQueueIndex = index
            playlistManager.currentQueueSource = state.queueSourceEnum
            if state.queueSourceEnum == .playlist, let id = state.sourceIdentifier.flatMap(UUID.init(uuidString:)) {
                playlistManager.currentPlaylist = playlistManager.playlists.first { $0.id == id }
            }
            playbackManager.prepareTrackForRestoration(tracks[index], fullTrack: full, at: position)
            Logger.info("Playback state restored")
        }
    }

    func handleLibraryChanged() {
        // A deleted current song can still have surviving neighbours. Validate
        // the full queue on restore rather than discarding it on the main thread.
        if libraryManager.folders.isEmpty { playbackStateStore.clear() }
    }
}

/// Serialize timer, close, quit and reset writes. Only the application's final
/// termination callback needs to wait for the writer. The queue snapshot cache
/// belongs exclusively to this worker.
final class PlaybackStateStore {
    static let uiKey = "SavedPlaybackUIState"
    private let key = "SavedPlaybackState"
    private let worker = DispatchQueue(label: "Rabbit.PlaybackState", qos: .utility)
    private let defaults: UserDefaults
    private let queueURL: URL
    private var alternateURL: URL { queueURL.appendingPathExtension("alternate") }
    private var cache: (revision: UInt64?, queue: PlaybackState.QueueSnapshot, alternate: Bool)?

    init(
        defaults: UserDefaults = .standard,
        queueURL: URL = AppDataPaths.current.directory.appendingPathComponent("playback-queue.json")
    ) {
        self.defaults = defaults
        self.queueURL = queueURL
    }

    func save(
        track: Track, queue: [Track], revision: UInt64,
        makeState: @escaping @Sendable (PlaybackState.QueueSnapshot) -> PlaybackState
    ) {
        worker.async { [self] in
            let snapshot: PlaybackState.QueueSnapshot
            if let cache, cache.revision == revision {
                snapshot = cache.queue
            } else {
                let updated = PlaybackState.QueueSnapshot(queue)
                // A metadata refresh or the first save after a restart can
                // change the in-memory revision without changing the queue.
                if let saved = cache?.queue, saved.ids == updated.ids, saved.paths == updated.paths {
                    snapshot = saved
                } else {
                    snapshot = updated
                }
            }
            let state = makeState(snapshot)
            do {
                let encoder = JSONEncoder()
                // Write only the inactive file. If the app exits before the new
                // progress record reaches disk, the old record is still usable.
                let changed = cache?.queue.generation != snapshot.generation
                let alternate: Bool
                if let cache {
                    alternate = changed ? !cache.alternate : cache.alternate
                } else if let saved = savedProgress(), saved.version >= 2 {
                    alternate = !saved.usesAlternateQueue
                } else {
                    alternate = false
                }
                let data = try encoder.encode(state.progressOnly(usesAlternateQueue: alternate))
                let uiData = try encoder.encode(state.createUIState(from: track))
                // Keep the large payload out of the defaults domain entirely.
                // Only commit a generation after all encoding and I/O succeeds.
                if changed {
                    let payload = try encoder.encode(snapshot)
                    try FileManager.default.createDirectory(
                        at: queueURL.deletingLastPathComponent(), withIntermediateDirectories: true
                    )
                    try payload.write(to: alternate ? alternateURL : queueURL, options: .atomic)
                }
                cache = (revision, snapshot, alternate)
                defaults.set(data, forKey: key)
                defaults.set(uiData, forKey: Self.uiKey)
            } catch {
                Logger.warning("Failed to save playback state: \(error)")
            }
        }
    }

    func clear() {
        worker.async { [self] in
            cache = nil
            defaults.removeObject(forKey: key)
            defaults.removeObject(forKey: Self.uiKey)
            for url in [queueURL, alternateURL] {
                do {
                    try FileManager.default.removeItem(at: url)
                } catch CocoaError.fileNoSuchFile {
                    continue
                } catch {
                    Logger.warning("Failed to clear saved queue: \(error)")
                }
            }
        }
    }

    private func savedProgress() -> PlaybackState? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(PlaybackState.self, from: data)
    }

    func load() -> PlaybackState? {
        worker.sync {
            guard var state = savedProgress(),
                  Date().timeIntervalSince(state.savedDate) <= 7 * 24 * 60 * 60 else { return nil }
            // Legacy records contain the whole queue inline.
            if state.version >= 2 {
                do {
                    let payload = try Data(contentsOf: state.usesAlternateQueue ? alternateURL : queueURL)
                    let snapshot = try JSONDecoder().decode(PlaybackState.QueueSnapshot.self, from: payload)
                    try state.attachQueue(snapshot)
                    cache = (nil, snapshot, state.usesAlternateQueue)
                } catch {
                    Logger.warning("Failed to load saved queue: \(error)")
                    return nil
                }
            }
            return state
        }
    }

    func flush() {
        worker.sync {}
    }
}
