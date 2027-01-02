#!/usr/bin/env bash
set -euo pipefail

script="scripts/installer.sh"
workflow=".github/workflows/release.yml"

if rg -n 'npm install --global create-dmg' "$workflow" >/dev/null; then
    printf 'release workflow must not install the incompatible npm create-dmg package; build-installer uses the Homebrew/create-dmg CLI syntax.\n' >&2
    exit 1
fi

if ! rg -n 'brew install create-dmg' "$workflow" >/dev/null; then
    printf 'release workflow must install the Homebrew create-dmg formula.\n' >&2
    exit 1
fi

if rg -n 'create-dmg "\$APP_NAME\.app"' "$script" >/dev/null; then
    printf 'build-installer must pass create-dmg an output .dmg path and source folder, not the app bundle as the output.\n' >&2
    exit 1
fi

if rg -n -- '--dmg-title' "$script" >/dev/null; then
    printf 'build-installer must not use unsupported create-dmg --dmg-title option.\n' >&2
    exit 1
fi

if ! rg -n 'INSTALLER_BACKGROUND="\$\{RABBIT_INSTALLER_BACKGROUND:-\$SCRIPT_DIR/\.\./Resources/dmg\.svg\}"' "$script" >/dev/null; then
    printf 'build-installer must default to the repository installer SVG background and allow an environment override.\n' >&2
    exit 1
fi

if ! rg -n 'cp "\$INSTALLER_BACKGROUND" "\$dmg_source/\.background/install\.svg"' "$script" >/dev/null; then
    printf 'build-installer must stage the SVG background inside the DMG source folder.\n' >&2
    exit 1
fi

if ! rg -n 'INSTALLER_DS_STORE="\$\{RABBIT_INSTALLER_DS_STORE:-\$SCRIPT_DIR/assets/installer\.DS_Store\}"' "$script" >/dev/null; then
    printf 'build-installer must default to the repository installer .DS_Store and allow an environment override.\n' >&2
    exit 1
fi

if ! rg -n -- '--add-file "\.DS_Store" "\$layout" 0 0 --skip-jenkins' "$script" >/dev/null; then
    printf 'build-installer must pass the fixed installer .DS_Store through create-dmg --add-file so create-dmg does not delete it from the source folder.\n' >&2
    exit 1
fi

if [ ! -f "scripts/assets/installer.DS_Store" ]; then
    printf 'repository must include scripts/assets/installer.DS_Store for deterministic DMG layout.\n' >&2
    exit 1
fi

if ! rg -n -- '--background "\$dmg_source/\.background/install\.svg"' "$script" >/dev/null; then
    printf 'build-installer must pass the staged SVG background to create-dmg.\n' >&2
    exit 1
fi

if ! rg -n -- '--window-size "\$DMG_WINDOW_WIDTH" "\$DMG_WINDOW_HEIGHT"' "$script" >/dev/null; then
    printf 'build-installer must set the create-dmg window size.\n' >&2
    exit 1
fi

if ! rg -n -- '--icon "\$APP_NAME\.app" "\$DMG_APP_ICON_X" "\$DMG_APP_ICON_Y"' "$script" >/dev/null; then
    printf 'build-installer must set the Rabbit app icon position.\n' >&2
    exit 1
fi

if ! rg -n -- '--app-drop-link "\$DMG_APPLICATIONS_ICON_X" "\$DMG_APPLICATIONS_ICON_Y"' "$script" >/dev/null; then
    printf 'build-installer must add an Applications drop link at the configured position.\n' >&2
    exit 1
fi

if ! rg -n -- '--skip-jenkins' "$script" >/dev/null; then
    printf 'build-installer must pass --skip-jenkins to create-dmg on CI to avoid Finder AppleScript hangs.\n' >&2
    exit 1
fi

