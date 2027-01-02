#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Exercise real transport methods with a controllable, silent backend.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{
cat Core/Playback/PlaybackProgressResolver.swift Core/Playback/MetadataEditPlaybackSuspension.swift
cat <<'SWIFT'
enum Logger { static func info(_ message: String) {} }
enum HelperUtils { static func sanitizedDuration(_ value: Double) -> Double { value } }
struct Track { let duration = 180.0 }
class Player {
    enum State { case playing, paused, stopped, ready }
    var state: State = .playing
    let duration = 180.0
    var acceptsSeek = false
    var requests: [Double] = []
    func pause() { state = state == .ready ? .stopped : .paused }
    func resume() { state = .playing }
    func seek(to position: Double) -> Bool {
        requests.append(position)
        return acceptsSeek
    }
}
class Tile {
    var updates = 0
    func updateNowPlayingInfo(track: Track, currentTime: Double, isPlaying: Bool) { updates += 1 }
}
final class Transport {
    let audioPlayer = Player()
    let nowPlayingManager = Tile()
    var currentTrack: Track? = Track()
    var currentFullTrack: Track? = Track()
    var restoredUITrack: Track?
    var isPlaying = true, wantsPlaybackActive = true
    var currentTime = 10.0, restoredPosition = 0.0
    var progressResolver = PlaybackProgressResolver()
    var lastObservedEngineProgress: Double? = 10, lastProgressSampleUptime: Double?
    var metadataEditSuspension: MetadataEditPlaybackSuspension?
    var metadataRestoreOperation: (suspensionGeneration: UInt64, entryId: Int)?
    var currentEntryId = 1
    var pendingPlaybackRestore: (entryId: Int, position: Double, shouldResume: Bool, didApplyPosition: Bool)?
    func deferMetadataEditPlayingIfNeeded() -> Bool { false }
    func deferMetadataWritePlayingIfNeeded() -> Bool { false }
    func deferMetadataEditPausedIfNeeded() -> Bool { false }
    func deferMetadataWritePausedIfNeeded() -> Bool { false }
    func deferMetadataEditToggleIfNeeded() -> Bool { false }
    func deferMetadataWriteToggleIfNeeded() -> Bool { false }
    func setPendingPlaybackRequestIntent(shouldStartPlaying: Bool) -> Bool { false }
    func togglePendingPlaybackRequestIntent() -> Bool { false }
    func recordSupersededMetadataFallback(shouldPlay: Bool) {}
    func cancelMetadataRestoreForPlaybackChange() {}
    var reloads = 0
    func startPlayback(of: Track, lightweightTrack: Track) { reloads += 1 }
    func startStateSaveTimer() {}
    func stopStateSaveTimer() {}
    func updateNowPlayingInfo() {}
SWIFT
sed -n -E '
/^    private (let playPauseToggleThrottleInterval|var lastPlayPauseToggleTime|enum RestoreSync)/p
/^    (private )?func (requestPlay|requestPause|togglePlayPause|pauseLoadedTrack|playLoadedTrack|seekTo|deferMetadataEditSeekIfNeeded|synchronizeActiveMetadataRestore|deferPendingPlaybackRestoreSeekIfNeeded|togglePendingPlaybackRestoreIntent|setPendingPlaybackRestoreIntent|shouldAcceptPlayPauseToggle|setPlaybackActive|syncPlaybackStateWithEngine|resetProgressResolution)\(/,/^    }/p
' Managers/PlaybackManager.swift
cat <<'SWIFT'
}
let transport = Transport()
transport.seekTo(time: 110)
precondition(transport.audioPlayer.requests == [110])
precondition(transport.currentTime == 10 && transport.restoredPosition == 0)
precondition(transport.nowPlayingManager.updates == 0)
for engine in [11.0,12.0,13.0,14.0] {
    let result = transport.progressResolver.resolve(
        engineProgress: engine, previousEngineProgress: transport.lastObservedEngineProgress,
        displayedProgress: transport.currentTime, elapsed: 1, duration: 180,
        playbackIsActive: true, tolerance: 0.2)
    precondition(result.progress == engine)
    transport.currentTime = result.progress!
    transport.lastObservedEngineProgress = engine
}
print("Rejected seek 10 -> 110 kept 10. UI followed engine through 14.")
for _ in 0..<1000 {
    precondition(transport.requestPause() && transport.audioPlayer.state == .paused && !transport.isPlaying)
    precondition(transport.requestPlay() && transport.audioPlayer.state == .playing && transport.isPlaying)
}
transport.togglePlayPause()
transport.togglePlayPause()
precondition(!transport.isPlaying && transport.audioPlayer.state == .paused)
precondition(transport.requestPlay() && transport.isPlaying)
print("1,000 immediate pause/play pairs passed. Toggle debounce retained.")
transport.seekTo(time: .nan)
transport.seekTo(time: .infinity)
precondition(transport.audioPlayer.requests == [110])
transport.audioPlayer.acceptsSeek = true
transport.seekTo(time: 190)
precondition(transport.currentTime == 180 && transport.restoredPosition == 180)
transport.seekTo(time: -5)
precondition(transport.currentTime == 0 && transport.restoredPosition == 0)
transport.audioPlayer.state = .stopped
transport.seekTo(time: 90)
precondition(transport.currentTime == 90 && transport.restoredPosition == 90)
precondition(transport.audioPlayer.requests == [110,180,0])
let settling = Transport()
settling.pendingPlaybackRestore = (1,10,true,true)
settling.seekTo(time: 120)
precondition(settling.currentTime == 10 && settling.pendingPlaybackRestore?.position == 10)
settling.metadataRestoreOperation = (1,1)
settling.metadataEditSuspension = MetadataEditPlaybackSuspension(
    generation: 1, trackID: 1, url: URL(fileURLWithPath: "/synthetic"), position: 10,
    wasPlaying: true, wasEngineActive: true, queueIndex: 0)
