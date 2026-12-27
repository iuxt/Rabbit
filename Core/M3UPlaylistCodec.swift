import Foundation

enum M3UPlaylistCodec {
    struct Entry: Hashable {
        let path: String
        // A single occurrence of a resolved track in the displayed playlist.
        let rowID: UUID?
    }

    private static let identityPrefix = "#RABBIT-ID:"

    static func persistedID(in content: String) -> UUID? {
        for line in content.split(whereSeparator: \.isNewline) where line.hasPrefix(identityPrefix) {
            if let id = UUID(uuidString: line.dropFirst(identityPrefix.count).trimmingCharacters(in: .whitespaces)) {
                return id
            }
        }
        return nil
    }

    // Track directives travel with a particular occurrence, even when the same
    // file appears twice. Unrecognized comments and blank lines stay in place.
    private static let trackDirectives = [
        "#EXTINF:", "#EXTVLCOPT:", "#EXTGRP:", "#EXTART:", "#EXTALB:", "#EXTGENRE:", "#EXTIMG:"
    ]

    /// Merge ordered rows into the original slots. Unresolved paths do not
    /// have row IDs and must survive even when every visible row is removed.
    static func renderEdit(source: String?, original: [Entry], ordered: [Entry], id: UUID)
        -> (entries: [Entry], content: String) {
        let originalIndex = Dictionary(uniqueKeysWithValues: original.enumerated().compactMap { index, entry in
            entry.rowID.map { ($0, index) }
        })
        let retained = Set(ordered.compactMap(\.rowID))
        var remaining = ordered[...]
        var entries: [Entry] = []
        var lines = [header, identityPrefix + id.uuidString]

        // Only parse the source when saving. Keep the original path spelling
        // and metadata without retaining a second document in the library.
        var annotations: [Int: [String]] = [:]
        var rawPaths: [Int: String] = [:]
        var comments: [Int: [String]] = [:]
        var index = 0
        if let source {
            let body = source.drop(while: { $0 == "\u{feff}" })
            var sourceLines = body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            if sourceLines.last?.isEmpty == true { sourceLines.removeLast() }
            for raw in sourceLines {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line == header || line.hasPrefix(identityPrefix) { continue }
                if !line.isEmpty && !line.hasPrefix(commentPrefix) {
                    if raw != line {
                        rawPaths[index] = String(raw)
                    }
                    index += 1
                } else if let field = line.firstIndex(of: ":"),
                          trackDirectives.contains(line[...field].uppercased()) {
                    annotations[index, default: []].append(String(raw))
                } else {
                    comments[index, default: []].append(String(raw))
                }
            }
        }

        func appendOriginal(_ i: Int) {
            entries.append(original[i])
            if let metadata = annotations[i] { lines.append(contentsOf: metadata) }
            lines.append(rawPaths[i] ?? original[i].path)
        }

        for (i, entry) in original.enumerated() {
            if let standalone = comments[i] { lines.append(contentsOf: standalone) }
            guard let rowID = entry.rowID else {
                appendOriginal(i)
                continue
            }
            guard retained.contains(rowID) else { continue }
            while let next = remaining.popFirst() {
                if let rowID = next.rowID, let oldIndex = originalIndex[rowID] {
                    appendOriginal(oldIndex)
                    break
                }
                entries.append(next)
                lines.append(next.path)
            }
        }
        // A file containing only comments still has a header, not a footer.
        if original.isEmpty, let standalone = comments[0] { lines.append(contentsOf: standalone) }
        entries.append(contentsOf: remaining)
        lines.append(contentsOf: remaining.map(\.path))
        if !original.isEmpty, let footer = comments[original.count] { lines.append(contentsOf: footer) }
        if let orphaned = annotations[original.count] { lines.append(contentsOf: orphaned) }
        return (entries, lines.joined(separator: lineEnding) + lineEnding)
    }

    static let supportedExtensions: Set<String> = ["m3u", "m3u8"]
    private static let header = "#EXTM3U"
    private static let commentPrefix = "#"
    private static let lineEnding = "\r\n"

    static func playlistDirectory(in musicFolder: URL) -> URL {
        musicFolder.appendingPathComponent("playlists", isDirectory: true)
    }

