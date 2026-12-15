# C17VM — ColorOS 17 GSI Emulator (ColorOS17-EmuGSI)

C17VM is a native SwiftUI app for Apple Silicon Macs (macOS 14+) that runs a
patched QEMU to boot the **ColorOS 17 (Android 17) ARM64 GSI** on a virtual
phone. QEMU is bundled inside the app; users never install it separately.

> **Read this first — honest status.** This repository contains real,
> buildable source: the SwiftUI app, the QEMU patch series, the guest-side HAL
> stubs, the build scripts and the full inspection record of the GSI. It does
> **not** claim that the nine milestones boot today. The QEMU capture patch was
> compiled and the device was instantiated in this workspace; the GSI was
> downloaded, hashed and inspected. **No Android boot, lock screen, audio
> recording, fingerprint or camera flow has been verified**, because the
> development environment is Linux x86_64 with no macOS/HVF and no Android 17
> virtual-device base. See [`docs/MILESTONES.md`](docs/MILESTONES.md) for the
> per-milestone status and the exact commands to test each one on a Mac.
> Nothing here fakes a boot screen or UI.

---

## What is in this repository

| Path | Contents |
| --- | --- |
| `app/` | SwiftUI sources for **C17VM.app** (UI, VM lifecycle, GSI import, disk prep, log viewer, embedded screen, virtual sensor controls). |
| `qemu-patches/` | QEMU patch series. `0001` adds a **USB audio capture endpoint** (microphone) to `usb-audio`, which upstream only does playback. Includes QEMU's `COPYING` (GPLv2). |
| `guest/` | Android-side virtual device support: fingerprint HAL stub, camera HAL wiring, virtio-serial event transport, init `.rc`, sepolicy, properties. |
| `scripts/` | `build-qemu.sh` (macOS, HVF), `build-app.sh` (swiftc + `.app` bundle), `make-dmg.sh`, `fetch-base.sh`, `run-qemu.sh`; `guest/apply-overlay.sh` pushes guest artifacts over adb. |
| `tools/` | `inspect-gsi.py` reproduces the GSI hash + contents inspection; `test-rfb.py` validates the RFB assumptions used by the embedded display client. |
| `docs/` | GSI inspection record, architecture, framework-fix list, per-milestone status, audio/camera/fingerprint notes. |

---

## The imported system image (verified in this repo)

The app imports the GSI locally. The image is **not** committed (see
`.gitignore`). The exact artifact inspected for this project:

* URL: `https://axisgsi.dolbaeb.me/storage/coloros/ColorOS-17-PLG110-1789230151842-18092026-AxisGSI.zip`
* Size: `3,435,589,433` bytes
* SHA-256: `13919439e823d0df07cd644c15bf875d537fe2d2d139d62dbba19f29d1345552`
* Archive: one entry, `system.img`, `6,851,592,192` bytes, raw **ext4**
* Android: **17** (`ro.build.version.sdk=37`), security patch `2026-09-01`
* Build: `alps/sys_mssi_64_cn_armv82/mssi_64_cn_armv82:17/CP2A.260605.016/1789230151842:user/release-keys`
* Product: `ossi` (OPPO Find X9 Pro, PLG110), ColorOS, `ro.debuggable=1`
* Notable: OPPO `my_*` partitions (`my_bigball`, `my_heytap`, `my_product`, …),
  `/system/axisgsi`, `/system/phh`, AOSP `virtual_camera` + `virtual_keyboard`
  binaries, and VINTF entries for `vendor.oplus.hardware.*` AIDL HALs.

Full details: [`docs/GSI-INSPECTION.md`](docs/GSI-INSPECTION.md).

> The image is a MediaTek-based ColorOS port. It is a GSI (`ro.treble.enabled=true`)
> but it still expects OPPO/MediaTek vendor services. That is the source of the
> framework work described in [`docs/FRAMEWORK-FIXES.md`](docs/FRAMEWORK-FIXES.md).

---

## Architecture

