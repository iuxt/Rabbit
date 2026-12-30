#!/bin/bash
# Exercise v9's batch control flow and transactions. The fixture inserts one association per track.
set -euo pipefail
cd "$(dirname "$0")/.."
D="${RABBIT_DERIVED_DATA:-}"
if [[ -z "$D" ]]; then
    for candidate in "$HOME"/Library/Developer/Xcode/DerivedData/Rabbit-*; do
        if [[ -f "$candidate/Build/Products/Debug/GRDB.o" ]]; then D="$candidate"; break; fi
    done
fi
if [[ ! -f "$D/Build/Products/Debug/GRDB.o" ]]; then
    echo 'Build Rabbit in Debug or set RABBIT_DERIVED_DATA first.' >&2
    exit 1
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{
cat <<'SWIFT'
import Foundation
import GRDB
enum Logger { static func info(_ text:String){}; static func error(_ text:String){fatalError(text)} }
enum ArtistParser { static func loadKnownArtists(){};static func unloadKnownArtists(){} }
struct FullTrack: FetchableRecord, TableRecord {
 let id:Int64
 var trackId:Int64? {id}
 static let databaseTableName="tracks"
 var albumId:Int64?
 init(row: Row){id=row["id"]; albumId=row["album_id"]}
 enum Columns {static let isDuplicate=Column("is_duplicate");static let trackId=Column("id")}
}
struct Artist: TableRecord {
 static let databaseTableName="artists"
 enum Columns { static let totalTracks=Column("total_tracks"); static let totalAlbums=Column("total_albums") }
}
struct Album: TableRecord {
 static let databaseTableName="albums"
 enum Columns { static let totalTracks=Column("total_tracks") }
}
struct TrackArtist:TableRecord {
 static let databaseTableName="track_artists"
 enum Columns { static let trackId=Column("track_id") }
}
struct AlbumArtist:TableRecord {static let databaseTableName="album_artists"}
struct PinnedItem { enum Columns { static let artistId=Column("artist_id");static let albumId=Column("album_id") } }
extension String {init(appLocalized key:String){self=key}}
@MainActor final class NotificationManager {
 static let shared=NotificationManager()
 func startActivity(_ s:String){}
 func updateActivityProgress(current:Int,total:Int){}
 func stopActivity(){}
 enum Severity {case info,error}
 func addMessage(_ s:Severity,_ message:String){}
}
final class DatabaseManager {
 let dbQueue:DatabasePool
 init(_ db:DatabasePool){dbQueue=db}
 func snapshotPinnedItems(idColumn:Column)->[Int]{[]}
 func relinkPinnedArtists(_ items:[Int]){}
 func relinkPinnedAlbums(_ items:[Int]){}
 func cleanupOrphanedData() async throws {}
 func processTrackArtists(_ track: FullTrack,in db:Database) throws {
  try db.execute(sql:"INSERT INTO track_artists(track_id,artist_id) VALUES (?,1)",arguments:[track.id])
 }
 func processTrackAlbum(_ track:inout FullTrack,in db:Database) throws {
  track.albumId = track.id
  try rebuildAlbumArtists(albumIDs:[track.id],in:db)
 }
 func rebuildAlbumArtists(albumIDs:Set<Int64>,in db:Database) throws {
  for id in albumIDs {
   try db.execute(sql:"INSERT OR IGNORE INTO album_artists(album_id,artist_id) VALUES (?,1)",arguments:[id])
  }
 }
 func interrupt() async throws {
  try await rebuildArtistAssociations(checkpoint:nil)
 }
 func run() async throws {
  let progress=try await dbQueue.read {db in try String.fetchOne(db,sql:"SELECT progress FROM background_migrations")}
  await loadKnownArtistsAndRebuild(progress:progress)
 }
SWIFT
sed -n '/^    private static let knownArtistsMigrationIdentifier/,/^    private func snapshotPinnedItems/{ /^    private func snapshotPinnedItems/!p; }' Managers/Database/DMBackgroundMigration.swift
sed -n '/^    func updateMigrationProgress(/,$p' Managers/Database/DMBackgroundMigration.swift
cat <<'SWIFT'
@main struct Run {
 static func main() async throws {
  let pool=try DatabasePool(path:CommandLine.arguments[1])
  try await pool.write { db in
   try db.execute(sql:"""
    CREATE TABLE tracks (id INTEGER PRIMARY KEY, album_id INTEGER, is_duplicate INTEGER DEFAULT 0);
    CREATE TABLE track_artists (track_id INTEGER PRIMARY KEY,artist_id INTEGER);
    CREATE TABLE album_artists (album_id INTEGER PRIMARY KEY,artist_id INTEGER);
    CREATE TABLE artists (id INTEGER PRIMARY KEY,total_tracks INTEGER,total_albums INTEGER);
    CREATE TABLE albums (id INTEGER PRIMARY KEY,total_tracks INTEGER);
    CREATE TABLE background_migrations(identifier TEXT PRIMARY KEY,progress TEXT,completed_at DATETIME);
    INSERT INTO background_migrations(identifier,progress) VALUES('v9_background_rebuild_artist_associations','{"offset":500}');
    WITH RECURSIVE seq(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM seq WHERE x<501)
    INSERT INTO tracks(id) SELECT x FROM seq;
    UPDATE tracks SET album_id=1001 WHERE id=1;
    INSERT INTO track_artists SELECT id,1 FROM tracks WHERE id<=500;
    INSERT INTO album_artists SELECT coalesce(album_id,id),1 FROM tracks WHERE id<=500;
    """)
  }
  let manager=DatabaseManager(pool)
  for n in 0...1 {
   if n==1 { try await pool.write {db in try db.execute(sql:"UPDATE background_migrations SET progress=NULL,completed_at=NULL")} }
   try await manager.run()
   try await pool.read { db in
    let count=try TrackArtist.fetchCount(db)
    let done=try Int.fetchOne(db,sql:"SELECT count(*) FROM background_migrations WHERE completed_at IS NOT NULL")
    let minID=try Int.fetchOne(db,sql:"SELECT min(track_id) FROM track_artists") ?? -1
    let albums=try AlbumArtist.fetchCount(db)
    let ids=try Int64.fetchAll(db,sql:"SELECT album_id FROM tracks WHERE id IN (1,501) ORDER BY id")
    precondition(ids == [1001,501] && count==501 && minID==1 && albums==501 && done==1)
    print(n==0 ? "legacy offset rebuild" : "fresh rebuild", "associations",count,"first",minID,"marked completed",done ?? -1)
   }
  }
  // An old offset no longer points at track 501 after deleting track 1.
  // Old versions could also clear previously committed links on restart.
  try await pool.write { db in
   try db.execute(sql:"""
    UPDATE background_migrations SET progress='{"offset":500}',completed_at=NULL;
    DELETE FROM tracks WHERE id=1;
    DELETE FROM track_artists WHERE track_id IN (1,2,501);
    DELETE FROM album_artists WHERE album_id IN (1001,2,501);
    """)
  }
  try await manager.run()
  try await pool.read { db in
   let linked=try Int.fetchOne(db,sql:"SELECT count(*) FROM tracks JOIN track_artists ON tracks.id=track_id JOIN album_artists ON tracks.album_id=album_artists.album_id")
   let done=try Int.fetchOne(db,sql:"SELECT count(*) FROM background_migrations WHERE completed_at IS NOT NULL")
   precondition(linked==500 && done==1)
   print("Legacy checkpoint rebuilt missing prefix and final track after deletion")
  }
  // Fail while persisting the second batch. Its rows and checkpoint must roll back together.
  try await pool.write { db in
   try db.execute(sql:"""
    INSERT INTO tracks(id) VALUES(1);
    UPDATE background_migrations SET progress=NULL,completed_at=NULL;
    CREATE TRIGGER interrupt BEFORE UPDATE OF progress ON background_migrations
    WHEN json_extract(NEW.progress,'$.offset')>500 BEGIN SELECT RAISE(ABORT,'injected'); END;
    """)
  }
  do {
   try await manager.interrupt()
   preconditionFailure("Expected a failed checkpoint")
  } catch let error as DatabaseError {
   precondition(error.resultCode == .SQLITE_CONSTRAINT)
  }
  try await pool.write { db in
   let count=try TrackArtist.fetchCount(db)
   let last=try Int.fetchOne(db,sql:"SELECT json_extract(progress,'$.lastTrackID') FROM background_migrations WHERE completed_at IS NULL")
   precondition(count==500 && last==500)
   // A deletion before the cursor must not shift the last row out of the next batch.
   try db.execute(sql:"""
    DROP TRIGGER interrupt;
    DELETE FROM tracks WHERE id=1;
    DELETE FROM track_artists WHERE track_id=1;
    DELETE FROM album_artists WHERE album_id=1;
    CREATE TRIGGER protect_prefix BEFORE DELETE ON track_artists
    WHEN OLD.track_id<=500 BEGIN SELECT RAISE(ABORT,'committed prefix must be preserved'); END;
    """)
  }
  try await manager.run()
  try await pool.read { db in
   let count=try TrackArtist.fetchCount(db)
   let maxID=try Int.fetchOne(db,sql:"SELECT max(track_id) FROM track_artists")
   precondition(count==500 && maxID==501)
   print("Checkpoint rollback and resume after deletion passed")
  }
 }
}
SWIFT
} > "$tmp/Migration.swift"
products="$D/Build/Products/Debug"
swiftc -swift-version 5 -parse-as-library -I "$products" -I "$D/SourcePackages/checkouts/GRDB.swift/Sources/GRDBSQLite" "$tmp/Migration.swift" "$products/GRDB.o" -lsqlite3 -o "$tmp/check"
"$tmp/check" "$tmp/fixture.sqlite"
