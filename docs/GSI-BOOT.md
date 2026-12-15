# Booting the ColorOS GSI on the Android 17 base

## The problem in one paragraph

The ColorOS zip contains one file: a raw ext4 `system.img` of 6,851,592,192
bytes. The Android 17 base does not mount a raw system partition. Its vendor
fstab (`/etc/fstab.ranchu`, extracted from `vendor.img`) says:

```
system   /system   ext4   ro,barrier=1   wait,logical,first_stage_mount
vendor   /vendor   ext4   ro,barrier=1   wait,logical,first_stage_mount
product  /product  ext4   ro,barrier=1   wait,logical,first_stage_mount
system_ext /system_ext ext4 ro,barrier=1 wait,logical,first_stage_mount
system_dlkm /system_dlkm ext4 noatime,ro wait,logical,first_stage_mount
/dev/block/vdc  /data  ext4 … wait,check,quota,…
/dev/block/platform/a003c00.virtio_mmio/by-name/metadata  /metadata  ext4 … wait,formattable,first_stage_mount
```

`logical` means "map this partition out of the `super` partition with
dm-linear". A raw ext4 image passed as `-system` is therefore ignored by
first-stage init; the GSI never becomes `/system`.

## What the base contains

`system.img` is a GPT disk:

| Partition | Offset | Size |
| --- | --- | --- |
| `vbmeta` | 2048 sectors | 1 MiB |
| `super` | 4096 sectors | 1,895,000,064 bytes |

`super` holds the dynamic partitions `system`, `vendor`, `product`,
`system_ext` and `system_dlkm`. The GSI (6.85 GB) is far larger than the whole
`super` (1.9 GB), so it cannot be swapped in place either.

## Options, in order of preference

1. **Build a super image with the GSI as `system`** (the correct fix).
   Use AOSP `lpmake` with a partition table that contains at least `system`
   (6.85 GB), plus `vendor`, `product`, `system_ext` and `system_dlkm` taken
   from the base. The `super` region in the GPT must grow, so the disk image
   has to be rebuilt (1 MiB `vbmeta`, then a larger `super`).
   `lpmake` is a host tool from AOSP; it is not shipped in the Android SDK, so
   the app would either bundle a static build or implement the LP metadata
   format itself. This is the next engineering task. It is not implemented.

2. **Patch the vendor fstab to use physical partitions.** Rewrite
   `/etc/fstab.ranchu` inside `vendor.img` so `system` is
   `/dev/block/vda` (or whichever virtio-blk device the emulator assigns) with
   no `logical` flag, and the same for the other partitions. This requires an
   ext4 writer (the file must be replaced in place, or the inode's extent tree
   updated) and it breaks the vbmeta chain, so `androidboot.verifiedbootstate`
   must be `orange` and dm-verity disabled. Feasible, but more invasive than
   option 1.

3. **Mount the GSI after boot.** Not possible: `/system` is needed before
   `init` can start `system_server`.

## What the app does today

* Setup downloads and verifies the GSI and stores it at
  `~/Library/Application Support/C17VM/gsi/13919439…/system.img`.
* "ColorOS 17 GSI" mode is selectable, but Start returns a specific error
  (`EmulatorError.gsiNeedsSuper`) instead of launching a VM that would show a
  black screen. The base mode is unaffected.

## How to validate a fix

1. Build the super/disk image.
2. Start base mode once to confirm the toolchain works.
3. Start GSI mode and watch `~/Library/Application Support/C17VM/logs/kernel.log`:
   first-stage init prints `init: [libfs_mgr]Mounted … /system`, then
   `init: Starting service 'zygote'`.
4. `adb shell getprop ro.build.version.sdk` must return `37`, and
   `ro.build.flavor` should mention ColorOS/AxisGSI, not `aosp_arm64`.
5. `adb logcat -b crash` must stay empty for at least two minutes.