if rg -n 'if \[ "\$\{CI:-false\}" = true \]; then' "$script" >/dev/null; then
    printf 'build-installer must not limit --skip-jenkins to CI; local and CI builds must use the fixed .DS_Store path.\n' >&2
    exit 1
fi

if ! rg -n 'create_dmg_with_layout "\$dmg_title" "\$dmg_path" "\$dmg_source" "\$layout"' "$script" >/dev/null; then
    printf 'build-installer must call create-dmg through the layout helper with output .dmg path and staged source folder.\n' >&2
    exit 1
fi

if ! rg -n 'create_dmg_bin="\$\(create_dmg_command\)"' "$script" >/dev/null; then
    printf 'build-installer must resolve create-dmg through the compatibility wrapper.\n' >&2
    exit 1
fi

if ! rg -n 'compatible_create_dmg_available' "$script" >/dev/null; then
    printf 'build-installer must verify the installed create-dmg command supports the Homebrew/create-dmg CLI before using layout arguments.\n' >&2
    exit 1
fi

if ! rg -n -- '--generate-ds-store' build.sh >/dev/null; then
    printf 'build-installer must expose an explicit --generate-ds-store maintainer mode.\n' >&2
    exit 1
fi

if ! rg -n 'generate_installer_ds_store\(\)' "$script" >/dev/null; then
    printf 'build-installer must implement a fixed .DS_Store regeneration helper.\n' >&2
    exit 1
fi

if ! rg -n 'stage_installer_ds_store "\$mounted_ds_store" "\$layout"' "$script" >/dev/null; then
    printf 'build-installer regeneration must remove temporary mount references from the generated Finder layout.\n' >&2
    exit 1
fi

if ! rg -n 'diskutil eject "\\\$\{DEV_NAME\}"' "$script" >/dev/null; then
    printf 'build-installer must patch deprecated create-dmg hdiutil detach calls to diskutil eject.\n' >&2
    exit 1
fi

if rg -n '^[[:space:]]+create-dmg ' "$script" | rg -v 'create-dmg --help' >/dev/null; then
    printf 'build-installer must not call create-dmg directly; use create_dmg_command instead.\n' >&2
    exit 1
fi

# Check the actual Finder records, not just the create-dmg command line.
unset RABBIT_INSTALLER_BACKGROUND RABBIT_INSTALLER_DS_STORE
source "$script"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT
app="$BUILD_DIR/Rabbit.app"
mkdir -p "$app/Contents"
touch "$app/Contents/fixture"
prepare_dmg_source "$app" "$BUILD_DIR/source"
cmp "$INSTALLER_BACKGROUND" "$BUILD_DIR/source/.background/install.svg"
[ ! -e "$BUILD_DIR/source/Applications" ]

for title in 'Rabbit 3.2.1 Local' 'Rabbit 65534.65534.65534 Local' 'Rabbit 4.0.12' 'Rabbit-Intel' 'Rabbit-AppleSilicon Local'; do
    stage_installer_ds_store "$INSTALLER_DS_STORE" "$BUILD_DIR/layout" "$title"
    python3 - "$BUILD_DIR/layout" "$title" <<'PY'
from pathlib import Path
import plistlib
import struct
import sys

data = Path(sys.argv[1]).read_bytes()
title = sys.argv[2]

def number(offset):
    return struct.unpack_from(">I", data, offset)[0]

def block(index):
    return 4 + (number(4 + number(8) + 8 + 4 * index) & ~31)

header = block(number(data.index(b"\x04DSDB") + 5))
root = block(number(header))
assert struct.unpack_from(">3I", data, header + 4) == (0, 5, 1), "invalid Finder tree depth or counts"
assert struct.unpack_from(">II", data, root) == (0, 5)
leaf = data[root + 8:root + number(header + 16)]

def blob(name, key):
    marker = name.encode("utf-16be") + key + b"blob"
    start = leaf.index(marker) + len(marker)
    size, = struct.unpack_from(">I", leaf, start)
    return leaf[start + 4:start + 4 + size]

