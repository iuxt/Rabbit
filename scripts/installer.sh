# Internal DMG packaging support for the root build.sh entry point.

# Configuration
APP_NAME="Rabbit"
SCHEME="Rabbit"
CONFIGURATION="Release"
PROJECT="Rabbit.xcodeproj"
NOTARY_PROFILE="Rabbit"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALLER_BACKGROUND="${RABBIT_INSTALLER_BACKGROUND:-$SCRIPT_DIR/../Resources/dmg.svg}"
INSTALLER_DS_STORE="${RABBIT_INSTALLER_DS_STORE:-$SCRIPT_DIR/assets/installer.DS_Store}"
CXX_EXPERIMENTAL_FLAGS='$(inherited) -D_LIBCPP_ENABLE_EXPERIMENTAL'
DMG_WINDOW_WIDTH=660
DMG_WINDOW_HEIGHT=400
DMG_ICON_SIZE=128
DMG_APP_ICON_X=165
DMG_APP_ICON_Y=180
DMG_APPLICATIONS_ICON_X=495
DMG_APPLICATIONS_ICON_Y=180

# Read from environment variables
TEAM_ID="${RABBIT_TEAM_ID:-}"
DEVELOPER_ID="${RABBIT_DEVELOPER_ID:-}"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Logging functions
log() { echo -e "✅ $1"; }
error() { echo -e "❌ $1" >&2; }
warning() { echo -e "⚠️  $1"; }
info() { echo -e "ℹ️  $1"; }

stage_installer_ds_store() {
    local template="$1" output="$2" dmg_title="$3"
    python3 "$SCRIPT_DIR/installer_layout.py" "$template" "$output" "$dmg_title" "$APP_NAME.app" \
        "$DMG_WINDOW_WIDTH" "$DMG_WINDOW_HEIGHT" "$DMG_ICON_SIZE" \
        "$DMG_APP_ICON_X" "$DMG_APP_ICON_Y" "$DMG_APPLICATIONS_ICON_X" "$DMG_APPLICATIONS_ICON_Y"
}

prepare_dmg_source() {
    local app_source="$1"
    local dmg_source="$2"

    if [ ! -s "$INSTALLER_BACKGROUND" ]; then
        error "Missing installer background at $INSTALLER_BACKGROUND"
        return 1
    fi
    rm -rf "$dmg_source" || return 1
    mkdir -p "$dmg_source/.background" || return 1
    ditto "$app_source" "$dmg_source/$APP_NAME.app" || return 1
    cp "$INSTALLER_BACKGROUND" "$dmg_source/.background/install.svg"
}

create_dmg_with_layout() {
    local dmg_title="$1"
    local dmg_path="$2"
    local dmg_source="$3"
    local layout="${4:-}"
    local create_dmg_bin
    create_dmg_bin="$(create_dmg_command)" || return 1

    local args=(
        --volname "$dmg_title"
        --hdiutil-quiet
        --no-internet-enable
        --window-size "$DMG_WINDOW_WIDTH" "$DMG_WINDOW_HEIGHT"
        --icon-size "$DMG_ICON_SIZE"
        --icon "$APP_NAME.app" "$DMG_APP_ICON_X" "$DMG_APP_ICON_Y"
        --app-drop-link "$DMG_APPLICATIONS_ICON_X" "$DMG_APPLICATIONS_ICON_Y"
        --background "$dmg_source/.background/install.svg"
    )

    # create-dmg removes .DS_Store from its source folder. Add the prepared
    # copy after mounting. Only --generate-ds-store uses Finder AppleScript.
    if [ -n "$layout" ]; then
        args+=(--add-file ".DS_Store" "$layout" 0 0 --skip-jenkins)
    fi

    "$create_dmg_bin" "${args[@]}" "$dmg_path" "$dmg_source"
}

