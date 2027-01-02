#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
derived="${RABBIT_DERIVED_DATA:-}"
if [[ -z "$derived" ]]; then
    for candidate in "$HOME"/Library/Developer/Xcode/DerivedData/Rabbit-*; do
        if [[ -f "$candidate/Build/Products/Debug/GRDB.o" ]]; then derived="$candidate"; break; fi
    done
fi
products="$derived/Build/Products/Debug"
sqlite_module="$derived/SourcePackages/checkouts/GRDB.swift/Sources/GRDBSQLite"
if [[ ! -f "$products/GRDB.o" ]]; then echo 'Build the Debug app first.' >&2; exit 1; fi
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT
python3 - "$test_dir" <<'PY'
from pathlib import Path
import sys
out=Path(sys.argv[1])
def method(path,signature):
 s=Path(path).read_text();a=s.index(signature);b=s.index('{',a)+1;depth=1
 while depth:
  if s[b]=='{':depth+=1
  elif s[b]=='}':depth-=1
  b+=1
 return s[a:b]+'\n'
full=Path('Models/Core/FullTrack.swift').read_text().split('    // MARK: - Associations')[0]+'}\n'
full=full.replace('Identifiable, Equatable, Hashable,','Identifiable,')
(out/'FullTrack.swift').write_text(full)
folder=Path('Models/Core/Folder.swift').read_text().split('    // MARK: - Associations')[0]+'}\n'
(out/'Folder.swift').write_text(folder)
genreModels = ''.join(
    Path('Models/Core/'+model+'.swift').read_text().split('    // MARK: - Associations')[0]+'}\n'
    for model in ['TrackGenre','Genre']
)
meta=Path('Core/Metadata/MetadataEngine.swift').read_text();meta=meta[meta.index('struct TrackMetadata'):meta.index('// MARK: - Metadata Reader')]
s='''import Foundation
import GRDB
enum HelperUtils {
 static func sanitizedDuration(_ n:Double)->Double {n.isFinite ? max(0,n) : 0}
 static func needsMetadataHealing(_ n:Double?)->Bool {sanitizedDuration(n ?? 0)<=0}
}
extension String {
 var nilIfEmpty:String? {isEmpty ? nil : self}
 init(appLocalized value:String) {self=value}
}
enum Logger {static func info(_ s:String){};static func error(_ s:String){};static func warning(_ s:String){}}
enum ArtistParser {static func parse(_ value:String)->[String] {[value]}}
enum DatabaseError:Error {case invalidTrackId;case scanFailed(String)}
@MainActor final class NotificationManager {
 static let shared=NotificationManager()
 enum Level {case warning}
 func addMessage(_ level:Level,_ message:String) {}
}
class ScanLookupCache {var affectedAlbumIDs = Set<Int64>(); var genres: [String: Genre] = [:]}
struct TrackArtist:Codable,FetchableRecord,PersistableRecord {static let databaseTableName="track_artists";var track_id:Int64;enum Columns {static let trackId=Column("track_id")}}
'''+genreModels+meta+method('Managers/Database/DMFolders.swift','struct ScannedFileVersion {')+method('Managers/Database/DMFolders.swift','actor ScanState {')+method('Managers/Database/DatabaseManager.swift','enum TrackProcessResult {')+'''
enum MetadataEngine {
 static var result:TrackMetadata!
 static var reads=0
 static func extractMetadata(from url:URL) async -> TrackMetadata {reads+=1;return result}
}
class DatabaseManager {
 let dbQueue:DatabaseQueue
 var completedScans=0
 init(_ queue:DatabaseQueue) {dbQueue=queue}
 func updateFolderMetadata(_ id:Int64,precomputedHash:String?) async throws {completedScans+=1}
 var albumIDs=[String:Int64]()
 func processTrackAlbum(_ track:inout FullTrack,in db:Database,cache:ScanLookupCache?) throws {
  guard track.album != "Unknown Album" else {return}
  let key=track.album + "|" + (Self.primaryArtist(for:track) ?? "")
  if albumIDs[key]==nil {albumIDs[key]=Int64(albumIDs.count+1)}
  track.albumId=albumIDs[key]
 }
 func processTrackArtists(_ track:FullTrack,in db:Database,cache:ScanLookupCache?) throws {
  try db.execute(sql:"INSERT INTO track_artists(track_id) VALUES (?)",arguments:[track.trackId])
 }
 func duplicateKeys(for ids:[Int64],in db:Database) throws -> Set<String> { [] }
 func refreshDuplicateGroups(keys:Set<String>,in db:Database,returningTracks:Bool) throws {}
 var rebuilt = Set<Int64>()
 func refreshScannedAlbumMetadata(in db:Database,cache:ScanLookupCache) throws {rebuilt=cache.affectedAlbumIDs}
'''
s+=method('Managers/Database/DMNormalization.swift','    static func primaryArtist(')
s+=method('Managers/Database/DMNormalization.swift','    func processTrackGenres(')
s+=method('Managers/Database/DMNormalization.swift','    private func findOrCreateGenre(')
s+=method('Managers/Database/DMMetadata.swift','    func applyMetadataToTrack(')
s+=method('Managers/Database/DMMetadata.swift','    func updateTrackIfNeeded(')
s+=method('Managers/Database/DMTrackProcessing.swift','    func processUpdatedTrack(')
s+=method('Managers/Database/DMTrackProcessing.swift','    func processNewTrack(')
s+=method('Managers/Database/DMTrackProcessing.swift','    private func saveScannedTracks(').replace('private ', '', 1)
s+=method('Managers/Database/DMTrackProcessing.swift','    private func processFile(').replace('private ', '', 1)
s+=method('Managers/Database/DMFolders.swift','    private func finalizeScan(').replace('private ', '', 1)
s+=method('Managers/Database/DMFolders.swift','    private func invalidateFolderScanHash(')
# Exercise the production reconciliation boundary, including its retry path.
scan=Path('Managers/Database/DMFolders.swift').read_text()
s+='''
 func scanCue(_ sheet:URL, audio:URL, folderId:Int64) async throws {
  struct Enumeration { let cueFiles:[URL] }
  let enumeration=Enumeration(cueFiles:[sheet])
  let musicFiles=[audio]
''' + scan[scan.index('        let existingFullTracksByPath:'):scan.index('        let claimedPaths = Set(cueTracks')] + ' }\n'
(out/'Support.swift').write_text(s+'}\n'+method('Managers/Database/DatabaseManager.swift','extension Array where Element: Hashable'))
PY
cat > "$test_dir/Main.swift" <<'SWIFT'
import Foundation
import GRDB
@main struct Main {
 static func main() async throws {
  let queue=try DatabaseQueue()
  let db=DatabaseManager(queue)
  let url=URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("scan-test.flac")
  try Data().write(to:url)
  var old=FullTrack(url:url)
  old.trackId=1;old.title="Old";old.artist="Artist";old.album="Album";old.albumId=1
  old.albumArtist="Album Artist";old.trackNumber=8;old.year="2000";old.duration=180
  old.sortTitle="Sort";old.extendedMetadata=ExtendedMetadata();old.extendedMetadata?.lyrics="Lyrics"
  old.playCount=4;old.dateAdded=Date(timeIntervalSince1970:1000)
  old.dateModified=Date(timeIntervalSince1970:500)
  var failed=old
  precondition(!db.updateTrackIfNeeded(&failed,with:TrackMetadata(url:url),at:url))
  precondition(failed.title=="Old" && failed.extendedMetadata?.lyrics=="Lyrics" && failed.dateModified==old.dateModified)
  var fresh=TrackMetadata(url:url);fresh.readSucceeded=true;fresh.duration=181
  var cleared=old
  precondition(db.updateTrackIfNeeded(&cleared,with:fresh,at:url))
  precondition(cleared.title=="scan-test" && cleared.artist=="Unknown Artist" && cleared.album=="Unknown Album")
  precondition(cleared.albumArtist==nil && cleared.trackNumber==nil && cleared.year.isEmpty && cleared.sortTitle==nil)
  precondition(cleared.extendedMetadata?.lyrics==nil && cleared.duration==181)
  precondition(cleared.playCount==4 && cleared.dateAdded==old.dateAdded)
  try await queue.write { [old] sql in
   try sql.create(table:"tracks") {t in
    for name in try! old.databaseDictionary.keys.sorted() {
     if name=="id" {t.primaryKey("id",.integer)} else {t.column(name)}
    }
   }
   try sql.execute(sql:"CREATE TABLE track_artists(track_id INTEGER);CREATE TABLE track_genres(track_id INTEGER,genre_id INTEGER,PRIMARY KEY(track_id,genre_id));")
   try sql.execute(sql:"CREATE TABLE folders(id INTEGER PRIMARY KEY,name TEXT,path TEXT,track_count INTEGER,date_added DATETIME,date_updated DATETIME,bookmark_data BLOB,shasum_hash TEXT)")
   try sql.execute(sql:"INSERT INTO folders VALUES (1,'Music','/Music',1,1000,1000,NULL,'previous-hash')")
   try old.insert(sql)
  }
  // Playback and duplicate detection write after the scan captured its record.
  try await queue.write { [cleared] sql in
   try sql.execute(sql:"UPDATE tracks SET play_count=5,last_played_date=?,date_added=?,is_duplicate=1,primary_track_id=9,duplicate_group_id='latest' WHERE id=1",arguments:[Date(timeIntervalSince1970:2000),Date(timeIntervalSince1970:900)])
   try db.processUpdatedTrack(cleared,in:sql)
  }
  let saved=try await queue.read {try FullTrack.fetchOne($0,key:1)!}
  precondition(saved.playCount==5 && saved.lastPlayedDate==Date(timeIntervalSince1970:2000))
  precondition(saved.dateAdded==Date(timeIntervalSince1970:900) && saved.isDuplicate && saved.primaryTrackId==9 && saved.duplicateGroupId=="latest")
  precondition(saved.albumId==nil && saved.album=="Unknown Album" && saved.trackNumber==nil)

  // Read failure must reach scan finalization and invalidate the folder hash;
  // otherwise an ordinary refresh would hide it indefinitely.
  MetadataEngine.result=TrackMetadata(url:url)
  let existing=[url.standardizedFileURL.path:old]
  let (_,failure)=await db.processFile(url,folderId:1,existingFullTracksByPath:existing)
  guard case .failed(let error)=failure else {preconditionFailure("Read failure was silently cached")}
  let state=ScanState()
  await state.addFailedFiles([(url:url,error:error)])
  let folder=try await queue.read {try Folder.fetchOne($0,key:1)!}
  try await db.finalizeScan(folderId:1,folder:folder,precomputedHash:"current-hash",scanState:state)
  let incomplete=try await queue.read {try Folder.fetchOne($0,key:1)!}
  precondition(incomplete.shasumHash==nil && incomplete.dateUpdated==folder.dateUpdated && db.completedScans==0)
  MetadataEngine.result=fresh
  let (_,retried)=await db.processFile(url,folderId:1,existingFullTracksByPath:existing)
  guard case .update(let retryTrack,_)=retried else {preconditionFailure("Unchanged failed file was not retried")}
  precondition(MetadataEngine.reads==2 && retryTrack.dateModified != old.dateModified)
  try await db.finalizeScan(folderId:1,folder:folder,precomputedHash:"current-hash",scanState:ScanState())
  precondition(db.completedScans==1)
  MetadataEngine.result=TrackMetadata(url:url)
  let (_,newFailure)=await db.processFile(url,folderId:1)
  guard case .failed=newFailure else {preconditionFailure("Unreadable new file must not be imported")}
  print("Scan metadata: removed tags, history preservation, failed-read protection and unchanged-file retry passed")

  // Incremental scans must re-read same-timestamp size changes and subsecond edits.
  let attrs=try url.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey])
  let version=ScannedFileVersion(attrs)
  MetadataEngine.result=fresh
  for (size, age, duration, shouldRead) in [
   (Int64(0),0.0,180.0,false),(1,0.0,180.0,true),(0,0.5,180.0,true),(0,0.0,0.0,true)
  ] {
   var previous=old
   previous.fileSize=size
   previous.duration=duration
   previous.dateModified=attrs.contentModificationDate!.addingTimeInterval(-age)
   MetadataEngine.reads=0
   let (_,result)=await db.processFile(url,folderId:1,existingFullTracksByPath:[url.standardizedFileURL.path:previous],fileVersion:version)
   precondition(MetadataEngine.reads == (shouldRead ? 1 : 0))
   switch result {
   case .skipped: precondition(!shouldRead)
   case .update(let track,_): precondition(shouldRead && track.fileSize==0 && track.dateModified==attrs.contentModificationDate)
   default: preconditionFailure("Unexpected incremental scan result")
   }
  }
  print("Incremental file size, subsecond edits and hydration checks passed")

  // Fail after both the track and its artist link have changed. A subsequent
  // success must recreate the genre rolled back with the failed insert.
  try await queue.write { sql in
   try sql.execute(sql:"""
    CREATE TABLE genres(id INTEGER PRIMARY KEY,name TEXT UNIQUE);
    INSERT INTO genres VALUES(1,'Old');
    INSERT INTO track_genres VALUES(1,1);
    UPDATE folders SET shasum_hash='previous-hash';
    ALTER TABLE track_artists ADD COLUMN original INTEGER DEFAULT 0;
    ALTER TABLE track_genres ADD COLUMN original INTEGER DEFAULT 0;
    UPDATE track_artists SET original=1;
    UPDATE track_genres SET original=1;
    CREATE TRIGGER reject_genre BEFORE INSERT ON track_genres
    WHEN (SELECT title FROM tracks WHERE id=NEW.track_id) LIKE 'Fail%'
    BEGIN SELECT RAISE(ABORT, 'injected genre failure'); END;
    """)
  }
  var update=saved
  update.title="Fail update"; update.genre="Pop"
  let folderURL=url.deletingLastPathComponent()
  var bad=FullTrack(url:folderURL.appendingPathComponent("Fail insert.flac"))
  var good=FullTrack(url:folderURL.appendingPathComponent("Good.flac"))
  bad.genre="Pop"; good.genre="Pop/Pop"; good.album="New album"
  let writeState=ScanState()
  let added=try await db.saveScannedTracks([(update,fresh),(bad,fresh),(good,fresh)],scanState:writeState)
  let failures=await writeState.getFailedFiles()
  guard added==1 && failures.map(\.url)==[url,bad.url] && db.rebuilt==[1] else {
   throw DatabaseError.scanFailed("Unexpected writes: \(added) added, \(failures)")
  }
  precondition(failures.allSatisfy { String(describing:$0.error).contains("injected genre failure") })
  try await db.finalizeScan(folderId:1,folder:folder,precomputedHash:"current-hash",scanState:writeState)
  try await queue.read { sql in
   let titles=try String.fetchAll(sql,sql:"SELECT title FROM tracks ORDER BY id")
   precondition(titles==["scan-test","Good"])
   for table in ["track_artists","track_genres"] {
    let ids=try Int.fetchAll(sql,sql:"SELECT track_id FROM \(table) ORDER BY track_id")
    let original=try Int.fetchOne(sql,sql:"SELECT original FROM \(table) WHERE track_id=1")
    precondition(ids==[1,2] && original==1)
   }
   let genres=try String.fetchAll(sql,sql:"SELECT name FROM track_genres JOIN genres ON id=genre_id ORDER BY track_id")
   let after=try Folder.fetchOne(sql,key:1)!
   precondition(genres==["Old","Pop"] && after.shasumHash==nil && db.completedScans==1)
  }
  print("Scan writes: failed inserts and updates roll back independently, preserve links and invalidate hash")

  // The menu still points to the whole file when a CUE first claims it.
  let sheet=folderURL.appendingPathComponent("Album.cue")
  try """
  TITLE "Album"
  FILE "scan-test.flac" WAVE
    TRACK 01 AUDIO
      PERFORMER "Alice"
      INDEX 01 00:00:00
    TRACK 02 AUDIO
      PERFORMER "Bob"
      INDEX 01 01:00:00
  """.write(to:sheet,atomically:true,encoding:.utf8)
  func canTrash(_ id:Int64, _ file:URL) throws -> Bool {
   try db.canTrashAudioFile(trackId:id,path:file.path)
  }
  let valid=try canTrash(1,url)
  let moved=try canTrash(1,good.url)
  let stale=try canTrash(99,url)
  precondition(valid && !moved && !stale)
  MetadataEngine.result=fresh
  try await db.scanCue(sheet,audio:url,folderId:1)
  let claimed=try canTrash(1,url)
  precondition(!claimed,"The still-present whole-file row must not allow trashing a CUE source")
  let ids=try await queue.write { sql in
   let tracks=try FullTrack.fetchAll(sql,sql:"SELECT * FROM tracks WHERE cue_segment IS NOT NULL ORDER BY id")
   precondition(tracks.map(\.artist)==["Alice","Bob"] && Set(tracks.compactMap(\.albumId)).count==1)
   precondition(tracks.allSatisfy {DatabaseManager.primaryArtist(for:$0)=="Various Artists"})
   try sql.execute(sql:"""
    DELETE FROM tracks WHERE id=1;
    CREATE TABLE playlist_tracks(track_id INTEGER REFERENCES tracks(id) ON DELETE CASCADE);
    INSERT INTO playlist_tracks SELECT id FROM tracks WHERE cue_segment IS NOT NULL;
    UPDATE tracks SET play_count=17,last_played_date=3000 WHERE cue_segment IS NOT NULL;
    UPDATE folders SET shasum_hash='cached';
    """)
   return tracks.compactMap(\.trackId)
  }
  let replaced=try canTrash(1,url)
  precondition(!replaced)
  MetadataEngine.result.duration=0
  do {
   try await db.scanCue(sheet,audio:url,folderId:1)
   preconditionFailure("Missing duration must abort before whole-file reconciliation")
  } catch DatabaseError.scanFailed { }
  let retry=try await queue.read { try Folder.fetchOne($0,key:1)! }
  precondition(retry.shasumHash==nil)
  MetadataEngine.result=fresh
  try await db.scanCue(sheet,audio:url,folderId:1)
  try await queue.read { sql in
   let tracks=try FullTrack.fetchAll(sql,sql:"SELECT * FROM tracks WHERE cue_segment IS NOT NULL ORDER BY id")
   let frozen=try Int64.fetchAll(sql,sql:"SELECT track_id FROM playlist_tracks ORDER BY track_id")
   precondition(tracks.compactMap(\.trackId)==ids && frozen==ids && Set(tracks.compactMap(\.albumId)).count==1)
   precondition(tracks.allSatisfy {$0.playCount==17 && $0.lastPlayedDate==Date(timeIntervalSince1970:3000)})
  }
  print("CUE trash guard, missing duration retry, history, frozen snapshot and album grouping passed")
 }
}
SWIFT
swiftc -parse-as-library -I "$products" -I "$sqlite_module" \
 "$test_dir/FullTrack.swift" "$test_dir/Folder.swift" "$test_dir/Support.swift" "$test_dir/Main.swift" \
 Core/Cue/CueSheet.swift Managers/Database/DMCueTracks.swift Models/Core/ExtendedMetadata.swift Core/FilenameStem.swift \
 "$products/GRDB.o" -lsqlite3 -o "$test_dir/test"
"$test_dir/test" "$test_dir"
