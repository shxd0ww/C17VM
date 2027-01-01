# C17VM v0.3.0

This release makes **Set Up C17VM** complete and hands the screen over to adb.
One button installs the Android 17 ARM64 base, Google's emulator, adb
(`platform-tools`) and the ColorOS 17 GSI into
`~/Library/Application Support/C17VM`; then the plain base boots first and the
ColorOS GSI boots from a super image that the app builds itself.

Nothing here needs Terminal, Homebrew or the Android SDK manager.

## What is new

* **Set Up C17VM installs four items**, not three: the base, the emulator,
  `platform-tools` (adb) and the ColorOS GSI. Each has progress, speed, pause,
  resume, a disk-space preflight and a pinned SHA-256.
* **Files are identified from their content.** A `.zip` is opened and the
  members are peeks at: GPT headers, ext4 superblocks, gzip names, ELF magics.
  A download called `download-9f3a71.zip` lands in the right place, and a file
  named `vendor.img` that is really a system image is reported as wrong instead
  of being accepted.
* **Downloads folder watcher.** When a base, GSI, emulator or adb archive shows
  up in `~/Downloads`, the main window offers to import it. Import stays
  available as a backup through **Import File…**.
* **The ColorOS GSI now has a home: a super image built by the app.**
  `SuperImageBuilder` writes an AOSP liblp v1.0 super partition containing the
  6,851,592,192-byte GSI as the logical `system` partition, inside a GPT disk
  that keeps the base's `vbmeta`. It is written once, verified by reading it
  back, and reused after that.
* **The screen comes from adb.** `adb exec-out screencap -p` supplies frames;
  clicks, drags and keys go back through `adb shell input`. The VNC client is
  gone: the emulator's headless QEMU refused VNC, so it could never have
  produced a frame.
* **A file checklist in the window.** Every required file is listed with its
  real type and the reason when it is missing, so "nothing happens" is gone.
* **Copy Diagnostics** puts the launch command, the serial console, logcat, the
  checklist and the guest screen size on the clipboard and in
  `logs/diagnostics.txt`.
* Two AVDs: `C17VM` (base) and `C17VM-GSI` (super image), both
  `1256x2760 @ 445 dpi`.

## Crashes found and fixed while testing on the real archives

These were not cosmetic. Each is described in
[`docs/MILESTONES.md`](MILESTONES.md) with the log that showed it.

1. **Every import hung forever.** `ZipPeek` kept the parent's copy of the pipe
   write end open, so reading a member smaller than the read buffer never saw
   EOF. Import of the 865 MB base and the 16 MB platform-tools archive both
   blocked indefinitely. The write end is now closed in the parent.
2. **Importing deleted the user's own file.** `install` removed the archive
   without checking where it came from, so importing the same zip twice failed
   with "not a C17VM component". Only archives inside C17VM's `downloads/` are
   deleted now.
3. **SHA-256 ran at about 1 MB/s.** A per-byte Swift loop with a fresh array per
   64-byte block made an 865 MB hash take longer than 15 minutes. CryptoKit is
   used on macOS; the fallback hashes blocks without allocating. The same file
   now hashes in 4.6 s and matches `ffccd67f…0c57e`.
4. **`prepare platformTools` was rejected** by the CLI's item lookup, because it
   compared a lowercased name with a camelCase `rawValue`. Caught by CI, fixed
   by case-folding both sides.
5. **The screen had no source at all.** VNC is replaced by adb screencap.
6. **A failed launch reported the wrong cause.** The app quoted
   `ERROR | Unable to connect to adb daemon on port: 5037`, printed before QEMU
   starts, instead of `HVF error: HV_UNSUPPORTED`. The launcher now prefers the
   fatal line, and when the hypervisor is missing twice it says so with
   `kern.hv_support`.
7. **`screen` and `diagnostics` hung forever.** `adb get-state` starts the adb
   server, the server inherits the pipe's write end, so `availableData` never
   sees EOF and the 5 s deadline was only checked after a read returned. This
   is the same class of bug as the ZIP hang. All child-process reads now go
   through `ProcessIO`, which runs the read on its own thread and escalates
   terminate → kill. Diagnostics on a home with no adb server returned in
   0.13 s afterwards (it did not return at all before).

## Verified for this release

On a Linux x86_64 host, against the real archives:

* `identify` on the base archive reports five roles resolved by content:
  `metadataKey`, `kernel`, `ramdisk`, `system` (GPT with `vbmeta` and `super`),
  `vendor`, and the archive kind `androidBase`.
* `import` of that renamed archive into a clean home installs all five files,
  passes the checklist, and leaves the source file untouched.
* `prepare platformTools` installs `adb`; `checklist` prints `[OK  ] adb`.
* The super image is built and re-verified:
  `super 6853492736 bytes, system 6851592192 bytes at 1048576, 1 partition(s)`.
  An independent Python parse of the same file confirms the GPT, both geometry
  SHA-256s, the metadata header and table SHA-256s, the `system` extent and the
  first MiB of the GSI.
* A file dropped into a watched folder is offered for import.

From a DMG installed on the arm64 `macos-15` runner (CI):

* `C17VM.app` and `C17VM.dmg` build, the DMG verifies, and
  `c17vm-setup` runs from a copy installed out of the mounted DMG.
* `prepare base`, `prepare emulator` and `prepare platformTools` install from
  that copy; `base`, `emulator` and `adb` report `ready`; the two AVDs are
  written with `hw.lcd.width=1256`, `hw.lcd.height=2760`, `hw.lcd.density=445`.
* `prepare gsi`, `super` and the GSI checklist complete. An interrupted
  download resumed at `36% 1.24 GB of 3.44 GB` instead of restarting, and the
  resumed file matched the pinned SHA-256 `13919439…45552`. On the runner the
  super image is byte-identical in size to the local build:
  `super 6853492736 bytes, system 6851592192 bytes at 1048576, 1 partition(s)`.
* The installed app prints both emulator command lines, and CI asserts them:
  hardware mode passes no accelerator, software mode passes
  `-accel off -feature -HVF -qemu -accel tcg` with
  `ANDROID_I_WANT_MY_TCG=yes`.
* The emulator accepts the ColorOS AVD: `Found systemPath …/c17gsi/arm64-v8a/`,
  `androidboot.qemu.avd_name=C17VM-GSI`, `androidboot.qemu.skin=1256x2760`.
  It stops at the hypervisor, not at the image.

8. **A stopped VM kept running, and its output pipe never closed.** The
   `emulator` binary execs `qemu-system-aarch64-headless`; killing the launcher
   left that child alive, holding the inherited stdout. A CI boot step with a
   15 minute window was still running after 52 minutes because `boot | tee log`
   waited for EOF. `stop()` and the software retry now kill leftover QEMU
   processes whose command line names this launcher's AVD.

## What still fails

* **No Android has booted anywhere yet.** I could not observe a boot on the
  machine this release was built on: it is Linux x86_64 with no macOS, no
  Hypervisor.framework and no `/dev/kvm`. The arm64 `macos-15` runner is itself
  a VM without nested virtualisation, so the emulator stops at
  `HVF error: HV_UNSUPPORTED` / `failed to initialize HVF: Invalid argument`.
  The app retries there with `-accel off`, `-qemu -accel tcg` and
  `ANDROID_I_WANT_MY_TCG=yes`; whether software emulation of API 37 reaches the
  launcher is **not** known.
* **The screen, touch, keys, audio, fingerprint and camera are therefore
  unproven.** The code paths exist (`adb screencap`, `adb shell input`,
  `finger touch` on the emulator console) but no frame has been seen. Milestones
  1–9 in [`docs/MILESTONES.md`](MILESTONES.md) stay **Not verified**.
* **The super image is structurally verified, not boot-verified.** Android
  accepting it is exactly what milestone 2 tests.
* **A real Apple Silicon Mac has not run this build.** If Hypervisor.framework
  is available there, the HVF path is the one that runs; that is the next thing
  to try, and `Copy Diagnostics` will contain the serial console if it fails.

Treat the `boot-logs` artifact of the `macos` job as the source of truth for
how far a boot gets. This release does not claim a working phone.

## Install

1. Open `C17VM.dmg` and drag **C17VM** to Applications.
2. Launch it and click **Set Up C17VM**. Peak disk use is about 17 GB (the GSI
   step needs 10.3 GB, the super image another 6.9 GB).
3. Leave **Android 17 base** selected and press **Start**.
4. If anything fails, press **Copy Diagnostics** and attach the text.

Requirements: Apple Silicon Mac, macOS 14 or later. Intel Macs are not
supported: the base and the GSI are arm64.
