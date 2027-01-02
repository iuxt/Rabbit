#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
fixture="$tmpdir/project with spaces"
mkdir -p "$fixture"/{scripts,Rabbit.xcodeproj,Utilities,website} "$tmpdir/bin" "$tmpdir/Applications"
cp "$repo_root/build.sh" "$fixture/build.sh"
cp "$repo_root/scripts/version.py" "$fixture/scripts/"
printf '1.2.3\n' > "$fixture/VERSION"
printf 'MARKETING_VERSION = 1.2.3;\nMARKETING_VERSION = 1.2.3;\n' > "$fixture/Rabbit.xcodeproj/project.pbxproj"
printf 'static let appVersion = "1.2.3"\n' > "$fixture/Utilities/Constants.swift"
printf "[params]\nversion = '1.2.3'\n" > "$fixture/website/hugo.toml"
export MOCK_ARGS="$tmpdir/build-args"
export MOCK_EVENTS="$tmpdir/app-events"
export MOCK_RUNNING="$tmpdir/app-running"
export MOCK_QUIT_DELAY="$tmpdir/quit-delay"
export PATH="$tmpdir/bin:$PATH"
unset MACOS_SIGN_IDENTITY
export MOCK_IDENTITIES="$tmpdir/identities"
export MOCK_CODESIGN="$tmpdir/codesign"
first_hash="$(printf '%040X' 1)"
second_hash="$(printf '%040X' 2)"
printf '  1) %s "Apple Development: First User"\n' "$first_hash" > "$MOCK_IDENTITIES"

cat > "$tmpdir/bin/security" <<'SH'
#!/bin/bash
[ "$*" = 'find-identity -v -p codesigning' ] || exit 58
cat "$MOCK_IDENTITIES"
SH

cat > "$tmpdir/bin/codesign" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >> "$MOCK_CODESIGN"
case "$1" in
    --verify) [ "${MOCK_VERIFY_FAIL:-false}" = false ] ;;
    -dv) printf 'Identifier=iuxt.Rabbit\n' >&2 ;;
    -dr)
        if [ "${MOCK_HASH_DR:-false}" = true ] || [ "${MACOS_SIGN_IDENTITY:-}" = - ]; then
            printf '# designated => cdhash H"1234"\n'
        else
            printf 'designated => identifier "iuxt.Rabbit" and anchor apple generic\n'
        fi ;;
    --force) [ "${MOCK_SIGN_FAIL:-false}" = false ] ;;
    *) exit 59 ;;
esac
SH

cat > "$tmpdir/bin/xcodebuild" <<'SH'
#!/bin/bash
set -euo pipefail
printf '%s\n' "$@" > "$MOCK_ARGS"
if [ "${MOCK_BUILD_FAIL:-false}" = true ]; then exit 42; fi
derived_data=""
while [ "$#" -gt 0 ]; do
    if [ "$1" = -derivedDataPath ]; then derived_data="$2"; shift; fi
    shift
done
app="$derived_data/Build/Products/Release/Rabbit.app"
mkdir -p "$app/Contents/MacOS"
sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/Current"
mkdir -p "$sparkle"/XPCServices/{Downloader,Installer}.xpc "$sparkle/Updater.app"
touch "$sparkle/Autoupdate"
printf '#!/bin/bash\nexit 0\n' > "$app/Contents/MacOS/Rabbit"
chmod +x "$app/Contents/MacOS/Rabbit"
printf 'new version\n' > "$app/version"
/usr/bin/xattr -w com.apple.quarantine 0081 "$app"
/usr/bin/xattr -w com.apple.quarantine 0081 "$app/Contents/MacOS/Rabbit"
/usr/bin/xattr -w org.Rabbit.test keep "$app"
# An incremental Xcode build can update resources without touching the bundle.
touch -t 202001010000 "$app"
SH

cat > "$tmpdir/bin/ditto" <<'SH'
#!/bin/bash
if [ "${MOCK_COPY_FAIL:-false}" = true ] && [[ "$2" == */.Rabbit-install.*/* ]]; then exit 43; fi
/bin/cp -pR "$1" "$2"
SH

cat > "$tmpdir/bin/mv" <<'SH'
#!/bin/bash
if [[ "$1" == */previous.app ]] && [ "${MOCK_RESTORE_FAIL:-false}" = true ]; then exit 46; fi
if [[ "$2" == */previous.app ]]; then
    [ ! -f "$MOCK_RUNNING" ] || exit 47
    printf 'backup\n' >> "$MOCK_EVENTS"
fi
if [[ "$1" == */.Rabbit-install.*/Rabbit.app ]]; then
    [ ! -f "$MOCK_RUNNING" ] || exit 47
    printf 'replace\n' >> "$MOCK_EVENTS"
    if [ "${MOCK_REPLACE_FAIL:-false}" = true ]; then exit 44; fi
