import Foundation
import SFBAudioEngine

enum TrackMetadataFileError: LocalizedError {
    case fileMissing(String)
    case unsupportedFormat(String)
    case fileNotWritable(String)
    case readFailed(String)
    case writeFailed(String)
    case verificationFailed([TrackMetadataEditableField])
    case embeddedRemovalFailed
    case embeddedWriteFailed

    var errorDescription: String? {
        switch self {
        case .fileMissing(let name):
            return String.localizedStringWithFormat(
                String(appLocalized: "The file “%1$@” no longer exists."),
                name
            )
        case .unsupportedFormat(let format):
            return String.localizedStringWithFormat(
                String(appLocalized: "The %1$@ format is read-only."),
                format.uppercased()
            )
        case .fileNotWritable(let name):
            return String.localizedStringWithFormat(
                String(appLocalized: "The file “%1$@” is not writable."),
                name
            )
        case .readFailed(let detail):
            return String.localizedStringWithFormat(
                String(appLocalized: "Could not read tags: %1$@"),
                detail
            )
        case .writeFailed(let detail):
            return String.localizedStringWithFormat(
                String(appLocalized: "Could not save tags: %1$@"),
                detail
            )
        case .embeddedRemovalFailed:
            return String(appLocalized: "Embedded lyrics or artwork could not be deleted. Please reopen the editor and try again.")
        case .embeddedWriteFailed:
            return String(appLocalized: "Embedded lyrics or artwork could not be verified after saving. Please reopen the editor and try again.")
        case .verificationFailed(let fields):
            let names = fields.map(localizedMetadataFieldName).joined(separator: ", ")
            return String.localizedStringWithFormat(
                String(appLocalized: "Saved tags could not be verified: %1$@"),
                names
            )
        }
    }

    var isPreflightSkip: Bool {
        switch self {
        case .fileMissing, .unsupportedFormat, .fileNotWritable:
            return true
        case .readFailed, .writeFailed, .verificationFailed, .embeddedRemovalFailed, .embeddedWriteFailed:
            return false
        }
    }
}

private func localizedMetadataFieldName(
    _ field: TrackMetadataEditableField
) -> String {
    switch field {
    case .title: return String(appLocalized: "Title")
    case .artist: return String(appLocalized: "Artist")
    case .album: return String(appLocalized: "Album")
    case .albumArtist: return String(appLocalized: "Album Artist")
    case .composer: return String(appLocalized: "Composer")
    case .genre: return String(appLocalized: "Genre")
    case .releaseDate: return String(appLocalized: "Release Date")
    case .trackNumber: return String(appLocalized: "Track Number")
    case .trackTotal: return String(appLocalized: "Total Tracks")
    case .discNumber: return String(appLocalized: "Disc Number")
    case .discTotal: return String(appLocalized: "Total Discs")
    case .bpm: return String(appLocalized: "BPM")
    case .compilation: return String(appLocalized: "Compilation")
    case .comment: return String(appLocalized: "Comment")
    }
}

extension AudioFile {
    /// SFBAudioEngine 0.13 assigns the MP4 grouping atom to lyrics. Correct it
    /// for both scanning and editing, including files that only have a grouping.
    var rabbitMetadata: AudioMetadata {
        let tags = metadata
        if tags.lyrics != nil,
           ["MP4", "AAC", "Apple Lossless"].contains(properties.formatName ?? ""),
           let text = ID3TrackMetadataWriter.mp4Text(at: url) {
            tags.lyrics = text.lyrics
            tags.grouping = text.grouping
        }
        // SFB parses only the first number of a combined APEv2 value (02/10).
        // Explicit TRACKTOTAL and DISCTOTAL fields take precedence.
        if (tags.trackNumber != nil && tags.trackTotal == nil) ||
            (tags.discNumber != nil && tags.discTotal == nil),
           ["WavPack", "Musepack", "Monkey's Audio"].contains(properties.formatName ?? "") {
            let totals = url.path.withCString { PTAPECombinedTotalsAtPath($0) }
            if tags.trackTotal == nil, totals.tracks > 0 { tags.trackTotal = Int(totals.tracks) }
            if tags.discTotal == nil, totals.discs > 0 { tags.discTotal = Int(totals.discs) }
        }
        return tags
    }
}

