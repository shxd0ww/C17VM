# Milestones — evidence, not intentions

Legend:

* **Verified here** — the behaviour was reproduced in this session and the log
  or command output is quoted below.
* **Verified in CI** — reproduced by `.github/workflows/build.yml` on
  `macos-15` (Apple Silicon) or `ubuntu-latest`; the run is linked.
* **Not verified** — no successful run exists. The reason is stated.

## Where this work was done

The interactive work ran on **Linux x86_64**, not on an Apple Silicon Mac. The
arm64 macOS half is covered by the `macos` CI job, which builds the app, builds
the DMG, installs it and runs the setup from the installed bundle. The setup
pipeline that needs the 6.85 GB GSI runs in the `gsi-setup` job on
`ubuntu-latest` (container `swift:6.2`), because it has the disk headroom; it
is the same `SetupCore` the app uses.

```
$ uname -a
Linux runtime-… 6.8.0-1055-gke #61-Ubuntu SMP … x86_64 GNU/Linux
$ sw_vers
bash: sw_vers: command not found
$ sysctl kern.hv_support
sysctl: cannot stat /proc/sys/kern/hv_support: No such file or directory
$ ls /dev/kvm
ls: cannot access '/dev/kvm': No such file or directory
```

There is no macOS, no Hypervisor.framework, no Apple Silicon and no hardware
virtualisation. The setup engine, hashes, ZIP handling, disk preflight and the
emulator launch path are testable here; the Android UI is not.

## Status