fi
/bin/mv "$@"
SH

# A private stage is visible only through the simulated sudo command.
# Ordinary shell tests on its reported path must not see previous.app.
cat > "$tmpdir/bin/sudo" <<'SH'
#!/bin/bash
case "$1" in
    -v) exit 0 ;;
    mktemp)
        shift
        visible="$(mktemp "$@")" || exit 1
        /bin/mv "$visible" "$visible.private" || exit 1
        printf '%s\n' "$visible"
        exit 0 ;;
esac
args=()
for arg in "$@"; do
    case "$arg" in
        */.Rabbit-install.*/*) arg="${arg%/*}.private/${arg##*/}" ;;
        */.Rabbit-install.*) arg="$arg.private" ;;
    esac
    args+=("$arg")
done
"${args[@]}"
SH

cat > "$tmpdir/bin/pgrep" <<'SH'
#!/bin/bash
[ "$1" = -x ] && [ "$2" = Rabbit ] || exit 48
if [ -f "$MOCK_QUIT_DELAY" ]; then
    remaining=$(cat "$MOCK_QUIT_DELAY")
    if [ "$remaining" -eq 0 ]; then
        rm -f "$MOCK_RUNNING" "$MOCK_QUIT_DELAY"
        printf 'stopped\n' >> "$MOCK_EVENTS"
    else
        printf '%s\n' "$((remaining - 1))" > "$MOCK_QUIT_DELAY"
    fi
fi
[ -f "$MOCK_RUNNING" ]
SH

cat > "$tmpdir/bin/osascript" <<'SH'
#!/bin/bash
[[ "${!#}" == "$MOCK_INSTALL_TARGET" ]] || exit 48
printf 'quit\n' >> "$MOCK_EVENTS"
if [ "${MOCK_QUIT_FAIL:-false}" = true ]; then exit 49; fi
if [ "${MOCK_QUIT_STUCK:-false}" = true ]; then exit 0; fi
if [ "${MOCK_DELAY_QUIT:-false}" = true ]; then
    printf '2\n' > "$MOCK_QUIT_DELAY"
else
    rm -f "$MOCK_RUNNING"
fi
SH

cat > "$tmpdir/bin/xattr" <<'SH'
#!/bin/bash
[ "$1" = -rsd ] && [ "$2" = com.apple.quarantine ] || exit 53
[ "$(cat "$3/version")" = 'new version' ] || exit 54
printf 'quarantine\n' >> "$MOCK_EVENTS"
if [ "${MOCK_XATTR_FAIL:-false}" = true ]; then exit 55; fi
/usr/bin/xattr "$@"
SH

cat > "$tmpdir/bin/open" <<'SH'
#!/bin/bash
printf 'launch\n' >> "$MOCK_EVENTS"
[ ! -f "$MOCK_RUNNING" ] || exit 50
[ "$(cat "$1/version")" = 'new version' ] || exit 51
if /usr/bin/xattr -p com.apple.quarantine "$1" >/dev/null 2>&1 ||
    /usr/bin/xattr -p com.apple.quarantine "$1/Contents/MacOS/Rabbit" >/dev/null 2>&1; then
    exit 56
fi
[ "$(/usr/bin/xattr -p org.Rabbit.test "$1")" = keep ] || exit 57
if [ "${MOCK_LAUNCH_FAIL:-false}" = true ]; then exit 52; fi
SH

# Exercise the quit timeout without spending thirty seconds in the test.
printf '#!/bin/bash\nexit 0\n' > "$tmpdir/bin/sleep"

for tool in create-dmg hdiutil diskutil; do
    printf '#!/bin/bash\nprintf "Unexpected DMG tool call\\n" >&2\nexit 45\n' > "$tmpdir/bin/$tool"
done
chmod +x "$tmpdir/bin/"*

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
target="$tmpdir/Applications/Rabbit.app"
export MOCK_INSTALL_TARGET="$target"
run_build() {
    : > "$MOCK_EVENTS"
    : > "$MOCK_CODESIGN"
    # Call from outside the repository, with spaces in both project and install paths.
    (cd "$tmpdir" && /bin/bash "$fixture/build.sh" --install-dir "$tmpdir/Applications" "$@") > "$tmpdir/output" 2>&1
}
seed_old_app() {
    rm -rf "$target"
    mkdir -p "$target"
    printf 'old version\n' > "$target/version"
    touch "$target/obsolete-file"
    touch "$MOCK_RUNNING"
}
assert_old_app() {
    [ "$(cat "$target/version")" = 'old version' ] || fail "Previous app was lost"
    [ -f "$target/obsolete-file" ] || fail "Previous app was modified"
}
assert_no_staging() {
    [ -z "$(find "$tmpdir/Applications" -name '.Rabbit-install.*' -print)" ] || fail "Install staging was not cleaned up"
}

