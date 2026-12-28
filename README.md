# C17VM — ColorOS 17 (Android 17) on a virtual phone

C17VM is a native SwiftUI app for Apple Silicon Macs (macOS 14+). One button
downloads the **Android 17 ARM64 base**, **Google's Android Emulator** and the
**ColorOS 17 GSI** into `~/Library/Application Support/C17VM`, verifies them,
and boots the plain base first. Users never open Terminal.

> **Honest status.** Setup is implemented and verified end to end (resume,
> SHA-256, disk preflight, ZIP64, extraction). The base is the real Google
> `arm64-v8a-37.0_r06` image and it is downloaded and validated, not invented.
> A fresh DMG install on the arm64 `macos-15` runner downloads, verifies and
> installs the base and the emulator, and writes the AVD.
> The Android UI has **not** been seen booting. The interactive work ran on a
> Linux x86_64 host where the emulator exits with
> `PCI bus not available for hda`; the macOS runner is a VM without nested
> virtualisation and stops at `HVF error: HV_UNSUPPORTED`. The app now retries
> there with `-accel off` (TCG). The GSI step is blocked on building a `super`
> image ([`docs/GSI-BOOT.md`](docs/GSI-BOOT.md)). See
> [`docs/MILESTONES.md`](docs/MILESTONES.md) for the per-milestone evidence.

---

## Use

1. Open `C17VM.dmg`, drag **C17VM** to Applications, launch it.
2. Click **Set Up C17VM**. Four downloads, with progress, pause/resume,
   disk-space checks and SHA-256 verification:

   | Item | Size | Installed to |
   | --- | --- | --- |
   | Android 17 ARM64 base (`arm64-v8a-37.0_r06.zip`) | 865,756,849 B | `system-images/android-37.0/default/arm64-v8a/` |
   | Android Emulator (`emulator-darwin_aarch64-17110731.zip`) | 417,393,611 B | `emulator/` |
   | adb (`platform-tools_r37.0.3-darwin.zip`) | 16,597,626 B | `platform-tools/` |
   | ColorOS 17 GSI (AxisGSI) | 3,435,589,433 B | `gsi/13919439…/system.img` |

   Each file is identified from its bytes, not its name, so a download that
   arrives as `download(3).zip` is still placed correctly. If a base, GSI,
   emulator or adb archive appears in `~/Downloads`, the window offers to
   import it.

3. Leave **Android 17 base** selected and press **Start**. The base boots
   before any GSI work, so failures are attributable.
4. **Import File…** remains available as a backup if a download server is
   unreachable; it accepts a base, GSI, emulator or adb archive.
5. If something goes wrong, press **Copy Diagnostics**.

Storage layout, logs and the AVD are documented in
[`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md). Everything is under one folder;
delete that folder to uninstall.

## What works today

* Setup: resumable downloads, pinned SHA-256 for all four artifacts, ZIP64
  sizes, disk-space preflight, extraction, content identification and
  structural validation. Verified from a DMG installed on arm64 macOS (base,
  emulator, adb) and on a clean home (base, emulator, adb and the GSI).
* Import: a renamed archive is recognised by its bytes and installed into the
  right place; the user's own file is never deleted.
* Storage: `~/Library/Application Support/C17VM` doubles as an
  `ANDROID_SDK_ROOT`, so the emulator finds the base without an SDK install.
* Launch: one AVD per mode (`C17VM`, `C17VM-GSI`), the emulator runs headless
  with `-show-kernel`, and the screen is read with `adb exec-out screencap -p`;
  clicks, drags and keys go back through `adb shell input`.
* ColorOS: the GSI is wrapped in a super image the app builds itself
  (`SuperImageBuilder`), verified by reading it back, and cached.
* Logs: `logs/kernel.log`, `logs/logcat.log`, `logs/emulator.log`; the app can
  open the folder.
* Virtual fingerprint: `finger touch` over the emulator console.
* `c17vm-setup` CLI (inside the app bundle) exposes `status`, `prepare`,
  `verify`, `verify-hash`, `avd`, `identify`, `checklist`, `import`, `super`,
  `diagnostics`, `watch`, `screen`, `boot` and `capture` for CI and for support.
  `capture` boots, waits for adb and saves a real guest screenshot.

## What does not work yet

* Android has not booted on either machine used for this release: Linux
  x86_64 without virtualisation (`PCI bus not available for hda`) and the
  arm64 macOS runner inside a VM (`HVF error: HV_UNSUPPORTED`, then a TCG retry
  that was not observed to finish). The exact output is in
  [`docs/MILESTONES.md`](docs/MILESTONES.md#why-the-base-did-not-boot).
* The ColorOS GSI is staged, wrapped in a verified super image, and not yet
  boot-tested. Whether Android accepts that image is milestone 2 in
  [`docs/MILESTONES.md`](docs/MILESTONES.md).
* The screen, touch, audio, fingerprint and camera are unproven: they need a
  guest that boots.
* Camera, audio capture and fingerprint *inside the guest* are not verified;
  they depend on the boot above. The old custom-QEMU HAL work is kept in
  `guest/` and `qemu-patches/` for reference only.

## Build

```bash
# macOS 14+, Xcode command line tools
./scripts/build-app.sh      # compiles the app and the CLI into dist/C17VM.app
./scripts/make-dmg.sh       # dist/C17VM.dmg
```

The app no longer bundles QEMU. `scripts/build-qemu.sh`, `qemu-patches/` and
`guest/` are the retired `-M virt` design; see
[`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md#why-the-bundled-qemu-was-retired).

Command-line setup, useful on CI or for support:

```bash
./scripts/build-cli.sh
C17VM_HOME=/tmp/c17vm-home ./dist/c17vm-setup prepare base
C17VM_HOME=/tmp/c17vm-home ./dist/c17vm-setup prepare emulator
C17VM_HOME=/tmp/c17vm-home ./dist/c17vm-setup status
C17VM_HOME=/tmp/c17vm-home ./dist/c17vm-setup boot 900   # macOS arm64
C17VM_HOME=/tmp/c17vm-home ./dist/c17vm-setup capture /tmp/base.png 1500
```

## Documentation

| File | Contents |
| --- | --- |
| [`docs/MILESTONES.md`](docs/MILESTONES.md) | Milestone status with the log lines that justify each row. |
| [`docs/GSI-BOOT.md`](docs/GSI-BOOT.md) | Why the raw GSI cannot mount, and the three ways to fix it. |
| [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) | Process model, storage layout, setup and boot flow. |
| [`docs/BASE.md`](docs/BASE.md) | The real base image: hashes, partitions, fstab, kernel limits. |
| [`docs/FRAMEWORK-FIXES-LOG.md`](docs/FRAMEWORK-FIXES-LOG.md) | Every crash observed and the fix, with exact log lines. |
| [`docs/RELEASE-NOTES.md`](docs/RELEASE-NOTES.md) | What this release does and does not do. |
| [`docs/GSI-INSPECTION.md`](docs/GSI-INSPECTION.md) | Contents of the ColorOS GSI. |

## Licensing

* C17VM source: MIT (see `LICENSE`).
* Google's system image and emulator are downloaded at setup time and remain
  subject to Google's terms; they are not redistributed here.
* The ColorOS GSI is downloaded from AxisGSI and is not redistributed here.
* `qemu-patches/` is GPLv2, as is QEMU.
* C17VM is not affiliated with OPPO, Google, AxisGSI or QEMU.