| # | Milestone | Status | Evidence / blocker |
| --- | --- | --- | --- |
| 0 | GSI downloaded, hashed, inspected | **Verified here** | 3,435,589,433 bytes, SHA-256 `13919439…45552`; one entry `system.img`, 6,851,592,192 bytes, ext4 magic `53ef` at offset 1080 |
| 0b | Real Android 17 ARM64 base exists and matches its hash | **Verified here** | `arm64-v8a-37.0_r06.zip`, 865,756,849 bytes, SHA-256 `ffccd67f…0c57e`, 20 entries, 2.04 GB extracted, `ro.build.version.sdk=37` |
| 0c | Setup downloads resume after interruption | **Verified here** | Killed at 758,267,904 bytes; next run sent `Range`, finished at 865,756,849 and passed SHA-256 |
| 0d | Setup verifies SHA-256 and rejects bad archives | **Verified here** | Matching hash for base/emulator/GSI; 1 MiB of random data reported `79e81a17…` vs expected `ffccd67f…` and was rejected |
| 0e | Disk preflight stops before downloading | **Verified here** | On a 64 MB filesystem: `Not enough free disk space: need 2.37 GB, have 67.1 MB`, no bytes downloaded |
| 0f | ZIP64 (>4 GiB entry) is read correctly | **Verified here** | GSI central directory reports `6851592192` bytes for `system.img` |
| 0g | Emulator and base install into Application Support | **Verified here** and **Verified in CI** | Locally `/tmp/e2e`: `base ready`, `emulator ready`, `gsi ready`, `downloads/` empty afterwards. In CI on arm64 macOS the same two items report `ready` and `emulator/emulator` is executable |
| 0h | `C17VM.app` + DMG build and install on arm64 macOS | **Verified in CI** | `macos` job: build, `hdiutil verify`, copy from the mounted DMG, then `c17vm-setup` from the installed bundle downloads base (865,756,849 bytes, 40 s) and emulator (417,393,611 bytes, 17 s) into `$RUNNER_TEMP/c17vm-home` and writes `avd/C17VM.avd/config.ini` |
| 0i | `prepare` fetches the item it was asked for | **Verified here** | Before fix 7 the same call printed `items=-1152921504606846951` and downloaded the GSI; after the move to `@main`, `prepare base` prints the base URL and size and stops at base |
| 0j | Files are identified from their bytes, not their names | **Verified here** | `/tmp/renamed-9f3a71.zip` (the base with a meaningless name) → `archive: androidBase`, five roles resolved by GPT/gzip/ext4 peeks |
| 0k | A renamed archive imports into a clean home | **Verified here** | `import /tmp/renamed-9f3a71.zip` → `imported base: Installed from renamed-9f3a71.zip.`, all five files present, `checklist` all `OK`, and the source file still on disk |
| 0l | A file dropped into Downloads is offered | **Verified here** | `C17VM_DOWNLOADS=/tmp/watchdl watch 20` → `platformTools 9571024 /tmp/watchdl/some-platform-tools.zip` |
| 0m | Super image holds the GSI byte for byte | **Verified here** | `super: super 6853492736 bytes, system 6851592192 bytes at 1048576, 1 partition(s)`; an independent Python parse of the same file checks the GPT, both geometry SHA-256s, the metadata header and table SHA-256s, the `system` extent (`13382016` sectors) and the first MiB against the GSI |
| 0r | An interrupted download resumes | **Verified here** | `prepare gsi` was killed at 1,242,866,640 bytes of 3,435,589,433. The next run printed `36% 1.24 GB of 3.44 GB` instead of 0%, the `.part` file kept growing, `Verifying SHA-256…` passed against the pinned `13919439…45552` (the installed folder is named after that digest) and the 6.4 GB `system.img` was installed |
| 0o | The whole setup pipeline passes in CI | **Verified in CI** | `gsi-setup` job, run [51909772939](https://github.com/shxd0ww/C17VM/actions/runs/51909772939): `prepare gsi` → `verify gsi` → ext4 magic → `prepare base` → `verify base` → `identify` a renamed base → `import` it into a clean home → `import` a renamed GSI → `super` → independent Python parse → `watch` → corrupt-archive, disk-preflight and junk-file rejections, all green |
| 0p | The emulator accepts the ColorOS AVD | **Verified in CI** | `macos` job: `Found systemPath …/system-images/android-37.0/c17gsi/arm64-v8a/`, `androidboot.qemu.avd_name=C17VM-GSI`, `androidboot.qemu.skin=1256x2760`. The run then stops at the hypervisor, not at the image |
| 0q | A failed launch names the real cause | **Verified in CI** | Before the fix the app reported `The emulator failed to launch: ERROR | Unable to connect to adb daemon on port: 5037`, a line printed before QEMU starts. The launcher now prefers `HV_UNSUPPORTED` / `failed to initialize` / `main loop exits abnormally` over that noise |
| 0n | adb is installed and can read the guest screen | **Verified here (install)** / **Not verified (frames)** | `platformTools ready`, `platform-tools/adb` executable, `checklist` → `[OK  ] adb Executable.`. `adb exec-out screencap` cannot be tried here: no guest has ever booted |
| 1 | Plain Android 17 base boots | **Not verified** | On this host QEMU exits at device creation (`PCI bus not available for hda`). On the arm64 macOS runner the emulator reaches QEMU and then fails on the hypervisor: `HVF error: HV_UNSUPPORTED` / `failed to initialize HVF`. See below |
| 2 | GSI mounts and init runs | **Blocked by 1** | The super image that carries the GSI as a logical `system` partition now exists and is verified (row 0m), so this is no longer a format problem. It waits on milestone 1 |
| 3 | `system_server` stays up | **Not verified** | Blocked by 1 and 2 |
| 4 | Lock screen and launcher | **Not verified** | Blocked by 1 and 2 |
| 5 | Keyboard and touch | **Not verified** | Blocked by 1 |
| 6 | Speaker and microphone | **Not verified** | Blocked by 1 |
| 7 | Fingerprint enroll / unlock | **Not verified** | Blocked by 1. The app now sends `finger touch` over the emulator console instead of a custom HAL |
| 8 | Camera preview / photo / video | **Not verified** | Not implemented on the emulator backend; the old virtual-camera HAL belonged to the custom QEMU device |
| 9 | Everything from inside the app | **Not verified** | Blocked by 1–8 |

## Crashes found and fixed in this session

Each one was reproduced on the real archives, and the fix was checked against
the same input.

### 1. Every import hung forever (fixed)

`ZipPeek` ran `unzip -p` and read its output through a `Pipe`. The parent kept
its own copy of the pipe's write end open, so `availableData` never saw EOF; any
member smaller than the 4096-byte read (every file except the big images)
blocked the whole import. The trace stopped right after the archive was
recognised:

```
[trace] ensure
[trace] kind
[trace] kind=zip
…  no further output, killed after 15 minutes
```

Fix: close the write end in the parent (`try? pipe.fileHandleForWriting.close()`),
read until EOF or a 20 s deadline, close the read end, then terminate. The same
import now prints `inventory=… members=…` immediately and finishes.

### 2. Importing deleted the user's own file (fixed)

`install` removed the archive after a successful install without checking where
it came from. The second import of the same zip then failed with
`… is not a C17VM component: it holds no Android base, GSI, emulator or adb.`
because the file no longer existed.

Fix: only delete archives inside C17VM's own `downloads/`
(`isOwnedArchive`). A file the user imported stays where it is; the app offers
to delete it afterwards instead.

### 3. SHA-256 ran at about 1 MB/s (fixed)

The hasher was a per-byte Swift loop that allocated a fresh array for every
64-byte block, so 865 MB did not finish inside 15 minutes and the CLI looked
hung.

```
$ time c17vm-setup identify base.zip     # before
(no output, killed after 900 s)
```

Fix: use CryptoKit on macOS, and a block-based fallback without per-block
allocation elsewhere.

```
$ time ./dist/c17vm-setup identify /tmp/dl/base.zip   # after
…
real    0m5.163s
$ sha256sum /tmp/dl/base.zip
ffccd67f6e26b1f4911854ba4e8510b2990ab6c71af33f71864d38bf5d80c57e
```

(The pinned hash in `SetupCatalog` matches.)

### 4. `prepare platformTools` was rejected (fixed)

CI: `usage: c17vm-setup <command> [item] … ##[error]Process completed with exit
code 2`. The item lookup compared `name.lowercased()` against `rawValue`
(`platformTools`), which never matches. Fix: case-fold both sides. `prepare
platformTools` now installs `adb` (9,571,024 bytes archive) and `checklist`
prints `[OK  ] adb`.

### 5. The screen had no source (replaced, not patched)

VNC was refused by the emulator's headless QEMU, so `VNCClient` could never
produce a frame. It is deleted; frames now come from `adb exec-out screencap -p`
and input goes back through `adb shell input`. This cannot be confirmed until a
guest boots (milestone 1).

## Why the base did not boot

The only real Android 17 ARM64 base is Google's emulator system image. It needs
the `ranchu` machine and goldfish devices, so it must be run by Google's
emulator, not by upstream QEMU `virt`. That is what the app now does.

On this x86_64 host the emulator's own QEMU frontend accepts the arm64 image
when it is launched through `qemu/linux-x86_64/qemu-system-aarch64` (the
`emulator` launcher refuses cross-architecture AVDs). It gets as far as building
the QEMU command line, then exits:

```
INFO  | Concatenated QEMU options: … -machine type=ranchu -smp cores=4 -m 4096
        … -device virtio-blk-device,drive=system …
        … -L lib/pc-bios -soundhw hda:input=off,output=off -append '…' -android-hw …
qemu-system-aarch64: PCI bus not available for hda
WARNING | QEMU main loop exits abnormally with code 1
```

`-soundhw` is processed before the machine's PCI bus exists, and this x86_64
build of `ranchu` has no PCI bus. The device set is chosen from the **host**
architecture: on Apple Silicon the emulator asks for the arm64 device set
(`virtio-*-device`), which is why the same code path is expected to work on the
target Mac but cannot be exercised here.

The arm64 macOS runner gets further: the emulator accepts the AVD, builds the
QEMU command line, prints the full `androidboot.*` set and then stops because
the runner is a VM without nested virtualisation:

```
INFO  | Found systemPath …/system-images/android-37.0/default/arm64-v8a/
INFO  | emuglConfig_init: vulkan_mode_selected:lavapipe gles_mode_selected:swangle
INFO  |   androidboot.qemu.avd_name=C17VM
HVF error: HV_UNSUPPORTED
qemu-system-aarch64-headless: failed to initialize HVF: Invalid argument
WARNING | QEMU main loop exits abnormally with code 1
```

`EmulatorLauncher` retries with `-accel off` and `ANDROID_I_WANT_MY_TCG=yes`
when it sees this, and the retry does start the kernel. From run
[51929161844](https://github.com/shxd0ww/C17VM/actions/runs/51929161844), the
`boot-base.log` shows the retry taking over and Android's `init` running:

```
INFO  | Feature 'HVF' (4) is overridden to 'disabled'
[    2.794044][    T1] init: init first stage started!
```

Software emulation is roughly **180× slower** on that runner: after 900 s of wall
clock the guest clock had only reached 4.94 s (the last kernel timestamp in the
log), and the process was still printing kernel messages when the job killed it.
A full Android 17 userspace boot at that rate needs hours, so the base reaches
`init` but not `zygote` or `surfaceflinger` inside a CI window. Milestone 1 is
therefore **partly verified**: the same command line, image and AVD start a
kernel; what is unproven is the GUI boot, which needs Hypervisor.framework.

Two bugs came out of that same log:

* The retry's failure was reported as "This Mac cannot virtualise an arm64
  guest", although HVF had been disabled successfully and the retry died for a
  different reason. The check read the whole log, including the first attempt's
  `HVF error`. It now reads only the bytes written after the retry began.
* The GSI step in the run after that produced 9 KB of console and no boot: the
  emulator reported `HVF error: HV_UNSUPPORTED` and then kept the wrapper alive
  for its 10-20 s shutdown grace, so `start()` saw a live process, reported a
  running emulator, and never retried in software. The log now decides, not
  `isRunning`. `scripts/test-hvf-fallback.sh` drives the CLI with an emulator
  that prints the HVF error and lingers 15 s, and asserts the retry happens and
  reaches `init first stage`.
* The base boot on the same run reached `SystemServer: Entered the Android
  system server!` (guest 358 s) under software emulation, with 1.3 MB of
  logcat, so the guest userspace does run without a hypervisor; it is only
  slow.
* The GSI panicked 15 s into every boot with `Attempted to kill init!
  exitcode=0x00007f00`, right after `partition(s) not found after polling
  timeout: super`. The serial console also showed the kernel exposing one
  partition on the system disk (`vdd: vdd1`) where the plain base shows two
  (`vdd: vdd1 vdd2`). The GPT itself was valid, but the protective MBR entry in
  the built super image had type `0xFF` instead of `0xEE`, so Linux parsed the
  disk as a DOS table and never read the GPT — `super` never existed. Fixed in
  `SuperImageBuilder.makeGPT`, and `verify` now refuses an image whose MBR entry
  is not type `0xEE`. Verified here: the rebuilt image reports `PTTYPE="gpt"`
  from `blkid` where it reported `PTTYPE="dos"` before.
* The boot printed 205 lines and then nothing, and the step was killed at its
  time limit with the app still inside `start()`. `settle()` detached both pipe
  readers and called `readToEnd()` on a live pipe eight seconds in, which both
  silences the console and blocks until the emulator exits. Readers are now kept
  for the process's life and a pipe is only emptied once it is gone. Splitting
  also moved to bytes: the kernel console ends lines with CR, not LF, so waiting
  for LF reported nothing. `scripts/test-console.sh` drives the CLI with a fake
  emulator that writes fragments the same way and asserts whole lines and the
  `init first stage` marker arrive.
* `identify` said "not a C17VM component" for a perfectly good base archive
  when `/usr/bin/unzip` was absent, because peeking inside the ZIP uses
  `unzip -p` and a nil peek makes every member unrecognised. It now reports
  "/usr/bin/unzip is missing…" instead. Found by trying the Linux build on a
  host without unzip.
* The console arrived chopped (`init: init first stage s` + `tarted!` on the next
  line) because each pipe chunk was split on newlines with no carry-over. Lines
  are now buffered per pipe, which is also what makes marker detection work.

The GSI attempt in that run failed in 10 s with

```
qemu-system-aarch64-headless: Could not open
  …/avd/../avd/C17VM-GSI.avd/userdata-qemu.img: No such file or directory
```

The GSI image directory was seeded with only four files. Reading the base
archive's central directory shows Google ships **no `userdata.img`**: the base
has a `data/` tree whose `empty_data_disk` is what the emulator turns into
`userdata-qemu.img`. The GSI folder had no `data` tree, so the file was never
created and QEMU opened a path that did not exist.

`GSIBoot` now links every base sysdir entry (except `system.img`) into the GSI
folder, symlinking directories, so `data/`, `build.prop`, `local.prop` and the
rest are there. The GSI checklist has a "Shared boot files for the GSI" row, and
the copy is verified here: after `prepare base`, `prepare gsi` and `super` in a
clean home the GSI folder holds the kernel, ramdisk, vendor, key, a `data`
symlink and the 6.86 GB super image; `checklist gsi` is all `OK` and a second
`super` returns in 0.02 s without rebuilding.

The screen path has its own problem, recorded here because it affects
milestone 4:

```
qemu-system-aarch64-headless: VNC supports only guest GPU, add "-gpu guest" option
```

That message appears even when `-gpu guest` is already on the command line, so
the emulator's headless QEMU rejects VNC for this image. `ScreenView` therefore
has nothing to show yet; reading frames over the emulator's gRPC service is the
planned replacement.

The earlier plan — a bundled patched QEMU on `-M virt` — cannot work with this
base: `virt` exposes `virtio-pci` and `virtio-mmio` at different addresses than
`ranchu`, the base's vendor fstab hard-codes
`/dev/block/platform/a003c00.virtio_mmio/by-name/metadata`, and `/system` is a
logical partition inside `super`. The kernel also has no `virtio_blk`,
`virtio_pci`, `goldfish_pipe` or `ranchu` drivers built in (checked with
`strings`), only `9p`. That is why the runtime moved to Google's emulator.

## What must be true before a milestone can be marked verified

* A macOS arm64 machine must reach `init: init first stage started` (reached
  under TCG on the `macos-15` runner) and `init: Starting service 'zygote'`
  (not reached; it needs Hypervisor.framework).
* The GSI step needs a `super` image containing the GSI as a logical `system`
  partition; until then mode "ColorOS 17 GSI" refuses to start with an explicit
  error instead of showing a black screen.

## Bugs found by reading the logs, and what they were

| Symptom | Cause | Fix |
| --- | --- | --- |
| `Unrecognised archive` on the 6.85 GB GSI | `availableData` blocked past the deadline, so only the 128 KiB prefix was seen and the archive was declared unknown | Bounded read on its own thread (`ZipPeek`, now `ProcessIO`), 64 KiB prefix plus the central directory |
| `The emulator failed to launch: ERROR` followed by `Unable to connect to adb daemon on port: 5037` | The reported line was the first one containing "error", and the emulator prints that before QEMU starts | `fatalDiagnostic` prefers `HV_UNSUPPORTED`, `failed to initialize`, `main loop exits abnormally`, `crashhandler_die` |
| `screen` and `diagnostics` never returned | `adb get-state` starts the adb server; the server inherits the pipe's write end, so EOF never arrives and `availableData` blocks with no timeout | All child-process reads go through `ProcessIO.read`; processes are terminated then killed |
| A 15 minute boot step still running after 52 minutes | The `emulator` binary execs `qemu-system-aarch64-headless`; the child outlived the launcher and held stdout, so `boot` piped into `tee` waited for EOF forever | `stop()`/retry kill leftover QEMU processes named after this AVD; CI writes boot output to a file, not a pipe |

## Commands used for the verified rows

```bash
# CI (Linux, x86_64, swift:6.2 container): the full setup pipeline
./scripts/build-cli.sh
export C17VM_HOME=/tmp/c17vm-home C17VM_KEEP_ARCHIVE=1
./dist/c17vm-setup prepare gsi && ./dist/c17vm-setup verify gsi
./dist/c17vm-setup prepare base && ./dist/c17vm-setup verify base
./dist/c17vm-setup identify /tmp/renamed-gsi.zip
./dist/c17vm-setup import /tmp/renamed-base.zip
./dist/c17vm-setup super
./dist/c17vm-setup checklist
```


```bash
# on any machine with Swift 6
./scripts/build-cli.sh
export C17VM_HOME=/tmp/c17vm-home
./dist/c17vm-setup prepare base
./dist/c17vm-setup prepare emulator
./dist/c17vm-setup prepare gsi
./dist/c17vm-setup status
./dist/c17vm-setup verify-hash gsi
./dist/c17vm-setup boot 900        # macOS arm64 only; needs the base + emulator
```

The CLI calls the same `SetupCore` and `EmulatorLauncher` the app uses, so a
passing CLI run is evidence for the app's setup path.
