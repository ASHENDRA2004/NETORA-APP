#!/bin/bash
# Builds NETORA.app (universal arm64 + x86_64 when possible) and optionally a DMG.
#
#   scripts/build_app.sh            # release .app in build/
#   scripts/build_app.sh --dmg      # also build/NETORA.dmg
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" scripts/build_app.sh --dmg
#
# Works with full Xcode or with the Command Line Tools only.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
BUILD="$ROOT/build"
APP="$BUILD/NETORA.app"
MAKE_DMG=0
[[ "${1:-}" == "--dmg" ]] && MAKE_DMG=1

# --- SDK selection (see scripts/sdk_env.sh) ------------------------------------------
source "$ROOT/scripts/sdk_env.sh"

# --- Compile ------------------------------------------------------------------------
echo "▸ Building arm64…"
swift build -c release --triple arm64-apple-macosx13.0 --scratch-path "$BUILD/.arm64"
# SwiftPM's output layout differs between toolchains; locate the product binary.
find_bin() { find "$1" -path "*elease*" -name NETORA -type f -perm +111 2>/dev/null | grep -v "\.dSYM" | head -1; }
BIN_ARM="$(find_bin "$BUILD/.arm64")"
BINARIES=("$BIN_ARM")

echo "▸ Building x86_64…"
if swift build -c release --triple x86_64-apple-macosx13.0 --scratch-path "$BUILD/.x86_64"; then
    BINARIES+=("$(find_bin "$BUILD/.x86_64")")
else
    echo "  ! x86_64 build failed — producing an Apple Silicon-only app."
fi

# --- Assemble bundle ----------------------------------------------------------------
echo "▸ Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [[ ${#BINARIES[@]} -gt 1 ]]; then
    lipo -create "${BINARIES[@]}" -output "$APP/Contents/MacOS/NETORA"
else
    cp "${BINARIES[0]}" "$APP/Contents/MacOS/NETORA"
fi
cp "$ROOT/Config/Info.plist" "$APP/Contents/Info.plist"
printf "APPL????" > "$APP/Contents/PkgInfo"

# --- Icon ---------------------------------------------------------------------------
ICONSET="$BUILD/AppIcon.iconset"
if [[ ! -f "$ROOT/Sources/NETORA/Resources/AppIcon.icns" ]]; then
    echo "▸ Rendering icon"
    rm -rf "$ICONSET" && mkdir -p "$ICONSET"
    swift "$ROOT/scripts/make_icon.swift" "$BUILD/icon_1024.png" >/dev/null
    for s in 16 32 128 256 512; do
        sips -z $s $s "$BUILD/icon_1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
        d=$((s * 2))
        sips -z $d $d "$BUILD/icon_1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$ROOT/Sources/NETORA/Resources/AppIcon.icns"
fi
cp "$ROOT/Sources/NETORA/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

# --- Sign ---------------------------------------------------------------------------
IDENTITY="${SIGN_IDENTITY:--}"
echo "▸ Signing with identity: $IDENTITY $( [[ "$IDENTITY" == "-" ]] && echo "(ad-hoc)")"
codesign --force --options runtime --timestamp=none \
    --entitlements "$ROOT/Config/NETORA.entitlements" \
    --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=1 "$APP"
lipo -info "$APP/Contents/MacOS/NETORA"

# --- DMG ----------------------------------------------------------------------------
if [[ $MAKE_DMG -eq 1 ]]; then
    echo "▸ Creating DMG"
    STAGE="$BUILD/dmg"
    rm -rf "$STAGE" "$BUILD/NETORA.dmg"
    mkdir -p "$STAGE"
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    hdiutil create -volname "NETORA" -srcfolder "$STAGE" -ov -format UDZO "$BUILD/NETORA.dmg" >/dev/null
    rm -rf "$STAGE"
    [[ "$IDENTITY" != "-" ]] && codesign --sign "$IDENTITY" "$BUILD/NETORA.dmg"
    echo "  → $BUILD/NETORA.dmg"
fi

echo "✓ Done: $APP"
