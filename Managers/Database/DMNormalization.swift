//
// DatabaseManager class extension
//
// This extension contains the data normalization methods which clean up any missing details in tracks,
// isolate duplicate album names as well as update track metadata across different db tables for album,
// artist, etc.
//

import Foundation
import GRDB

/// Cache for entity lookups within a single write transaction to avoid redundant SELECTs
class ScanLookupCache {
    var artists: [String: Artist] = [:]        // normalizedName -> Artist
    var albums: [String: Album] = [:]          // compositeKey -> Album
    var genres: [String: Genre] = [:]          // name -> Genre
    var affectedAlbumIDs = Set<Int64>()
}

extension DatabaseManager {
    /// Rebuild once per scan batch so removed album tags cannot leave stale
    /// primary artists or release dates attached to a surviving album.
    func refreshScannedAlbumMetadata(in db: Database, cache: ScanLookupCache) throws {
        try rebuildAlbumMetadata(albumIDs: cache.affectedAlbumIDs, in: db)
        try rebuildAlbumArtists(albumIDs: cache.affectedAlbumIDs, in: db)
    }

    // MARK: - Artist Management

    /// Find or create an artist by name
    func findOrCreateArtist(_ name: String, in db: Database, cache: ScanLookupCache? = nil) throws -> Artist {
        let normalizedName = ArtistParser.normalizeArtistName(name)

        // Check cache first
        if let cached = cache?.artists[normalizedName] {
            return cached
        }

        // Try to find existing artist
        if let existing = try Artist
            .filter(Artist.Columns.normalizedName == normalizedName)
            .fetchOne(db) {
            cache?.artists[normalizedName] = existing
            return existing
        }

        // Resolve a merged-away name to its canonical artist via alias (see DMMerge).
        if let alias = try ArtistAlias.filter(ArtistAlias.Columns.normalizedAlias == normalizedName).fetchOne(db),
           let canonical = try Artist.fetchOne(db, key: alias.canonicalArtistId) {
            cache?.artists[normalizedName] = canonical
            return canonical
        }

        // Create new artist
        let artist = Artist(name: name)
        try artist.insert(db)
        cache?.artists[normalizedName] = artist
        return artist
    }

    /// Process all artists for a track (artists, composers, album artists)
    func processTrackArtists(_ track: FullTrack, in db: Database, cache: ScanLookupCache? = nil) throws {
        guard let trackId = track.trackId else { return }

        // Process main artists
        if !track.artist.isEmpty && track.artist != "Unknown Artist" {
            try processArtistsForField(
                track.artist,
                trackId: trackId,
                role: TrackArtist.Role.artist,
                in: db,
                cache: cache
            )
        }

        // Process composers
        if !track.composer.isEmpty && track.composer != "Unknown Composer" {
            try processArtistsForField(
                track.composer,
                trackId: trackId,
                role: TrackArtist.Role.composer,
                in: db,
                cache: cache
            )
        }

        // Process album artists; fall back to the track artist when there's no
        // album-artist tag so the track still groups under an album artist (matches
        // how most players treat a missing album-artist). See resolvedAlbumArtistField.
        if let albumArtistField = resolvedAlbumArtistField(for: track) {
            try processArtistsForField(
                albumArtistField,
                trackId: trackId,
                role: TrackArtist.Role.albumArtist,
                in: db,
                cache: cache
            )
        }
    }

    /// The album-artist field for a track: the album-artist tag when present, else the
    /// track artist as a fallback (nil when neither is meaningful). Shared by ingestion
    /// and the v12 backfill so both apply the same rule.
    func resolvedAlbumArtistField(for track: FullTrack) -> String? {
        LibraryFilterType.resolvedAlbumArtist(albumArtist: track.albumArtist, artist: track.artist)
    }

    func processArtistsForField(_ field: String, trackId: Int64, role: String, in db: Database, cache: ScanLookupCache? = nil) throws {
        let artistNames = ArtistParser.parse(field)
        var linked = Set<Int64>()

        for (index, artistName) in artistNames.enumerated() {
            if role == TrackArtist.Role.albumArtist && artistName == LibraryFilterType.albumArtists.unknownPlaceholder {
                continue
            }
            let artist = try findOrCreateArtist(artistName, in: db, cache: cache)

            // Distinct tag values can resolve to the same artist after a merge.
            guard let artistId = artist.id, linked.insert(artistId).inserted else { continue }

            // Create track-artist relationship
            let trackArtist = TrackArtist(
                trackId: trackId,
                artistId: artistId,
                role: role,
                position: index
            )

            try trackArtist.insert(db)
        }
    }

    // MARK: - Album Management

