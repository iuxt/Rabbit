#!/usr/bin/env bash
set -euo pipefail

# Exercises the production file service on disposable MP3/FLAC/M4A/Ogg/WAV/AIFF/TTA/WavPack files.
# Build Debug first; override RABBIT_DERIVED_DATA_DIR and FFMPEG as needed.
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
FFMPEG="${FFMPEG:-/opt/homebrew/bin/ffmpeg}"
DERIVED="${RABBIT_DERIVED_DATA_DIR:-}"
if [[ -z "$DERIVED" ]]; then
    for candidate in "$HOME"/Library/Developer/Xcode/DerivedData/Rabbit-*; do
        if [[ -f "$candidate/Build/Products/Debug/SFBAudioEngine.o" ]]; then
            DERIVED="$candidate"
            break
        fi
    done
fi
if [[ ! -x "$FFMPEG" || ! -f "$DERIVED/Build/Products/Debug/SFBAudioEngine.o" ]]; then
    printf '%s\n' 'Requires ffmpeg and a Debug build (RABBIT_DERIVED_DATA_DIR).' >&2
    exit 1
fi
PRODUCTS="$DERIVED/Build/Products/Debug"
CHECKOUTS="$DERIVED/SourcePackages/checkouts"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/rabbit-embedded-content.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

for format in mp3 flac m4a ogg opus wav aiff tta wv; do
    "$FFMPEG" -hide_banner -loglevel error -f lavfi \
        -i 'sine=frequency=440:sample_rate=44100' -t 0.2 "$TMP_DIR/sample.$format"
done

# Generate raw tags without passing through the reader/writer under test.
for format in m4a wv; do
    if [[ "$format" == m4a ]]; then
        fields=(-metadata grouping=GROUP_FIXTURE -metadata track=2/10 -metadata disc=2/7)
    else
        fields=(-metadata TRACKNUMBER=02/10 -metadata DISCNUMBER=2/7 -metadata BPM=112.5)
    fi
    "$FFMPEG" -hide_banner -loglevel error -f lavfi -i anullsrc -t 0.2 \
        -metadata title=oldTitle -metadata lyrics=LYRICS_FIXTURE "${fields[@]}" "$TMP_DIR/raw.$format"
done

"$FFMPEG" -hide_banner -loglevel error -f lavfi \
    -i 'color=c=red:s=16x16' -frames:v 1 "$TMP_DIR/replacement.jpg"

cat >"$TMP_DIR/Harness.swift" <<'SWIFT'
import Foundation
import SFBAudioEngine

// These collaborators are unrelated to metadata reads, which skip artwork.
enum Logger {
    static func warning(_ message: String) { print(message) }
    static func error(_ message: String) { print(message) }
}
enum AlbumArtFormat { static let maxArtworkSize = 16 * 1024 * 1024 }
enum ImageUtils {
    static func compressImage(from: Data, source: String?) -> Data? { fatalError("Unexpected image conversion") }
}

extension String {
    init(appLocalized key: String) { self = key }
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}

@main
struct Harness {
    static func checkReaders(_ snapshot: TrackMetadataSnapshot) async {
        let url = snapshot.target.url
        let expected = snapshot.tags
        for reader: any MetadataReader in [SFBMetadataReader(), CrescendoMetadataReader()] {
            let metadata = await reader.extractMetadata(from: url)
            expect(metadata.readSucceeded, "Scanner could not read fixture")
            expect(metadata.trackNumber == expected.trackNumber && metadata.totalTracks == expected.trackTotal,
                   "Scanner and editor disagree on track numbers")
            expect(metadata.discNumber == expected.discNumber && metadata.totalDiscs == expected.discTotal,
                   "Scanner and editor disagree on disc numbers")
            expect(metadata.extended.lyrics == snapshot.embeddedLyrics, "Scanner and editor disagree on lyrics")
            if url.pathExtension == "m4a" {
                expect(metadata.extended.grouping == "GROUP_FIXTURE", "Scanner lost MP4 grouping")
            }
        }
    }