assert plistlib.loads(blob(".", b"bwsp"))["WindowBounds"].endswith("{660, 400}}")
icons = plistlib.loads(blob(".", b"icvp"))
assert (icons["iconSize"], icons["arrangeBy"], icons["backgroundType"]) == (128, "none", 2)
assert struct.unpack_from(">II", blob("Rabbit.app", b"Iloc")) == (165, 180)
assert struct.unpack_from(">II", blob("Applications", b"Iloc")) == (495, 180)
alias = icons["backgroundImageAlias"]
assert struct.unpack_from(">H", alias, 4)[0] == len(alias)
assert title.encode("utf-16be") in alias and b"/Volumes/" + title.encode() in alias
assert b"/.background/install.svg" in alias and b"Rabbit Layout" not in alias
assert b"pBBkblob" not in data and b"pBB0blob" not in data
# Reproduce the original failure: a single leaf incorrectly marked as a branch.
bad = bytearray(data)
struct.pack_into(">I", bad, header + 4, 1)
Path(sys.argv[1] + ".bad").write_bytes(bad)
PY
done

if stage_installer_ds_store "$BUILD_DIR/layout.bad" "$BUILD_DIR/invalid" "$title" 2>/dev/null ||
    INSTALLER_BACKGROUND="$BUILD_DIR/missing" prepare_dmg_source "$app" "$BUILD_DIR/source" 2>/dev/null; then
    printf 'A damaged Finder layout or missing background must fail packaging.\n' >&2
    exit 1
fi

# Run the same conditional path as create_installer, with no Apple service
# calls or archives. A failed command must stop all later notarization steps.
(
    ditto() {
        calls="${calls} archive"
        : > "${!#}"
        [ "$failure" != archive ]
    }
    xcrun() {
        calls="$calls $2"
        case "$2" in
            submit) [ "$3" = "$expected_submission" ] || exit 1 ;;
            staple|validate) [ "$3" = "$expected_target" ] || exit 1 ;;
            *) exit 1 ;;
        esac
        [ "$failure" != "$2" ]
    }
    for type in app dmg; do
        expected_target="$BUILD_DIR/Mock Rabbit.$type"
        expected_submission="$expected_target"
        prefix=""
        if [ "$type" = app ]; then
            expected_submission="$expected_target.zip"
            prefix=" archive"
        fi
        for failure in archive submit staple validate none; do
            if [ "$type" = dmg ] && [ "$failure" = archive ]; then continue; fi
            calls=""
            if notarize "$expected_target" "$type" > /dev/null 2>&1; then
                [ "$failure" = none ] || exit 1
            else
                [ "$failure" != none ] || exit 1
            fi
            case "$failure" in
                archive) expected="$prefix" ;;
                submit) expected="$prefix submit" ;;
                staple) expected="$prefix submit staple" ;;
                *) expected="$prefix submit staple validate" ;;
            esac
            [ "$calls" = "$expected" ] && [ ! -e "$expected_target.zip" ] || exit 1
        done
    done
)

# Optional macOS smoke test with an empty fixture app. No Xcode build or Finder UI.
if [ "${1:-}" = --integration ]; then
    VERSION=3.2.1
    if compatible_create_dmg_available; then
        create_installer_image "$app" "$BUILD_DIR/primary.dmg" Universal " Local"
    fi
    compatible_create_dmg_available() { return 1; }
    create_installer_image "$app" "$BUILD_DIR/fallback.dmg" AppleSilicon " Local"
    if verify_installer_image "$BUILD_DIR/fallback.dmg" "Rabbit-AppleSilicon Local" "$BUILD_DIR/layout.bad" 2>/dev/null; then
        printf 'Verification accepted an unexpected layout in the disk image.\n' >&2
        exit 1
    fi
fi

printf 'Installer argument and Finder layout checks passed\n'