    static func primaryArtist(for track: FullTrack) -> String? {
        if let name = track.albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty, name != "Unknown Artist", name != "Unknown Album Artist" {
            return name
        }
        if track.compilation { return "Various Artists" }
        guard !track.artist.isEmpty, track.artist != "Unknown Artist" else { return nil }
        return ArtistParser.parse(track.artist).first
    }

    /// Guest credits never identify a release. Untagged releases have their own bucket.
    func findOrCreateAlbum(_ title: String, albumArtist: String?, in db: Database, cache: ScanLookupCache? = nil) throws -> Album {
        let normalizedTitle = Album.normalizeTitle(title)
        let normalizedArtistName = albumArtist.flatMap { artist in
            (!artist.isEmpty && artist != "Unknown Artist") ? ArtistParser.normalizeArtistName(artist) : nil
        }

        // Check cache first
        let cacheKey = AlbumAlias.key(normalizedTitle, normalizedArtistName)
        if let cached = cache?.albums[cacheKey] {
            return cached
        }

        // Resolve a merged-away album to its canonical album via alias (see DMMerge).
        if let alias = try AlbumAlias.filter(AlbumAlias.Columns.normalizedKey == cacheKey).fetchOne(db),
           let canonical = try Album.fetchOne(db, key: alias.canonicalAlbumId) {
            cache?.albums[cacheKey] = canonical
            return canonical
        }

        let resolvedArtist = try albumArtist.flatMap { name -> Artist? in
            guard normalizedArtistName != nil else { return nil }
            return try findOrCreateArtist(name, in: db, cache: cache)
        }
        if let canonicalName = resolvedArtist?.normalizedName, canonicalName != normalizedArtistName,
           let alias = try AlbumAlias.fetchOne(db, key: AlbumAlias.key(normalizedTitle, canonicalName)),
           let album = try Album.fetchOne(db, key: alias.canonicalAlbumId) {
            cache?.albums[cacheKey] = album
            return album
        }
        if let existing = try Album.fetchOne(db, sql: """
            SELECT a.* FROM albums a
            LEFT JOIN album_artists aa ON aa.album_id = a.id AND aa.role = 'primary'
            WHERE a.normalized_title = ? AND aa.artist_id IS ?
            ORDER BY a.id LIMIT 1
            """, arguments: [normalizedTitle, resolvedArtist?.id]) {
            cache?.albums[cacheKey] = existing
            return existing
        }

        // No existing album found, create new one
        let album = Album(title: title)
        try album.insert(db)

        if let artistId = resolvedArtist?.id, let albumId = album.id {
            let relation = AlbumArtist(
                albumId: albumId,
                artistId: artistId,
                role: AlbumArtist.Role.primary,
                position: 0
            )
            try relation.insert(db)
        }

        cache?.albums[cacheKey] = album
        return album
    }

    /// Process album for a track
    func processTrackAlbum(_ track: inout FullTrack, in db: Database, cache: ScanLookupCache? = nil) throws {
        guard !track.album.isEmpty && track.album != "Unknown Album" else { return }

        let albumArtistName = Self.primaryArtist(for: track)
        let album = try findOrCreateAlbum(track.album, albumArtist: albumArtistName, in: db, cache: cache)
        track.albumId = album.id

        // Update album metadata if we have more info
        if let albumId = album.id {
            try updateAlbumMetadata(albumId: albumId, from: track, in: db)

            // Process all artists from the track as album artists
            if !track.artist.isEmpty && track.artist != "Unknown Artist" {
                try processAlbumArtists(albumId, artistString: track.artist, in: db, cache: cache)
            }
        }
    }

    /// Process all artists for an album
    private func processAlbumArtists(_ albumId: Int64, artistString: String, in db: Database, cache: ScanLookupCache? = nil) throws {
        // Parse all artists from the string
        let artistNames = ArtistParser.parse(artistString)

        // Get existing album artists
        let existingAlbumArtists = try AlbumArtist
            .filter(AlbumArtist.Columns.albumId == albumId)
            .fetchAll(db)
        
        // Create a set of existing artist IDs for this album
        var existingArtistIds = Set(existingAlbumArtists.map { $0.artistId })
        
        for (index, artistName) in artistNames.enumerated() {
            let artist = try findOrCreateArtist(artistName, in: db, cache: cache)

            guard let artistId = artist.id else { continue }

            // Skip if this artist is already associated with the album
            if !existingArtistIds.insert(artistId).inserted {
                continue
            }
            
            // Determine role - primary for first artist if no artists exist yet
            let role: String
            if existingAlbumArtists.isEmpty && index == 0 {
                role = AlbumArtist.Role.primary
            } else {
                role = AlbumArtist.Role.featured
            }
            
            // Calculate position
            let position = existingAlbumArtists.count + index
            
            // Create album-artist relationship
            let albumArtist = AlbumArtist(
                albumId: albumId,
                artistId: artistId,
                role: role,
                position: position
            )
            
            try albumArtist.insert(db)
        }
    }