verify_installer_image() (
    local dmg_path="$1" dmg_title="$2" layout="$3"
    local mount_dir
    mount_dir="$(mktemp -d "${TMPDIR:-/tmp}/rabbit-verify.XXXXXX")" || return 1
    hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount_dir" "$dmg_path" || {
        rmdir "$mount_dir"
        return 1
    }
    trap 'diskutil eject "$mount_dir" >/dev/null || exit 1; rmdir "$mount_dir" 2>/dev/null || true' EXIT

    if [ "$(diskutil info -plist "$mount_dir" | plutil -extract VolumeName raw -)" != "$dmg_title" ] ||
        ! cmp -s "$layout" "$mount_dir/.DS_Store" ||
        ! cmp -s "$INSTALLER_BACKGROUND" "$mount_dir/.background/install.svg" ||
        [ ! -d "$mount_dir/$APP_NAME.app" ] ||
        [ "$(readlink "$mount_dir/Applications")" != /Applications ]; then
        error "Installer layout verification failed for $dmg_path"
        return 1
    fi
    if [ "${DEVELOPMENT_SIGNED:-false}" = true ]; then
        codesign --verify --deep --strict -R="certificate leaf = H\"$SIGN_IDENTITY\"" "$mount_dir/$APP_NAME.app" || return 1
    fi
)

create_installer_image() {
    local app_source="$1" dmg_path="$2" suffix="$3" label="${4:-}"
    local dmg_title="$APP_NAME $VERSION$label"
    local dmg_source="$BUILD_DIR/dmg-source-$suffix"
    local layout="$BUILD_DIR/$suffix.DS_Store"
    [ "$suffix" = Universal ] || dmg_title="$APP_NAME-$suffix$label"

    stage_installer_ds_store "$INSTALLER_DS_STORE" "$layout" "$dmg_title" || return 1
    prepare_dmg_source "$app_source" "$dmg_source" || return 1
    if compatible_create_dmg_available; then
        create_dmg_with_layout "$dmg_title" "$dmg_path" "$dmg_source" "$layout" || return 1
    else
        # diskutil skips .DS_Store when importing a folder. Preserve it in
        # an HFS+ image first, then compress that image in place.
        ln -s /Applications "$dmg_source/Applications" || return 1
        cp "$layout" "$dmg_source/.DS_Store" || return 1
        hdiutil makehybrid -quiet -hfs -hfs-volume-name "$dmg_title" \
            -hfs-openfolder "$dmg_source" -o "$dmg_path" "$dmg_source" || return 1
        if diskutil image --help >/dev/null 2>&1; then
            diskutil image create from --format UDZO "$dmg_path" "$dmg_path" || return 1
        else
            # Older macOS versions only provide image conversion in hdiutil.
            mv "$dmg_path" "$dmg_source.raw.dmg" || return 1
            hdiutil convert -quiet -format UDZO "$dmg_source.raw.dmg" -o "$dmg_path" || return 1
            rm -f "$dmg_source.raw.dmg"
        fi
    fi
    verify_installer_image "$dmg_path" "$dmg_title" "$layout" || return 1
    log "Verified Finder layout and background for $dmg_title"
    rm -rf "$dmg_source"
}

generate_installer_ds_store() {
    local app_source="$1"
    local suffix="$2"
    local dmg_source="$BUILD_DIR/dmg-source-$suffix-ds-store"
    local dmg_path="$BUILD_DIR/${APP_NAME}-${suffix}-ds-store-layout.dmg"
    local mount_dir=""
    local mounted_ds_store=""

    if ! compatible_create_dmg_available; then
        error "Cannot generate installer .DS_Store because compatible create-dmg is not installed"
        return 1
    fi

    if [ ! -d "$app_source" ]; then
        error "Cannot generate installer .DS_Store because $app_source does not exist"
        return 1
    fi

    rm -f "$dmg_path"
    prepare_dmg_source "$app_source" "$dmg_source" || return 1

    create_dmg_with_layout "$APP_NAME Layout" "$dmg_path" "$dmg_source" || {
        rm -rf "$dmg_source"
        error "create-dmg failed while generating installer .DS_Store"
        return 1
    }
    rm -rf "$dmg_source"

    mount_dir="$(mktemp -d "${TMPDIR:-/tmp}/rabbit-ds-store.XXXXXX")"
    hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$mount_dir" "$dmg_path" || {
        rmdir "$mount_dir"
        error "Failed to mount generated layout DMG"
        return 1
    }

    mounted_ds_store="$mount_dir/.DS_Store"
    local layout="$BUILD_DIR/$suffix.DS_Store" status=0
    stage_installer_ds_store "$mounted_ds_store" "$layout" "$APP_NAME Layout" || status=$?
    diskutil eject "$mount_dir" >/dev/null || return 1
    rmdir "$mount_dir" 2>/dev/null || true
    rm -f "$dmg_path"
    [ "$status" = 0 ] || return "$status"
    mkdir -p "$(dirname "$INSTALLER_DS_STORE")" || return 1
    cp "$layout" "$INSTALLER_DS_STORE" || return 1
    log "Installer .DS_Store regenerated at $INSTALLER_DS_STORE"
}

