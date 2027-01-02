#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Reuse the app's built GRDB module; no package downloads or user database access.
derived="${RABBIT_DERIVED_DATA:-}"
if [[ -z "$derived" ]]; then
    for candidate in "$HOME"/Library/Developer/Xcode/DerivedData/Rabbit-*; do
        if [[ -f "$candidate/Build/Products/Debug/GRDB.o" ]]; then
            derived="$candidate"
            break
        fi
    done
fi
products="$derived/Build/Products/Debug"
sqlite_module="$derived/SourcePackages/checkouts/GRDB.swift/Sources/GRDBSQLite"
if [[ ! -f "$products/GRDB.o" || ! -d "$sqlite_module" ]]; then
    echo 'Build the Debug app first, or set RABBIT_DERIVED_DATA to its DerivedData directory.' >&2
    exit 1
fi
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT
# Compile the production schema, migrations, pool configuration and M3U query.
# Only omit playlist seed data and dependencies unrelated to those operations.
python3 - "$test_dir/Fixture.swift" <<'PY'
import sys
from pathlib import Path
def method(file, name):
    source = Path(file).read_text()
    start = source.index('    ' + name)
    return source[start:source.index('\n    }', start) + 6] + '\n'
db = 'Managers/Database/'
setup = Path(db + 'DMSetup.swift').read_text().split('    // MARK: - Seed Default Playlists')[0]
setup = '\n'.join(line for line in setup.splitlines() if 'try seedDefault' not in line)
Path(sys.argv[1]).write_text(setup + '\n}\n' + '''
enum Logger {
    static func info(_ message: String) {}
    static func error(_ message: String) { fatalError(message) }
}
struct Track: FetchableRecord, TableRecord {
    static let databaseTableName = "tracks"
    enum Columns { static let trackId = Column("id") }
    let id = UUID()
    let trackId: Int64?
    init(row: Row) throws { trackId = row["id"] }
}
enum ArtistParser {
    static func parse(_ value: String) -> [String] { value.components(separatedBy: ";") }
    static func normalizeArtistName(_ name: String) -> String { name.lowercased() }
}
enum TrackSortField: String { case dateAdded, title }
class ScanLookupCache {
    var artists: [String: Artist] = [:]
    var albums: [String: Album] = [:]
    var affectedAlbumIDs = Set<Int64>()
}
struct ArtistEntity { let name: String; let trackCount: Int }
struct AlbumEntity {
    let name: String; let trackCount: Int; let albumId: Int64?
    let representativeTrackURL: URL?; let cueSheetURL: URL?
    let year: String; let duration: Double; let artistName: String?; let dateAdded: Date?
}
enum HelperUtils {
''' + method('Utilities/HelperUtils.swift', 'static func sanitizedDuration(') + '''
}
struct FullTrack: FetchableRecord, TableRecord {
    static let databaseTableName = "tracks"
    enum Columns { static let trackId = Column("id"), albumId = Column("album_id") }
    let trackId: Int64?, albumId: Int64?, albumArtist: String?, album: String, artist: String
    let compilation: Bool
    var trackNumber: Int?, releaseDate: String?, year: String = "", totalDiscs: Int?
    init(row: Row) {
        trackId = row["id"]; albumId = row["album_id"]; albumArtist = row["album_artist"]
        album = row["album"]; artist = row["artist"]; compilation = row["compilation"]
    }
''' + method('Models/Core/FullTrack.swift', 'static func makeDuplicateKey(') + '''
}
struct DatabaseManager {
    let dbQueue: DatabasePool
''' + method(db+'DatabaseManager.swift', 'static func makePool(')
    + method(db+'DMCleanup.swift', 'func cleanupOrphanedDataLocked(')
    + method(db+'DMSearchQueries.swift', 'static func searchableTrackColumnSQL(')
    + method(db+'DMQueries.swift', 'func canonicalArtistName(')
    + method(db+'DMQueries.swift', 'func getTracks(byIds')
    + method(db+'DMCategoryQueries.swift', 'func librarySnapshot(')
    + method(db+'DMCategoryQueries.swift', 'private func albumEntities(')
    + method(db+'DMTrackMetadataEditing.swift', 'func rebuildAlbumMetadata(')
    + method(db+'DMTrackMetadataEditing.swift', 'func rebuildAlbumArtists(')
    + ''.join(method(db+'DMNormalization.swift', name) for name in [
        'func findOrCreateAlbum(', 'func findOrCreateArtist(', 'static func primaryArtist(',
        'func repairAlbumIdentities(', 'func updateEntityStats(', 'func updateAlbumStats(', 'func updateArtistStats('])
    + method(db+'DMQueries.swift', 'func matchPlaylistPaths(') + '}\n')
