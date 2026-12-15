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

echo "==> Assembling bundle"
cp "$ROOT/app/Info.plist" "$CONTENTS/Info.plist"
printf 'APPL????' > "$CONTENTS/PkgInfo"

QEMU_DIR="$ROOT/dist/qemu"
if [[ -x "$QEMU_DIR/qemu-system-aarch64" ]]; then
    cp "$QEMU_DIR/qemu-system-aarch64" "$RES/"
    cp "$QEMU_DIR/qemu-img" "$RES/" 2>/dev/null || true
    cp "$QEMU_DIR/COPYING.qemu" "$RES/" 2>/dev/null || true
else
    echo "warning: dist/qemu not found; run scripts/build-qemu.sh first." >&2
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
if [[ -f "$RES/qemu-system-aarch64" ]]; then
    codesign --force --sign - --options runtime \
        --entitlements "$ROOT/app/QEMU.entitlements" \
        "$RES/qemu-system-aarch64"
fi
codesign --force --sign - --options runtime \
    --entitlements "$ROOT/app/C17VM.entitlements" \
    "$APP"

echo "==> Verifying entitlements"
codesign -d --entitlements :- "$APP" 2>/dev/null | grep -q hypervisor \
    && echo "    app: hypervisor entitlement present"
[[ -f "$RES/qemu-system-aarch64" ]] && codesign -d --entitlements :- "$RES/qemu-system-aarch64" 2>/dev/null | grep -q hypervisor \
    && echo "    qemu: hypervisor entitlement present"

echo "Done: $APP"