settling.seekTo(time: 110)
precondition(settling.currentTime == 10 && settling.pendingPlaybackRestore?.position == 10)
precondition(settling.metadataEditSuspension?.fallbackPosition == 10)
settling.audioPlayer.acceptsSeek = true
settling.seekTo(time: 75)
precondition(settling.currentTime == 75 && settling.pendingPlaybackRestore?.position == 75)
precondition(settling.metadataEditSuspension?.fallbackPosition == 75)
print("Seek clamping, unloaded position and rejected restore seeks passed.")
for toggle in [false, true] {
    let loading = Transport()
    loading.audioPlayer.state = .ready
    loading.isPlaying = false
    if toggle { loading.togglePlayPause() } else { precondition(loading.requestPause()) }
    precondition(!loading.wantsPlaybackActive && loading.audioPlayer.state == .stopped)
    precondition(loading.requestPlay() && loading.reloads == 1)

    let restoring = Transport()
    restoring.audioPlayer.state = .ready
    restoring.isPlaying = false
    restoring.pendingPlaybackRestore = (1, 74, true, false)
    if toggle { restoring.togglePlayPause() } else { precondition(restoring.requestPause()) }
    precondition(!restoring.wantsPlaybackActive && restoring.pendingPlaybackRestore?.shouldResume == false)
    precondition(restoring.requestPlay() && restoring.pendingPlaybackRestore?.shouldResume == true)
    precondition(restoring.audioPlayer.state == .ready && restoring.reloads == 0)
    precondition(restoring.pendingPlaybackRestore?.position == 74)
}
print("Pause and toggle cancel a plain load and preserve deferred restoration.")
SWIFT
} > "$tmp/main.swift"
swiftc "$tmp/main.swift" -o "$tmp/test"
"$tmp/test"

