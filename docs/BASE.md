# The Android 17 ARM64 base

C17VM no longer asks the user to supply a base. Setup downloads Google's
official API 37 ARM64 system image and installs it into the SDK layout the
emulator expects.

## Artifact

| Field | Value |
| --- | --- |
| URL | `https://dl.google.com/android/repository/sys-img/android/arm64-v8a-37.0_r06.zip` |
| Size | 865,756,849 bytes |
| SHA-256 | `ffccd67f6e26b1f4911854ba4e8510b2990ab6c71af33f71864d38bf5d80c57e` |
| SHA-1 (Google's manifest) | `f94cb780748169b5944b7c2e5c0693e5077ec8c4` |
| Installed to | `~/Library/Application Support/C17VM/system-images/android-37.0/default/arm64-v8a/` |

## Contents (verified)

```
arm64-v8a/kernel-ranchu        17,304,741 bytes  (gzip; ARM64 Image inside)
arm64-v8a/ramdisk.img          1,841,024 bytes
arm64-v8a/system.img         GPT: vbmeta @2048, super @4096 (1,895,000,064)
arm64-v8a/vendor.img         GPT: vendor @2048 (104,857,600)
arm64-v8a/encryptionkey.img  GPT: metadata @2048 (16,777,216)
arm64-v8a/build.prop         ro.build.version.sdk=37, ro.build.version.release=17
arm64-v8a/data/empty_data_disk
arm64-v8a/advancedFeatures.ini
```

## Mount requirements (from the guest, not guessed)

`vendor.img` → `/etc/fstab.ranchu`:

* `/system`, `/vendor`, `/product`, `/system_ext`, `/system_dlkm` are
  **logical** partitions inside `super`.
* `/data` is `/dev/block/vdc`, ext4, with file-based encryption and quota.
* `/metadata` is
  `/dev/block/platform/a003c00.virtio_mmio/by-name/metadata` — a virtio-mmio
  path, which is why the `ranchu` machine matters.
* `/dev/block/zram0` is used for swap.

The kernel has `9p` built in and **no** `virtio_blk`, `virtio_pci`,
`virtio_mmio`, `goldfish_pipe`, `goldfish_fb`, `ranchu` or `snd_usb_audio`
(checked with `strings Image | grep -c`). It is not a general-purpose QEMU
guest kernel.

## Consequences

* Boot it with Google's emulator (`ranchu`), not with `qemu-system-aarch64 -M virt`.
* The GSI cannot be dropped in as a raw `-system` image; see
  [`GSI-BOOT.md`](GSI-BOOT.md).
* A user-supplied "base" from the old instructions will not work. Setup owns
  the base now; `scripts/fetch-base.sh` is a thin wrapper around
  `c17vm-setup prepare base`.
