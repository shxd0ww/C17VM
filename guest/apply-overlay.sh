#!/usr/bin/env bash
# Apply the C17VM guest overlay to a running VM over adb.
#
# This is the bring-up path: it pushes the bridge and the (prebuilt) HAL
# binaries and their init files. Building the HALs requires an Android 17
# source tree; see guest/README.md. This script only pushes artifacts that
# already exist.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ADB="${ADB:-adb}"
OUT="${OUT:-$ROOT/guest/out}"

command -v "$ADB" >/dev/null || { echo "error: adb not found" >&2; exit 1; }

echo "==> Waiting for device"
"$ADB" wait-for-device
"$ADB" root >/dev/null 2>&1 || true
"$ADB" remount >/dev/null 2>&1 || true

echo "==> Creating data directories"
"$ADB" shell mkdir -p /data/c17vm/finger /data/c17vm/camera
"$ADB" shell chmod 0770 /data/c17vm /data/c17vm/finger /data/c17vm/camera

echo "==> Pushing bridge"
if [[ -x "$OUT/c17vm-bridge" ]]; then
    "$ADB" push "$OUT/c17vm-bridge" /vendor/bin/c17vm-bridge
    "$ADB" shell chmod 0755 /vendor/bin/c17vm-bridge
else
    echo "    skipped: $OUT/c17vm-bridge not built"
fi

echo "==> Pushing fingerprint HAL"
FP="$OUT/vendor.oplus.hardware.biometrics.fingerprint@2.1-service-c17vm"
if [[ -x "$FP" ]]; then
    "$ADB" push "$FP" "/vendor/bin/hw/$(basename "$FP")"
    "$ADB" shell chmod 0755 "/vendor/bin/hw/$(basename "$FP")"
else
    echo "    skipped: $FP not built"
fi

echo "==> Pushing init files"
for rc in "$ROOT/guest/common/c17vm-bridge.rc" \
          "$ROOT/guest/fingerprint/fingerprint.c17vm.rc" \
          "$ROOT/guest/camera/virtual_camera.rc"; do
    [[ -f "$rc" ]] && "$ADB" push "$rc" "/vendor/etc/init/$(basename "$rc")"
done

echo "==> Pushing properties and camera config"
[[ -f "$ROOT/guest/overlay/vendor.prop" ]] && \
    "$ADB" push "$ROOT/guest/overlay/vendor.prop" /vendor/etc/c17vm.prop
[[ -f "$ROOT/guest/camera/camera_config.xml" ]] && \
    "$ADB" push "$ROOT/guest/camera/camera_config.xml" /vendor/etc/c17vm_camera.xml

echo "==> Starting services"
"$ADB" shell setprop sys.boot_completed 1 >/dev/null 2>&1 || true
"$ADB" shell start c17vm-bridge 2>/dev/null || true
"$ADB" shell start c17vm-fingerprint 2>/dev/null || true
"$ADB" shell start virtual_camera 2>/dev/null || true

echo "Done. Check: adb logcat -s C17VMFingerprint c17vm-bridge"