PY
sed -n '/^extension Array {/,/^}/p' Managers/Database/DatabaseManager.swift >> "$test_dir/Fixture.swift"
cat > "$test_dir/Test.swift" <<'SWIFT'
import Foundation
import GRDB

func expect(_ test: @autoclosure () throws -> Bool) rethrows {
    let ok = try test()
    precondition(ok)
}

@main struct Test {
    // Legacy ALTER TABLE may leave a different column order. Compare the column
    // definitions, foreign keys, named indexes and triggers independently of it.
    static func structure(_ db: Database) throws -> Set<String> {
        Set(try String.fetchAll(db, sql: """
            SELECT printf('%s.%s:%s:%d:%d:%s',s.name,c.name,c.type,c."notnull",c.pk,c.dflt_value)
            FROM sqlite_schema s JOIN pragma_table_info(s.name) c
            WHERE s.type='table' AND s.name NOT LIKE 'sqlite_%'
            UNION ALL
            SELECT printf('%s.%s->%s.%s:%s',s.name,f."from",f."table",f."to",f.on_delete)
            FROM sqlite_schema s JOIN pragma_foreign_key_list(s.name) f WHERE s.type='table'
            UNION ALL
            SELECT sql FROM sqlite_schema WHERE type IN ('index','trigger') AND sql IS NOT NULL
            """))
    }

