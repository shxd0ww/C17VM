#!/usr/bin/env bash
# On a host without a hypervisor the emulator wrapper reports HVF_UNSUPPORTED and
# then lives on for another 10-20 seconds. The launcher must read that from the
# log and start again with software emulation instead of reporting a boot.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI="${1:-$ROOT/dist/c17vm-setup}"
HOME_DIR="$(mktemp -d)"
trap 'rm -rf "$HOME_DIR"' EXIT

fail() { echo "FAIL: $*" >&2; [ -f "$HOME_DIR/boot.txt" ] && cat "$HOME_DIR/boot.txt"; exit 1; }

mkdir -p "$HOME_DIR/emulator" "$HOME_DIR/logs" "$HOME_DIR/avd" "$HOME_DIR/.android"
mkdir -p "$HOME_DIR/system-images/android-37.0/default/arm64-v8a"
for name in kernel-ranchu ramdisk.img system.img vendor.img; do
    echo dummy > "$HOME_DIR/system-images/android-37.0/default/arm64-v8a/$name"
done

cat > "$HOME_DIR/emulator/emulator" <<'FAKE'
#!/usr/bin/env bash
if [ -n "${ANDROID_I_WANT_MY_TCG:-}" ]; then
    printf '[    2.7][  T1] init: init first stage started!\r'
    sleep 120
fi
printf 'HVF error: HV_UNSUPPORTED\n'
printf 'qemu-system-aarch64-headless: failed to initialize HVF: Invalid argument\n'
printf 'INFO | Wait for emulator (pid 12) 10 seconds to shutdown gracefully before kill\n'
sleep 15
FAKE
chmod +x "$HOME_DIR/emulator/emulator"

C17VM_HOME="$HOME_DIR" "$CLI" boot 20 > "$HOME_DIR/boot.txt" 2>&1
status=$?
grep -q 'retrying with software emulation' "$HOME_DIR/boot.txt" \
    || fail "the HVF failure was not noticed"
grep -q '^boot: markers: init: init first stage started$' "$HOME_DIR/boot.txt" \
    || fail "the software attempt did not reach the console"
[ "$status" -eq 0 ] || fail "boot exited $status"
echo "fallback: HVF failure is retried in software"
