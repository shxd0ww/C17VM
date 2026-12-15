# Android 17 ARM64 virtual-device base

C17VM is a **system-only GSI** runner. The ColorOS archive contains only
`system.img`. You must supply the rest of the phone as a Cuttlefish-style ARM64
virtual-device base.

## Required files (`base/`)

| File | Purpose |
| --- | --- |
| `kernel` | Android 17 arm64 kernel with `virtio_blk`, `virtio_gpu`, `virtio_input`, `virtio_net`, `snd_usb_audio`, `9p` and `virtio_console` built in or as modules. |
| `vendor.img` | vendor partition with the virtio HALs: `android.hardware.graphics.composer`, `allocator`, `audio`, `keyboard`, `sensors`, `camera.provider` (or the AOSP `virtual_camera`), plus `init` and the vendor `fstab`. |
| `vbmeta.img` | vbmeta for the vendor/boot chain with **verification and verity disabled**. |

Optional:

| File | Purpose |
| --- | --- |
| `boot.img` | if your base ships a boot image instead of a raw `kernel`. |
| `userdata.img` | initial userdata; otherwise C17VM creates an empty qcow2. |

## Where to get it

Use a base built from the **same Android 17 branch** as the GSI (API 37).
Mixing an Android 16 vendor with an Android 17 system is the most common cause
of an early `system_server` crash.

Options:

* A Cuttlefish `aosp_cf_arm64_phone` build for Android 17. Extract `kernel`,
  `vendor.img` and `vbmeta.img` from the image set.
* Any ARM64 virtual-device vendor image that exposes virtio devices and a
  `fstab` able to mount `/system` from a raw ext4 image.

The base is **not** committed to this repository. `scripts/fetch-base.sh`
accepts a directory or a tarball:

```bash
C17VM_BASE_DIR=/path/to/base ./scripts/fetch-base.sh
# or
C17VM_BASE_URL=https://example.invalid/android17-arm64-base.tar.gz ./scripts/fetch-base.sh
```

## Disabling verified boot (emulator images only)

The base's `vbmeta.img` must be generated with verification disabled:

```bash
avbtool make_vbmeta_image \
    --flags 2 \
    --padding_size 4096 \
    --output vbmeta.img
# or, on an existing image:
fastboot --disable-verity --disable-verification flash vbmeta vbmeta.img
```

The kernel command line also sets `androidboot.verifiedbootstate=orange`.
These changes apply to the emulator images only. Never flash them to a
physical device.

## fstab expectations

The vendor `fstab` should mount the system disk by label or by the virtio block
device, for example:

```
/dev/block/vda  /system  ext4  ro,barrier=1  wait,first_stage_mount
/dev/block/vdb  /vendor  ext4  ro,barrier=1  wait,first_stage_mount
/dev/block/vdc  /data    ext4  noatime,nosuid,nodev  wait,check
```

Adjust to the order QEMU exposes the drives (system, vendor, userdata).

## Verifying the base before boot

```bash
./scripts/run-qemu.sh --serial-stdio
```

Expected first lines on the serial console:

```
Booting Linux on physical CPU 0x0000000000
...
init: init first stage started
```

If you never reach `init first stage`, the problem is the kernel/base, not the
GSI.
