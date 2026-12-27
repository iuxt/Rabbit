#!/usr/bin/env bash
set -euo pipefail

python3 - <<'PY'
from pathlib import Path

source = Path("Managers/PlaybackManager.swift").read_text()

if "@Published private(set) var wantsPlaybackActive" not in source:
    raise SystemExit("PlaybackManager must track whether the latest transport intent wants active playback.")

def method(name):
    start = source.index(f"func {name}()")
    return source[start:source.index("\n    }", start)]

def require_order(body, *steps):
    cursor = 0
    for step in steps:
        position = body.find(step, cursor)
        if position < 0:
            raise SystemExit(f"{body.splitlines()[0]} missing or out of order: {step}")
        cursor = position + len(step)

# Throttle toggles before routing either command. The same helpers are also
# used by explicit commands, which must not be subject to toggle throttling.
require_order(
    method("togglePlayPause"),
    "guard shouldAcceptPlayPauseToggle() else",
    "if shouldPause {", "pauseLoadedTrack()", "} else", "playLoadedTrack()",
)

pause_body = method("pauseLoadedTrack")
require_order(pause_body, "wantsPlaybackActive = false", "audioPlayer.pause()", "setPlaybackActive(false)")
if "syncPlaybackStateWithEngine()" in pause_body:
    raise SystemExit(
        "togglePlayPause must not immediately re-read engine state after pause(); "
        "async backends can still report .playing and overwrite the paused UI."
    )

play_body = method("playLoadedTrack")
require_order(play_body, "} else", "wantsPlaybackActive = true", "audioPlayer.resume()", "syncPlaybackStateWithEngine()")
if "isPlaying = true" in play_body:
    raise SystemExit(
        "togglePlayPause must not optimistically mark playback as playing after resume(); "
        "the engine can reject a resume while not actually paused/loaded, leaving the play button stale."
    )

active_start = source.index("private func setPlaybackActive")
active_end = source.index("private func syncPlaybackStateWithEngine", active_start)
active_body = source[active_start:active_end]

for expected in (
    "isPlaying = playing",
    "startStateSaveTimer()",
    "stopStateSaveTimer()",
    "updateNowPlayingInfo()",
):
    if expected not in active_body:
        raise SystemExit(f"setPlaybackActive must handle {expected}")

helper_start = source.index("private func syncPlaybackStateWithEngine()")
helper_end = source.index("private func startPlayback", helper_start)
helper_body = source[helper_start:helper_end]

for expected in (
    "case .playing:",
    "case .paused, .stopped, .ready:",
    "setPlaybackActive(wantsPlaybackActive)",
    "setPlaybackActive(false)",
):
    if expected not in helper_body:
        raise SystemExit(f"syncPlaybackStateWithEngine must handle {expected}")

start_start = source.index("func audioPlayerDidStartPlaying")
start_end = source.index("func audioPlayerStateChanged", start_start)
start_body = source[start_start:start_end]

if "self.audioPlayer.state == .playing" not in start_body:
    raise SystemExit("audioPlayerDidStartPlaying must re-check the current engine state before marking UI playing.")

if "self.wantsPlaybackActive" not in start_body:
    raise SystemExit("audioPlayerDidStartPlaying must ignore stale start callbacks after a pause intent.")

pending_index = start_body.index("if let pending = self.pendingNext")
pending_body = start_body[pending_index:start_body.index("} else", pending_index)]

if "guard self.wantsPlaybackActive" not in pending_body:
    raise SystemExit("audioPlayerDidStartPlaying must not promote gapless advances after a pause intent.")

if "entryId == self.currentEntryId" not in start_body:
    raise SystemExit("audioPlayerDidStartPlaying must ignore start callbacks for non-current entries.")

if "self.setPlaybackActive(true)" not in start_body:
    raise SystemExit("audioPlayerDidStartPlaying must update app playback state through setPlaybackActive.")

state_start = source.index("func audioPlayerStateChanged")
state_end = source.index("func audioPlayerDidFinishPlaying", state_start)
state_body = source[state_start:state_end]

if "let effectiveState = self.audioPlayer.state" not in state_body:
    raise SystemExit("PlaybackManager state callbacks must re-read the current engine state before updating UI.")

if "switch newState" in state_body:
    raise SystemExit("PlaybackManager state callbacks must not switch on potentially stale callback state.")

if "switch effectiveState" not in state_body:
    raise SystemExit("PlaybackManager state callbacks must switch on current effective engine state.")

playing_index = state_body.index("case .playing:")
playing_body = state_body[playing_index:state_body.index("case .paused:", playing_index)]

if "self.wantsPlaybackActive" not in playing_body:
    raise SystemExit("PlaybackManager must not let stale .playing callbacks override a pause intent.")

ready_index = state_body.index("case .ready:")
ready_body = state_body[ready_index:state_body.index("}", ready_index)]

if "self.setPlaybackActive(false)" not in ready_body:
    raise SystemExit("PlaybackManager must treat backend .ready as not playing in state callbacks.")

throttle_start = source.index("private func shouldAcceptPlayPauseToggle")
throttle_end = source.index("private func setPlaybackActive", throttle_start)
throttle_body = source[throttle_start:throttle_end]

for expected in (
    "Date().timeIntervalSinceReferenceDate",
    "playPauseToggleThrottleInterval",
    "lastPlayPauseToggleTime",
    "lastPlayPauseToggleTime = now",
):
    if expected not in throttle_body:
        raise SystemExit(f"shouldAcceptPlayPauseToggle must use {expected}")

print("Playback toggle state consistency checks passed")
PY
