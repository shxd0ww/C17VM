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

Option 1 is implemented, without `lpmake`: `SuperImageBuilder` writes the
liblp metadata itself.

* Setup downloads and verifies the GSI and stores it at
  `~/Library/Application Support/C17VM/gsi/13919439…/system.img`.
* On the first ColorOS boot, `GSIBoot.prepare` builds
  `gsi/super.img` and writes `gsi/super.json` so a second boot reuses it unless
  the GSI or the base system image changed.
* The super image is a GPT disk: the base's `vbmeta` copied verbatim at 1 MiB,
  then a `super` partition containing the GSI as the logical `system`
  partition. Its metadata was cross-checked against the API 37 base image
  itself (see the field list below), not guessed.
* `system-images/android-37.0/c17gsi/arm64-v8a/` is filled with hard links to
  the base `kernel-ranchu`, `ramdisk.img`, `vendor.img` and
  `encryptionkey.img`, and with the super image as `system.img`; AVD
  `C17VM-GSI` points at it.

### Field layout used (checked against the real base)

| Structure | Offset | Value |
| --- | --- | --- |
| geometry magic | 0 | `0x616c4467` |
| geometry struct size | 4 | `52` |
| geometry checksum | 8 | SHA-256 of the first 52 bytes, zeroed at 8..40 |
| `metadata_max_size` | 40 | `65536` |
| `metadata_slot_count` | 44 | `2` |
| `logical_block_size` | 48 | `4096` |
| metadata magic | 0 | `0x414c5030` |
| header size | 8 | `128` |
| header checksum | 12 | SHA-256, zeroed at 12..44 |
| `tables_size` | 44 | u32 |
| tables checksum | 48 | SHA-256 of the tables |
| descriptors | 80 | partitions, extents, groups, block devices |

The base image stores two metadata slots with a backup each
(`12288, 77824, 143360, 208896`) and starts partition data at 1 MiB, which is
what the builder writes too.

### What was verified

```
$ c17vm-setup super
super: /tmp/imp1/gsi/super.img
super: super 6853492736 bytes, system 6851592192 bytes at 1048576, 1 partition(s)
super: 6.86 GB on disk
```

and, parsed independently with Python from the same file:

```
gpt part vbmeta 2048 4095 1048576
gpt part super 4096 13389823 6853492736
geom magic 67446c61 struct 52
geom sha ok True max 65536 slots 2
meta magic 0x414c5030 ver (10, 0)
hdr sha ok True tables 236
tables sha ok True
desc [(0, 1, 52), (52, 1, 24), (76, 2, 48), (172, 1, 64)]
part0 b'system' (1, 0, 1, 1)
extent0 (13382016, 0, 2048, 1)
groups b'default' b'emulator_dynamic_partitions'
dev (2048, 1048576, 0, 6853492736) b'super'
first MB identical True
```

What is **not** verified is that Android accepts it: that needs a boot, and no
guest has booted yet (milestone 1).

## Option 2, if the super route fails on a real boot

Patch `/etc/fstab.ranchu` inside `vendor.img` so `system` is a physical
partition and `verifiedbootstate` is `orange`. It needs an ext4 writer and
breaks the vbmeta chain, so it stays the fallback.

## How to validate a fix

1. Build the super/disk image.
2. Start base mode once to confirm the toolchain works.
3. Start GSI mode and watch `~/Library/Application Support/C17VM/logs/kernel.log`:
   first-stage init prints `init: [libfs_mgr]Mounted … /system`, then
   `init: Starting service 'zygote'`.
4. `adb shell getprop ro.build.version.sdk` must return `37`, and
   `ro.build.flavor` should mention ColorOS/AxisGSI, not `aosp_arm64`.
5. `adb logcat -b crash` must stay empty for at least two minutes.