# Fail at Xcode before the default invocation can touch the real /Applications.
if (cd "$tmpdir" && MOCK_BUILD_FAIL=true /bin/bash "$fixture/build.sh") > "$tmpdir/output" 2>&1; then
    fail "Default build returned success after an Xcode failure"
fi
rg -F "$fixture/build/local-" "$MOCK_ARGS" >/dev/null || fail "Default must use the local install build"

seed_old_app
run_build
[ "$(cat "$target/version")" = 'new version' ] || fail "New app was not installed"
[ ! "$target" -ot "$target/version" ] || fail "Installed app retained a stale bundle timestamp"
[ ! -f "$target/obsolete-file" ] || fail "Replacement retained files from the old app"
rg -Fx "ARCHS=$(uname -m)" "$MOCK_ARGS" >/dev/null || fail "Default architecture must match this Mac"
rg -Fx 'MARKETING_VERSION=1.2.3' "$MOCK_ARGS" >/dev/null || fail "App version must come from VERSION"
rg -Fx "CODE_SIGN_IDENTITY=$first_hash" "$MOCK_ARGS" >/dev/null || fail "Single development identity was not selected"
for args in '--verify --deep --strict --verbose=2' '-dv --verbose=4' '-dr -'; do
    rg -F -- "$args " "$MOCK_CODESIGN" >/dev/null || fail "Missing codesign $args"
done
signed="$(grep '^--force ' "$MOCK_CODESIGN" | sed 's|.*/||')"
[ "$signed" = $'Downloader.xpc\nInstaller.xpc\nAutoupdate\nUpdater.app\nSparkle.framework\nRabbit.app' ] ||
    fail "Sparkle helpers must be signed before their framework and the app"
if rg '^--force .*--deep' "$MOCK_CODESIGN" >/dev/null; then fail "Recursive signing is not allowed"; fi
assert_no_staging
[ "$(cat "$MOCK_EVENTS")" = $'quit\nbackup\nreplace\nquarantine\nlaunch' ] || fail "Expected quit → replace → clear quarantine → launch order"

seed_old_app
printf '  2) %s "Apple Development: Second User"\n' "$second_hash" >> "$MOCK_IDENTITIES"
if run_build; then fail "Ambiguous identity was accepted"; fi
rg -F MACOS_SIGN_IDENTITY "$tmpdir/output" >/dev/null || fail "Missing identity selection hint"
MACOS_SIGN_IDENTITY="Apple Development: Second User" run_build --no-install
rg -Fx "CODE_SIGN_IDENTITY=$second_hash" "$MOCK_ARGS" >/dev/null || fail "Explicit name was ignored"
rg -F -- '--verify -R=identifier "iuxt.Rabbit" and anchor apple generic' "$MOCK_CODESIGN" >/dev/null ||
    fail "Rebuild did not test the prior app's designated requirement"
MACOS_SIGN_IDENTITY="$first_hash" run_build --no-install
rg -Fx "CODE_SIGN_IDENTITY=$first_hash" "$MOCK_ARGS" >/dev/null || fail "Explicit hash was ignored"
if MACOS_SIGN_IDENTITY=unknown run_build; then fail "Unknown signing identity was accepted"; fi
printf '  1) %s "Developer ID Application: Other User"\n' "$second_hash" > "$MOCK_IDENTITIES"
if run_build; then fail "Missing development identity was accepted"; fi
rg -F 'No valid Apple Development' "$tmpdir/output" >/dev/null || fail "Missing certificate error"
MACOS_SIGN_IDENTITY=- run_build --no-install
rg -Fx 'CODE_SIGN_IDENTITY=-' "$MOCK_ARGS" >/dev/null || fail "Explicit Ad Hoc signing was ignored"
rg -Fx 'RUNTIME_EXCEPTION_DISABLE_LIBRARY_VALIDATION=YES' "$MOCK_ARGS" >/dev/null ||
    fail "Ad-hoc builds must be able to load the embedded audio frameworks without a Team ID"
printf '  2) %s "Apple Development: First User"\n' "$first_hash" >> "$MOCK_IDENTITIES"
if MOCK_SIGN_FAIL=true run_build; then fail "Failed signing was ignored"; fi
if MOCK_VERIFY_FAIL=true run_build; then fail "Failed signature verification was ignored"; fi
if MOCK_HASH_DR=true run_build; then fail "Development build accepted a cdhash-only DR"; fi
assert_old_app
[ -f "$MOCK_RUNNING" ] && [ ! -s "$MOCK_EVENTS" ] || fail "Signing failure affected the running app"

