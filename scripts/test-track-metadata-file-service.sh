#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SERVICE="$ROOT_DIR/Core/Metadata/SFBTrackMetadataFileService.swift"
WRITER="$ROOT_DIR/Core/Metadata/ID3TrackMetadataWriter.swift"
BRIDGE_HEADER="$ROOT_DIR/Core/Metadata/ID3TagWriterBridge.h"

require_pattern() {
    local pattern="$1"
    local message="$2"
    if ! rg -n "$pattern" "$SERVICE" >/dev/null 2>&1; then
        printf '%s\n' "$message" >&2
        exit 1
    fi
}

reject_pattern() {
    local pattern="$1"
    local message="$2"
    if rg -n "$pattern" "$SERVICE" >/dev/null 2>&1; then
        printf '%s\n' "$message" >&2
        exit 1
    fi
}

require_pattern 'actor SFBTrackMetadataFileService' 'Metadata file access must be actor-isolated.'
require_pattern 'static let writableExtensions: Set<String>' 'The writable extension allowlist is missing.'
require_pattern '"mp3".*"m4a".*"flac".*"wav"' 'The common writable formats are missing.'
require_pattern 'ID3TrackMetadataWriter\.probe' 'Writer selection must inspect actual ID3-carrier content.'
require_pattern 'guard id3Container.supportsSelectiveWriting' 'Only recognized selective writers may edit files.'
require_pattern 'ID3TrackMetadataWriter\.write\(patch, to: target\.url\)' 'Every writable format must write only dirty fields through the bridge.'
reject_pattern '\.writeMetadata\(\)' 'Rewriting an entire SFB snapshot can corrupt MP4 grouping and APEv2 number pairs.'
require_pattern 'let metadata = audioFile.rabbitMetadata' 'Editor and verification must read MP4 grouping separately from lyrics.'
require_pattern 'try loadSnapshot\(target: target\)' 'The service must reopen the file after writing.'
require_pattern 'patch.mismatchedFields\(in: verified.tags\)' 'The service must verify every dirty field.'
require_pattern 'func preflightWrite\(' 'The service must preflight before playback is suspended.'
require_pattern 'startAccessingSecurityScopedResource' 'The service must honor sandbox security scope.'
require_pattern 'stopAccessingSecurityScopedResource' 'Security scope must be balanced.'
reject_pattern 'AtomicMetadataFileReplacer' 'In-place writes must not depend on the atomic swap/rename replacer.'
reject_pattern 'renamex_np|RENAME_SWAP' 'In-place writes must not swap or rename a sibling copy.'
reject_pattern 'AudioMetadata\(\)' 'Replacing the whole metadata object can erase untouched tags.'
reject_pattern '"dsf".*"dff"' 'Unverified DSF/DSDIFF ID3 writers must not be advertised as writable.'

if [[ ! -f "$WRITER" ]]; then
    printf '%s\n' 'The Swift selective ID3 writer is missing.' >&2
    exit 1
fi

if ! rg -n 'PTID3ProbeContainerAtPath' "$WRITER" >/dev/null 2>&1; then
    printf '%s\n' 'The Swift writer must call the content-probing C bridge.' >&2
    exit 1
fi

if [[ ! -f "$BRIDGE_HEADER" ]] ||
   ! rg -n 'PTID3WriteMetadataAtPath' "$BRIDGE_HEADER" >/dev/null 2>&1; then
    printf '%s\n' 'The selective ID3 C ABI is missing.' >&2
    exit 1
fi

printf '%s\n' 'Track metadata file service checks passed'