    static func main() async throws {
        let path = CommandLine.arguments[1]
        let unrelated = try DatabaseManager.makePool(path: path + ".other")
        try await unrelated.write { db in
            try db.execute(sql: "CREATE TABLE other_data(value TEXT); INSERT INTO other_data VALUES ('kept')")
        }
        do {
            try DatabaseMigrator.migrate(unrelated)
            fatalError("An unrelated database must not become an empty library")
        } catch DatabaseMigrator.SchemaError.missing {
            try await unrelated.read { db in
                try expect(!db.tableExists("tracks"))
                try expect(String.fetchOne(db,sql:"SELECT value FROM other_data") == "kept")
            }
        }
        let pool = try DatabaseManager.makePool(path: path)
        let manager = DatabaseManager(dbQueue: pool)
        try DatabaseMigrator.setupMigrator().migrate(pool, upTo: "v20_fts_exclude_unknown_metadata")
        // Recreate the old table layout and the same-named, role-first index.
        try await pool.write { db in
            try db.execute(sql: """
                ALTER TABLE artists ADD COLUMN bio TEXT;
                ALTER TABLE albums ADD COLUMN artwork_data BLOB;
                ALTER TABLE tracks ADD COLUMN track_artwork_data BLOB;
                ALTER TABLE playlists ADD COLUMN cover_artwork_data BLOB;
                CREATE INDEX idx_tracks_album_id ON tracks(album_id);
                DROP INDEX idx_tracks_play_count;
                DROP INDEX idx_tracks_last_played;
                DROP TABLE playlist_locations;
                DROP TABLE playlist_preferences;
                DROP INDEX idx_album_single_primary;
                INSERT INTO artists(id,name,normalized_name,created_at,updated_at,bio)
                    VALUES (10,'A','a',0,0,'old'),(11,'B','b',0,0,NULL);
                INSERT INTO albums(id,title,normalized_title,created_at,updated_at,artwork_data)
                    VALUES (10,'Live','live',0,0,x'ff'),(11,'Kept','kept',0,0,NULL);
                INSERT INTO album_artists VALUES (10,10,'primary',0),(10,11,'primary',1);
                INSERT INTO album_aliases VALUES('old|live|a','Old|Live',11,0);
                CREATE TABLE legacy_pins AS SELECT *, NULL AS entity_id FROM pinned_items;
                DROP TABLE pinned_items;
                ALTER TABLE legacy_pins RENAME TO pinned_items;
                INSERT INTO pinned_items(id,item_type,filter_type,filter_value,album_id,display_name,sort_order,date_added)
                    VALUES (1,'library','Albums','Live',10,'Live',2,0),
                           (2,'library','Albums','Live',NULL,'Live',1,0),
                           (3,'library','Albums','Gone',999,'Gone',0,0);
                INSERT INTO pinned_items(id,item_type,playlist_id,display_name,sort_order,date_added)
                    VALUES (4,'playlist','file-id','File',3,0);
                INSERT INTO playlists(id,name,type,is_user_editable,is_content_editable,date_created,date_modified,smart_criteria)
                    VALUES ('smart','Frozen','smart',1,0,0,0,'{"autoUpdate":false}');
                DROP INDEX idx_tracks_duplicate_key;
                ALTER TABLE tracks DROP COLUMN duplicate_key;
                DROP INDEX idx_album_artists_primary;
                CREATE INDEX idx_album_artists_primary ON album_artists(role,position,album_id,artist_id);
                DROP INDEX idx_tracks_path_nocase;
                DROP INDEX idx_playlist_tracks_track_id;
                INSERT INTO folders(name,path,date_added,date_updated) VALUES ('Root','/music',0,0);
                INSERT INTO tracks(folder_id,path,filename,title,artist,album,year,duration,date_added,play_count)
                    VALUES (1,'/music/One','One',' Café ','Singer','Live','2025',179.5,0,7),
                           (1,'/music/ONE','ONE','Other','A','B','2020',22,0,3);
                UPDATE tracks SET is_duplicate=1 WHERE id=2;
                INSERT INTO playlist_tracks VALUES ('smart',1,0,0);
                CREATE INDEX prevent_drop ON tracks(track_artwork_data);
                """)
        }
        precondition(DatabaseMigrator.hasUnappliedMigrations(pool))
        do {
            try DatabaseMigrator.migrate(pool)
            fatalError("Expected the legacy column dependency to fail")
        } catch {
            try await pool.write { db in
                try expect(db.columns(in: "artists").contains { $0.name == "bio" })
                try expect(Int.fetchOne(db, sql:"SELECT count(*) FROM pinned_items") == 4)
                try db.execute(sql:"DROP INDEX prevent_drop")
            }
        }
        try DatabaseMigrator.migrate(pool)
        try DatabaseMigrator.migrate(pool)
        precondition(!DatabaseMigrator.hasUnappliedMigrations(pool))
        try await pool.write { db in
            try db.execute(sql: """
                INSERT INTO artists(id,name,normalized_name,created_at,updated_at) VALUES (5,'Singer','singer',0,0);
                INSERT INTO artist_aliases VALUES ('old name','Old Name',5,0);
                """)
        }
        let alias = await manager.canonicalArtistName(forAlias: "Old NAME")
        let missing = await manager.canonicalArtistName(forAlias: "No match")
        precondition(alias == "Singer" && missing == nil)
        try await pool.read { db in
            try expect(Int.fetchOne(db, sql: "SELECT count(*) FROM background_migrations WHERE identifier='v21_repair_hidden_copies' AND completed_at IS NULL") == 1)
            try expect(String.fetchOne(db, sql: "PRAGMA journal_mode") == "wal")
            try expect(String.fetchOne(db, sql: "PRAGMA integrity_check") == "ok")
            try expect(String.fetchOne(db, sql: "SELECT duplicate_key FROM tracks WHERE id=1") == "café|singer|live|2025|180")
            try expect(Int.fetchOne(db, sql: "SELECT play_count FROM tracks WHERE id=1") == 7)
            try expect(Int.fetchOne(db, sql: "SELECT count(*) FROM tracks_fts WHERE tracks_fts MATCH 'café'") == 1)
            let album = try db.indexes(on: "album_artists").first { $0.name == "idx_album_artists_primary" }
            precondition(album?.columns == ["album_id","role","position","artist_id"])
            for (sql, index) in [
                ("SELECT * FROM tracks WHERE play_count>=5 ORDER BY play_count DESC LIMIT 25", "idx_tracks_play_count"),
                ("SELECT * FROM tracks WHERE last_played_date>'2025' ORDER BY last_played_date DESC NULLS FIRST LIMIT 25", "idx_tracks_last_played"),
                ("SELECT * FROM tracks WHERE path='x' COLLATE NOCASE", "idx_tracks_path_nocase"),
                ("SELECT id FROM tracks WHERE duplicate_key='x'", "idx_tracks_duplicate_key"),
                ("SELECT track_id FROM playlist_tracks WHERE track_id=1", "idx_playlist_tracks_track_id"),
                ("SELECT * FROM tracks WHERE is_duplicate=0 AND play_count>=5 ORDER BY play_count DESC LIMIT 25", "idx_tracks_duplicate_play_count"),
                ("SELECT * FROM tracks WHERE is_duplicate=0 AND last_played_date>'2025' ORDER BY last_played_date DESC NULLS FIRST LIMIT 25", "idx_tracks_duplicate_last_played")
            ] {
                let plan = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql).map { $0["detail"] as String }.joined()
                precondition(plan.contains(index) && !plan.contains("TEMP B-TREE"), plan)
            }
        }
        let paths = [["/music/ONE"], ["/missing", "/music/one", "/music/ONE"], ["/missing"]]
            + Array(repeating: ["/music/One"], count: 501)
        let rows = await manager.matchPlaylistPaths(paths)
        precondition(rows.count == 503 && rows[0]?.trackId == 2 && rows[1]?.trackId == 1 && rows[2] == nil)
        precondition(Set(rows.values.map(\.id)).count == rows.count)
        let savedIDs: [Int64] = [2] + Array(repeating: 999, count: 500) + [1, 2]
        let restored = manager.getTracks(byIds: savedIDs)
        precondition(restored.compactMap(\.trackId) == [2, 1], "Keep Discover order across batches and ignore stale IDs")

