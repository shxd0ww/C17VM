# Milestones — evidence, not intentions

Legend:

* **Verified here** — the behaviour was reproduced in this session and the log
  or command output is quoted below.
* **Verified in CI** — reproduced by `.github/workflows/build.yml` on
  `macos-15` (Apple Silicon) or `ubuntu-latest`; the run is linked.
* **Not verified** — no successful run exists. The reason is stated.

## Where this work was done

This session ran on **Linux x86_64**, not on an Apple Silicon Mac:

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
| 0g | Emulator and base install into Application Support | **Verified here** | `base ready`, `emulator ready`, executable bit set on `emulator/emulator` and `qemu/linux-x86_64/qemu-system-aarch64` |
| 0h | `C17VM.app` + DMG build and install on arm64 macOS | **Verified in CI** | `macos` job: build, `hdiutil verify`, copy from the mounted DMG, run `c17vm-setup` from the installed bundle |
| 1 | Plain Android 17 base boots | **Not verified** | The emulator starts the arm64 guest on this host but QEMU exits at device creation: `qemu-system-aarch64: PCI bus not available for hda`. See "Why the base did not boot here" |
| 2 | GSI mounts and init runs | **Not verified** | The GSI is a raw ext4 `system.img`; the Android 17 vendor fstab mounts `/system` from a logical partition inside `super`. See [`GSI-BOOT.md`](GSI-BOOT.md) |
| 3 | `system_server` stays up | **Not verified** | Blocked by 1 and 2 |
| 4 | Lock screen and launcher | **Not verified** | Blocked by 1 and 2 |
| 5 | Keyboard and touch | **Not verified** | Blocked by 1 |
| 6 | Speaker and microphone | **Not verified** | Blocked by 1 |
| 7 | Fingerprint enroll / unlock | **Not verified** | Blocked by 1. The app now sends `finger touch` over the emulator console instead of a custom HAL |
| 8 | Camera preview / photo / video | **Not verified** | Not implemented on the emulator backend; the old virtual-camera HAL belonged to the custom QEMU device |
| 9 | Everything from inside the app | **Not verified** | Blocked by 1–8 |

## Why the base did not boot here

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
target Mac but cannot be exercised here. That expectation is **not** a
verification. The `macos` CI job runs the real thing and its log is attached to
the run.

The earlier plan — a bundled patched QEMU on `-M virt` — cannot work with this
base: `virt` exposes `virtio-pci` and `virtio-mmio` at different addresses than
`ranchu`, the base's vendor fstab hard-codes
`/dev/block/platform/a003c00.virtio_mmio/by-name/metadata`, and `/system` is a
logical partition inside `super`. The kernel also has no `virtio_blk`,
`virtio_pci`, `goldfish_pipe` or `ranchu` drivers built in (checked with
`strings`), only `9p`. That is why the runtime moved to Google's emulator.

## What must be true before a milestone can be marked verified

* A macOS arm64 machine (or the `macos-15` CI job) must reach
  `init: init first stage started` and `init: Starting service 'zygote'`.
* The GSI step needs a `super` image containing the GSI as a logical `system`
  partition; until then mode "ColorOS 17 GSI" refuses to start with an explicit
  error instead of showing a black screen.

## Commands used for the verified rows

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