actor SFBTrackMetadataFileService {
    static let writableExtensions: Set<String> = [
        "mp3", "m4a", "flac", "wav", "aiff", "aif",
        "ogg", "oga", "opus", "spx", "ape", "mpc",
        "wv", "tta"
    ]

    private let fileManager = FileManager.default

    func load(target: TrackMetadataEditTarget) -> TrackMetadataLoadResult {
        do {
            return .loaded(try loadSnapshot(target: target))
        } catch {
            return .unavailable(
                target: target,
                reason: error.localizedDescription
            )
        }
    }

    func preflightWrite(target: TrackMetadataEditTarget) throws {
        let didStartScope = target.url.startAccessingSecurityScopedResource()
        defer {
            if didStartScope {
                target.url.stopAccessingSecurityScopedResource()
            }
        }

        _ = try validateWritable(target)
        do {
            _ = try AudioFile(readingPropertiesAndMetadataFrom: target.url)
        } catch {
            throw TrackMetadataFileError.readFailed(error.localizedDescription)
        }
    }

    func write(
        target: TrackMetadataEditTarget,
        patch: TrackMetadataPatch
    ) throws -> TrackMetadataSnapshot {
        guard !patch.isEmpty else {
            return try loadSnapshot(target: target)
        }

        let didStartScope = target.url.startAccessingSecurityScopedResource()
        defer {
            if didStartScope {
                target.url.stopAccessingSecurityScopedResource()
            }
        }

        _ = try validateWritable(target)
        do {
            try ID3TrackMetadataWriter.write(patch, to: target.url)
        } catch {
            throw TrackMetadataFileError.writeFailed(
                error.localizedDescription
            )
        }

        let verified = try loadSnapshot(target: target)
        let mismatches = patch.mismatchedFields(in: verified.tags)
        guard mismatches.isEmpty else {
            throw TrackMetadataFileError.verificationFailed(mismatches)
        }
        guard (!patch.removeEmbeddedLyrics || verified.embeddedLyrics == nil),
              (!patch.removeEmbeddedArtwork || verified.embeddedArtwork.isEmpty) else {
            throw TrackMetadataFileError.embeddedRemovalFailed
        }
        if let lyrics = patch.embeddedLyrics, verified.embeddedLyrics != lyrics {
            throw TrackMetadataFileError.embeddedWriteFailed
        }
        if let artwork = patch.embeddedArtwork, verified.embeddedArtwork != [artwork] {
            throw TrackMetadataFileError.embeddedWriteFailed
        }
        return verified
    }

    private func loadSnapshot(
        target: TrackMetadataEditTarget
    ) throws -> TrackMetadataSnapshot {
        guard fileManager.fileExists(atPath: target.url.path) else {
            throw TrackMetadataFileError.fileMissing(target.displayName)
        }

        let didStartScope = target.url.startAccessingSecurityScopedResource()
        defer {
            if didStartScope {
                target.url.stopAccessingSecurityScopedResource()
            }
        }

        var target = target
        target.fileVersion = try fileVersion(at: target.url)
        let audioFile: AudioFile
        do {
            audioFile = try AudioFile(readingPropertiesAndMetadataFrom: target.url)
        } catch {
            throw TrackMetadataFileError.readFailed(error.localizedDescription)
        }

        let metadata = audioFile.rabbitMetadata
        let tags = TrackEditableTags(
            title: metadata.title,
            artist: metadata.artist,
            album: metadata.albumTitle,
            albumArtist: metadata.albumArtist,
            composer: metadata.composer,
            genre: metadata.genre,
            releaseDate: metadata.releaseDate,
            trackNumber: metadata.trackNumber,
            trackTotal: metadata.trackTotal,
            discNumber: metadata.discNumber,
            discTotal: metadata.discTotal,
            bpm: metadata.bpm,
            compilation: metadata.isCompilation ?? false,
            comment: metadata.comment
        ).normalized()

        let restrictionReason = writeRestriction(for: target)

        let resourceValues = try? target.url.resourceValues(forKeys: [.fileSizeKey])
        let fileSize = resourceValues?.fileSize.map(Int64.init)
        let format = target.url.pathExtension.lowercased()

        return TrackMetadataSnapshot(
            target: target,
            tags: tags,
            file: TrackMetadataFileSummary(
                filename: target.displayName,
                path: target.url.path,
                format: format,
                duration: audioFile.properties.duration,
                fileSize: fileSize
            ),
            isWritable: restrictionReason == nil,
            restrictionReason: restrictionReason,
            embeddedLyrics: metadata.lyrics,
            embeddedArtwork: metadata.attachedPictures.map(\.imageData)
        )
    }

    private func writeRestriction(
        for target: TrackMetadataEditTarget
    ) -> String? {
        do {
            _ = try validateWritable(target)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func fileVersion(at url: URL) throws -> TrackMetadataEditTarget.FileVersion {
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
        return .init(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                     modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanos: info.st_mtimespec.tv_nsec)
    }

    private func validateWritable(
        _ target: TrackMetadataEditTarget
    ) throws -> ID3TrackMetadataContainer {
        guard fileManager.fileExists(atPath: target.url.path) else {
            throw TrackMetadataFileError.fileMissing(target.displayName)
        }
        let format = target.url.pathExtension.lowercased()
        guard Self.writableExtensions.contains(format) else {
            throw TrackMetadataFileError.unsupportedFormat(format)
        }
        guard fileManager.isWritableFile(atPath: target.url.path) else {
            throw TrackMetadataFileError.fileNotWritable(target.displayName)
        }
        let id3Container = ID3TrackMetadataWriter.probe(target.url)
        guard id3Container.supportsSelectiveWriting else {
            throw TrackMetadataFileError.unsupportedFormat(format)
        }
        if format == "mp3", id3Container != .mpeg {
            throw TrackMetadataFileError.unsupportedFormat(format)
        }
        if let expected = target.fileVersion, try fileVersion(at: target.url) != expected {
            throw TrackMetadataFileError.writeFailed(
                String(appLocalized: "The audio file changed. Reopen the editor and try again.")
            )
        }
        return id3Container
    }
}