# Share a delayed database open between Shortcuts and the first window.
# No real database, folders, playback engine, or App Intents service is used.
{
sed '/^struct LibraryStartupView/,$d' Application/LibraryStartup.swift
cat Managers/Automation/{AutomationManager,AMContent}.swift
sed -n '/^enum AutomationLibrary {/,/^}/p' Managers/Automation/AutomationEntities.swift
cat <<'SWIFT'
extension String { init(appLocalized value: String) { self = value } }
enum Logger { static func critical(_ value: String) {} }
enum LibraryFilterType { case artists }
struct LibraryFilterItem { var isAllItem = false; let name: String }
struct AlbumEntity { let name: String; let trackCount: Int; let albumId: Int64? }
struct Track { let title: String }
enum PlaylistPlaybackError: Error { case empty }
enum OpenFailure: Error { case unavailable }

final class DatabaseManager {
    static let gate = DispatchSemaphore(value: 0)
    static var attempts = 0
    init() throws {
        precondition(!Thread.isMainThread)
        Self.attempts += 1
        if Self.attempts == 1 { throw OpenFailure.unavailable }
        precondition(Self.gate.wait(timeout: .now() + 5) == .success)
    }
    func readFolders() throws -> [String] { ["Music"] }
    func getTracksForAlbumEntity(_ album: AlbumEntity) -> [Track] { [] }
}
final class LibraryManager {
    let databaseManager: DatabaseManager
    let cachedLibraryCategories: [LibraryFilterType: [LibraryFilterItem]] = [:]
    let albumEntities: [AlbumEntity] = []
    var entitiesLoaded = true, foldersReady = false
    var entityLoadTask: Task<Void, Never>?
    init(_ database: DatabaseManager) { databaseManager = database }
    func loadEntities() {}
    @MainActor func waitForFolderLocations() async -> Bool {
        while !foldersReady && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
        return foldersReady
    }
    func getTracksBy(filterType: LibraryFilterType, value: String) -> [Track] {
        precondition(!Thread.isMainThread && foldersReady)
        return value == "Artist" ? [Track(title: "A")] : []
    }
    func getLibraryFilterItemsFromDatabase(for: LibraryFilterType) -> [LibraryFilterItem] {
        precondition(!Thread.isMainThread && foldersReady)
        return [LibraryFilterItem(name: "Artist")]
    }
}
@MainActor final class PlaylistManager {
    var titles: [String] = []
    func playTrack(_ track: Track, fromTracks: [Track]) { titles.append(track.title) }
    func tracksForPlayback(playlistID: UUID) async throws -> [Track] { [] }
    func enqueue(_ tracks: [Track], playNext: Bool) { titles += tracks.map(\.title) }
}
final class PlaybackManager {}
@MainActor final class AppCoordinator {
    static var shared: AppCoordinator?
    let libraryManager: LibraryManager
    let playlistManager = PlaylistManager()
    let playbackManager = PlaybackManager()
    init(databaseManager: DatabaseManager, initialFolders: [String]) {
        libraryManager = LibraryManager(databaseManager)
        Self.shared = self
    }
}
@main struct Test {
    @MainActor static func main() async throws {
        let manager = AutomationManager.shared
        do {
            try await manager.play(filterType: .artists, value: "Artist")
            fatalError("Failed open reported success")
        } catch OpenFailure.unavailable {}
        let startup = LibraryStartup.shared
        precondition(startup.failure != nil)
        startup.open()
        let play = Task { try await manager.play(filterType: .artists, value: "Artist") }
        let picker = Task { try await AutomationLibrary.values(for: .artists) }
        let cancelled = Task { try await manager.play(filterType: .artists, value: "Artist") }
        do {
            try await AutomationManager.readLibrary(timeout: .milliseconds(30)) { _ -> Void in
                fatalError("Timed-out lookup was executed")
            }
            fatalError("Timeout reported success")
        } catch AutomationLibraryError.timedOut {}
        cancelled.cancel()
        do { try await cancelled.value; fatalError("Cancelled intent reported success") }
        catch is CancellationError {}

        DatabaseManager.gate.signal()
        let coordinator = try await startup.readyCoordinator()
        precondition(DatabaseManager.attempts == 2 && coordinator.playlistManager.titles.isEmpty)
        coordinator.libraryManager.foldersReady = true
        try await play.value
        let names = try await picker.value
        precondition(names == ["Artist"] && coordinator.playlistManager.titles == ["A"])
        do {
            try await manager.play(filterType: .artists, value: "Missing")
            fatalError("Empty request reported success")
        } catch AutomationLibraryError.noTracks {}
        precondition(coordinator.playlistManager.titles == ["A"])
        print("Shortcuts shared open, retry, folder wait, timeout, cancellation and empty match passed.")
    }
}
SWIFT
} > "$tmp/Automation.swift"
swiftc -parse-as-library "$tmp/Automation.swift" -o "$tmp/automation"
"$tmp/automation"
