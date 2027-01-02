#!/usr/bin/env bash
set -euo pipefail

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

cat > "$tmpdir/stubs.swift" <<'SWIFT'
import Foundation

struct Track {
    var id = UUID()
    func withRowID(_ id: UUID) -> Track { var copy = self; copy.id = id; return copy }
    var playlistURL: URL { url }
    var trackId: Int64?
    let url: URL
}

struct Folder {
    let url: URL
}

struct Playlist {
    var id = UUID()
    var name: String
    var tracks: [Track]
    var fileBacking: PlaylistFileBacking?
    var trackCount = 0
    var dateModified = Date()
}

final class DatabaseManager {
    func playlistLocations() async throws -> [String:UUID] { [:] }
    func matchPlaylistPaths(_ entries: [[String]]) async -> [Int: Track] {
        [:]
    }
}

enum Logger {
    static func info(_ message: String) {}
    static func warning(_ message: String) {}
    static func error(_ message: String) {}
}

enum FilesystemUtils {
    static func sanitizeFilename(_ filename: String) -> String {
        filename
    }
}
SWIFT
sed -n '/^struct PlaylistFileBacking:/,/^}/p' Models/Core/Playlist.swift >> "$tmpdir/stubs.swift"

cat > "$tmpdir/main.swift" <<'SWIFT'
import Foundation

class TestFileManager: FileManager {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    override func url(for directory: FileManager.SearchPathDirectory, in domain: FileManager.SearchPathDomainMask,
                      appropriateFor url: URL?, create shouldCreate: Bool) throws -> URL {
        precondition(directory == .trashDirectory)
        return root.appendingPathComponent("trash")
    }
}

final class FailingTrashFileManager: TestFileManager {
    override func trashItem(
        at url: URL,
        resultingItemURL outResultingURL: AutoreleasingUnsafeMutablePointer<NSURL?>?
    ) throws {
        throw NSError(domain: NSCocoaErrorDomain, code: 3328)
    }
}

final class NilResultTrashFileManager: TestFileManager {
    override func trashItem(
        at url: URL,
        resultingItemURL outResultingURL: AutoreleasingUnsafeMutablePointer<NSURL?>?
    ) throws {
        outResultingURL?.pointee = nil
    }
}

func assertPlaylistDeleteFallsBack(
    fileManager: TestFileManager,
    playlistName: String,
    line: UInt = #line
) throws {
    let root = fileManager.root
    defer { try? FileManager.default.removeItem(at: root) }
    let store = PlaylistFileStore(fileManager: fileManager)
    let created = try store.createPlaylist(named: "Created", tracks: [], in: Folder(url: root))
    let playlist = try store.rename(created, to: playlistName)
    let playlistURL = playlist.fileBacking!.fileURL

    let trashDirectory = try fileManager.url(
        for: .trashDirectory,
        in: .userDomainMask,
        appropriateFor: nil,
        create: true
    )
    let fallbackURL = TrackTrashFallback.fallbackURL(
        for: playlistURL,
        trashDirectory: trashDirectory,
        fileManager: fileManager
    )
    try store.delete(playlist)

    if FileManager.default.fileExists(atPath: playlistURL.path) {
        fputs("Expected playlist file to be removed after Trash fallback at line \(line)\n", stderr)
        exit(1)
    }

    if !FileManager.default.fileExists(atPath: fallbackURL.path) {
        fputs("Expected playlist file at fallback Trash URL \(fallbackURL.path) at line \(line)\n", stderr)
        exit(1)
    }
}

final class NoTrashFileManager: TestFileManager {
    override func trashItem(at url: URL, resultingItemURL: AutoreleasingUnsafeMutablePointer<NSURL?>?) throws {
        fatalError("A stale playlist must never reach trashItem")
    }
}

func assertStaleDeletionRejected() async throws {
    let manager = NoTrashFileManager()
    let store = PlaylistFileStore(fileManager: manager)
    let folder = Folder(url: manager.root)
    defer { try? manager.removeItem(at: manager.root) }
    for scenario in 0..<4 {
        let created = try store.createPlaylist(named: "Mix", tracks: [], in: folder)
        let url = created.fileBacking!.fileURL
        let loaded = await store.loadPlaylists(from: [folder], databaseManager: DatabaseManager())
        let playlist = loaded.playlists.first!
        switch scenario {
        case 0:
            try "edited\n".write(to: url, atomically: false, encoding: .utf8)
        case 1:
            try playlist.fileBacking!.sourceContent!.write(to: url, atomically: true, encoding: .utf8)
        case 2:
            try manager.removeItem(at: url)
            try manager.createDirectory(at: url, withIntermediateDirectories: true)
            try Data().write(to: url.appendingPathComponent("keep-me"))
        default:
            let original = url.appendingPathExtension("original")
            try manager.moveItem(at: url, to: original)
            try manager.createSymbolicLink(at: url, withDestinationURL: original)
        }
        do {
            try store.delete(playlist)
            fatalError("Stale deletion succeeded")
        } catch PlaylistFileStoreError.fileChanged { }
        precondition(manager.fileExists(atPath: url.path))
        try manager.removeItem(at: url)
    }
}

try await assertStaleDeletionRejected()
try assertPlaylistDeleteFallsBack(fileManager: FailingTrashFileManager(), playlistName: "failing-trash-\(UUID().uuidString)")
try assertPlaylistDeleteFallsBack(fileManager: NilResultTrashFileManager(), playlistName: "nil-trash-\(UUID().uuidString)")

print("Playlist Trash fallback checks passed")
SWIFT

swiftc \
    "$tmpdir/stubs.swift" \
    Utilities/LocalizationSettings.swift \
    Core/M3UPlaylistCodec.swift \
    Core/TrackTrashFallback.swift \
    Managers/Playlist/PlaylistFileStore.swift \
    "$tmpdir/main.swift" \
    -o "$tmpdir/test-playlist-trash-fallback"

"$tmpdir/test-playlist-trash-fallback"