        // A reader must complete while a write is open, without seeing its uncommitted state.
        let ready = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            try! pool.write { db in
                try db.execute(sql: "UPDATE tracks SET play_count=8 WHERE id=1")
                ready.signal()
                precondition(release.wait(timeout: .now() + 5) == .success)
            }
            done.signal()
        }
        precondition(ready.wait(timeout: .now() + 5) == .success)
        try await pool.read { db in try expect(Int.fetchOne(db, sql: "SELECT play_count FROM tracks WHERE id=1") == 7) }
        release.signal()
        precondition(done.wait(timeout: .now() + 5) == .success)
        try await pool.read { db in try expect(Int.fetchOne(db, sql: "SELECT play_count FROM tracks WHERE id=1") == 8) }
        try await pool.write { db in
            for (table, retired) in [("tracks","track_artwork_data"), ("albums","artwork_data"),
                                     ("artists","bio"), ("playlists","cover_artwork_data")] {
                try expect(!db.columns(in:table).contains { $0.name == retired })
            }
            try expect(!db.columns(in:"pinned_items").contains { $0.name == "entity_id" })
            try expect(!db.indexes(on:"tracks").contains { $0.name == "idx_tracks_album_id" })
            try expect(Row.fetchAll(db,sql:"PRAGMA foreign_key_check").isEmpty)
            try expect(Int.fetchOne(db,sql:"SELECT count(*) FROM playlist_tracks WHERE playlist_id='smart'") == 1)
            try expect(Int64.fetchAll(db,sql:"SELECT id FROM pinned_items ORDER BY id") == [2,4])
            try expect(Int.fetchOne(db,sql:"SELECT album_id FROM pinned_items WHERE id=2") == 10)
            try expect(String.fetchOne(db,sql:"SELECT role FROM album_artists WHERE artist_id=11") == "featured")
            let cache = ScanLookupCache()
            let a = try manager.findOrCreateAlbum("Live", albumArtist:"A", in:db, cache:cache)
            let b = try manager.findOrCreateAlbum("Live", albumArtist:"B", in:db, cache:cache)
            let unknown = try manager.findOrCreateAlbum("Live", albumArtist:nil, in:db, cache:cache)
            precondition(a.id == 10 && Set([a.id,b.id,unknown.id]).count == 3)
            let manual = try manager.findOrCreateAlbum("Old|Live",albumArtist:"A",in:db)
            precondition(manual.id == 11 && AlbumAlias.key("old|live","a") != AlbumAlias.key("old","live|a"))
            try db.execute(sql:"""
                UPDATE tracks SET album_id=10,album='Live',artist='A',album_artist='A';
                INSERT INTO track_artists(track_id,artist_id) VALUES (1,10),(2,10);
                """)
        }
        for hide in [false,true] {
            UserDefaults.standard.setVolatileDomain(["hideDuplicateTracks":hide], forName:UserDefaults.argumentDomain)
            let result = try await manager.librarySnapshot()
            let n = hide ? 1 : 2
            precondition(result.trackCount == n && result.folderCounts[1] == n)
            precondition(result.albums.first?.trackCount == n && result.artists.first?.trackCount == n)
        }
        try await pool.write { db in
            // A manual merge may deliberately combine different primary tags.
            try db.execute(sql:"""
                INSERT INTO album_artists VALUES (11,11,'primary',0);
                INSERT INTO tracks(folder_id,path,filename,album,artist,album_artist,album_id,date_added)
                    VALUES (1,'/music/3','3','Kept','A','A',11,0),
                           (1,'/music/4','4','Kept','B','B',11,0);
                UPDATE tracks SET album_artist='B' WHERE id=2;
                """)
            try manager.rebuildAlbumArtists(albumIDs:[11],in:db)
            try expect(Int.fetchOne(db,sql:"SELECT artist_id FROM album_artists WHERE album_id=11 AND role='primary'") == 11)
            try manager.repairAlbumIdentities(in:db)
            try expect(Int.fetchOne(db,sql:"SELECT COUNT(DISTINCT album_id) FROM tracks WHERE id<=2") == 2)
            try expect(Int.fetchOne(db,sql:"SELECT COUNT(*) FROM tracks WHERE album_id=11") == 2)
            try expect(Row.fetchAll(db,sql:"PRAGMA foreign_key_check").isEmpty)
            try db.execute(sql:"DELETE FROM albums WHERE id=10")
            try expect(Int64.fetchAll(db,sql:"SELECT id FROM pinned_items") == [4])
            try expect(Int.fetchOne(db,sql:"SELECT play_count FROM tracks WHERE id=1") == 8)
        }
        let suite = "RabbitPreferences." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let id = UUID()
        defaults.set(try JSONEncoder().encode([id.uuidString:"title"]), forKey:"playlistSortCriteria")
        let other = UUID()
        defaults.set(try JSONEncoder().encode([other.uuidString:"dateAdded"]), forKey:"playlistSortFields")
        defaults.set(try JSONEncoder().encode([id.uuidString.lowercased():false]), forKey:"playlistSortAscending")
        defaults.set(["old":id.uuidString],forKey:"relocatedPlaylistIDs")
        let saved = try DatabaseManager.loadPlaylistPreferences(from:pool, defaults:defaults)
        precondition(saved[id] == PlaylistSortPreference(field:"title",ascending:false))
        precondition(saved[other]?.field == "dateAdded")
        precondition(defaults.object(forKey:"relocatedPlaylistIDs") == nil)
        defaults.set(Data([0xff]), forKey:"playlistSortFields")
        defaults.set(try JSONEncoder().encode([id.uuidString:"title"]), forKey:"playlistSortCriteria")
        try await pool.write { db in
            try DatabaseManager.movePlaylistIdentity(from:"old",to:"next",fallback:UUID(),in:db)
            try DatabaseManager.movePlaylistIdentity(from:"next",to:"last",fallback:UUID(),in:db)
        }
        let locations = try await manager.playlistLocations()
        precondition(locations == ["last":id])
        manager.savePlaylistPreference(id,preference:PlaylistSortPreference(field:"dateAdded",ascending:true))
        try await pool.write { _ in }
        let restoredPrefs = try DatabaseManager.loadPlaylistPreferences(from:pool,defaults:defaults)
        precondition(defaults.data(forKey:"playlistSortFields") == Data([0xff]))
        precondition(defaults.object(forKey:"playlistSortCriteria") == nil)
        precondition(restoredPrefs[id]?.field == "dateAdded" && restoredPrefs[id]?.ascending == true)
        print("Legacy field removal, rollback, pins, album identity, visibility and playlist preferences passed")
        let upgraded = try await pool.read { try structure($0) }
        try await pool.erase()
        try DatabaseMigrator.migrate(pool)
        try await pool.read { db in
            try expect(structure(db) == upgraded)
            try expect(Int.fetchOne(db, sql: "SELECT count(*) FROM tracks") == 0)
            try expect(db.columns(in: "tracks").contains { $0.name == "duplicate_key" })
        }
        print("Library pool: migration, index plans, batch path matching, WAL snapshots and reset passed")

        let legacy = try DatabaseManager.makePool(path: path + ".v22")
        try DatabaseMigrator.setupMigrator().migrate(legacy, upTo: "v22_library_integrity")
        try await legacy.write { db in
            try db.execute(sql: """
                DROP INDEX IF EXISTS idx_tracks_cue_source;
                INSERT INTO folders(id,name,path,date_added,date_updated,shasum_hash)
                    VALUES (1,'Split','/split',0,0,'old'), (2,'Other','/other',0,0,'keep'), (3,'Retry','/retry',0,0,NULL);
                INSERT INTO albums(id,title,normalized_title,created_at,updated_at)
                    VALUES (1,'Mix','mix',0,0), (2,'Mix','mix',0,0);
                INSERT INTO tracks(folder_id,path,filename,artist,album,album_artist,album_id,date_added,cue_segment)
                    VALUES (1,'/split/mix.cue#track-1','mix','Alice','Mix','Unknown Artist',1,0,'{"sheetPath":"/split/mix.cue","sourcePath":"/split/song.flac"}'),
                           (1,'/split/mix.cue#track-2','mix','Bob','Mix','Unknown Artist',2,0,'{"sheetPath":"/split/mix.cue","sourcePath":"/split/song.flac"}'),
                           (2,'/other/unreadable','damaged','Other','Other',NULL,NULL,0,'malformed');
                """)
        }
        try DatabaseMigrator.migrate(legacy)
        let migrated = DatabaseManager(dbQueue: legacy)
        try await legacy.write { db in
            try expect(structure(db) == upgraded)
            try expect(String.fetchAll(db,sql:"SELECT COALESCE(shasum_hash,'retry') FROM folders ORDER BY id") == ["","keep","retry"])
            let plan = try Row.fetchAll(db, sql: """
                EXPLAIN QUERY PLAN SELECT 1 FROM tracks WHERE cue_segment IS NOT NULL
                AND json_valid(cue_segment) AND json_extract(cue_segment, '$.sourcePath') = '/split/song.flac'
                """).map { $0["detail"] as String }.joined()
            precondition(plan.contains("idx_tracks_cue_source"),plan)
            try db.execute(sql: "UPDATE tracks SET album_artist='Various Artists', album_id=1 WHERE folder_id=1")
            try migrated.repairAlbumIdentities(in: db)
            try expect(Int.fetchOne(db,sql:"SELECT COUNT(DISTINCT album_id) FROM tracks WHERE folder_id=1") == 1)
        }
        print("CUE migration, incremental retry selection, indexed source lookup and background album repair passed")
    }
}
SWIFT
swiftc -parse-as-library -I "$products" -I "$sqlite_module" "$test_dir/Fixture.swift" \
    Managers/Database/{DatabaseMigration,DMPreferences}.swift Managers/PlaylistSortManager.swift \
    Models/Core/{Album,Artist,AlbumAlias,ArtistAlias,AlbumArtist,TrackArtist}.swift \
    Utilities/AppPreferences.swift Core/Metadata/AlbumMetadataAggregate.swift "$test_dir/Test.swift" "$products/GRDB.o" \
    -lsqlite3 -o "$test_dir/check"
