#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{
cat <<'SWIFT'
import Foundation
enum AppInfo { static let version = "test" }
struct AppDataPaths {
    static let current = AppDataPaths()
    var directory: URL { URL(fileURLWithPath: CommandLine.arguments[1]) }
}
enum Logger { static func warning(_ value: String) {} }
enum RepeatMode { case off, one, all }
enum PlaylistManager { enum QueueSource { case library, folder, playlist } }
struct Track {
    let trackId: Int64?
    let url: URL
    var libraryPath: String { url.path }
    let title = "test", artist = "test", album = "test", duration = 90.0
    func withRowID(_ id: UUID) -> Track { self }
}
SWIFT
cat Models/Core/PlaybackState.swift
sed -n '/^final class PlaybackStateStore/,$p' Application/AppCoordinator.swift
cat <<'SWIFT'
let folder = AppDataPaths.current.directory
let name = "RabbitStateTests." + folder.lastPathComponent
let defaults = UserDefaults(suiteName: name)!
let file = folder.appendingPathComponent("queue.json")
let store = PlaybackStateStore(defaults: defaults, queueURL: file)
let key = "SavedPlaybackState"
let tracks = (1...1000).map { Track(trackId: Int64($0), url: folder.appendingPathComponent("track-\($0)")) }

func save(_ rows: [Track], revision: UInt64, position: Double) {
    store.save(track: rows[0], queue: rows, revision: revision) { snapshot in
        precondition(!Thread.isMainThread)
        return PlaybackState(currentTrack: rows[0], playbackPosition: position,
            queue: snapshot, currentQueueIndex: 0, queueSource: .library, volume: 0.7,
            isMuted: false, shuffleEnabled: false, repeatMode: .all)
    }
}

if CommandLine.arguments[2] == "save" {
    // Version 1 stored IDs/paths inline and did not have a generation.
    let state = PlaybackState(currentTrack: tracks[0], playbackPosition: 5, queue: .init(tracks),
        currentQueueIndex: 0, queueSource: .library, volume: 1,
        isMuted: false, shuffleEnabled: false, repeatMode: .one)
    var v1 = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as! [String: Any]
    v1["version"] = 1
    v1.removeValue(forKey: "queueGeneration")
    v1.removeValue(forKey: "usesAlternateQueue")
    defaults.set(try JSONSerialization.data(withJSONObject: v1), forKey: key)
    let old = store.load()!
    precondition(old.queueTrackIds.count == 1000 && old.playbackPosition == 5)

    // Force a failed atomic write, then retry the same revision. A failed save
    // may not replace the readable legacy defaults or mark the queue persisted.
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    save(tracks, revision: 1, position: 10)
    store.flush()
    precondition(store.load()?.playbackPosition == 5)
    try FileManager.default.removeItem(at: file)
    save(tracks, revision: 1, position: 10)
    store.flush()
    let payload = try Data(contentsOf: file)
    precondition(payload.count > 10000)
    for i in 11...30 { save(tracks, revision: 1, position: Double(i)) }
    store.flush()
    let afterTimer = try Data(contentsOf: file)
    precondition(afterTimer == payload)
    precondition(defaults.data(forKey: key)!.count < 1000)
    precondition(defaults.data(forKey: PlaybackStateStore.uiKey)!.count < 500)
    print("Legacy restore, failed-save retry, timer writes and close flush passed.")
} else {
    defer { defaults.removePersistentDomain(forName: name) }
    let state = store.load()!
    precondition(state.playbackPosition == 30 && state.queueTrackIds == tracks.compactMap(\.trackId))
    let original = try Data(contentsOf: file)
    save(tracks, revision: 1, position: 31)
    store.flush()
    let firstSave = try Data(contentsOf: file)
    precondition(original == firstSave)
    save(Array(tracks.reversed()), revision: 2, position: .nan)
    store.flush()
    precondition(store.load()?.playbackPosition == 31)
    let previousProgress = defaults.data(forKey: key)!
    save(Array(tracks.reversed()), revision: 2, position: 32)
    store.flush()
    let updated = store.load()!
    precondition(updated.queueTrackIds.first == 1000 && updated.playbackPosition == 32)
    precondition(updated.queueGeneration != state.queueGeneration)
    let alternate = file.appendingPathExtension("alternate")
    precondition(updated.usesAlternateQueue && FileManager.default.fileExists(atPath: alternate.path))
    // Simulate termination after queue replacement but before defaults commit.
    let newProgress = defaults.data(forKey: key)!
    defaults.set(previousProgress, forKey: key)
    let restarted = PlaybackStateStore(defaults: defaults, queueURL: file)
    let previous = restarted.load()!
    precondition(previous.playbackPosition == 31 && previous.queueTrackIds == state.queueTrackIds)
    defaults.set(newProgress, forKey: key)
    try original.write(to: alternate, options: .atomic)
    precondition(store.load() == nil, "must not mix generations")
    save(tracks, revision: 3, position: 33)
    store.clear()
    store.flush()
    precondition(!FileManager.default.fileExists(atPath: file.path))
    precondition(!FileManager.default.fileExists(atPath: alternate.path))
    precondition(defaults.data(forKey: key) == nil && defaults.data(forKey: PlaybackStateStore.uiKey) == nil)
    save(tracks, revision: 3, position: 34)
    store.flush()
    precondition(store.load()?.playbackPosition == 34)
    store.clear()
    store.flush()
    print("Process restart, generation match, encoding failure, clear and re-save passed.")
}
SWIFT
} > "$tmp/main.swift"
swiftc "$tmp/main.swift" -o "$tmp/test"
"$tmp/test" "$tmp" save
"$tmp/test" "$tmp" restart