MOCK_DELAY_QUIT=true run_build
[ "$(cat "$MOCK_EVENTS")" = $'quit\nstopped\nbackup\nreplace\nquarantine\nlaunch' ] || fail "Replacement did not wait for shutdown"
assert_no_staging

rm -rf "$target"
run_build --universal --version 1.2.3
[ -x "$target/Contents/MacOS/Rabbit" ] || fail "First installation failed"
rg -Fx 'ARCHS=x86_64 arm64' "$MOCK_ARGS" >/dev/null || fail "Universal architectures missing"
assert_no_staging
[ "$(cat "$MOCK_EVENTS")" = $'replace\nquarantine\nlaunch' ] || fail "First installation must clear quarantine and launch without requesting quit"

if run_build --version 2.0.0; then fail "A version different from VERSION was accepted"; fi
[ ! -s "$MOCK_EVENTS" ] || fail "Mismatched version changed the running app"

seed_old_app
run_build --no-install --intel-only
assert_old_app
[ -f "$MOCK_RUNNING" ] && [ ! -s "$MOCK_EVENTS" ] || fail "Build-only mode changed the running app"
rg -Fx 'ARCHS=x86_64' "$MOCK_ARGS" >/dev/null || fail "Intel architecture missing"
run_build --no-install --arm-only
assert_old_app
rg -Fx 'ARCHS=arm64' "$MOCK_ARGS" >/dev/null || fail "Apple Silicon architecture missing"

if MOCK_BUILD_FAIL=true run_build; then fail "Build failure returned success"; fi
assert_old_app
[ ! -s "$MOCK_EVENTS" ] || fail "Build failure quit or launched the app"
if MOCK_COPY_FAIL=true run_build; then fail "Install copy failure returned success"; fi
assert_old_app
assert_no_staging
[ ! -s "$MOCK_EVENTS" ] || fail "Copy failure quit or launched the app"
if MOCK_REPLACE_FAIL=true run_build; then fail "Install replacement failure returned success"; fi
assert_old_app
assert_no_staging
if rg -Fx 'launch' "$MOCK_EVENTS" >/dev/null; then fail "Failed replacement launched the app"; fi

seed_old_app
if MOCK_XATTR_FAIL=true run_build; then fail "Quarantine removal failure returned success"; fi
assert_old_app
assert_no_staging
if rg -Fx 'launch' "$MOCK_EVENTS" >/dev/null; then fail "The app launched after quarantine removal failed"; fi

# Simulate a protected destination without requiring root, including on CI
# runners that have write access to every fixture directory.
sed 's/^USE_SUDO=false$/USE_SUDO=true/' "$repo_root/build.sh" > "$fixture/build.sh"
for failure in MOCK_COPY_FAIL MOCK_REPLACE_FAIL MOCK_XATTR_FAIL; do
    seed_old_app
    export "$failure=true"
    if run_build; then fail "Privileged $failure returned success"; fi
    unset "$failure"
    assert_old_app
    assert_no_staging
done
seed_old_app
if MOCK_XATTR_FAIL=true MOCK_RESTORE_FAIL=true run_build; then fail "Restore failure returned success"; fi
backup=("$tmpdir/Applications"/.Rabbit-install.*/previous.app)
[ "$(cat "${backup[0]}/version")" = 'old version' ] || fail "Restore failure destroyed the only old app"
rm -rf "${backup[0]%/previous.app}"
cp "$repo_root/build.sh" "$fixture/build.sh"

seed_old_app
if MOCK_QUIT_FAIL=true run_build; then fail "Quit failure returned success"; fi
assert_old_app
assert_no_staging
[ "$(cat "$MOCK_EVENTS")" = quit ] || fail "Quit failure must prevent replacement and launch"
if MOCK_QUIT_STUCK=true run_build; then fail "Quit timeout returned success"; fi
assert_old_app
assert_no_staging
[ "$(cat "$MOCK_EVENTS")" = quit ] || fail "Quit timeout must prevent replacement and launch"

if MOCK_LAUNCH_FAIL=true run_build; then fail "Launch failure returned success"; fi
[ "$(cat "$target/version")" = 'new version' ] || fail "Launch failure must preserve the installed new app"
assert_no_staging

rm -rf "$target"
mkdir "$tmpdir/linked-app"
ln -s "$tmpdir/linked-app" "$target"
if run_build; then fail "Symlink destination was accepted"; fi
[ -L "$target" ] || fail "Symlink destination was modified"

for option in --version --install-dir --unknown; do
    if /bin/bash "$fixture/build.sh" "$option" > "$tmpdir/output" 2>&1; then
        fail "Invalid argument was accepted: $option"
    fi
done
[ -z "$(find "$fixture/build" -name '*.dmg' -print)" ] || fail "Local build created a DMG"
printf 'Local build and install checks passed\n'
