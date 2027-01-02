import Foundation
import GRDB

extension DatabaseManager {
    /// Called by the trash worker. During reconciliation virtual rows can already
    /// exist while the old whole-file row still awaits removal.
    func canTrashAudioFile(trackId: Int64, path: String) throws -> Bool {
        try dbQueue.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT EXISTS (
                    SELECT 1 FROM tracks WHERE id = ? AND path = ? AND cue_segment IS NULL
                ) AND NOT EXISTS (
                    SELECT 1 FROM tracks
                    WHERE cue_segment IS NOT NULL AND json_valid(cue_segment)
                      AND json_extract(cue_segment, '$.sourcePath') = ?
                )
                """, arguments: [trackId, path, path]) == true
        }
    }

    /// Prepare a whole sheet before changing the database. An invalid or missing
    /// source leaves ordinary audio import available instead of hiding the rip.
    func prepareCueTracks(
        sheets: [URL], audioURLs: [URL], folderId: Int64,
        existing: [String: FullTrack]
    ) async throws -> [(FullTrack, TrackMetadata)] {
        guard !sheets.isEmpty else { return [] }
        let sourceIndex = CueSheet.SourceIndex(audioURLs)
        let existingSheets = Set(existing.values.compactMap { $0.cueSegment?.sheetPath })
        var result: [(FullTrack, TrackMetadata)] = []
        var claimedSources = Set<String>()
        var metadataByPath: [String: TrackMetadata] = [:]
        for sheetURL in sheets.sorted(by: { $0.path < $1.path }) {
            do {
                let sheet = try CueSheet.read(from: sheetURL)
                let sources = try sheet.resolveSources(relativeTo: sheetURL, using: sourceIndex)
                guard claimedSources.isDisjoint(with: sources.map(\.path)) else {
                    throw CueSheet.ParseError.invalidSheet
                }
                for source in Set(sources) where metadataByPath[source.path] == nil {
                    let metadata = await MetadataEngine.extractMetadata(from: source)
                    guard metadata.readSucceeded else {
                        // Abort before reconciliation: a transient read failure
                        // must not replace existing virtual tracks with a whole file.
                        throw DatabaseError.scanFailed("Cannot read metadata: \(source.path)")
                    }
                    metadataByPath[source.path] = metadata
                }
                if existingSheets.contains(sheetURL.path),
                   let unavailable = sources.first(where: {
                       guard let duration = metadataByPath[$0.path]?.duration else { return true }
                       return !duration.isFinite || duration <= 0
                   }) {
                    // A tag-only read does not establish that the sheet is invalid.
                    // Let the caller invalidate the scan hash and retry next time.
                    throw DatabaseError.scanFailed("Cannot read duration: \(unavailable.path)")
                }
                var prepared: [(FullTrack, TrackMetadata)] = []
                let albumArtist = cueAlbumArtist(sheet, metadata: metadataByPath[sources[0].path])
                let albumTitle = sheet.title ?? sheetURL.deletingPathExtension().lastPathComponent
                for (index, entry) in sheet.entries.enumerated() {
                    let source = sources[index]
                    guard let metadata = metadataByPath[source.path], let start = entry.start,
                          metadata.duration.isFinite, metadata.duration > start else {
                        throw CueSheet.ParseError.invalidSheet
                    }
                    let nextIndex = sources.indices.dropFirst(index + 1).first { sources[$0] == source }
                    let end = nextIndex.flatMap { sheet.entries[$0].start } ?? metadata.duration
                    guard end > start, end <= metadata.duration + 1.0 / 75 else {
                        throw CueSheet.ParseError.invalidSheet
                    }
                    let segment = CueTrackSegment(sheetPath: sheetURL.path, sourcePath: source.path,
                                                  number: entry.number, start: start, end: min(end, metadata.duration), albumSourcePath: sources[0].path)
                    // Reuse IDs, date-added and listening history across CUE edits.
                    var track = existing[segment.libraryPath] ?? FullTrack(url: source)
                    // A changed FILE can keep its virtual ID but needs the new source URL.
                    if track.url != source {
                        let previous = track
                        track = FullTrack(url: source)
                        track.trackId = previous.trackId
                        track.dateAdded = previous.dateAdded
                        track.playCount = previous.playCount
                        track.lastPlayedDate = previous.lastPlayedDate
                    }
                    track.folderId = folderId
                    applyMetadataToTrack(&track, from: metadata, at: source)
                    track.cueSegment = segment
                    track.title = entry.title ?? String(format: "%02d", entry.number)
                    track.artist = entry.performer ?? sheet.performer ?? albumArtist
                    track.album = albumTitle
                    track.albumArtist = albumArtist
                    track.composer = entry.songwriter ?? sheet.songwriter ?? track.composer
                    track.genre = sheet.genre ?? track.genre
                    track.year = sheet.year ?? track.year
                    track.releaseDate = sheet.year ?? track.releaseDate
                    track.discNumber = sheet.discNumber ?? track.discNumber
                    track.trackNumber = entry.number
                    track.totalTracks = sheet.entries.count
                    track.duration = segment.duration
                    // File-level sort tags describe the entire image.
                    track.sortTitle = nil
                    track.sortArtist = nil
                    track.sortAlbum = nil
                    track.sortAlbumArtist = nil
                    prepared.append((track, metadata))
                }
                result += prepared
                claimedSources.formUnion(sources.map(\.path))
            } catch let error as CueSheet.ParseError {
                Logger.warning("Ignoring unusable CUE sheet \(sheetURL.lastPathComponent): \(error)")
            }
        }
        return result
    }

    private func cueAlbumArtist(_ sheet: CueSheet, metadata: TrackMetadata?) -> String {
        func name(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty, value != "Unknown Artist", value != "Unknown Album Artist" else { return nil }
            return value
        }
        if let artist = name(sheet.performer) ?? name(metadata?.albumArtist) ?? name(metadata?.artist) {
            return artist
        }
        // Normalization ignores "Unknown Artist" and otherwise falls back to
        // individual performers, splitting a single release into several albums.
        let performers = Set(sheet.entries.compactMap { name($0.performer) })
        if performers.count > 1 || metadata?.compilation == true { return "Various Artists" }
        return performers.first ?? "Unknown Artist"
    }

    func saveCueTracks(_ tracks: [(FullTrack, TrackMetadata)]) async throws {
        guard !tracks.isEmpty else { return }
        try await dbQueue.write { db in
            var keys = try self.duplicateKeys(for: tracks.compactMap { $0.0.trackId }, in: db)
            let cache = ScanLookupCache()
            for (track, metadata) in tracks {
                keys.insert(track.duplicateKey)
                if track.trackId == nil {
                    try self.processNewTrack(track, metadata: metadata, in: db, cache: cache)
                } else {
                    try self.processUpdatedTrack(track, in: db, cache: cache)
                }
            }
            try self.refreshDuplicateGroups(keys: keys, in: db, returningTracks: false)
            try self.refreshScannedAlbumMetadata(in: db, cache: cache)
        }
    }
}
