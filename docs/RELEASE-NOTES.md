# C17VM v0.2.0

This release replaces the "bring your own base" flow with a single **Set Up
C17VM** button. The app downloads the Android 17 ARM64 base, Google's emulator
and the ColorOS 17 GSI into
`~/Library/Application Support/C17VM`, verifies them and boots the plain base
first. No Terminal, no Homebrew, no SDK manager.

## What is new

* **Set Up C17VM** button and sheet with per-file progress, speed, pause and
  resume.
* Downloads survive interruption: a `.part` file plus `ETag`/`Last-Modified`
  sidecar is resumed with `Range` + `If-Range`.
* Disk-space check before every download and before extraction, including the
  ZIP64 uncompressed size (the GSI expands to 6.85 GB).
* SHA-256 verification of every archive against a pinned hash, followed by
  structural validation (GPT `EFI PART`, ext4 magic `53ef`, executable
  emulator).
* Everything lives under `~/Library/Application Support/C17VM`; the storage
  root is also a valid `ANDROID_SDK_ROOT`, so the emulator finds the images.
* **Android 17 base** and **ColorOS 17 GSI** modes, with the base selected by
  default. The base is the first thing to boot.
* Kernel console (`logs/kernel.log`) and logcat (`logs/logcat.log`) are captured
  for every run and can be opened from the app.
* Manual **Import GSI…** is still available as a backup and feeds the same
  install location.
* The virtual fingerprint button now talks to the emulator console
  (`finger touch`), which works with the emulator's own fingerprint HAL.

## Verified for this release

* SHA-256 implementation matches `sha256sum` on the base, emulator and GSI
  archives.
* A base download killed at 758,267,904 bytes resumed to 865,756,849 bytes and
  passed verification.
* A 3.4 GB GSI download resumed, verified (`13919439…45552`), extracted to
  6,851,592,192 bytes and passed the ext4 check.
* A corrupted archive is rejected; a download that does not fit is refused
  before any bytes are written (`need 2.37 GB, have 67.1 MB`).
* `C17VM.app` and `C17VM.dmg` build on `macos-15` (arm64), the DMG verifies,
  and `c17vm-setup` runs from a copy installed out of the mounted DMG.
* From that fresh DMG install the setup downloads the Android 17 base
  (865,756,849 bytes in about 40 s) and the emulator (417,393,611 bytes in
  about 17 s), verifies both SHA-256 values, extracts them into
  `$RUNNER_TEMP/c17vm-home`, reports `base ready` / `emulator ready` and writes
  `avd/C17VM.avd/config.ini`.
* On a clean local home (`prepare all`) the same code path installs base,
  emulator **and** the ColorOS GSI: `status` prints `base ready`,
  `emulator ready`, `gsi ready`, the downloads directory is empty afterwards,
  `gsi/…/system.img` is 6,851,592,192 bytes with ext4 magic `53ef`, and
  `emulator/emulator` is executable.

## What still fails

* **Android does not boot on either machine used for this work.** The Linux
  x86_64 host has no macOS, HVF or `/dev/kvm`; the emulator accepts the arm64
  image there but exits at `qemu-system-aarch64: PCI bus not available for hda`
  because the x86_64 build of `ranchu` has no PCI bus and the emulator always
  emits `-soundhw`.
* **The screen is not wired up.** The emulator's headless QEMU rejects VNC
  (`VNC supports only guest GPU, add "-gpu guest" option`) even with
  `-gpu guest` present, so the app's screen view stays empty. Kernel log and
  logcat do work.
* **The arm64 macOS runner cannot virtualise.** It is a VM without nested
  virtualisation, so the emulator reaches QEMU and stops with
  `HVF error: HV_UNSUPPORTED` / `failed to initialize HVF: Invalid argument`.
  The app now retries with `-accel off` plus `ANDROID_I_WANT_MY_TCG=yes` in
  that case, but a TCG boot of Android 17 was not observed to completion, so
  boot is **not** claimed. On a
  real Apple Silicon Mac with Hypervisor.framework the HVF path is the one that
  runs.
* **The ColorOS GSI is not booted.** The GSI is a raw ext4 `system.img`, while
  the Android 17 vendor fstab mounts `/system` from a logical partition inside
  `super`. Mode "ColorOS 17 GSI" therefore refuses to start with an explanation
  instead of showing a black screen. The fix (building a `super` image with
  `lpmake`) is described in `docs/GSI-BOOT.md` and is not implemented.
* Milestones 3–9 (system_server, lock screen, input, audio, fingerprint,
  camera, all-from-the-app) are blocked by the two items above and are not
  claimed.

The `macos-15` CI job runs the same setup and a real base boot attempt on
Apple Silicon; its `boot-logs` artifact contains `boot.log` for that run. Treat
those logs, not this text, as the source of truth for whether the base boots.

## Install

1. Open `C17VM.dmg` and drag **C17VM** to Applications.
2. Launch it and click **Set Up C17VM**. About 16 GB of free space is needed
   at peak (10.3 GB for the GSI step).
3. Leave **Android 17 base** selected and press Start.

Requirements: Apple Silicon Mac, macOS 14 or later. Intel Macs are not
supported: the base and the GSI are arm64.
