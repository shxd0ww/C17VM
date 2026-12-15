# QEMU patches

Base: **QEMU 9.2.3** (`https://download.qemu.org/qemu-9.2.3.tar.xz`).

## Series

| Patch | Purpose |
| --- | --- |
| `0001-usb-audio-add-capture-endpoint.patch` | Adds a 48 kHz mono USB **capture** endpoint to `hw/usb/dev-audio.c`, which upstream implements playback-only. |

## Applying

```bash
curl -LO https://download.qemu.org/qemu-9.2.3.tar.xz
tar xf qemu-9.2.3.tar.xz
cd qemu-9.2.3
for p in ../qemu-patches/*.patch; do patch -p1 < "$p"; done
mkdir build && cd build
../configure --target-list=aarch64-softmmu
make -j"$(nproc)"
```

`scripts/build-qemu.sh` does this automatically, including the patch-already-
applied check.

## Patch 0001 details

Upstream `usb-audio` exposes one isochronous OUT endpoint. The patch:

* extends the Audio Control header to two streaming interfaces,
* adds a microphone Input Terminal (ID 4), Feature Unit (ID 5) and USB
  streaming Output Terminal (ID 6),
* adds streaming interface 2 with an isochronous IN endpoint `0x82`,
  96-byte packets (48 kHz × mono × 16 bit × 1 ms),
* adds an input ring buffer fed by `AUD_read()` and served to the guest,
* handles `USB_TOKEN_IN` on endpoint 2, with silence on underrun,
* tears down the capture voice on reset/unrealize.

The QEMU coreaudio backend is configured with matching rates:

```
-audiodev coreaudio,id=snd0,out.frequency=48000,out.channels=2,in.frequency=48000,in.channels=1
```

## Verification performed

* Patch applies to QEMU 9.2.3.
* `qemu-system-aarch64` builds with zero errors.
* `-device usb-audio` instantiates on `qemu-xhci`; monitor `info usb` reports
  `QEMU USB Audio Interface`.
* Guest-side capture (ALSA card, recording) is **not** verified.

## Licensing

The patch modifies QEMU source, which is GPLv2. `COPYING` and `COPYING.LIB` are
included in this directory. Any binary built from the patch is GPLv2. The
SwiftUI app and the guest HAL sources are MIT (see the repository `LICENSE`),
but the combined `.app` redistributes a GPLv2 QEMU binary, so distribution must
comply with GPLv2 for that binary (source availability).