    private func updateAlbumMetadata(albumId: Int64, from track: FullTrack, in db: Database) throws {
        guard let album = try Album.fetchOne(db, key: albumId) else { return }

        var needsUpdate = false

        // Update release year if not set
        if album.releaseYear == nil && !track.year.isEmpty && track.year != "Unknown Year" {
            if let year = Int(track.year), (1900...2100).contains(year) {
                album.releaseYear = year
                needsUpdate = true
            }
        }

        // Update release date if not set
        if album.releaseDate == nil && track.releaseDate != nil {
            album.releaseDate = track.releaseDate
            needsUpdate = true
        }

        // Copy extended metadata that might be useful
        if album.label == nil, let label = track.extendedMetadata?.label {
            album.label = label
            needsUpdate = true
        }

        if needsUpdate {
            try album.update(db)
        }
    }

    // MARK: - Genre Management

    /// Find or create genres for a track
    func processTrackGenres(_ track: FullTrack, in db: Database, cache: ScanLookupCache? = nil) throws {
        guard let trackId = track.trackId,
              !track.genre.isEmpty && track.genre != "Unknown Genre" else { return }

        // Genres might be separated by various delimiters
        let genreNames = track.genre
            .split(separator: ";")
            .flatMap { $0.split(separator: "/") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .removingDuplicates()

        for genreName in genreNames {
            let genre = try findOrCreateGenre(String(genreName), in: db, cache: cache)

            guard let genreId = genre.id else { continue }

            // Create track-genre relationship
            let trackGenre = TrackGenre(trackId: trackId, genreId: genreId)
            try trackGenre.insert(db)
        }
    }

    private func findOrCreateGenre(_ name: String, in db: Database, cache: ScanLookupCache? = nil) throws -> Genre {
        // Check cache first
        if let cached = cache?.genres[name] {
            return cached
        }

        if let existing = try Genre
            .filter(Genre.Columns.name == name)
            .fetchOne(db) {
            cache?.genres[name] = existing
            return existing
        }

        // Genre is a value type. Cache the inserted row including its generated ID.
        let genre = try Genre(name: name).insertAndFetch(db)
        cache?.genres[name] = genre
        return genre
    }

    // MARK: - Stats Update

    /// Update artist and album statistics
    func updateEntityStats(in db: Database) throws {
        try updateArtistStats(in: db)
        try updateAlbumStats(in: db)
    }

    /// Recompute totalTracks and totalAlbums for every artist in a single SQL statement.
    func updateArtistStats(in db: Database) throws {
        // GRDB's query interface can't express correlated subqueries bound
        // to the UPDATE's outer row so we're using raw SQL here.
        try db.execute(sql: """
            UPDATE artists
            SET total_tracks = (
                    SELECT COUNT(DISTINCT ta.track_id)
                    FROM track_artists ta
                    JOIN tracks t ON t.id = ta.track_id
                    WHERE ta.artist_id = artists.id
                      AND ta.role = 'artist'
                      AND t.is_duplicate = 0
                ),
                total_albums = (
                    SELECT COUNT(DISTINCT album_id)
                    FROM album_artists
                    WHERE artist_id = artists.id
                ),
                updated_at = ?
            """, arguments: [Date()])
    }

    /// Recompute totalTracks for every album in a single SQL statement.
    func updateAlbumStats(in db: Database) throws {
        // GRDB's query interface can't express correlated subqueries bound
        // to the UPDATE's outer row so we're using raw SQL here.
        try db.execute(sql: """
            UPDATE albums
            SET total_tracks = (
                    SELECT COUNT(*)
                    FROM tracks
                    WHERE tracks.album_id = albums.id
                      AND tracks.is_duplicate = 0
                ),
                updated_at = ?
            """, arguments: [Date()])
    }

    // MARK: - Query Methods for Normalized Data

    /// Get all artists with track counts
    func getAllArtists() throws -> [Artist] {
        try dbQueue.read { db in
            try Artist
                .order(Artist.Columns.sortName)
                .fetchAll(db)
        }
    }

    /// Get all albums with track counts
    func getAllAlbums() throws -> [Album] {
        try dbQueue.read { db in
            try Album
                .order(Album.Columns.sortTitle)
                .fetchAll(db)
        }
    }

    /// Get all genres with track counts
    func getAllGenres() throws -> [Genre] {
        try dbQueue.read { db in
            try Genre
                .order(Genre.Columns.name)
                .fetchAll(db)
        }
    }

    /// Get tracks by artist (including all roles)
    func getTracksByArtist(_ artistId: Int64) throws -> [Track] {
        try dbQueue.read { db in
            let trackIds = try TrackArtist
                .filter(TrackArtist.Columns.artistId == artistId)
                .select(TrackArtist.Columns.trackId, as: Int64.self)
                .fetchAll(db)

            return try Track
                .filter(trackIds.contains(Track.Columns.trackId))
                .fetchAll(db)
        }
    }

    /// Get tracks by album
    func getTracksByAlbum(_ albumId: Int64) throws -> [Track] {
        try dbQueue.read { db in
            try Track
                .filter(Track.Columns.albumId == albumId)
                .order(Track.Columns.discNumber, Track.Columns.trackNumber)
                .fetchAll(db)
        }
    }

    /// Get tracks by genre
    func getTracksByGenre(_ genreId: Int64) throws -> [Track] {
        try dbQueue.read { db in
            let trackIds = try TrackGenre
                .filter(TrackGenre.Columns.genreId == genreId)
                .select(TrackGenre.Columns.trackId, as: Int64.self)
                .fetchAll(db)

            return try Track
                .filter(trackIds.contains(Track.Columns.trackId))
                .fetchAll(db)
        }
    }

    /// Get tracks by decade
    func getTracksByDecade(_ decade: Int) throws -> [Track] {
        try dbQueue.read { db in
            let startYear = String(decade)
            let endYear = String(decade + 9)

            return try Track
                .filter(Track.Columns.year >= startYear)
                .filter(Track.Columns.year <= endYear)
                .filter(Track.Columns.year != "")
                .filter(Track.Columns.year != "Unknown Year")
                .order(Track.Columns.year, Track.Columns.album)
                .fetchAll(db)
        }
    }

    /// Get decade statistics
    func getDecadeStats() throws -> [(decade: Int, count: Int)] {
        try dbQueue.read { db in
            // A single GROUP BY query returns one row per year with its count; we then
            // bucket the per-year counts into decades in Swift. This replaces the prior
            // per-year COUNT(*) loop (one query per distinct year).
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT year, COUNT(*) AS track_count
                    FROM tracks
                    WHERE year != '' AND year != 'Unknown Year'
                    GROUP BY year
                    """
            )

            var decadeStats: [Int: Int] = [:]
            for row in rows {
                guard let year = Int(row["year"]), year > 0 else { continue }
                let decade = (year / 10) * 10
                let count: Int = row["track_count"]
                decadeStats[decade, default: 0] += count
            }

            // Convert to array and sort
            return decadeStats
                .map { (decade: $0.key, count: $0.value) }
                .sorted { $0.decade > $1.decade }
        }
    }

    /// Repair old automatic grouping from stored tags without accessing files.
    /// Exclude manual merges, even if they deliberately combine different artists.
    func repairAlbumIdentities(in db: Database) throws {
        let candidates = try Int64.fetchAll(db, sql: """
            SELECT t.album_id FROM tracks t
            WHERE t.album_id IS NOT NULL
              AND NOT EXISTS (SELECT 1 FROM album_aliases WHERE canonical_album_id = t.album_id)
            GROUP BY t.album_id
            HAVING COUNT(DISTINCT COALESCE(NULLIF(t.album_artist, ''), t.artist, '')) > 1
                OR MIN(COALESCE(t.compilation, 0)) <> MAX(COALESCE(t.compilation, 0))
            """)
        let cache = ScanLookupCache()
        for id in candidates {
            let tracks = try FullTrack.filter(FullTrack.Columns.albumId == id)
                .order(FullTrack.Columns.trackId).fetchAll(db)
            let names = Set(tracks.map { Self.primaryArtist(for: $0).map(ArtistParser.normalizeArtistName) })
            guard names.count > 1 else { continue }
            for track in tracks {
                let album = try findOrCreateAlbum(track.album, albumArtist: Self.primaryArtist(for: track), in: db, cache: cache)
                guard let target = album.id, target != id else { continue }
                try db.execute(sql: "UPDATE tracks SET album_id = ? WHERE id = ?", arguments: [target, track.trackId])
                cache.affectedAlbumIDs.formUnion([id, target])
            }
        }
        for batch in Array(cache.affectedAlbumIDs).chunked(into: 300) {
            try rebuildAlbumMetadata(albumIDs: Set(batch), in: db)
            try rebuildAlbumArtists(albumIDs: Set(batch), in: db)
        }
        if !cache.affectedAlbumIDs.isEmpty { try cleanupOrphanedDataLocked(in: db) }
    }
}
