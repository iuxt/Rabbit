#!/usr/bin/env bash
# Round-trip and edge-case tests for M3UPlaylistCodec, covering the fixes in the
# code review: write paths relative to the playlist file's directory (not the
# music folder), percent-decoding only scheme entries, and the /Volumes heuristic.
set -euo pipefail

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

cat > "$tmpdir/main.swift" <<'SWIFT'
import Foundation

let musicRoot = URL(fileURLWithPath: "/Music")
let playlistFile = musicRoot.appendingPathComponent("playlists/Rock.m3u")

// --- render: track inside music folder -> relative to playlist dir (../) ---
let inside = musicRoot.appendingPathComponent("Artist/Album/Song.flac")
let rendered = M3UPlaylistCodec.render(
    trackURLs: [inside],
    musicFolder: musicRoot,
    playlistFileURL: playlistFile
)
// Playlist lives at /Music/playlists/, track at /Music/Artist/... -> "../Artist/..."
precondition(rendered.contains("../Artist/Album/Song.flac"),
             "Expected track inside music folder to be relative (../) to playlist dir, got:\n\(rendered)")
print("render: inside-folder relative path OK")

// --- render: track outside music folder -> relative path via ../ (still resolvable) ---
let outside = URL(fileURLWithPath: "/External/Loose.mp3")
let renderedOutside = M3UPlaylistCodec.render(
    trackURLs: [outside],
    musicFolder: musicRoot,
    playlistFileURL: playlistFile
)
// /External is reachable from /Music/playlists via ../../External, so a relative
// path is still emitted (and resolvable by external players relative to the .m3u).
precondition(renderedOutside.contains("External/Loose.mp3"),
             "Expected outside-folder track path in output, got:\n\(renderedOutside)")
print("render: outside-folder relative path OK")

// --- round-trip: render then pathVariations resolves back to the original ---
let tracks = [
    musicRoot.appendingPathComponent("Artist/Album/Song.flac"),
    URL(fileURLWithPath: "/External/Loose.mp3")
]
let content = M3UPlaylistCodec.render(
    trackURLs: tracks,
    musicFolder: musicRoot,
    playlistFileURL: playlistFile
)
let entries = M3UPlaylistCodec.parseTrackEntries(from: content)
precondition(entries.count == 2, "Expected 2 entries after round-trip, got \(entries.count)")

// Each entry's first pathVariation should resolve to the standardized original path.
let expectedPaths = Set(tracks.map { $0.standardizedFileURL.path })
for entry in entries {
    let variations = M3UPlaylistCodec.pathVariations(
        for: entry, musicFolder: musicRoot, playlistFileURL: playlistFile
    )
    let matched = variations.first { expectedPaths.contains($0) }
    precondition(matched != nil,
                 "Round-trip failed: entry '\(entry)' did not resolve to any expected path. Variations: \(variations)")
}
print("round-trip: render -> parse resolves back to originals OK")

// --- percent-decoding: only applied to scheme entries, not bare paths ---
let schemeEntry = M3UPlaylistCodec.pathVariations(
    for: "file:///Music/Encoded%20Name.m4a",
    musicFolder: musicRoot,
    playlistFileURL: playlistFile
)
precondition(schemeEntry.contains("/Music/Encoded Name.m4a"),
             "file:// scheme entry should be percent-decoded, got: \(schemeEntry)")
print("percent-decode: scheme entry decoded OK")

let sharedPaths = M3UPlaylistCodec.Paths(musicFolder: musicRoot, playlistFileURL: playlistFile)
precondition(sharedPaths.variations(for: "./../a/./c/../song.flac").first == "/Music/a/song.flac")
precondition(sharedPaths.variations(for: "../../../../../song.flac").first == "/song.flac")
precondition(sharedPaths.variations(for: "a\\b\\file.flac").first == "/Music/playlists/a/b/file.flac")

// A bare path with a literal % should NOT be decoded. The literal "%20" stays as-is.
let literalPercent = M3UPlaylistCodec.pathVariations(
    for: "/Music/50%20Cool.flac",
    musicFolder: musicRoot,
    playlistFileURL: playlistFile
)
precondition(literalPercent.contains("/Music/50%20Cool.flac"),
             "Bare path with literal % should NOT be percent-decoded, got: \(literalPercent)")