    static func checkNativeTags(_ service: SFBTrackMetadataFileService, in directory: URL) async throws {
        for format in ["m4a", "wv"] {
            let original = directory.appendingPathComponent("raw." + format)
            let url = directory.appendingPathComponent("title." + format)
            try FileManager.default.copyItem(at: original, to: url)
            let target = TrackMetadataEditTarget(trackID: nil, url: url)
            guard case .loaded(let snapshot) = await service.load(target: target) else {
                fatalError("Cannot load \(format) fixture")
            }
            expect(snapshot.embeddedLyrics == "LYRICS_FIXTURE", "\(format) grouping is not lyrics")
            expect(snapshot.tags.trackTotal == 10 && snapshot.tags.discTotal == 7, "Editor lost combined totals")
            await checkReaders(snapshot)
            try await service.preflightWrite(target: snapshot.target)
            let updated = try await service.write(target: snapshot.target, patch: .init(title: .set("newTitle")))
            expect(updated.embeddedLyrics == "LYRICS_FIXTURE", "Title edit changed \(format) lyrics")

            let edit = directory.appendingPathComponent("numbers." + format)
            try FileManager.default.copyItem(at: url, to: edit)
            let numbers = try await service.write(target: .init(trackID: nil, url: edit), patch: .init(
                artist: .set("Artist"), album: .set("Album"), albumArtist: .set("Artist"),
                composer: .set("Composer"), genre: .set("Rock"), releaseDate: .set("2026-01-01"),
                trackNumber: .set(4), discTotal: .set(9), bpm: .set(99), compilation: .set(true),
                comment: .set("Comment"), removeEmbeddedLyrics: true))
            expect(numbers.tags.trackTotal == 10 && numbers.tags.discNumber == 2, "Lost untouched number in \(format)")
            expect(numbers.embeddedLyrics == nil, "Grouping shadowed deleted lyrics")
            let cleared = try await service.write(target: numbers.target, patch: .init(
                trackTotal: .remove, discNumber: .remove, bpm: .remove, compilation: .set(false)))
            expect(cleared.tags.discTotal == 9 && cleared.tags.trackNumber == 4, "Clearing paired fields failed")
            await checkReaders(cleared)

            let pairs = directory.appendingPathComponent("pairs." + format)
            try FileManager.default.copyItem(at: original, to: pairs)
            let totals = try await service.write(target: .init(trackID: nil, url: pairs),
                                                 patch: .init(trackTotal: .set(21), discTotal: .set(12)))
            expect(totals.tags.trackNumber == 2 && totals.tags.discNumber == 2, "Total edit changed numbers")
            await checkReaders(totals)
            let onlyTotals = try await service.write(target: totals.target,
                                                     patch: .init(trackNumber: .remove, discNumber: .remove))
            expect(onlyTotals.tags.trackTotal == 21 && onlyTotals.tags.discTotal == 12, "Removing numbers lost totals")
            await checkReaders(onlyTotals)
            let empty = try await service.write(target: onlyTotals.target,
                                                patch: .init(trackTotal: .remove, discTotal: .remove))
            expect(empty.tags.trackNumber == nil && empty.tags.discNumber == nil, "Empty pairs reappeared")
            await checkReaders(empty)
        }
    }