```
┌──────────────────────────── C17VM.app (SwiftUI, macOS 14+, arm64) ───────────────────────────┐
│  ContentView ── ScreenView (embedded RFB/VNC client) ── ControlBar ── LogView                 │
│       │                                                                                       │
│  VMController ── GSIInstaller ── DiskManager ── VirtualDevices (fingerprint/camera channel)     │
│       │                                                                                       │
│       └─ spawns bundled qemu-system-aarch64 (HVF) with:                                        │
│            -M virt,highmem=on            -accel hvf                                           │
│            -device virtio-gpu-pci        -display none  +  -vnc 127.0.0.1:<port>              │
│            -device virtio-keyboard-pci   -device virtio-multitouch-pci                        │
│            -device qemu-xhci -device usb-audio (patched: playback + capture)                  │
│            -device virtio-serial-pci -device virtserialport (c17vm events)                    │
│            -drive system/vendor/userdata (raw/qcow2)                                          │
└───────────────────────────────────────────────────────────────────────────────────────────────┘
        │ VNC (screen + input)                 │ virtio-serial            │ ALSA via USB audio
        ▼                                      ▼                          ▼
   guest SurfaceFlinger                 c17vm event daemon          USB headset (mic+speaker)
                                              │
                                     fingerprint HAL stub / camera HAL stub
```

The phone screen is shown **inside the app window** by running QEMU headless
and embedding a minimal RFB (VNC) client. The same RFB connection forwards
keyboard and pointer events to the guest, which sees them through
`virtio-keyboard-pci` and `virtio-multitouch-pci`.

Audio uses a virtual USB headset on the xHCI controller, handled by the guest
kernel's `snd-usb-audio` driver: 48 kHz stereo playback, 48 kHz mono capture
from the Mac microphone. This is why QEMU's `usb-audio` needed the capture
endpoint patch.

Virtual fingerprint and camera are **purely virtual**. The app never touches
Touch ID, the webcam, Continuity Camera, or any real biometric/camera hardware,
and it does not request camera permission. Simulated sensor events travel over
the virtio-serial channel to the guest HAL stubs.

---

## Build and run (on a Mac)

Requirements: macOS 14+, Apple Silicon, Xcode 16+ command line tools, Homebrew
(for `ninja`, `meson`, `pkg-config`, `glib`, `pixman`), and ~15 GB free disk.

```bash
# 1. Build the patched QEMU (aarch64-softmmu, HVF enabled)
./scripts/build-qemu.sh

# 2. Build C17VM.app (swiftc + bundle assembly; no Xcode project required)
./scripts/build-app.sh

# 3. Package the DMG
./scripts/make-dmg.sh

# 4. (once) prepare the Android 17 virtual-device base images
./scripts/fetch-base.sh
```

Then open `dist/C17VM.dmg`, drag **C17VM** to Applications, launch it, choose
**Import GSI…** and pick the ColorOS 17 zip. The app verifies the SHA-256,
validates the ext4 `system.img`, creates the `userdata` disk, and enables
**Start**.

### Prebuilt DMG

