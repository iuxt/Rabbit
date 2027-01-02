import Foundation

enum TrackTrashSidecars {
    static let lyricExtensions = ["ttml", "ksc", "lrc", "srt"]
    // Reuse the canonical format lists so a newly-supported audio/artwork extension
    // is recognized here automatically. Hand-maintaining a parallel copy risks
    // trashing directory cover art when the audio set grows but this list doesn't
    // (the scanner would then see "no remaining audio file" and remove the art).
    private static let supportedAudioExtensions: Set<String> = Set(AudioFormat.supportedExtensions.map { $0.lowercased() })
    private static let supportedArtworkExtensions: Set<String> = Set(AlbumArtFormat.supportedExtensions.map { $0.lowercased() })
    private static let knownArtworkFilenames: Set<String> = Set(AlbumArtFormat.knownFilenames.map { $0.lowercased() })

    static func sidecarURLs(
        forAudioURL audioURL: URL,
        fileManager: FileManager = .default
    ) -> [URL] {
        sidecars(in: audioURL.deletingLastPathComponent(), for: [audioURL],
                 excluding: audioURL, fileManager: fileManager).map(\.url)
    }

    /// A single move is planned just before trashing its audio. Batch callers
    /// pass only successful moves, after all audio moves in the directory.
    static func sidecars(
        in directory: URL,
        for audioURLs: [URL],
        excluding pendingMove: URL? = nil,
        fileManager: FileManager = .default
    ) -> [(owner: URL, url: URL)] {
        // If enumeration fails, ownership is unknown. Preserve every sidecar.
        guard let owner = audioURLs.last,
              let contents = try? fileManager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey]
              ) else { return [] }

        let pendingPath = pendingMove?.standardizedFileURL.path
        var remainingStems = Set<String>()
        var containsCueSheet = false
        var lyrics: [URL] = []
        var artwork: [URL] = []
        for url in contents {
            let ext = url.pathExtension.lowercased()
            if ext == "cue" {
                // The sheet can use this directory's cover even when its audio
                // lives in a subdirectory. It does not own same-stem lyrics.
                containsCueSheet = true
            } else if supportedAudioExtensions.contains(ext), isRegularFile(url) {
                if let pendingPath, url.standardizedFileURL.path == pendingPath { continue }
                remainingStems.insert(foldedStem(url))
            } else if lyricExtensions.contains(ext), isRegularFile(url) {
                lyrics.append(url)
            } else if supportedArtworkExtensions.contains(ext),
                      knownArtworkFilenames.contains(url.deletingPathExtension().lastPathComponent.lowercased()),
                      isRegularFile(url),
                      (try? url.resourceValues(forKeys: [.isHiddenKey]).isHidden) == false {
                artwork.append(url)
            }
        }

        var result: [(owner: URL, url: URL)] = []
        if !lyrics.isEmpty {
            let caseSensitive = (try? directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                .volumeSupportsCaseSensitiveNames) != false
            func key(_ url: URL) -> String {
                caseSensitive ? url.deletingPathExtension().lastPathComponent : foldedStem(url)
            }
            var owners: [String: URL] = [:]
            for audio in audioURLs { owners[key(audio)] = audio }
            for lyric in lyrics {
                // Protect shared stems even on case-sensitive volumes. Only move
                // names a direct lookup of the lowercase lyric extension can open.
                guard !remainingStems.contains(foldedStem(lyric)),
                      !caseSensitive || lyric.pathExtension == lyric.pathExtension.lowercased(),
                      let audio = owners[key(lyric)] else { continue }
                result.append((audio, lyric))
            }
        }
        if remainingStems.isEmpty && !containsCueSheet {
            result += artwork.map { (owner, $0) }
        }
        return result
    }

    private static func foldedStem(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent.folding(options: .caseInsensitive, locale: nil)
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
}
