#!/usr/bin/env bash
# RETIRED: the app now runs Google's Android Emulator. This script is kept so
# the -M virt experiment in qemu-patches/ stays reproducible. See
# docs/ARCHITECTURE.md.
# Build the patched QEMU for Apple Silicon (aarch64-softmmu + HVF).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
QEMU_VERSION="${QEMU_VERSION:-9.2.3}"
SRC="$ROOT/qemu"
DIST="$ROOT/dist/qemu"

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "warning: this script targets macOS. Building on $(uname -s) will not produce HVF support." >&2
fi

for tool in curl tar make; do
    command -v "$tool" >/dev/null || { echo "missing required tool: $tool" >&2; exit 1; }
done

if [[ ! -d "$SRC" ]]; then
    echo "==> Downloading QEMU $QEMU_VERSION"
    curl -fL --retry 3 -o "$ROOT/qemu.tar.xz" \
        "https://download.qemu.org/qemu-$QEMU_VERSION.tar.xz"
    tar xf "$ROOT/qemu.tar.xz" -C "$ROOT"
    mv "$ROOT/qemu-$QEMU_VERSION" "$SRC"
    rm -f "$ROOT/qemu.tar.xz"
fi

echo "==> Applying C17VM patch series"
shopt -s nullglob
for patch_file in "$ROOT"/qemu-patches/*.patch; do
    if patch -p1 -d "$SRC" --dry-run --forward <"$patch_file" >/dev/null 2>&1; then
        echo "    $(basename "$patch_file")"
        patch -p1 -d "$SRC" --forward <"$patch_file"
    elif patch -p1 -d "$SRC" -R --dry-run <"$patch_file" >/dev/null 2>&1; then
        echo "    $(basename "$patch_file") (already applied)"
    else
        echo "error: $(basename "$patch_file") does not apply cleanly" >&2
        exit 1
    fi
done

echo "==> Configuring"
mkdir -p "$SRC/build"
(
    cd "$SRC/build"
    ../configure --target-list=aarch64-softmmu --disable-docs --disable-werror
)

echo "==> Building"
make -C "$SRC/build" -j"$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

echo "==> Installing into dist/qemu"
mkdir -p "$DIST"
if [[ -x "$SRC/build/qemu-system-aarch64" ]]; then
    cp "$SRC/build/qemu-system-aarch64" "$DIST/"
elif [[ -x "$SRC/build/qemu-system-aarch64-unsigned" ]]; then
    # On macOS QEMU builds an unsigned binary and makes the signed wrapper a
    # separate custom target. build-app.sh signs the bundled copy itself.
    cp "$SRC/build/qemu-system-aarch64-unsigned" "$DIST/qemu-system-aarch64"
else
    echo "error: qemu-system-aarch64 was not produced" >&2
    exit 1
fi
cp "$SRC/build/qemu-img" "$DIST/"
cp "$ROOT/qemu-patches/COPYING" "$DIST/COPYING.qemu"

# QEMU needs its option ROMs (for example efi-virtio.rom) and VNC keymaps at
# runtime. The -L argument points the bundled binary at this directory.
mkdir -p "$DIST/qemu-data"
for f in "$SRC"/pc-bios/*.rom "$SRC"/pc-bios/*.bin "$SRC"/pc-bios/*.ndrv "$SRC"/pc-bios/*.dtb; do
    cp "$f" "$DIST/qemu-data/"
done
cp -R "$SRC/pc-bios/keymaps" "$DIST/qemu-data/"
echo "Done: $DIST/qemu-system-aarch64"
