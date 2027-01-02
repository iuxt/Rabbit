//
// DatabaseMigration.swift
//
// Database migration entry point for Rabbit using GRDB's migration system.
//
// Fresh installs use DMSetup. Upgrades run each outstanding step in its own
// transaction, including the compatibility checks for pre-squash libraries.

import Foundation
import GRDB

/// Registers database migrations using GRDB's built-in migration system
enum DatabaseMigrator {
    /// Creates and configures the database migrator with all migrations
    static func setupMigrator() -> GRDB.DatabaseMigrator {
        var migrator = GRDB.DatabaseMigrator()

        // MARK: - Baseline Schema
        migrator.registerMigration("v1_initial_schema") { db in
            // Fresh database — build the current schema from the static setup methods.
            // Existing databases are already at baseline (legacy v2..v16 migrations were
            // applied in prior releases and have been squashed into setupDatabaseSchema).
            let tablesExist = try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE type = 'table'
                              AND name NOT LIKE 'sqlite_%' AND name <> 'grdb_migrations')
                """) == true

            if !tablesExist {
                try DatabaseManager.setupDatabaseSchema(in: db)
            } else {
                Logger.info("Existing database detected, marking as v1 baseline")
            }
        }

        // Some pre-baseline databases lack auxiliary tables used by later steps.
        // Never accept an unrelated/partial database as an empty library.
        migrator.registerMigration("baseline_compatibility") { db in
            for table in ["folders", "tracks", "artists", "albums", "track_artists", "album_artists",
                          "genres", "track_genres", "playlists", "playlist_tracks"] {
                guard try db.tableExists(table) else { throw SchemaError.missing(table) }
            }
            try DatabaseManager.createBackgroundMigrationsTable(in: db)
            try DatabaseManager.createArtistAliasesTable(in: db)
            try DatabaseManager.createAlbumAliasesTable(in: db)
            try DatabaseManager.createPinnedItemsTable(in: db)
            if try !db.tableExists("tracks_fts") {
                try DatabaseManager.createFTSTable(in: db)
            }
        }

        // Repairs databases that predate `shasum_hash` on `folders`. The column was
        // originally added by a legacy v2 migration that was squashed into v1 baseline,
        // but `createFoldersTable` did not declare it, so existing installs (and fresh
        // installs created by the squashed code) lack it while the `Folder` model writes
        // it unconditionally — see `LMFolders.addFolder` INSERT failures.
        migrator.registerMigration("v17_add_folders_shasum_hash") { db in
            let columnExists = try db.columns(in: "folders").contains { $0.name == "shasum_hash" }
            if !columnExists {
                try db.alter(table: "folders") { t in
                    t.add(column: "shasum_hash", .text)
                }
                Logger.info("Added shasum_hash column to folders table")
            }
        }

        // Switches the FTS5 index from the default unicode61 tokenizer to trigram.
        // unicode61 does not segment CJK runs, so "编号89757" is indexed as a single
        // token and substring queries like "89757" or "简单" can never match. trigram
        // indexes all 3-character substrings, so any ≥3-char query matches anywhere
        // in any indexed column. Queries with tokens shorter than 3 characters fall
        // back to LIKE in `DMSearchQueries`.
        migrator.registerMigration("v18_fts_trigram_tokenizer") { db in
            let tableSQL = try String.fetchOne(
                db,
                sql: "SELECT sql FROM sqlite_master WHERE type='table' AND name='tracks_fts'"
            ) ?? ""

            guard !tableSQL.contains("trigram") else { return }

            try db.execute(sql: "DROP TRIGGER IF EXISTS tracks_fts_insert")
            try db.execute(sql: "DROP TRIGGER IF EXISTS tracks_fts_update")
            try db.execute(sql: "DROP TRIGGER IF EXISTS tracks_fts_delete")
            try db.drop(table: "tracks_fts")

            try DatabaseManager.createFTSTable(in: db)
            Logger.info("Rebuilt tracks_fts with trigram tokenizer")
        }

        migrator.registerMigration("v19_cue_segments") { db in
            if try !db.columns(in: "tracks").contains(where: { $0.name == "cue_segment" }) {
                try db.alter(table: "tracks") { t in t.add(column: "cue_segment", .text) }
            }
            // CUE files now participate in scanning and folder hashes.
            try db.execute(sql: "UPDATE folders SET shasum_hash = NULL")
        }

        // Older indexes included display placeholders such as "Unknown Composer",
        // causing ordinary substring searches (e.g. "know") to match unrelated tracks.
        migrator.registerMigration("v20_fts_exclude_unknown_metadata") { db in
            try DatabaseManager.rebuildFTSSearchIndex(in: db)
        }

        migrator.registerMigration("v21_library_lookup_indices") { db in
            // New databases already have the column and the current indices.
            guard try !db.columns(in: "tracks").contains(where: { $0.name == "duplicate_key" }) else { return }
            try db.alter(table: "tracks") { t in t.add(column: "duplicate_key", .text) }
            try db.execute(sql: """
                UPDATE tracks SET duplicate_key = rabbit_duplicate_key(title, artist, album, year, duration);
                INSERT OR IGNORE INTO background_migrations(identifier)
                    SELECT 'v21_repair_hidden_copies'
                    WHERE EXISTS (SELECT 1 FROM tracks WHERE is_duplicate = 1 AND primary_track_id IS NULL);
                """)
            // Replace the old role-first index and the single-column prefix.
            try db.execute(sql: "DROP INDEX IF EXISTS idx_album_artists_primary")
            try db.execute(sql: "DROP INDEX IF EXISTS idx_tracks_folder_id")
            try DatabaseManager.createLibraryLookupIndices(in: db)
        }

        migrator.registerMigration("v22_library_integrity") { db in
            // Validate mandatory legacy fields before discarding any retired data.
            // Preparing queries checks column names without reading library rows.
            for sql in [
                "SELECT id,name,path,bookmark_data,track_count,date_added,date_updated,shasum_hash FROM folders",
                "SELECT id,title,normalized_title,sort_title,created_at,updated_at,release_year FROM albums",
                "SELECT id,name,normalized_name,sort_name,total_tracks,total_albums,created_at,updated_at FROM artists",
                "SELECT id,path,folder_id,album_id,filename,filename_stem,cue_segment,date_added,play_count,is_duplicate,duplicate_key,extended_metadata FROM tracks",
                "SELECT id,name,type,is_user_editable,is_content_editable,date_created,date_modified,smart_criteria,sort_order FROM playlists"
            ] {
                _ = try db.makeStatement(sql: sql)
            }
            try removeRetiredColumns(in: db)
            try DatabaseManager.createLibraryPreferences(in: db)
            try migrateAlbumKeys(in: db)
            // Keep the first primary by display order, retaining other credits.
            try db.execute(sql: """
                UPDATE OR REPLACE album_artists SET role = 'featured' WHERE rowid IN (
                    SELECT rowid FROM (
                        SELECT rowid, ROW_NUMBER() OVER (
                            PARTITION BY album_id ORDER BY position, artist_id
                        ) AS ordinal FROM album_artists WHERE role = 'primary'
                    ) WHERE ordinal > 1
                );
                """)
            try rebuildPins(in: db)
            for index in ["idx_tracks_album_id", "idx_tracks_album", "idx_tracks_is_duplicate",
                          "idx_albums_normalized_title", "idx_track_artists_track_id",
                          "idx_album_artists_album_id", "idx_playlist_tracks_playlist_id"] {
                try db.execute(sql: "DROP INDEX IF EXISTS \(index)")
            }
            try DatabaseManager.createIndices(in: db)
            try db.execute(sql: """
                INSERT OR IGNORE INTO background_migrations(identifier)
                SELECT 'v22_album_identity' WHERE EXISTS (SELECT 1 FROM tracks);
                """)
        }

        migrator.registerMigration("v23_cue_source_and_album_identity") { db in
            try DatabaseManager.createCueSourceIndex(in: db)
            // An empty hash schedules incremental reconciliation of split sheets.
            // Preserve NULL, which requests a full retry after an incomplete scan.
            try db.execute(sql: """
                UPDATE folders SET shasum_hash = ''
                WHERE shasum_hash IS NOT NULL AND id IN (
                    SELECT folder_id FROM tracks
                    WHERE cue_segment IS NOT NULL AND json_valid(cue_segment)
                      AND TRIM(COALESCE(album_artist, '')) IN ('', 'Unknown Artist', 'Unknown Album Artist')
                    GROUP BY folder_id, json_extract(cue_segment, '$.sheetPath')
                    HAVING COUNT(DISTINCT album_id) > 1
                );
                """)
        }

        return migrator
    }

    enum SchemaError: LocalizedError {
        case missing(String)
        var errorDescription: String? {
            switch self {
            case .missing(let name):
                return String(format: NSLocalizedString("Missing database table “%@”", comment: ""), name)
            }
        }
    }

    private static func removeRetiredColumns(in db: Database) throws {
        let identifiers = ["discogs_id", "musicbrainz_id", "spotify_id", "apple_music_id"]
        let columns = [
            "artists": identifiers + ["artwork_data", "bio", "bio_source", "bio_updated_at", "image_url",
                                      "image_source", "image_updated_at", "country", "formed_year",
                                      "disbanded_year", "genres", "websites", "members"],
            "albums": identifiers + ["artwork_data", "album_type", "description", "review", "review_source",
                                     "cover_art_url", "thumbnail_url", "catalog_number", "barcode", "genres"],
            "tracks": ["track_artwork_data"],
            "playlists": ["cover_artwork_data"]
        ]
        for (table, retired) in columns {
            let existing = Set(try db.columns(in: table).map(\.name))
            for column in retired where existing.contains(column) {
                try db.execute(sql: "ALTER TABLE \(table) DROP COLUMN \(column)")
            }
        }
    }

    private static func migrateAlbumKeys(in db: Database) throws {
        let aliases = try AlbumAlias.fetchAll(db)
        guard !aliases.isEmpty else { return }
        try db.execute(sql: "DELETE FROM album_aliases")
        for alias in aliases {
            // The display title disambiguates old keys containing a literal pipe.
            let title = Album.normalizeTitle(alias.displayTitle)
            let prefix = title + "|"
            guard alias.normalizedKey.hasPrefix(prefix) else {
                try alias.insert(db)
                continue
            }
            let artist = String(alias.normalizedKey.dropFirst(prefix.count))
            try AlbumAlias(normalizedKey: AlbumAlias.key(title, artist), displayTitle: alias.displayTitle,
                           canonicalAlbumId: alias.canonicalAlbumId, createdAt: alias.createdAt).insert(db)
        }
    }

    private static func rebuildPins(in db: Database) throws {
        let oldColumns = Set(try db.columns(in: "pinned_items").map(\.name))
        try db.execute(sql: "ALTER TABLE pinned_items RENAME TO old_pins")
        try DatabaseManager.createPinnedItemsTable(in: db)
        try DatabaseManager.createLibraryIntegrityIndices(in: db)
        for column in ["artist_id", "album_id", "subtitle"] where !oldColumns.contains(column) {
            try db.execute(sql: "ALTER TABLE old_pins ADD COLUMN \(column)")
        }
        // Preserve the earliest visible pin for each target. A title-only legacy
        // pin can acquire an ID only when that title has a single candidate.
        try db.execute(sql: """
            INSERT INTO pinned_items(id, item_type, filter_type, filter_value, artist_id,
                                     album_id, playlist_id, display_name, subtitle, sort_order, date_added)
            SELECT id, item_type, filter_type, filter_value,
                COALESCE(artist_id, CASE WHEN filter_type = 'Artists' THEN
                    (SELECT min(id) FROM artists WHERE name = p.filter_value HAVING count(*) = 1) END),
                COALESCE(album_id, CASE WHEN filter_type = 'Albums' THEN
                    (SELECT min(id) FROM albums WHERE title = p.filter_value HAVING count(*) = 1) END),
                upper(playlist_id), display_name, subtitle, sort_order, date_added
            FROM old_pins p
            WHERE (artist_id IS NULL OR artist_id IN (SELECT id FROM artists))
              AND (album_id IS NULL OR album_id IN (SELECT id FROM albums))
            ORDER BY sort_order, id
            ON CONFLICT DO NOTHING;
            DROP TABLE old_pins;
            """)
    }

    /// Apply all pending migrations to the database
    static func migrate(_ dbQueue: any DatabaseWriter) throws {
        let migrator = setupMigrator()
        try migrator.migrate(dbQueue)

        Logger.info("Database migrations completed")
    }

    /// Check if there are unapplied migrations
    static func hasUnappliedMigrations(_ dbQueue: any DatabaseWriter) -> Bool {
        do {
            let migrator = setupMigrator()
            return try dbQueue.read { db in
                try !migrator.hasCompletedMigrations(db)
            }
        } catch {
            Logger.error("Failed to check migration status: \(error)")
            return false
        }
    }

    /// Get list of applied migrations
    static func appliedMigrations(_ dbQueue: any DatabaseWriter) -> [String] {
        (try? dbQueue.read { try setupMigrator().appliedMigrations($0) }) ?? []
    }
}

// MARK: - Migration Helpers

extension Database {
    /// Helper to create an index if it doesn't exist
    func createIndexIfNotExists(
        name: String,
        table: String,
        columns: [String],
        unique: Bool = false
    ) throws {
        let indexExists = try self.indexes(on: table).contains { $0.name == name }

        if !indexExists {
            try self.create(
                index: name,
                on: table,
                columns: columns,
                unique: unique,
                ifNotExists: true
            )
        }
    }

    /// Helper to create a table only if it doesn't exist
    func createTableIfNotExists(
        _ name: String,
        body: (TableDefinition) throws -> Void
    ) throws {
        try self.create(table: name, ifNotExists: true, body: body)
    }
}
