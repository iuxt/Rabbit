#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT
python3 - "$test_dir" <<'PY'
from pathlib import Path
import sys
s=Path('Managers/Playlist/PMPlayback.swift').read_text()
a=s.index('    nonisolated static func nextAvailableQueueIndex(')
b=s.index('\n    /// Resolves the index',a)
Path(sys.argv[1],'Support.swift').write_text('''import Foundation
struct Track {let url:URL}
enum RepeatMode {case off,one,all}
@MainActor final class PlaylistManager {
'''+s[a:b]+'}\n')
PY
cat > "$test_dir/Main.swift" <<'SWIFT'
import Foundation
@main struct Main {
 static func main() async {
  let queue=(0..<10000).map {Track(url:URL(fileURLWithPath:"/music/\($0).flac"))}
  await Task.detached {
   for mode in [RepeatMode.off,.one,.all] {
    var calls=0
    let absent=PlaylistManager.nextAvailableQueueIndex(in:queue,after:0,repeatMode:mode) {_ in
     precondition(!Thread.isMainThread)
     calls+=1;return false
    }
    precondition(absent == nil && calls == queue.count-1)
   }
   let exists:(URL)->Bool = {$0.lastPathComponent == "1.flac"}
   precondition(PlaylistManager.nextAvailableQueueIndex(in:queue,after:0,repeatMode:.one,fileExists:exists)==1)
   precondition(PlaylistManager.nextAvailableQueueIndex(in:queue,after:9999,repeatMode:.off,fileExists:exists)==nil)
   precondition(PlaylistManager.nextAvailableQueueIndex(in:queue,after:9999,repeatMode:.all,fileExists:exists)==1)
   precondition(PlaylistManager.nextAvailableQueueIndex(in:[],after:0,repeatMode:.all,fileExists:exists)==nil)
   precondition(PlaylistManager.nextAvailableQueueIndex(in:[queue[0]],after:0,repeatMode:.one,fileExists:exists)==nil)
  }.value
  print("Missing tracks: bounded background search, repeat-one, wraparound and empty queues passed")
 }
}
SWIFT
swiftc -parse-as-library "$test_dir/Support.swift" "$test_dir/Main.swift" -o "$test_dir/test"
"$test_dir/test"

# Exercise the real request and completion guards around a blocked volume probe.
{
cat <<'SWIFT'
import Foundation
extension String { init(appLocalized value: String) { self = value } }
struct Track {
    let title: String
    var url: URL { URL(fileURLWithPath: "/" + title) }
    func fullTrack(using: Int) async throws -> Track? { self }
}
struct AudioEntryId { let id: String }
enum Logger { static func warning(_ message: String) {}; static func error(_ message: String) {} }
@MainActor final class NotificationManager {
    static let shared = NotificationManager()
    enum Kind { case error }
    var errors = 0
    func addMessage(_ kind: Kind, _ message: String) { errors += 1 }
}
struct FileManager {
    static let `default` = FileManager()
    static let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    func fileExists(atPath path: String) -> Bool {
        precondition(!Thread.isMainThread)
        if path.hasPrefix("/slow") {
            Self.entered.signal()
            precondition(Self.release.wait(timeout: .now() + 2) == .success)
        }
        return !path.hasSuffix("missing")
    }
}
@MainActor final class PlaylistManager {
    var currentQueue = [Track(title: "slow-missing"), Track(title: "next")]
    var currentQueueIndex = 0, repeatMode = 0
    var queueRevision: UInt64 = 0
    var skipped: [Int] = []
    func playFromQueue(at index: Int) { skipped.append(index) }
    nonisolated static func nextAvailableQueueIndex(in: [Track], after: Int, repeatMode: Int) -> Int? { 1 }
}
@MainActor final class Player {
    struct Database { let dbQueue = 0 }
    struct Library { let databaseManager = Database() }
    let libraryManager = Library(), playlistManager = PlaylistManager()
    var restoredUITrack: Track?, restoredPosition = 0
    var playbackRequestGeneration: UInt64 = 0, checkedCompletions = 0
    var played: [String] = [], paused = false
    func deferPlaybackDuringMetadataWrite(_ track: Track) -> Bool { false }
    func deferMetadataEditPlayIfNeeded(_ track: Track) -> Bool { false }
    func deferMetadataWritePlayIfNeeded(_ track: Track) -> Bool { false }
    func deferMetadataEditPausedIfNeeded() -> Bool { false }
    func deferMetadataWritePausedIfNeeded() -> Bool { false }
    func cancelMetadataRestoreForPlaybackChange() {}
    func completeMetadataSupersessionForPlaybackStart(_ track: Track) {}
    func startPlayback(of track: Track, lightweightTrack: Track, resumeAfterRestore: Bool, entryId: AudioEntryId) {
        played.append(track.title)
        paused = !resumeAfterRestore
    }
    func stop() { invalidatePlaybackRequests() }
    func requestPause() { paused = true; pendingPlaybackRequest?.shouldStartPlaying = false }
    func isCurrentPlaybackRequest(_ generation: UInt64) -> Bool {
        checkedCompletions += 1
        return generation == playbackRequestGeneration
    }
    func stagePendingPlaybackRequest(generation: UInt64, track: Track) {
        pendingPlaybackRequest = PendingPlaybackRequest(generation: generation, track: track,
            shouldStartPlaying: true, fallbackShouldPlay: false, fallbackIntentWasExplicitlySet: false)
    }
    func discardPendingPlaybackRequest(generation: UInt64) { _ = consumePendingPlaybackRequest(generation: generation) }
SWIFT
sed -n -E '
/^    private struct PendingPlaybackRequest /,/^    }/p
/^    private var pendingPlaybackRequest:/p
/^    (private )?func (beginPlaybackRequest|invalidatePlaybackRequests|consumePendingPlaybackRequest|playTrack|skipMissingTrack)\(/,/^    }/p
' Managers/PlaybackManager.swift
cat <<'SWIFT'
}
@main struct Test {
    @MainActor static func waitUntil(_ ready: () -> Bool) async {
        for _ in 0..<2000 {
            if ready() { return }
            try! await Task.sleep(nanoseconds: 1_000_000)
        }
        fatalError("Timed out waiting for playback request")
    }
    @MainActor static func main() async {
        for missing in [true, false] {
            let p = Player()
            p.playTrack(Track(title: missing ? "slow-missing" : "slow"))
            await waitUntil { FileManager.entered.wait(timeout: .now()) == .success }
            if missing {
                p.playTrack(Track(title: "current"))
                await waitUntil { p.played == ["current"] }
            } else {
                p.stop()
            }
            let prior = p.checkedCompletions
            FileManager.release.signal()
            await waitUntil { p.checkedCompletions > prior }
            precondition(p.played == (missing ? ["current"] : []))
            precondition(p.playlistManager.skipped.isEmpty && NotificationManager.shared.errors == 0)
        }
        let p = Player()
        p.playTrack(Track(title: "slow"))
        await waitUntil { FileManager.entered.wait(timeout: .now()) == .success }
        p.requestPause()
        FileManager.release.signal()
        await waitUntil { p.played == ["slow"] }
        precondition(p.paused)
        print("Delayed file probes respect newer tracks, stop and pause.")
    }
}
SWIFT
} > "$test_dir/Requests.swift"
swiftc -parse-as-library "$test_dir/Requests.swift" -o "$test_dir/requests"
"$test_dir/requests"