    static func main() async throws {
        let service = SFBTrackMetadataFileService()
        let picture = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aVxkAAAAASUVORK5CYII=")!
        let replacement = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        try await checkNativeTags(service, in: URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent())
        for path in CommandLine.arguments.dropFirst(2) {
            let source = URL(fileURLWithPath: path)
            let file = try AudioFile(readingPropertiesAndMetadataFrom: source)
            file.metadata.title = "Keep this title"
            file.metadata.artist = "Keep this artist"
            file.metadata.comment = "Keep this comment"
            file.metadata.lyrics = "[00:01.00]内嵌歌词\n[00:02.00]Second line"
            file.metadata.attachPicture(AttachedPicture(imageData: picture, type: .frontCover))
            file.metadata.attachPicture(AttachedPicture(imageData: picture, type: .backCover))
            try file.writeMetadata()

            for artworkFirst in [false, true] {
                let url = source.deletingPathExtension().appendingPathExtension(artworkFirst ? "art-first" : "lyrics-first")
                    .appendingPathExtension(source.pathExtension)
                try FileManager.default.copyItem(at: source, to: url)
                let sidecar = url.deletingPathExtension().appendingPathExtension("lrc")
                let external = url.deletingPathExtension().appendingPathExtension("jpg")
                try Data("External lyrics".utf8).write(to: sidecar)
                try picture.write(to: external)
                let target = TrackMetadataEditTarget(trackID: nil, url: url)
                guard case .loaded(let original) = await service.load(target: target) else {
                    fatalError("Could not read \(url)")
                }
                expect(original.isWritable, "Fixture must be writable")
                expect(original.embeddedLyrics != nil && !original.embeddedArtwork.isEmpty, "Embedded preview must come from the file")
                var patch = TrackMetadataPatch()
                patch.removeEmbeddedLyrics = !artworkFirst
                patch.removeEmbeddedArtwork = artworkFirst
                expect(!patch.isEmpty, "Content-only deletion must be a nonempty patch")
                if source.pathExtension == "flac" {
                    let same = try Data(contentsOf: url)
                    try same.write(to: url, options: .atomic)
                    do {
                        _ = try await service.write(target: original.target, patch: patch)
                        fatalError("Stale edit should fail after an atomic file replacement")
                    } catch TrackMetadataFileError.writeFailed { }
                }
                let first = try await service.write(target: target, patch: patch)
                expect(first.tags == original.tags, "Deleting content must preserve all editable tags")
                if artworkFirst {
                    expect(first.embeddedArtwork.isEmpty && first.embeddedLyrics == original.embeddedLyrics, "Artwork deletion must preserve lyrics")
                } else {
                    expect(first.embeddedLyrics == nil && Set(first.embeddedArtwork) == Set(original.embeddedArtwork), "Lyrics deletion must preserve artwork")
                }
                patch.removeEmbeddedLyrics = artworkFirst
                patch.removeEmbeddedArtwork = !artworkFirst
                let second = try await service.write(target: target, patch: patch)
                expect(second.embeddedLyrics == nil && second.embeddedArtwork.isEmpty, "Both embedded fields must be deleted")
                expect(second.tags == original.tags, "Sequential deletion must preserve tags")
                var embed = TrackMetadataPatch()
                embed.embeddedLyrics = "[00:03.00]新歌词\n[00:04.00]New line"
                expect(!embed.isEmpty, "Lyrics-only embedding must enable writing")
                let lyricsAdded = try await service.write(target: target, patch: embed)
                expect(lyricsAdded.embeddedLyrics == embed.embeddedLyrics && lyricsAdded.embeddedArtwork.isEmpty,
                       "Embedding lyrics must preserve the absence of artwork")
                embed = TrackMetadataPatch()
                embed.embeddedArtwork = picture
                expect(!embed.isEmpty, "Artwork-only embedding must enable writing")
                let artworkAdded = try await service.write(target: target, patch: embed)
                expect(artworkAdded.embeddedArtwork == [picture] && artworkAdded.embeddedLyrics == lyricsAdded.embeddedLyrics,
                       "Embedding artwork must preserve lyrics")
                embed.embeddedArtwork = replacement
                embed.embeddedLyrics = "[00:05.00]替换后的歌词"
                let replaced = try await service.write(target: target, patch: embed)
                expect(replaced.embeddedArtwork == [replacement] && replaced.embeddedLyrics == embed.embeddedLyrics,
                       "Embedding again must replace existing content and support JPEG artwork")
                expect(replaced.tags == original.tags, "Embedding must preserve other tags")
                var remove = TrackMetadataPatch()
                remove.removeEmbeddedArtwork = true
                remove.removeEmbeddedLyrics = true
                let removedAgain = try await service.write(target: target, patch: remove)
                expect(removedAgain.embeddedArtwork.isEmpty && removedAgain.embeddedLyrics == nil,
                       "Newly embedded content must be deletable")
                let externalLyrics = try Data(contentsOf: sidecar)
                let externalArtwork = try Data(contentsOf: external)
                expect(externalLyrics == Data("External lyrics".utf8) && externalArtwork == picture, "External files must be untouched")
                print("Embedded content embedding/replacement/removal passed: \(url.lastPathComponent)")
            }
        }
    }
}
SWIFT

xcrun clang++ -std=c++17 -fobjc-arc \
    -I"$CHECKOUTS/CXXTagLib/Sources/taglib/include" \
    -c "$ROOT_DIR/Core/Metadata/ID3TagWriterBridge.mm" -o "$TMP_DIR/bridge.o"

