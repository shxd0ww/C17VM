#!/usr/bin/env bash
# The capture command must boot, find adb, and save a real screenshot file.
# A fake emulator and a fake adb stand in for the guest here.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI="${1:-$ROOT/dist/c17vm-setup}"
HOME_DIR="$(mktemp -d)"
SHOT="$HOME_DIR/shot.png"
trap 'rm -rf "$HOME_DIR"' EXIT

fail() { echo "FAIL: $*" >&2; [ -f "$HOME_DIR/capture.txt" ] && cat "$HOME_DIR/capture.txt"; exit 1; }

mkdir -p "$HOME_DIR/emulator" "$HOME_DIR/logs" "$HOME_DIR/avd" "$HOME_DIR/.android"
mkdir -p "$HOME_DIR/platform-tools" "$HOME_DIR/disks"
mkdir -p "$HOME_DIR/system-images/android-37.0/default/arm64-v8a"
for name in kernel-ranchu ramdisk.img system.img vendor.img; do
    echo dummy > "$HOME_DIR/system-images/android-37.0/default/arm64-v8a/$name"
done

python3 - "$HOME_DIR/screen.png" <<'PNG'
import random, struct, sys, zlib

random.seed(7)
width = height = 96
rows = b"".join(b"\x00" + bytes(random.getrandbits(8) for _ in range(width * 4))
                for _ in range(height))


def chunk(kind, data):
    return (struct.pack(">I", len(data)) + kind + data
            + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF))


png = (b"\x89PNG\r\n\x1a\n"
       + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
       + chunk(b"IDAT", zlib.compress(rows, 1))
       + chunk(b"IEND", b""))
open(sys.argv[1], "wb").write(png)
PNG

cat > "$HOME_DIR/emulator/emulator" <<'FAKE'
#!/usr/bin/env bash
printf '[    2.7][  T1] init: init first stage started!\r'
[ -n "${ANDROID_I_WANT_MY_TCG:-}" ] && printf '[    9.1][  T1] init: Starting service '"'"'surfaceflinger'"'"'...\r'
sleep 120
FAKE

cat > "$HOME_DIR/platform-tools/adb" <<FAKE
#!/usr/bin/env bash
case "\$*" in
    *start-server*) exit 0 ;;
    *get-state*) echo device ;;
    *"shell getprop sys.boot_completed"*) echo 1 ;;
    *"shell wm size"*) echo "Physical size: 1256x2760" ;;
    *"shell wm density"*) echo "Physical density: 445" ;;
    *"exec-out screencap -p"*) cat "$HOME_DIR/screen.png" ;;
    *) exit 0 ;;
esac
FAKE
chmod +x "$HOME_DIR/emulator/emulator" "$HOME_DIR/platform-tools/adb"

C17VM_HOME="$HOME_DIR" "$CLI" capture "$SHOT" 20 > "$HOME_DIR/capture.txt" 2>&1
status=$?

[ "$status" -eq 0 ] || fail "capture exited $status"
[ -f "$SHOT" ] || fail "no screenshot file"
cmp -s "$SHOT" "$HOME_DIR/screen.png" || fail "the screenshot was not the guest frame"
grep -q '^capture: boot_completed=true$' "$HOME_DIR/capture.txt" \
    || fail "boot_completed was not reported"
grep -q 'capture: guest 1256x2760 @445' "$HOME_DIR/capture.txt" \
    || fail "the guest display size was not reported"
echo "capture: a guest screenshot is saved and boot_completed is seen"
