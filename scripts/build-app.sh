#!/usr/bin/env bash
# Build C17VM.app without an Xcode project: swiftc + manual bundle assembly.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/dist/C17VM.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RES="$CONTENTS/Resources"

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "error: C17VM.app must be built on macOS (SwiftUI/AppKit)." >&2
    exit 1
fi

SDK="$(xcrun --sdk macosx --show-sdk-path)"
TARGET="arm64-apple-macos14.0"

echo "==> Compiling Swift sources"
mkdir -p "$MACOS" "$RES"
swiftc -O -parse-as-library \
    -target "$TARGET" -sdk "$SDK" \
    -o "$MACOS/C17VM" \
    "$ROOT"/app/C17VM/*.swift \
    -framework SwiftUI -framework AppKit -framework CoreGraphics \
    -framework CryptoKit -framework UniformTypeIdentifiers

echo "==> Compiling the setup CLI (shared with the app)"
"$ROOT/scripts/build-cli.sh" "$MACOS/c17vm-setup"

echo "==> Assembling bundle"
cp "$ROOT/app/Info.plist" "$CONTENTS/Info.plist"
printf 'APPL????' > "$CONTENTS/PkgInfo"

QEMU_DIR="$ROOT/dist/qemu"
if [[ -x "$QEMU_DIR/qemu-system-aarch64" ]]; then
    cp "$QEMU_DIR/qemu-system-aarch64" "$RES/"
    cp "$QEMU_DIR/qemu-img" "$RES/" 2>/dev/null || true
    cp "$QEMU_DIR/COPYING.qemu" "$RES/" 2>/dev/null || true
    if [[ -d "$QEMU_DIR/qemu-data" ]]; then
        cp -R "$QEMU_DIR/qemu-data" "$RES/"
    fi
else
    echo "warning: dist/qemu not found; run scripts/build-qemu.sh first." >&2
fi

# QEMU links Homebrew's glib/pixman dynamically. Copy those dylibs into the
# bundle and rewrite the load commands so the app works on a Mac without
# Homebrew.
bundle_dylibs() {
    local binary="$1"
    local frameworks="$CONTENTS/Frameworks"
    mkdir -p "$frameworks"
    local -a queue=("$binary")
    local seen=" "
    while ((${#queue[@]})); do
        local current="${queue[0]}"
        queue=("${queue[@]:1}")
        while IFS= read -r dep; do
            case "$dep" in
                /System/*|/usr/lib/*|@executable_path/*|@loader_path/*) continue ;;
            esac
            local base
            base="$(basename "$dep")"
            if [[ "$seen" == *" $base "* ]]; then
                install_name_tool -change "$dep" "@rpath/$base" "$current" 2>/dev/null || true
                continue
            fi
            seen="$seen$base "
            cp -f "$dep" "$frameworks/$base"
            chmod u+w "$frameworks/$base"
            install_name_tool -id "@rpath/$base" "$frameworks/$base"
            install_name_tool -change "$dep" "@rpath/$base" "$current" 2>/dev/null || true
            queue[${#queue[@]}]="$frameworks/$base"
        done < <(otool -L "$current" | tail -n +2 | awk '{print $1}')
    done
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$binary" 2>/dev/null || true
}

if [[ -x "$RES/qemu-system-aarch64" ]]; then
    echo "==> Bundling QEMU dylibs"
    bundle_dylibs "$RES/qemu-system-aarch64"
    if [[ -x "$RES/qemu-img" ]]; then
        bundle_dylibs "$RES/qemu-img"
    fi
fi

# Base images are optional at build time; the app reads them from
# ~/Library/Application Support/C17VM/base. Bundle them if present so a fresh
# install works out of the box.
if [[ -d "$ROOT/base" ]]; then
    mkdir -p "$RES/base"
    cp -R "$ROOT/base/." "$RES/base/"
fi
cp "$ROOT/LICENSE" "$RES/LICENSE" 2>/dev/null || true

echo "==> Signing"
if [[ -d "$CONTENTS/Frameworks" ]]; then
    for dylib in "$CONTENTS/Frameworks/"*.dylib; do
        [[ -e "$dylib" ]] || continue
        codesign --force --sign - --options runtime "$dylib"
    done
fi
if [[ -f "$RES/qemu-system-aarch64" ]]; then
    codesign --force --sign - --options runtime \
        --entitlements "$ROOT/app/QEMU.entitlements" \
        "$RES/qemu-system-aarch64"
fi
if [[ -f "$RES/qemu-img" ]]; then
    codesign --force --sign - --options runtime "$RES/qemu-img"
fi
codesign --force --sign - --options runtime \
    --entitlements "$ROOT/app/C17VM.entitlements" \
    "$APP"

echo "==> Verifying entitlements"
if codesign -d --entitlements :- "$APP" 2>/dev/null | grep -q hypervisor; then
    echo "    app: hypervisor entitlement present"
fi
if [[ -f "$RES/qemu-system-aarch64" ]] && \
   codesign -d --entitlements :- "$RES/qemu-system-aarch64" 2>/dev/null | grep -q hypervisor; then
    echo "    qemu: hypervisor entitlement present"
fi

echo "Done: $APP"
