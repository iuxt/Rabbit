#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT

# Compile the production loader with a slow read and a grant counter. Test
# with disposable folders so no system bookmark or real library is needed.
cat > "$test_dir/Load.swift" <<'SWIFT'
import Foundation

struct Folder {
    var url: URL
    var name = ""
    var bookmarkData: Data?
}
enum Logger {
    static func warning(_ message: String) {}
    static func error(_ message: String) { fatalError(message) }
}
enum Level { case error }
struct NotificationManager {
    static let shared = Self()
    func addMessage(_ level: Level, _ text: String) { fatalError(text) }
}
final class Database {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    var started: Bool { entered.wait(timeout: .now()) == .success }
    var reads = 0
    var results: [Folder] = []
    func readFolders() throws -> [Folder] {
        precondition(!Thread.isMainThread)
        reads += 1
        let rows = results
        if reads == 1 {
            entered.signal()
            precondition(release.wait(timeout: .now() + 5) == .success)
        }
        return rows
    }
    func relocateFolders(_ moves: [(original: Folder, updated: Folder)]) async throws { fatalError() }
    func getTracks(byIds ids: [Int64]) -> [Track] { [] }
}
struct Track { var trackId: Int64? }
struct AppCoordinator {
    static let shared: Self? = nil
    var playlistManager: Self { self }
    let currentQueue: [Track] = []
    func applyMetadataEditResults(_ tracks: [Track]) {}
    func updateSmartPlaylists() {}
    func reloadFileBackedPlaylists() {}
    func handleLibraryChanged() {}
}
final class LibraryManager {
    let databaseManager = Database()
    var activeSecurityScopes: [String: LibraryFolderAccess] = [:]
    var folderReloadPending = false, folderLocationsReady = true, libraryLoadNotificationPending = false
    var folderLocationTask: Task<Void, Never>?
    var folders: [Folder] = [], tracks: [Track] = [], folderTrackCounts: [Int] = []
    var published = 0
    func loadPinnedItems() async {}
    func refreshBookmarkForFolder(_ folder: Folder) async {}
    func loadLibraryCategories() {}
    func updateSearchResults() {}
    @MainActor func refreshEntities() { published += 1 }
}
extension URL {
    static var starts = 0, stops = 0
    func startTestGrant() -> Bool {
        precondition(!Thread.isMainThread)
        URL.starts += 1
        return true
    }
    func stopTestGrant() { URL.stops += 1 }
}
SWIFT
sed -n '/^final class LibraryFolderAccess:/,/^    \/\/\/ Load all tracks into memory/p' Managers/Library/LMLibrary.swift \
    | sed 's/startAccessingSecurityScopedResource/startTestGrant/;s/stopAccessingSecurityScopedResource/stopTestGrant/' >> "$test_dir/Load.swift"
cat >> "$test_dir/Load.swift" <<'SWIFT'
}
@main struct Test {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let folder = Folder(url: root)
        let manager = LibraryManager()
        let db = manager.databaseManager
        manager.loadMusicLibrary(initialFolders: [folder])
        precondition(manager.folders.count == 1 && !manager.folderLocationsReady)
        let ready = await manager.waitForFolderLocations()
        precondition(ready && URL.starts == 1 && db.reads == 0)
        db.results = []
        manager.loadMusicLibrary()
        while !db.started { try await Task.sleep(for: .milliseconds(5)) }
        db.results = [folder]
        manager.loadMusicLibrary()
        db.release.signal()
        let reloaded = await manager.waitForFolderLocations()
        precondition(reloaded && db.reads == 2 && manager.published == 2 && manager.folders.count == 1)
        precondition(URL.starts == 1 && URL.stops == 0, "A retained folder must reuse its scope")
        db.results = []
        manager.loadMusicLibrary()
        let removed = await manager.waitForFolderLocations()
        precondition(removed && manager.folders.isEmpty && URL.stops == 1)
        print("Off-main folder reads, coalesced reloads and balanced scope lifetimes passed")
    }
}
SWIFT
swiftc -parse-as-library "$test_dir/Load.swift" -o "$test_dir/load"
"$test_dir/load" "$test_dir"