// And it must NOT have been decoded into a space.
precondition(!literalPercent.contains("/Music/50 Cool.flac"),
             "Bare path literal %20 was wrongly decoded to space, got: \(literalPercent)")
print("percent-decode: bare path literal % preserved OK")

// --- /Volumes heuristic: UNC/SMB share maps to /Volumes ---
let unc = M3UPlaylistCodec.pathVariations(
    for: "//server/share/file.flac",
    musicFolder: musicRoot,
    playlistFileURL: playlistFile
)
precondition(unc.contains("/Volumes/server/share/file.flac"),
             "UNC share should map to /Volumes, got: \(unc)")
print("/Volumes heuristic: UNC share OK")

// A bare local path like /tmp/x.flac must NOT be rewritten to /Volumes/tmp/x.flac.
let localTmp = M3UPlaylistCodec.pathVariations(
    for: "/tmp/x.flac",
    musicFolder: musicRoot,
    playlistFileURL: playlistFile
)
precondition(!localTmp.contains("/Volumes/tmp/x.flac"),
             "Bare local path must not be rewritten to /Volumes/..., got: \(localTmp)")
print("/Volumes heuristic: bare local path not fabricated OK")

// '#' begins a directive, backslashes normally separate folders, and a
// newline would otherwise introduce a second row.
for name in ["#intro.flac", " #intro.flac", "a\\b.flac", "c\nd.flac", "x\r\ny.flac", "100%20.flac"] {
    let url = playlistFile.deletingLastPathComponent().appendingPathComponent(name)
    let text = M3UPlaylistCodec.render(trackURLs: [url], musicFolder: musicRoot, playlistFileURL: playlistFile)
    let entries = M3UPlaylistCodec.parseTrackEntries(from: text)
    precondition(entries.count == 1)
    let found = M3UPlaylistCodec.pathVariations(for: entries[0], musicFolder: musicRoot, playlistFileURL: playlistFile)
    precondition(found.first == url.path, "Failed to restore \(name.debugDescription): \(found)")
}

// Keep directives bound to distinct occurrences of the same path, including
// offline occurrences. Unknown notes must not disappear on removal.
let id = UUID()
let first = M3UPlaylistCodec.Entry(path: "A", rowID: UUID())
let second = M3UPlaylistCodec.Entry(path: "A", rowID: UUID())
let offline = M3UPlaylistCodec.Entry(path: "B", rowID: nil)
let extra = M3UPlaylistCodec.Entry(path: "C", rowID: UUID())
let original = "\u{feff}#EXTM3U\n#PLAYLIST:My list\n#EXTINF:1,one\nA\n#note\n#EXTINF:2,offline\nB\n#EXTINF:3,two\n#EXTVLCOPT:start-time=4\nA\n#footer\n"
precondition(M3UPlaylistCodec.parseTrackEntries(from: original) == ["A", "B", "A"])
let moved = M3UPlaylistCodec.renderEdit(source: original, original: [first, offline, second],
                                       ordered: [second, first, extra], id: id)
precondition(moved.entries == [second, offline, first, extra])
precondition(moved.content == [
    "#EXTM3U", "#RABBIT-ID:\(id)", "#PLAYLIST:My list", "#EXTINF:3,two", "#EXTVLCOPT:start-time=4",
    "A", "#note", "#EXTINF:2,offline", "B", "#EXTINF:1,one", "A", "C", "#footer", ""
].joined(separator: "\r\n"))
let removed = M3UPlaylistCodec.renderEdit(source: moved.content, original: moved.entries,
                                         ordered: [first], id: id)
precondition(removed.entries == [offline, first])
precondition(removed.content.contains("#EXTINF:1,one\r\nA"))
precondition(removed.content.contains("#note\r\n#EXTINF:2,offline\r\nB"))
precondition(!removed.content.contains("two") && !removed.content.contains("#EXTVLCOPT:"))
precondition(removed.content.hasSuffix("#footer\r\n"))
print("All M3U codec round-trip tests passed")
SWIFT

swiftc Core/M3UPlaylistCodec.swift "$tmpdir/main.swift" -o "$tmpdir/m3u-test"
"$tmpdir/m3u-test"
