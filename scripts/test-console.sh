#!/usr/bin/env bash
# Checks that the emulator console reaches the log as whole lines. QEMU writes
# in fragments, unterminated for seconds at a time, and the kernel console ends
# lines with CR, so a reader that only waits for LF shows nothing at all.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI="${1:-$ROOT/dist/c17vm-setup}"
HOME_DIR="$(mktemp -d)"
trap 'rm -rf "$HOME_DIR"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$HOME_DIR/emulator" "$HOME_DIR/logs" "$HOME_DIR/avd" "$HOME_DIR/.android"
mkdir -p "$HOME_DIR/system-images/android-37.0/default/arm64-v8a"
for name in kernel-ranchu ramdisk.img system.img vendor.img; do
    echo dummy > "$HOME_DIR/system-images/android-37.0/default/arm64-v8a/$name"
done

cat > "$HOME_DIR/emulator/emulator" <<'FAKE'
#!/usr/bin/env bash
printf 'INFO | fake emulator starting\n'
sleep 1
printf '[    0.0][  T0] Bootin'
sleep 1
printf 'g Linux on physical CPU 0x0\r'
sleep 1
printf '[    2.7][  T1] init: init first sta'
sleep 1
printf 'ge started!\r'
sleep 120
FAKE
chmod +x "$HOME_DIR/emulator/emulator"

C17VM_HOME="$HOME_DIR" "$CLI" boot 20 > "$HOME_DIR/boot.txt" 2>&1
status=$?

grep -q '^\[    0.0\]\[  T0\] Booting Linux on physical CPU 0x0$' "$HOME_DIR/boot.txt" \
    || { cat "$HOME_DIR/boot.txt"; fail "the console line was not reported whole"; }
grep -q '^boot: markers: init: init first stage started$' "$HOME_DIR/boot.txt" \
    || { cat "$HOME_DIR/boot.txt"; fail "the console marker was not seen"; }
[ "$status" -eq 0 ] || fail "boot exited $status"
echo "console: whole lines and markers arrive"
