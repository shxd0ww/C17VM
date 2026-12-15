#!/usr/bin/env bash
# Prepare the Android 17 ARM64 virtual-device base (kernel + vendor + vbmeta).
#
# C17VM ships no base images. You must provide an Android 17 arm64 virtual
# device base (Cuttlefish-style). This script accepts one of:
#   1. base/ already populated,
#   2. a tarball/zip in $C17VM_BASE_URL,
#   3. a directory in $C17VM_BASE_DIR that it copies from.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASE="$ROOT/base"
mkdir -p "$BASE"

need=(kernel vendor.img vbmeta.img)
have_all() {
    for f in "${need[@]}"; do
        [[ -f "$BASE/$f" ]] || return 1
    done
}

if have_all; then
    echo "Base images already present in $BASE"
    ls -lh "$BASE"
    exit 0
fi

if [[ -n "${C17VM_BASE_DIR:-}" ]]; then
    echo "==> Copying base from $C17VM_BASE_DIR"
    cp -R "$C17VM_BASE_DIR/." "$BASE/"
elif [[ -n "${C17VM_BASE_URL:-}" ]]; then
    echo "==> Downloading base from $C17VM_BASE_URL"
    tmp="$(mktemp -d)"
    curl -fL --retry 3 -o "$tmp/base.download" "$C17VM_BASE_URL"
    case "$C17VM_BASE_URL" in
        *.zip) unzip -o "$tmp/base.download" -d "$tmp/out" ;;
        *.tar.gz|*.tgz) mkdir -p "$tmp/out"; tar xzf "$tmp/base.download" -C "$tmp/out" ;;
        *.tar.xz) mkdir -p "$tmp/out"; tar xJf "$tmp/base.download" -C "$tmp/out" ;;
        *) echo "error: unsupported archive type" >&2; exit 1 ;;
    esac
    # Accept either flat files or a single subdirectory.
    if [[ -f "$tmp/out/kernel" ]]; then
        cp -R "$tmp/out/." "$BASE/"
    else
        kernel_path="$(find "$tmp/out" -maxdepth 2 -name kernel | head -1)"
        [[ -n "$kernel_path" ]] || { echo "error: kernel not found in archive" >&2; exit 1; }
        cp -R "$(dirname "$kernel_path")/." "$BASE/"
    fi
    rm -rf "$tmp"
else
    cat >&2 <<'EOF'
error: no Android 17 arm64 virtual-device base found.

C17VM needs these files in ./base :
  kernel      an Android 17 arm64 kernel with virtio drivers
  vendor.img  vendor partition with virtio graphics/input/audio HALs
  vbmeta.img  vbmeta with verification disabled for the emulator only

Provide them with one of:
  C17VM_BASE_DIR=/path/to/base ./scripts/fetch-base.sh
  C17VM_BASE_URL=https://.../android17-arm64-base.tar.gz ./scripts/fetch-base.sh

The base must match Android 17 (API 37). A base built for a different
Android release will not boot this GSI. See docs/BASE.md.
EOF
    exit 1
fi

if ! have_all; then
    echo "error: base is still incomplete after copy. Expected: ${need[*]}" >&2
    ls -la "$BASE" >&2
    exit 1
fi

echo "Base ready:"
ls -lh "$BASE"