GitHub Actions builds `C17VM.app` and `C17VM.dmg` on the arm64 `macos-15`
runner. Download the latest release from
[github.com/shxd0ww/C17VM/releases/latest](https://github.com/shxd0ww/C17VM/releases/latest),
or take the `C17VM-dmg` artifact from the latest Actions run.

The build is ad-hoc signed, not notarized, so the first launch needs
right-click → Open, or:

```bash
xattr -dr com.apple.quarantine /Applications/C17VM.app
```

The DMG contains the app and the patched QEMU only. The GSI and the Android 17
base images are not bundled; import the GSI in the app and place the base in
`~/Library/Application Support/C17VM/base`.

### Entitlements

* `C17VM` is signed with `com.apple.security.hypervisor` (HVF) and
  `com.apple.security.device.audio-input` (microphone).
* The bundled `qemu-system-aarch64` is signed with
  `com.apple.security.hypervisor`. Without it QEMU cannot use HVF.
* **No** camera entitlement and **no** `NSCameraUsageDescription` is present.
  `NSMicrophoneUsageDescription` explains the microphone use.

See `app/C17VM/C17VM.entitlements`, `app/QEMU.entitlements`, and
`app/Info.plist`.

---

## Hardware matrix (target)

| Function | Implementation | Status |
| --- | --- | --- |
| CPU | QEMU `-M virt`, HVF | source ready, untested on Mac |
| Display | `virtio-gpu-pci`, software rendering first | source ready, untested |
| Keyboard | `virtio-keyboard-pci` | stock QEMU, untested |
| Touch | `virtio-multitouch-pci` (mouse as touch) | stock QEMU, untested |
| Speaker | USB audio OUT, 48 kHz stereo | patched QEMU, compiled |
| Microphone | USB audio IN, 48 kHz mono, host mic | patched QEMU, compiled |
| Fingerprint | virtual HAL + simulated events | skeleton, untested |
| Camera | virtual front/rear HAL, test pattern/image/video | skeleton, untested |
| Modem / phone | **not in v1** | excluded |

---

## What is verified, and what is not

Verified in the authoring environment (Linux x86_64):

1. The GSI downloads, its zip validates, its SHA-256 is recorded, and its ext4
   contents/properties were read with `debugfs`.
2. `qemu-patches/0001` applies to QEMU 9.2.3, `qemu-system-aarch64` **builds
   cleanly**, and the patched `usb-audio` device **instantiates** on `qemu-xhci`.
3. `virtio-multitouch` and `virtio-keyboard` exist in the chosen QEMU baseline.
4. The RFB 3.8 assumptions used by the embedded display client — protocol
   version, `None` security, 24-byte ServerInit, 32 bpp true-colour pixel
   format with shifts `(16,8,0)`, and a Raw framebuffer update — were validated
   against the patched QEMU's own VNC server with `tools/test-rfb.py`.
5. `C17VM.app` and `C17VM.dmg` build successfully on the arm64 `macos-15`
   GitHub Actions runner. The DMG is 13,287,263 bytes and has a valid UDIF
   `koly` trailer. See `.github/workflows/build.yml`.

Not verified anywhere yet:

* Any Android boot or milestone 1–9.
* HVF on Apple Silicon.
* End-to-end audio capture, fingerprint and camera flows.
* The guest HAL stubs compiling against an Android 17 tree (they need the
  AIDL interfaces generated from that tree).

Do not treat the milestone table as passing. It is a test plan plus a status
column.

---

## Documentation

| Document | Contents |
| --- | --- |
| [`docs/GSI-INSPECTION.md`](docs/GSI-INSPECTION.md) | What is inside the imported ColorOS 17 archive, with hashes. |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | How the app, QEMU, display, input and virtual devices fit together. |
| [`docs/BASE.md`](docs/BASE.md) | The Android 17 ARM64 virtual-device base: required files, fstab, vbmeta. |
| [`docs/AUDIO.md`](docs/AUDIO.md) | The USB capture endpoint patch and how to verify recording. |
| [`docs/CAMERA.md`](docs/CAMERA.md) | Virtual front/rear cameras and the OPPO provider shim. |
| [`docs/FINGERPRINT.md`](docs/FINGERPRINT.md) | Virtual sensor, event protocol, enrollment/unlock/rejection. |
| [`docs/FRAMEWORK-FIXES.md`](docs/FRAMEWORK-FIXES.md) | Anticipated ColorOS/OPPO framework fixes and how to diagnose each. |
| [`docs/FRAMEWORK-FIXES-LOG.md`](docs/FRAMEWORK-FIXES-LOG.md) | Record of fixes actually applied (empty until a real boot is debugged). |
| [`docs/MILESTONES.md`](docs/MILESTONES.md) | Milestone 1–9 test plan with honest status and commands. |
| [`guest/README.md`](guest/README.md) | Guest-side HALs, event protocol and build instructions. |

---

## Legal and safety

* C17VM is not affiliated with OPPO, Google, AxisGSI or QEMU.
* The ColorOS GSI is third-party software, imported by the user. It is not
  redistributed here. You are responsible for its license and for the legality
  of running it in your jurisdiction.
* QEMU patches are GPLv2; binaries built from them are GPLv2.
* The virtual fingerprint reads no real biometric data and stores none. The
  virtual camera reads no real camera hardware. Do not use this project to
  bypass security on a real device.
* Only run images you are entitled to run.