"$test_dir/check" "$test_dir/library.db"

# A foreign-key failure during snapshot replacement must also roll back the
# metadata and deletion of the original members. Use the real schema and writer.
cat > "$test_dir/Snapshot.swift" <<'SWIFT'
import Foundation
import GRDB
enum Logger { static func info(_ message: String) {} }
struct Track: TableRecord {
    static let databaseTableName = "tracks"
    let trackId: Int64?
}
struct PlaylistFileBacking {}
SWIFT
sed -n -e '/^enum PlaylistType:/,/^}/p' -e '/^struct SmartPlaylistCriteria:/,/^}/p' \
    -e '/^struct Playlist: /,/^    \/\/ Associations/p' Models/Core/Playlist.swift >> "$test_dir/Snapshot.swift"
printf '}\nextension Database {\n' >> "$test_dir/Snapshot.swift"
sed -n '/^    func createTableIfNotExists(/,/^    }/p' Managers/Database/DatabaseMigration.swift >> "$test_dir/Snapshot.swift"
printf '}\nstruct DatabaseManager { let dbQueue: DatabasePool\n' >> "$test_dir/Snapshot.swift"
sed -n '/^    static func createPlaylistsTable(/,/^    }/p; /^    static func createPlaylistTracksTable(/,/^    }/p' \
    Managers/Database/DMSetup.swift >> "$test_dir/Snapshot.swift"