MODULE_FLAGS=()
for map in "$CHECKOUTS"/CXX*/Sources/*/include/module.modulemap; do
    MODULE_FLAGS+=(-Xcc "-fmodule-map-file=$map")
done
MODULE_FLAGS+=(-Xcc "-fmodule-map-file=$DERIVED/Build/Intermediates.noindex/GeneratedModuleMaps/CSFBAudioEngine.modulemap")
OBJECTS=()
for name in SFBAudioEngine CSFBAudioEngine AVFAudioExtensions CXXAudioRingBuffer \
    CXXDispatchSemaphore CXXRingBuffer CXXUnfairLock MAC dumb speex taglib; do
    OBJECTS+=("$PRODUCTS/$name.o")
done
FRAMEWORK_FLAGS=()
for name in wavpack ogg FLAC opus vorbis lame mpc mpg123 sndfile tta-cpp; do
    FRAMEWORK_FLAGS+=(-framework "$name")
done
xcrun swiftc -parse-as-library -swift-version 5 \
    -I "$PRODUCTS" -I "$CHECKOUTS/SFBAudioEngine/Sources/CSFBAudioEngine/include" -F "$PRODUCTS" -F "$PRODUCTS/PackageFrameworks" \
    "${MODULE_FLAGS[@]}" -import-objc-header "$ROOT_DIR/Core/Metadata/ID3TagWriterBridge.h" \
    "$ROOT_DIR/Core/Metadata/TrackMetadataEditModel.swift" \
    "$ROOT_DIR/Core/Metadata/ID3TrackMetadataWriter.swift" \
    "$ROOT_DIR/Core/Metadata/SFBTrackMetadataFileService.swift" \
    "$ROOT_DIR/Core/MediaBackend.swift" "$ROOT_DIR/Models/Core/ExtendedMetadata.swift" \
    "$ROOT_DIR/Core/Metadata/"{MetadataEngine,MetadataMapping,CrescendoMetadataReader,SFBMetadataReader}.swift \
    "$TMP_DIR/Harness.swift" "$TMP_DIR/bridge.o" "${OBJECTS[@]}" \
    "${FRAMEWORK_FLAGS[@]}" -framework Crescendo -framework Accelerate -framework AudioToolbox \
    -framework AVFAudio -framework CoreAudio -framework ImageIO -framework UniformTypeIdentifiers \
    -lc++ -lz -Xlinker -rpath -Xlinker "$PRODUCTS" -o "$TMP_DIR/harness"

"$TMP_DIR/harness" "$TMP_DIR/replacement.jpg" "$TMP_DIR/sample.mp3" "$TMP_DIR/sample.flac" \
    "$TMP_DIR/sample.m4a" "$TMP_DIR/sample.ogg" "$TMP_DIR/sample.opus" "$TMP_DIR/sample.wav" "$TMP_DIR/sample.aiff" "$TMP_DIR/sample.tta" "$TMP_DIR/sample.wv"
python3 - "$TMP_DIR" "$(dirname "$FFMPEG")/ffprobe" <<'PY'
import json, subprocess, sys
from pathlib import Path

def tags(name):
    data = subprocess.check_output([sys.argv[2], "-v", "error", "-show_entries", "format_tags",
                                    "-of", "json", str(Path(sys.argv[1]) / name)])
    return {k.lower(): v for k, v in json.loads(data)["format"]["tags"].items()}

for ext in ("m4a", "wv"):
    before = tags("raw." + ext)
    after = tags("title." + ext)
    assert before["lyrics"] == "LYRICS_FIXTURE"
    if ext == "m4a":
        assert before["grouping"] == tags("numbers.m4a")["grouping"] == "GROUP_FIXTURE"
    else:
        assert (before["tracknumber"], before["discnumber"], before["bpm"]) == ("02/10", "2/7", "112.5")
    assert after == dict(before, title="newTitle"), (before, after)
    print("Verified title-only edit with ffprobe:", ext)
PY
for format in mp3 flac m4a ogg opus wav aiff tta wv; do
    before="$("$FFMPEG" -v error -i "$TMP_DIR/sample.$format" -map 0:a:0 -f hash -hash sha256 -)"
    for order in art-first lyrics-first; do
        after="$("$FFMPEG" -v error -i "$TMP_DIR/sample.$order.$format" -map 0:a:0 -f hash -hash sha256 -)"
        [[ "$before" == "$after" ]] || { printf '%s\n' "Audio changed: $format ($order)" >&2; exit 1; }
    done
done
printf '%s\n' 'Embedded content real-file checks passed; decoded audio is unchanged.'