compatible_create_dmg_available() {
    command -v create-dmg >/dev/null 2>&1 || return 1
    create-dmg --help 2>&1 | grep -q -- '--window-size <width> <height>'
}

create_dmg_command() {
    local original
    original="$(command -v create-dmg)"

    if ! diskutil image --help >/dev/null 2>&1 || ! grep -q 'hdiutil_retry detach "${DEV_NAME}"' "$original"; then
        printf '%s\n' "$original"
        return 0
    fi

    local wrapper_dir="${BUILD_DIR:-${TMPDIR:-/tmp}/rabbit-build}/create-dmg-diskutil-eject"
    local original_dir
    original_dir="$(cd "$(dirname "$original")" && pwd)"
    local prefix_dir
    prefix_dir="$(dirname "$original_dir")"

    rm -rf "$wrapper_dir"
    mkdir -p "$wrapper_dir"
    cp "$original" "$wrapper_dir/create-dmg"
    touch "$wrapper_dir/.this-is-the-create-dmg-repo"

    local support_source=""
    if [ -d "$original_dir/support" ]; then
        support_source="$original_dir/support"
    elif [ -d "$prefix_dir/share/create-dmg/support" ]; then
        support_source="$prefix_dir/share/create-dmg/support"
    fi

    if [ -n "$support_source" ]; then
        cp -R "$support_source" "$wrapper_dir/support"
        # Both older /Volumes templates and newer mountDir templates need the
        # actual Finder disk path and the case-sensitive .DS_Store filename.
        perl -0pi -e 's#^([ \t]*)set dsStore to [^\r\n]*#$1set dsStore to quoted form of ((POSIX path of (it as alias)) & ".DS_Store")#mg' "$wrapper_dir/support/template.applescript"
    fi

    perl -0pi -e '
        s/hdiutil resize -limits "\$\{DMG_TEMP_NAME\}"/hdiutil resize -limits "\${DMG_TEMP_NAME}" 2>\/dev\/null/g;
        s/hdiutil resize \$\{HDIUTIL_VERBOSITY\} -size \$\{DISK_IMAGE_SIZE\}m "\$\{DMG_TEMP_NAME\}"/diskutil image resize --size \${DISK_IMAGE_SIZE}m "\${DMG_TEMP_NAME}"/g;
        s/DEV_NAME=\$\(hdiutil attach -mountrandom \$\{MOUNT_RANDOM_PATH\} -readwrite -noverify -noautoopen -nobrowse "\$\{DMG_TEMP_NAME\}"/MOUNT_DIR="\${TMPDIR:-\/tmp}\/dmg.\${RANDOM}.\$\$"\nmkdir -p "\${MOUNT_DIR}"\nDEV_NAME=\$\(diskutil image attach --mountPoint "\${MOUNT_DIR}" --nobrowse "\${DMG_TEMP_NAME}"/g;
        s/hdiutil_retry detach "\$\{DEV_NAME\}"/diskutil eject "\${DEV_NAME}"/g;
    ' "$wrapper_dir/create-dmg"
    chmod +x "$wrapper_dir/create-dmg"
    printf '%s\n' "$wrapper_dir/create-dmg"
}

# Check required tools
check_requirements() {
    local missing_tools=()
    
    # Check for Xcode
    if ! command -v xcodebuild >/dev/null 2>&1; then
        missing_tools+=("xcodebuild (Install Xcode from App Store)")
    fi
    
    if ! command -v codesign >/dev/null 2>&1; then
        missing_tools+=("codesign (Install Xcode Command Line Tools)")
    fi

    if ! command -v hdiutil >/dev/null 2>&1; then
        missing_tools+=("hdiutil (Install macOS)")
    fi

    if ! command -v diskutil >/dev/null 2>&1; then
        missing_tools+=("diskutil (Install macOS)")
    fi
    
    # Check for notarytool (if not bypassing)
    if [ "$BYPASS_NOTARY" = false ] && ! command -v xcrun >/dev/null 2>&1; then
        missing_tools+=("xcrun (Install Xcode Command Line Tools)")
    fi
    
    # Check optional tools
    # xcpretty only matters for the signed/notarized path (run_build); local
    # builds never invoke it, so don't warn about its absence there.
    if [ "$LOCAL_PACKAGE" = false ] && ! command -v xcpretty >/dev/null 2>&1; then
        warning "xcpretty not found - install with: gem install xcpretty"
        warning "Build output will be verbose without xcpretty"
    fi
    
    if ! command -v create-dmg >/dev/null 2>&1; then
        warning "create-dmg not found - install with: brew install create-dmg"
        warning "Using fallback DMG creation method"
    elif ! compatible_create_dmg_available; then
        warning "Installed create-dmg command does not support the Homebrew/create-dmg layout arguments"
        warning "Using fallback DMG creation method"
    fi
    
    # Exit if required tools are missing
    if [ ${#missing_tools[@]} -gt 0 ]; then
        error "Missing required tools:"
        for tool in "${missing_tools[@]}"; do
            error "  - $tool"
        done
        echo ""
        error "Please install the missing tools and try again."
        exit 1
    fi
    
    if [ ! -d "$PROJECT" ]; then
        error "Cannot find $PROJECT"
        exit 1
    fi
}

# Progress animation
show_progress() {
    local pid=$1
    tput civis  # Hide cursor
    while kill -0 $pid 2>/dev/null; do
        for dots in "" "." ".." "..."; do
            printf "\r   Building%-4s " "$dots"
            sleep 0.1
            kill -0 $pid 2>/dev/null || break
        done
    done
    printf "\r                    \r"
    tput cnorm  # Show cursor
}

# Run xcodebuild with standard parameters
run_build() {
    local action="$1"
    local log_file="$2"
    local arch="$3"
    shift 3
    
    # Configure signing based on available credentials
    local sign_config=""
    if [ -n "$DEVELOPER_ID" ] && [ "$DEVELOPER_ID" != "-" ]; then
        # Use Developer ID (paid account)
        sign_config="DEVELOPMENT_TEAM='$TEAM_ID' CODE_SIGN_IDENTITY='$DEVELOPER_ID' CODE_SIGNING_REQUIRED=YES CODE_SIGNING_ALLOWED=YES CODE_SIGN_STYLE=Manual ENABLE_HARDENED_RUNTIME=YES OTHER_CODE_SIGN_FLAGS='--timestamp --options=runtime'"
    else
        # Use automatic signing (free account)
        sign_config="CODE_SIGN_IDENTITY='Apple Development' CODE_SIGNING_REQUIRED=YES CODE_SIGNING_ALLOWED=YES CODE_SIGN_STYLE=Automatic ENABLE_HARDENED_RUNTIME=NO"
    fi
    
    local cmd="xcodebuild $action \
        -project '$PROJECT' \
        -scheme '$SCHEME' \
        -configuration '$CONFIGURATION' \
        $sign_config \
        MARKETING_VERSION='$VERSION' \
        CLANG_CXX_LANGUAGE_STANDARD='gnu++20' \
        OTHER_CPLUSPLUSFLAGS='$CXX_EXPERIMENTAL_FLAGS' \
        ARCHS='$arch' \
        ONLY_ACTIVE_ARCH=NO \
        $*"
    
    if [ "$VERBOSE" = false ]; then
        cmd="$cmd -quiet"
        if command -v xcpretty >/dev/null 2>&1; then
            (eval "$cmd" 2>&1 | tee "$log_file" | xcpretty --no-utf --simple >/dev/null 2>&1) &
            local pid=$!
            show_progress $pid
            wait $pid
            return $?
        fi
    fi
    
    eval "$cmd" 2>&1 | tee "$log_file"
    return ${PIPESTATUS[0]}
}

# Let Xcode expand the sandbox entitlements and sign the embedded frameworks.
run_local_build() {
    local log_file="$1"
    local arch="$2"
    local derived_data="$3"

    local cmd=(
        xcodebuild build
        -project "$PROJECT"
        -scheme "$SCHEME"
        -configuration "$CONFIGURATION"
        -destination "generic/platform=macOS"
        -derivedDataPath "$derived_data"
        "MARKETING_VERSION=$VERSION"
        "CLANG_CXX_LANGUAGE_STANDARD=gnu++20"
        "OTHER_CPLUSPLUSFLAGS=$CXX_EXPERIMENTAL_FLAGS"
        "ARCHS=$arch"
        ONLY_ACTIVE_ARCH=NO
        CODE_SIGNING_ALLOWED=YES
        CODE_SIGNING_REQUIRED=YES
        CODE_SIGN_STYLE=Manual
        CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
        "CODE_SIGN_IDENTITY=$SIGN_IDENTITY"
        DEVELOPMENT_TEAM=
        # Ad-hoc signatures have no Team ID to match the embedded audio frameworks.
        RUNTIME_EXCEPTION_DISABLE_LIBRARY_VALIDATION=YES
    )

    if [ "$VERBOSE" = false ]; then
        cmd+=(-quiet)
    fi

    "${cmd[@]}" 2>&1 | tee "$log_file"
    return ${PIPESTATUS[0]}
}

# Notarize function (app or dmg)
notarize() {
    local target="$1" type="$2" submission="$1"
    info "Notarizing $type (this may take 5-15 minutes)..."

    # Callers test this function's status, so errexit is disabled throughout.
    if [[ "$target" == *.app ]]; then
        submission="${target}.zip"
        if ! ditto -c -k --keepParent "$target" "$submission"; then
            rm -f "$submission"
            error "Could not archive $type for notarization"
            return 1
        fi
    fi

    local submitted=false
    if xcrun notarytool submit "$submission" --keychain-profile "$NOTARY_PROFILE" --wait; then
        submitted=true
    fi
    if [ "$submission" != "$target" ]; then rm -f "$submission" || return 1; fi
    if [ "$submitted" != true ]; then
        error "$type notarization failed!"
        return 1
    fi

    xcrun stapler staple "$target" || return 1
    xcrun stapler validate "$target" || return 1
    log "$type notarization completed"
}

# Create DMG for specific architecture
create_installer() {
    local arch="$1"
    local suffix="$2"
    local display_name="$3"
    
    log "Building $display_name version..."
    
    local archive_path="$BUILD_DIR/$APP_NAME-$suffix.xcarchive"
    local export_path="$BUILD_DIR/export-$suffix"
    local dmg_path="$BUILD_DIR/${APP_NAME}-${VERSION}-$suffix.dmg"
    local error_log="$BUILD_DIR/build-$suffix.log"
    
    # Step 1: Archive
    info "Archiving for $display_name..."
    run_build archive "$error_log" "$arch" \
        -archivePath "$archive_path" \
        -destination "generic/platform=macOS" \
        MARKETING_VERSION="$VERSION" || return 1
    
    if [ ! -d "$archive_path" ]; then
        error "Archive failed for $display_name! Check $error_log for details"
        grep -E "(error:|ERROR:|failed|FAILED)" "$error_log" 2>/dev/null | tail -10
        return 1
    fi
    
    # Step 2: Export based on signing method
    info "Exporting signed app..."
    mkdir -p "$export_path"
    
    if [ -n "$DEVELOPER_ID" ] && [ "$DEVELOPER_ID" != "-" ]; then
        # Export with Developer ID
        cat > "$BUILD_DIR/exportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>developer-id</string>
    <key>teamID</key>
    <string>$TEAM_ID</string>
</dict>
</plist>
EOF
        
        xcodebuild -exportArchive \
            -archivePath "$archive_path" \
            -exportPath "$export_path" \
            -exportOptionsPlist "$BUILD_DIR/exportOptions.plist" &>/dev/null || return 1
    else
        # Export with development signing (free account)
        cat > "$BUILD_DIR/exportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>development</string>
</dict>
</plist>
EOF
        
        xcodebuild -exportArchive \
            -archivePath "$archive_path" \
            -exportPath "$export_path" \
            -exportOptionsPlist "$BUILD_DIR/exportOptions.plist" &>/dev/null || return 1
    fi
    
    [ -d "$export_path/$APP_NAME.app" ] || { error "Export failed"; return 1; }
    
    # Step 3: Notarize app (skip if bypassing)
    if [ "$BYPASS_NOTARY" = false ]; then
        notarize "$export_path/$APP_NAME.app" "app" || return 1
    else
        warning "Skipping app notarization (signed but not notarized)"
    fi
    
    # Step 4: Create DMG
    info "Creating DMG for $display_name..."
    create_installer_image "$export_path/$APP_NAME.app" "$dmg_path" "$suffix" || return 1

    # Step 5: Sign DMG if we have Developer ID
    if [ -n "$DEVELOPER_ID" ] && [ "$DEVELOPER_ID" != "-" ]; then
        info "Signing DMG..."
        codesign --force --sign "$DEVELOPER_ID" "$dmg_path" || return 1
        
        if [ "$BYPASS_NOTARY" = false ]; then
            notarize "$dmg_path" "DMG" || return 1
        else
            warning "Skipping DMG notarization (signed but not notarized)"
        fi
    else
        warning "DMG not signed (using free developer account)"
    fi
    
    # Generate checksum
    cd "$BUILD_DIR" && shasum -a 256 "$(basename "$dmg_path")" > "$(basename "$dmg_path").sha256" && cd - >/dev/null
    
    # Cleanup
    rm -rf "$archive_path" "$export_path" "$error_log" "$BUILD_DIR/exportOptions.plist"
    
    return 0
}

# Package a direct Xcode build without archive/export or notarization.
create_local_installer() {
    local arch="$1"
    local suffix="$2"
    local display_name="$3"

    log "Building $display_name version..."

    local derived_data="$BUILD_DIR/DerivedData-$suffix"
    local export_path="$BUILD_DIR/local-$suffix"
    local dmg_path="$BUILD_DIR/${APP_NAME}-${VERSION}-$suffix-local.dmg"
    local error_log="$BUILD_DIR/build-local-$suffix.log"

    info "Building sandboxed app for $display_name..."
    run_local_build "$error_log" "$arch" "$derived_data"

    local products_dir="$derived_data/Build/Products/$CONFIGURATION"
    local built_app=""
    built_app=$(find "$products_dir" -maxdepth 1 -name "*.app" -type d | head -n 1)

    if [ -z "$built_app" ] || [ ! -d "$built_app" ]; then
        error "Local build failed for $display_name! Check $error_log for details"
        grep -E "(error:|ERROR:|failed|FAILED)" "$error_log" 2>/dev/null | tail -10
        return 1
    fi

    rm -rf "$export_path"
    mkdir -p "$export_path"
    ditto "$built_app" "$export_path/$APP_NAME.app"
    local packaged_app="$export_path/$APP_NAME.app"
    if [ "$DEVELOPMENT_SIGNED" = true ]; then
        sign_development_app "$packaged_app"
    else
        codesign --verify --strict "$packaged_app" || return 1
    fi
    if [ -n "${RABBIT_SIGN_UPDATE_TOOL:-}" ]; then
        # Keep the pinned SwiftPM signing tool for the isolated signing step.
        install -m 755 "$derived_data/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update" "$RABBIT_SIGN_UPDATE_TOOL" || return 1
        [ "$(plutil -extract CFBundleVersion raw "$packaged_app/Contents/Info.plist")" = "$VERSION" ] || return 1
        [ -d "$packaged_app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc" ] || return 1
    fi
    codesign -d --xml --entitlements - "$packaged_app" | python3 -c '
import plistlib, sys
entitlements = plistlib.loads(sys.stdin.buffer.read())
for key in ("app-sandbox", "files.user-selected.read-write", "files.bookmarks.app-scope",
            "network.client", "cs.disable-library-validation"):
    if entitlements.get("com.apple.security." + key) is not True:
        sys.exit("Missing build entitlement: " + key)
' || return 1

    if [ "$GENERATE_DS_STORE" = true ]; then
        local generate_status=0
        generate_installer_ds_store "$export_path/$APP_NAME.app" "$suffix" || generate_status=$?
        rm -rf "$derived_data" "$export_path" "$error_log"
        return $generate_status
    fi

    info "Creating DMG for $display_name..."
    create_installer_image "$export_path/$APP_NAME.app" "$dmg_path" "$suffix" " Local" || return 1
    if [ "$DEVELOPMENT_SIGNED" = true ]; then
        codesign --sign "$SIGN_IDENTITY" --timestamp=none "$dmg_path"
        codesign --verify --strict -R="certificate leaf = H\"$SIGN_IDENTITY\"" "$dmg_path"
    fi

    (cd "$BUILD_DIR" && shasum -a 256 "$(basename "$dmg_path")" > "$(basename "$dmg_path").sha256")

    rm -rf "$derived_data" "$export_path" "$error_log"

    return 0
}

# Print bypass instructions
print_bypass_instructions() {
    if [ -n "$DEVELOPER_ID" ] && [ "$DEVELOPER_ID" != "-" ]; then
        # Instructions for Developer ID signed but not notarized
        echo -e "${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
        echo -e "${YELLOW}⚠️  Signed but Not Notarized - Testing Build${NC}"
        echo -e "${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}\n"
        
        echo -e "This build is signed with your Developer ID but not notarized."
        echo -e "Users will see an 'unidentified developer' warning.\n"
        
        echo -e "${GREEN}To install:${NC}"
        echo -e "  1. Right-click the DMG → Open"
        echo -e "  2. Click 'Open' in the warning dialog"
        echo -e "  3. Drag Rabbit to Applications"
        echo -e "  4. Right-click Rabbit.app → Open"
        echo -e "  5. Click 'Open' in the warning dialog\n"
    else
        # Instructions for free account development build
        echo -e "${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
        echo -e "${YELLOW}⚠️  Development Build - Free Account${NC}"
        echo -e "${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}\n"
        
        echo -e "${RED}IMPORTANT LIMITATIONS:${NC}"
        echo -e "  • This app will ${RED}expire after 7 days${NC}"
        echo -e "  • It may only work on this machine"
        echo -e "  • Cannot be shared with other users\n"
        
        echo -e "${GREEN}To install:${NC}"
        echo -e "  1. Open the DMG"
        echo -e "  2. Drag Rabbit to Applications"
        echo -e "  3. Open Rabbit from Applications"
        echo -e "  4. If blocked, go to System Settings → Privacy & Security"
        echo -e "  5. Click 'Open Anyway'\n"
        
        echo -e "${YELLOW}After 7 days:${NC} You'll need to rebuild the app with this script.\n"
    fi
    
    echo -e "${YELLOW}Note:${NC} This build is for testing only, not for distribution to end users.\n"
}

# Print local package instructions
print_local_instructions() {
    echo -e "${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${YELLOW}⚠️  Unsigned Local Build${NC}"
    echo -e "${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}\n"

    echo -e "This DMG is unsigned and not notarized. It is intended for this Mac only.\n"

    echo -e "${GREEN}To install:${NC}"
    echo -e "  1. Open the DMG"
    echo -e "  2. Drag Rabbit to Applications"
    echo -e "  3. If macOS blocks launch, right-click Rabbit.app and choose Open"
    echo -e "  4. If still blocked, go to System Settings → Privacy & Security and click Open Anyway\n"
}

package_architecture() {
    if [ "$LOCAL_PACKAGE" = true ]; then
        create_local_installer "$@"
    else
        create_installer "$@"
    fi
}

package_installer() (
    # Bash 3 treats empty arrays as unset under nounset.
    set +u

    # Validate environment variables based on mode
    if [ "$DEVELOPMENT_SIGNED" = true ]; then
        info "Signing the application and DMG with Apple Development"
    elif [ "$LOCAL_PACKAGE" = true ]; then
        warning "Local packaging mode - building unsigned DMG without signing or notarization"
    elif [ "$BYPASS_NOTARY" = false ]; then
        # Full notarization requires Developer ID
        if [ -z "$TEAM_ID" ] || [ -z "$DEVELOPER_ID" ]; then
            error "Missing required environment variables for notarization!"
            echo ""
            echo "Please set the following environment variables:"
            echo "  export RABBIT_TEAM_ID=\"your-team-id\""
            echo "  export RABBIT_DEVELOPER_ID=\"Developer ID Application: Your Name (TEAMID)\""
            echo ""
            echo "Example:"
            echo "  export RABBIT_TEAM_ID=\"ABCD1234XY\""
            echo "  export RABBIT_DEVELOPER_ID=\"Developer ID Application: John Doe (ABCD1234XY)\""
            echo ""
            echo "Or run with --bypass-notary to skip notarization"
            exit 1
        fi
    else
        # Bypass mode - check if we have Developer ID, otherwise use free account
        if [ -z "$TEAM_ID" ] || [ -z "$DEVELOPER_ID" ]; then
            warning "No Developer ID found - will use free Apple Developer account"
            warning "⚠️  The app will be signed with a development certificate that:"
            warning "   • Expires after 7 days"
            warning "   • May only work on this machine"
            warning "   • Cannot be distributed to other users"
            echo ""
            echo "This is suitable for personal use and testing only."
            echo ""
            read -p "Continue with development signing? (y/n) " -n 1 -r
            echo
            if [[ ! $REPLY =~ ^[Yy]$ ]]; then
                exit 1
            fi
            TEAM_ID=""
            DEVELOPER_ID=""
        else
            info "Using Developer ID for signing (without notarization)"
        fi
    fi

    # Check for notarization credentials (skip if bypassing)
    if [ "$BYPASS_NOTARY" = false ]; then
        if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" &>/dev/null; then
            error "Notarization credentials not found!"
            error "Please run: xcrun notarytool store-credentials '$NOTARY_PROFILE'"
            error "  --apple-id 'your-apple-id@email.com'"
            error "  --team-id '$TEAM_ID'"
            error "  --password 'your-app-specific-password'"
            exit 1
        fi
    else
        if [ "$DEVELOPMENT_SIGNED" = true ]; then
            info "Development signing does not include notarization"
        elif [ "$LOCAL_PACKAGE" = true ]; then
            warning "Bypassing signing and notarization for local package"
        else
            warning "Bypassing notarization - app will be signed but not notarized"
        fi
    fi

    # Check requirements
    check_requirements

    # Stage each build separately from previous installers and local app builds.
    mkdir -p "$OUTPUT_DIR"
    OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
    BUILD_DIR="$(mktemp -d "$OUTPUT_DIR/.rabbit-installer.XXXXXX")"
    trap 'rm -rf "$BUILD_DIR"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    log "Building $APP_NAME version $VERSION"

    if [ "$ARCH" = separate ]; then
        package_architecture x86_64 Intel Intel
        package_architecture arm64 AppleSilicon "Apple Silicon"
    else
        package_architecture "$ARCH" "$SUFFIX" "$DISPLAY_NAME"
    fi

    DMGS=()
    for dmg in "$BUILD_DIR"/*.dmg; do
        [ -f "$dmg" ] || continue
        DMGS+=("$OUTPUT_DIR/$(basename "$dmg")")
    done

    # Concurrent builds stage separately and serialize publication of the package/checksum pair.
    python3 - "$BUILD_DIR" "$OUTPUT_DIR" <<'PYTHON'
import fcntl
import os
from pathlib import Path
import sys

staging, output = map(Path, sys.argv[1:])
directory = os.open(output, os.O_RDONLY)
try:
    fcntl.flock(directory, fcntl.LOCK_EX)
    for dmg in staging.glob("*.dmg"):
        checksum = dmg.with_suffix(".dmg.sha256")
        os.replace(dmg, output / dmg.name)
        os.replace(checksum, output / checksum.name)
finally:
    os.close(directory)
PYTHON

    # Summary
    echo -e "\n${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${GREEN}✅ Build completed successfully!${NC}"
    echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}\n"

    # List all created DMGs
    for dmg in "${DMGS[@]}"; do
        if [ -f "$dmg" ]; then
            printf '📦 %s\n' "$dmg"
            echo -e "   📱 Version: ${GREEN}$VERSION${NC}"
            echo -e "   📏 Size: ${GREEN}$(du -h "$dmg" | cut -f1)${NC}"
            echo -e "   📋 SHA256: ${GREEN}$(cat "$dmg.sha256" | awk '{print $1}')${NC}"
            if [ "$BYPASS_NOTARY" = true ]; then
                if [ "$DEVELOPMENT_SIGNED" = true ]; then
                    echo '   Apple Development signed, not notarized'
                elif [ "$LOCAL_PACKAGE" = true ]; then
                    echo -e "   ⚠️  ${YELLOW}Unsigned local build${NC}"
                elif [ -n "$DEVELOPER_ID" ] && [ "$DEVELOPER_ID" != "-" ]; then
                    echo -e "   ⚠️  ${YELLOW}Signed but not notarized${NC}"
                else
                    echo -e "   ⚠️  ${YELLOW}Development build (expires in 7 days)${NC}"
                fi
            else
                echo -e "   ✅ Notarized and ready for distribution"
            fi
            echo ""
        fi
    done

    # Show bypass instructions if applicable
    if [ "$DEVELOPMENT_SIGNED" = true ]; then
        info "Apple Development is for testing. Gatekeeper may block this build."
    elif [ "$LOCAL_PACKAGE" = true ]; then
        print_local_instructions
    elif [ "$BYPASS_NOTARY" = true ]; then
        print_bypass_instructions
    fi

    # GitHub Actions outputs (for the first DMG found)
    if [ -n "$GITHUB_ACTIONS" ]; then
        for dmg in "${DMGS[@]}"; do
            if [ -f "$dmg" ]; then
                {
                    echo "dmg-path=$dmg"
                    echo "dmg-name=$(basename "$dmg")"
                    echo "version=$VERSION"
                    echo "sha256=$(cat "$dmg.sha256" | awk '{print $1}')"
                } >> "$GITHUB_OUTPUT"
                break
            fi
        done
    fi

    log "Done!"
)