    static func playlistFiles(in musicFolder: URL, fileManager: FileManager = .default) -> [URL] {
        let directory = playlistDirectory(in: musicFolder)
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return urls
            .filter { supportedExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func parseTrackEntries(from content: String) -> [String] {
        content.drop(while: { $0 == "\u{feff}" }).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix(commentPrefix) }
    }

    static func readText(from url: URL) throws -> String {
        if let utf8 = try? String(contentsOf: url, encoding: .utf8) {
            return utf8
        }
        return try String(contentsOf: url, encoding: .isoLatin1)
    }

    static func pathVariations(for entry: String, musicFolder: URL, playlistFileURL: URL) -> [String] {
        Paths(musicFolder: musicFolder, playlistFileURL: playlistFileURL).variations(for: entry)
    }

    static func relativeOrAbsolutePath(for trackURL: URL, musicFolder: URL, playlistFileURL: URL) -> String {
        Paths(musicFolder: musicFolder, playlistFileURL: playlistFileURL).path(for: trackURL)
    }

    // The directory URL and relative-path base are shared by all rows.
    struct Paths {
        private let root: [Substring]
        private let base: [Substring]

        init(musicFolder: URL, playlistFileURL: URL) {
            root = musicFolder.standardizedFileURL.path.split(separator: "/")
            base = Array(playlistFileURL.standardizedFileURL.path.split(separator: "/").dropLast())
        }

        func variations(for entry: String) -> [String] {
            var normalized = entry
            if entry.first?.isWhitespace == true || entry.last?.isWhitespace == true {
                normalized = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            // Strip URL schemes. Percent-decoding only applies to scheme-bearing entries:
            // bare relative/absolute paths are file paths and may legitimately contain
            // a literal `%` character, which unconditional decoding would corrupt.
            var wasSchemeEntry = false
            let schemePrefix = normalized.prefix(7).lowercased()
            for scheme in ["file://", "smb://", "afp://", "nfs://"] where schemePrefix.hasPrefix(scheme) {
                normalized = String(normalized.dropFirst(scheme.count))
                wasSchemeEntry = true
                break
            }

            if normalized.hasPrefix("//") {
                // UNC/SMB-style share path: map to a /Volumes mount point.
                normalized = "/Volumes" + String(normalized.dropFirst(1))
            }

            if normalized.utf8.contains(UInt8(ascii: "\\")) {
                normalized = normalized.replacingOccurrences(of: "\\", with: "/")
            }
            if wasSchemeEntry {
                normalized = normalized.removingPercentEncoding ?? normalized
            }

            var result: [String] = []
            func appendUnique(_ path: String) {
                if !result.contains(path) {
                    result.append(path)
                }
            }

            if normalized.hasPrefix("/") {
                appendUnique(URL(fileURLWithPath: normalized, isDirectory: false).standardizedFileURL.path)
                // Only emit the cross-form (drop or add `/Volumes`) variant for entries that
                // came in as a UNC/SMB share — a bare local path like /tmp/x.flac must not be
                // rewritten into /Volumes/tmp/x.flac, which could silently bind the wrong track.
                if normalized.hasPrefix("/Volumes/") {
                    appendUnique(String(normalized.dropFirst(8)))
                }
            } else {
                var relativePath = normalized
                while relativePath.hasPrefix("./") {
                    relativePath = String(relativePath.dropFirst(2))
                }
                // Standard M3U paths are relative to the playlist itself. Retain the
                // music-root interpretation only as a fallback for legacy files.
                let components = relativePath.split(separator: "/")
                appendUnique(Self.resolve(components, from: base))
                appendUnique(Self.resolve(components, from: root))
                appendUnique(relativePath)
            }

            return result
        }

        // Resolve POSIX components without probing each possibly-offline path.
        // Relative paths may climb above either base, but never above "/".
        private static func resolve(_ components: [Substring], from base: [Substring]) -> String {
            var result = base
            for part in components {
                if part == ".." {
                    _ = result.popLast()
                } else if part != "." {
                    result.append(part)
                }
            }
            return "/" + result.joined(separator: "/")
        }

        /// M3U treats leading # as a directive, backslashes as separators and
        /// newlines as record boundaries. Only scheme URLs are percent decoded.
        func path(for trackURL: URL) -> String {
            let track = trackURL.standardizedFileURL
            let target = track.path.split(separator: "/")
            let common = zip(base, target).prefix(while: { $0 == $1 }).count
            let relative = String(repeating: "../", count: base.count - common)
                + target.dropFirst(common).joined(separator: "/")
            let path = relative.isEmpty ? track.path : relative
            if path.contains("\\") || path.contains(where: \.isNewline)
                || path.first?.isWhitespace == true || path.last?.isWhitespace == true {
                return track.absoluteString
            }
            return path.hasPrefix(commentPrefix) ? "./" + path : path
        }
    }

    static func render(trackURLs: [URL], musicFolder: URL, playlistFileURL: URL) -> String {
        let paths = Paths(musicFolder: musicFolder, playlistFileURL: playlistFileURL)
        var lines = [header]
        lines.reserveCapacity(trackURLs.count + 1)

        for url in trackURLs {
            lines.append(paths.path(for: url))
        }

        return lines.joined(separator: lineEnding) + lineEnding
    }
}
