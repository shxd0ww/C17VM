# Milestones — test plan and honest status

Legend:

* **Verified** — reproduced in this repository's authoring environment.
* **Built** — code compiles / device instantiates, but the end-to-end behavior
  was not exercised.
* **Not verified** — no run has been performed. This is the state of every
  Android-level milestone.

> The authoring environment is Linux x86_64. It has no macOS, no HVF, no
> Apple Silicon and no Android 17 virtual-device base. Therefore milestones
> 1–9 have **not** been executed. They are listed with the exact procedure to
> run on a Mac so the status can be filled in truthfully.

| # | Milestone | Status | How to test |
| --- | --- | --- | --- |
| 0 | GSI inspected, hash recorded | **Verified** | `tools/inspect-gsi.py` |
| 0b | Patched QEMU builds; `usb-audio` instantiates | **Verified** | `scripts/build-qemu.sh`; `qemu-system-aarch64 -device usb-audio -device qemu-xhci` |
| 0c | RFB 3.8 handshake + Raw framebuffer update match the embedded client | **Verified** | `tools/test-rfb.py --port 5905` against `qemu-system-aarch64 -display none -vnc 127.0.0.1:5` |
| 0d | `C17VM.app` and `C17VM.dmg` build on arm64 macOS CI | **Verified** | GitHub Actions `.github/workflows/build.yml`; artifact `C17VM-dmg` |
| 1 | Android 17 virtual base boots on patched QEMU | **Not verified** | `qemu-system-aarch64 … -serial file:serial.log`; expect `init: init first stage started` then `init: Starting service 'zygote'` |
| 2 | GSI mounts and init runs | **Not verified** | serial log shows `/system` mounted and `init` second stage; `adb shell getprop ro.build.version.sdk` → `37` |
| 3 | `system_server` stays up, no bootloop | **Not verified** | `adb shell pidof system_server` twice 60 s apart; `adb logcat -b crash` empty; `dumpsys activity` responds |
| 4 | Lock screen and launcher appear | **Not verified** | screen in app shows keyguard, swipe unlocks to launcher |
| 5 | Keyboard and touch work | **Not verified** | type in Settings search; drag/tap with mouse; `adb shell getevent` shows events |
| 6 | Speaker output and microphone recording | **Not verified** | `adb shell tinyplay /sdcard/test.wav`; record with `tinycap`; pull files and listen |
| 7 | Virtual fingerprint enroll / unlock / reject | **Not verified** | Settings → fingerprint enrollment using **Touch Sensor**; unlock; **Wrong Finger** rejected |
| 8 | Virtual camera preview / photo / video | **Not verified** | open camera app, confirm test pattern; capture photo and video |
| 9 | Everything works from inside C17VM.app | **Not verified** | run the app bundle, repeat 1–8 without a terminal |

## Procedure notes

### 1–3: boot

```bash
# on the Mac, from the repo root
./scripts/build-qemu.sh
./scripts/fetch-base.sh          # Android 17 arm64 base (kernel, vendor, vbmeta)
./scripts/build-app.sh

# run QEMU directly first, so the serial console is visible
C17VM_QEMU=./qemu/build/qemu-system-aarch64 \
C17VM_BASE=./base ./scripts/run-qemu.sh --serial-stdio
```

Keep the serial log. The first sign of life is `init: init first stage started`.
A bootloop shows `system_server` restarting: look for
`ServiceManager: Waiting for service` and `FATAL EXCEPTION` in
`logcat -b crash`.

### 6: audio

Playback:

```bash
adb push test-48k-stereo.wav /data/local/tmp/
adb shell tinyplay /data/local/tmp/test-48k-stereo.wav
```

Capture:

```bash
adb shell tinycap /data/local/tmp/rec.wav -D 0 -d 0 -c 1 -r 48000 -b 16 -T 5
adb pull /data/local/tmp/rec.wav
```

`rec.wav` must contain the Mac microphone signal. If the capture PCM is missing
from `tinymix`/`tinycap -D 0 -d 0`, the USB capture endpoint did not enumerate:
check `adb shell dmesg | grep -i usb` for `snd-usb-audio` and the capture
endpoint.

### 7: fingerprint

The app writes `{"event":"finger.touch"}` to the `c17vm.events` virtio-serial
port. Confirm the guest bridge receives it:

```bash
adb shell "cat /dev/c17vm-events" &   # if the bridge exposes a debug node
adb logcat -s C17VMFingerprint
```

### 8: camera

```bash
adb shell dumpsys media.camera | grep -i virtual
adb shell cmd media.camera ...        # or use the camera app
```

The virtual camera provider must be enabled (`virtual_camera` service no longer
`disabled`). See `CAMERA.md`.
