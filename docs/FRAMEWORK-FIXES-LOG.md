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

### Fix 7 — `prepare base` downloaded the GSI (uninitialised array in the CLI)

- Stage: setup, any `prepare <item>` call
- Trigger (exact output, CI run 49485233265 and reproduced here):
    ```
    free disk:  47.01 GB
      base     idle
    prepare base exit: 0
    find: /Users/runner/work/_temp/c17vm-home: No such file or directory
    ```
    With temporary breadcrumbs the cause was visible:
    ```
    prepare: target=base items=-1152921504606846951
    prepare: start gsi
    ```
- Diagnosis: the CLI was a `main.swift` with top-level `await` and a local
  `let items: [SetupItem]` initialised in an `if/else` chain. The compiler
  produced code that read the array before it was written, so the count was
  garbage and the loop ran over whatever memory followed. The same binary
  printed correct output for `paths`, which is why the bug looked like a
  silent no-op.
- Change: the whole command surface moved to `tools/c17vm-setup/CLI.swift`
  with `@main struct C17VMSetup { static func main() async throws }`, and
  `build-cli.sh` compiles it with `-parse-as-library`. No top-level code
  remains.
- Re-test: `prepare base` prints the base URL, 865,756,849 bytes, and
  `done (ready Installed.)`; `prepare all` installs base, emulator and GSI.

### Fix 8 — Free space read as 0 for a directory that did not exist yet

- Stage: setup, `paths` and the disk preflight
- Trigger (exact output):
    `free disk:  Zero KB`
- Diagnosis: `attributesOfFileSystem` fails for a path that does not exist, and
  `freeSpace` turned that failure into `0`. The preflight then either blocked a
  legitimate download or printed "Zero KB".
- Change: `SetupCore.freeSpace` walks up to the nearest existing ancestor and
  returns `-1` when the volume cannot be queried; `requireSpace` skips the check
  when the value is unknown.
- Re-test: `free disk: 47.02 GB` on a fresh CI home, `52.67 GB` locally.

### Fix 9 — Extraction failed with "The file doesn't exist."

- Stage: setup, extract
- Trigger (exact output):
    `0% Extracting…` then
    `failed: The operation could not be completed. The file doesn't exist.`
- Diagnosis: `runUnzip` hard-coded `/usr/bin/unzip`; on a host without it,
  `Process.run()` throws a generic Foundation error that names no tool.
- Change: the tool is checked before launch and reported as
  `SetupError.toolMissing("/usr/bin/unzip")`; `C17VM_UNZIP` overrides the path
  for test environments.
- Re-test: with unzip present, base extracted to 2.04 GB and the GSI's
  `system.img` to 6,851,592,192 bytes.

### Fix 10 — CI treated a passing `status` check as a failure

- Stage: CI, macOS job
- Trigger: the step ended with `##[error]Process completed with exit code 1`
  immediately after a `status` line that showed `base ready`, `emulator ready`.
- Diagnosis: `status` exits 1 while the GSI is missing, and
  `set -o pipefail` made `status | grep -q "base     ready"` fail even though
  grep matched.
- Change: the job captures the output first (`status_out=$("$APP" status || true)`)
  and greps the string.
- Re-test: the `macos` job passes and reaches the AVD and boot steps.

### Fix 11 — HVF unavailable inside a VM aborted the boot

- Stage: boot, emulator startup (macOS CI)
- Trigger (exact output from the `macos-15` runner):
    ```
    HVF error: HV_UNSUPPORTED
    qemu-system-aarch64-headless: failed to initialize HVF: Invalid argument
    WARNING | QEMU main loop exits abnormally with code 1
    ```
- Diagnosis: GitHub's arm64 runners are themselves VMs without nested
  virtualisation, so Hypervisor.framework refuses to initialise. The launcher
  treated the immediate exit as "VNC passthrough unavailable" and retried with
  the same accelerator, so the second attempt failed the same way.
- Change: `EmulatorLauncher.start` reads the emulator log after the 5 s probe;
  when it contains `HVF`/`HV_UNSUPPORTED` it relaunches with `-accel off`
  (TCG) and says so in the log before falling back to the screen-less retry.
- Re-test: the fallback is in place; a TCG boot of Android 17 was not observed
  to completion, so milestone 1 stays unverified.

### Fix 12 — `logs/emulator.log` was always empty, so the retry ladder could not see HVF

- Stage: boot, launcher
- Trigger: after the first HVF fallback was added, the `macos` run still showed
  three identical `HVF error: HV_UNSUPPORTED` blocks and no retry message, and
  `logs/emulator.log` contained nothing.
- Diagnosis: two separate faults.
  1. The pipe readers forwarded the emulator's output to `onLog` but never
     wrote it to `logHandle`, so `emulator.log` stayed empty and the launcher's
     `logTail` always returned `""`.
  2. `settle()` only called `usleep`, so the run loop never ran and the pipe
     readers never fired during the 5 s probe.
- Change: the readers now write the raw bytes to the log as well as forward
  lines; `settle()` pumps the run loop and drains both pipes after the process
  exits.
- Re-test: a fake emulator that prints `HVF error: HV_UNSUPPORTED` and exits
  now produces
  `Hardware virtualisation is unavailable; retrying with software emulation.
  This is slow.`, and `emulator.log` contains one copy of each attempt.

### Fix 13 — `-accel off` is refused unless TCG is forced

- Stage: boot, software fallback
- Trigger (exact output):
    `ERROR | Software CPU emulation (-accel off) is not supported. A hardware
    CPU accelerator is required (or set ANDROID_I_WANT_MY_TCG=yes to force TCG
    software emulation).`
- Diagnosis: the emulator gates TCG behind an environment variable even though
  the binary contains the TCG accelerator.
- Change: `launch` sets `ANDROID_I_WANT_MY_TCG=yes` whenever `accelOff` is used.
- Re-test: a fake emulator that prints `HVF error: HV_UNSUPPORTED` shows the
  second launch with `-accel off` and `ANDROID_I_WANT_MY_TCG=yes`. On the macOS
  runner the TCG attempt now starts QEMU instead of being refused, but a full
  Android boot under TCG was not observed, so milestone 1 stays unverified.

### Known, not fixed — VNC passthrough is rejected by the emulator

- Stage: boot, screen
- Trigger (exact output):
    `qemu-system-aarch64-headless: VNC supports only guest GPU, add "-gpu
    guest" option`
- Observation: the same message appears with `-gpu guest` already on the
  command line, and without `-vnc` the emulator starts normally. The bundled
  `qemu-system-aarch64-headless` therefore refuses QEMU's VNC server for this
  image.
- Consequence: `ScreenView` receives nothing from the VNC client; the app can
  still show the kernel log and logcat.
- Next step: read frames from the emulator's gRPC service
  (`-grpc 8554`) instead of VNC. Not implemented.
