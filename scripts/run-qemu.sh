#!/usr/bin/env bash
# Run the VM from a terminal, outside the app. Useful for milestone debugging.
#
#   ./scripts/run-qemu.sh --serial-stdio
#   C17VM_IMAGE=/path/system.img ./scripts/run-qemu.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
QEMU="${C17VM_QEMU:-$ROOT/dist/qemu/qemu-system-aarch64}"
BASE="${C17VM_BASE:-$ROOT/base}"
USERDATA="${C17VM_USERDATA:-/tmp/c17vm-userdata.qcow2}"
SERIAL_MODE="file"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --serial-stdio) SERIAL_MODE="stdio"; shift ;;
        --image) IMAGE="$2"; shift 2 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done

IMAGE="${IMAGE:-${C17VM_IMAGE:-}}"
if [[ -z "$IMAGE" ]]; then
    IMAGE="$(find "$HOME/Library/Application Support/C17VM/gsi" -name system.img 2>/dev/null | head -1 || true)"
fi
[[ -n "$IMAGE" && -f "$IMAGE" ]] || { echo "error: no system.img; import a GSI or pass --image" >&2; exit 1; }
[[ -x "$QEMU" ]] || { echo "error: $QEMU not found; run scripts/build-qemu.sh" >&2; exit 1; }
for f in kernel vendor.img vbmeta.img; do
    [[ -f "$BASE/$f" ]] || { echo "error: missing $BASE/$f; run scripts/fetch-base.sh" >&2; exit 1; }
done
[[ -f "$USERDATA" ]] || "$ROOT/dist/qemu/qemu-img" create -f qcow2 "$USERDATA" 8G

if [[ "$SERIAL_MODE" == "stdio" ]]; then
    SERIAL_ARGS=(-serial mon:stdio)
else
    SERIAL_ARGS=(-serial "file:$ROOT/serial.log")
fi

exec "$QEMU" \
    -machine virt,highmem=on,accel=hvf \
    -L "$(dirname "$QEMU")/qemu-data" \
    -cpu host -smp 4 -m 4096 \
    -kernel "$BASE/kernel" \
    -append "console=ttyAMA0 earlycon=pl011,0x9000000 androidboot.hardware=cutf_cvm androidboot.selinux=permissive androidboot.verifiedbootstate=orange androidboot.force_normal_boot=1 loglevel=7" \
    -drive if=none,id=system,file="$IMAGE",format=raw,readonly=on \
    -device virtio-blk-pci,drive=system \
    -drive if=none,id=vendor,file="$BASE/vendor.img",format=raw,readonly=on \
    -device virtio-blk-pci,drive=vendor \
    -drive if=none,id=userdata,file="$USERDATA",format=qcow2 \
    -device virtio-blk-pci,drive=userdata \
    -device virtio-gpu-pci \
    -device virtio-keyboard-pci \
    -device virtio-multitouch-pci \
    -device qemu-xhci,id=xhci \
    -device usb-audio,bus=xhci.0,audiodev=snd0 \
    -audiodev coreaudio,id=snd0,out.frequency=48000,out.channels=2,in.frequency=48000,in.channels=1 \
    -device virtio-serial-pci \
    -chardev socket,id=c17vm0,path=/tmp/c17vm-events.sock,server=on,wait=off \
    -device virtserialport,chardev=c17vm0,name=c17vm.events \
    -device virtio-net-pci,netdev=net0 \
    -netdev user,id=net0,hostfwd=tcp::5555-:5555 \
    -display none -vnc 127.0.0.1:1 \
    "${SERIAL_ARGS[@]}"
