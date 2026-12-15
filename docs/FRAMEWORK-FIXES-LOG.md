# Fixes log

This file records **actually applied** fixes, each tied to a real log line and
a re-test. No Android boot has completed yet, so there are no guest-side
framework entries; the entries below are the setup and launcher failures that
were observed and fixed while making setup work.

Do not add speculative entries here. The anticipated guest-side first pass
lives in [`FRAMEWORK-FIXES.md`](FRAMEWORK-FIXES.md).

## Template

```
### Fix N — <short title>

- Milestone: <1..9>
- Trigger (exact log):
    <paste the serial/logcat line>
- Diagnosis:
    <missing service / library / property>
- Change:
    <file(s) and what changed>
- Re-test:
    <command and result; did system_server stay up past the previous point?>
```

## Entries

### Fix 1 — download reported a truncated file that was complete

- Stage: setup, `prepare base`
- Trigger (exact output):
    `failed: Download ended early: expected 864925289 bytes, received 865756849.`
- Diagnosis: `URLSession` negotiated gzip and decoded it transparently.
  `expectedContentLength` was the *compressed* length (864,925,289) while the
  bytes written to disk were the real 865,756,849-byte zip. The truncation
  check compared the two.
- Change: `Downloader.swift` sends `Accept-Encoding: identity`, and
  `SetupCore` passes the catalog size as the authoritative total.
- Re-test: `prepare base` completed at `100% 865.8 MB of 865.8 MB`, SHA-256
  matched `ffccd67f…0c57e`, extraction validated.

### Fix 2 — `_MultiHandle deallocated with non-zero retain count`

- Stage: setup, end of any download (swift-corelibs-foundation)
- Trigger (exact output):
    `Object 0x758c5c005be0 of class _MultiHandle deallocated with non-zero retain count 2.`
- Diagnosis: the delegate-backed `URLSession` was invalidated from inside its
  own `didCompleteWithError` callback. The libcurl multi handle was released
  twice and the process aborted before verification.
- Change: `Downloader.finish` no longer invalidates the session from the
  callback. Sessions are appended to `retainedSessions` and released at process
  exit (at most three per setup run).
- Re-test: the 3.4 GB GSI resumed, verified and extracted with no crash.

### Fix 3 — emulator could not create its audio device (x86_64 host only)

- Stage: boot, base image
- Trigger (exact output):
    `qemu-system-aarch64: PCI bus not available for hda`
    (and `… for virtio-snd-pci` before that)
- Diagnosis: the emulator adds `-soundhw`, which QEMU processes before the
  machine's PCI bus exists. This x86_64 build of `ranchu` has no PCI bus. The
  device set is chosen from the host architecture; Apple Silicon asks for
  `virtio-*-device` instead.
- Change: none possible in the app. `VirtioSndCard` was turned off in a test
  copy of `advancedFeatures.ini`, which moved the failure from
  `virtio-snd-pci` to `hda`; audio cannot be disabled from the AVD config
  because the emulator always emits `-soundhw`. Documented in
  `docs/MILESTONES.md` as the blocker for x86_64 hosts.
- Re-test: not possible on this host; the `macos-15` CI job is the re-test.

### Fix 4 — GLES renderer failed before QEMU started

- Stage: boot, emulator startup
- Trigger (exact output):
    `Failed to find exactly 1 GLES 2.x config: found 0.`
    `Could not start renderer`
    `Vulkan Loader … Failed to open JSON file …/qemu/linux-x86_64/lib/qemu/lib64/vulkan/lvp_icd.json`
- Diagnosis: the emulator resolves its data directory relative to `argv[0]`.
  Running `qemu/linux-x86_64/qemu-system-aarch64` directly made it look for
  `lib64/` under `qemu/linux-x86_64/lib/qemu/`.
- Change: for the Linux experiment, a symlink
  `qemu/linux-x86_64/lib/qemu -> emulator root` restored the paths. The app
  launches the top-level `emulator` binary, which computes the paths correctly.
- Re-test: renderer initialised, QEMU reached device creation (then hit fix 3).

### Fix 5 — `Another emulator instance is running`

- Stage: boot, repeated attempts
- Trigger (exact output):
    `ERROR | Another emulator instance is running. Please close it or run all emulators with -read-only flag.`
- Diagnosis: the previous QEMU process survived its frontend and left
  `~/.android/avd/running/pid_*.ini` and `*.lock` files.
- Change: `EmulatorLauncher.stop()` terminates the child and the app's Reset
  removes `snapshots`, `*.lock`, `multiinstance.lock` and the qcow2 overlays.
- Re-test: subsequent launches started cleanly.

### Fix 6 — ZIP64 entry size

- Stage: setup, GSI extraction
- Trigger: the central directory reported `system.img` as 0 bytes / 4 GiB-1
  without ZIP64 parsing.
- Diagnosis: the GSI's `system.img` is 6,851,592,192 bytes, so its size lives
  in the ZIP64 extra field (`0x0001`), not the 32-bit field.
- Change: `ZipInfo.swift` reads the ZIP64 end-of-central-directory locator and
  the per-entry extra field.
- Re-test: `inspect gsi.zip` prints `6851592192 system.img`; extraction
  produced a 6,851,592,192-byte file with ext4 magic `53ef`.