sed -n '/^    func saveSmartPlaylist(/,/^    }/p' Managers/Database/DMPlaylists.swift >> "$test_dir/Snapshot.swift"
cat >> "$test_dir/Snapshot.swift" <<'SWIFT'
}
@main struct SnapshotTest {
    static func main() async throws {
        let pool = try DatabasePool(path: CommandLine.arguments[1])
        let manager = DatabaseManager(dbQueue: pool)
        try await pool.write { db in
            try db.execute(sql: "CREATE TABLE tracks(id INTEGER PRIMARY KEY); INSERT INTO tracks VALUES(1)")
            try DatabaseManager.createPlaylistsTable(in: db)
            try DatabaseManager.createPlaylistTracksTable(in: db)
        }
        var list = Playlist(name: "Old", criteria: SmartPlaylistCriteria(autoUpdate: false))
        try await manager.saveSmartPlaylist(list, snapshot: [Track(trackId: 1)])
        list.name = "New"
        do {
            try await manager.saveSmartPlaylist(list, snapshot: [Track(trackId: 2)])
            fatalError("Saving a removed track must fail")
        } catch let error as DatabaseError {
            precondition(error.resultCode == .SQLITE_CONSTRAINT)
        }
        try await pool.read { db in
            let saved = try Playlist.fetchOne(db)
            let members = try PlaylistTrack.fetchAll(db)
            precondition(saved?.name == "Old" && members.map(\.trackId) == [1])
        }
        print("Frozen playlist rollback passed")
    }
}
SWIFT
swiftc -parse-as-library -I "$products" -I "$sqlite_module" "$test_dir/Snapshot.swift" \
    Models/Core/PlaylistTrack.swift "$products/GRDB.o" -lsqlite3 -o "$test_dir/snapshot"
"$test_dir/snapshot" "$test_dir/snapshot.db"
