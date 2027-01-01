# Audio: virtual USB headset with microphone

> **Legacy design.** This document describes the retired custom-QEMU
> (`-M virt`) backend. The app now runs Google's Android Emulator; see
> [`ARCHITECTURE.md`](ARCHITECTURE.md) for the current design.

## Goal

The guest must see a **real ALSA capture device** backed by the Mac
microphone, and a stereo playback device, so Android apps can record and play.

Upstream QEMU's `usb-audio` device implements **playback only**. The patch in
`qemu-patches/0001-usb-audio-add-capture-endpoint.patch` adds a capture path.

## What the patch changes (`hw/usb/dev-audio.c`)

### Descriptors

* Audio Control interface header: `bInCollection` 1 → 2 and `wTotalLength`
  `0x2b` → `0x4b`, so it now announces two streaming interfaces.
* Adds a microphone terminal chain:
  * Input Terminal ID 4, type `0x0201` (microphone), 1 channel.
  * Feature Unit ID 5, source 4, mono.
  * Output Terminal ID 6, type `0x0101` (USB streaming), source 5.
* Adds streaming interface **2**:
  * alt 0: no endpoint (disabled).
  * alt 1: one isochronous **IN** endpoint `0x82`, `wMaxPacketSize = 96`
    (48 kHz × 1 ch × 16 bit × 1 ms), 48 kHz mono S16_LE.
* `bNumInterfaces` 2 → 3.

### State and data path

* New `in` substate: `altset`, `audsettings`, `SWVoiceIn *voice`, `streambuf`,
  `channels`.
* `usb_audio_reinit_in()` opens the capture voice at 48 kHz mono S16.
* `input_callback()` reads from the voice with `AUD_read()` and appends whole
  96-byte packets to a ring buffer (`streambuf_put_raw`).
* `usb_audio_handle_data()` now serves `USB_TOKEN_IN` on endpoint 2 by popping
  one packet (`streambuf_get_raw`), padding with silence on underrun.
* `set_interface` dispatches interface 2 to `usb_audio_set_input_altset()`.
* Reset and unrealize deactivate/close the capture voice.

### Formats

| Direction | Rate | Channels | Format |
| --- | --- | --- | --- |
| Playback (EP1 OUT) | 48000 | 2 | S16_LE |
| Capture (EP2 IN) | 48000 | 1 | S16_LE |

The QEMU coreaudio backend is configured to match:

```
-audiodev coreaudio,id=snd0,out.frequency=48000,out.channels=2,in.frequency=48000,in.channels=1
```

## Guest view

The guest kernel's `snd-usb-audio` driver binds the device and exposes:

```
card 0: Audio [QEMU USB Audio], device 0: USB Audio [USB Audio]   # playback
card 0: Audio [QEMU USB Audio], device 0: USB Audio [USB Audio]   # capture
```

Android's `tinyalsa` uses card 0 device 0. Verify with:

```bash
adb shell cat /proc/asound/cards
adb shell cat /proc/asound/pcm
```

Expected capture line: `00-00: USB Audio : USB Audio : capture 1`.

## Verification (not yet performed)

1. `adb shell tinyplay /data/local/tmp/test-48k-stereo.wav` → hear audio on the
   Mac.
2. `adb shell tinycap /data/local/tmp/rec.wav -D 0 -d 0 -c 1 -r 48000 -b 16 -T 5`
   → pull and confirm it contains the Mac microphone signal.
3. Record inside a ColorOS app (e.g. Sound Recorder) and play it back.

If capture is absent, check `dmesg | grep -i usb` for the interface count and
confirm the guest kernel has `CONFIG_SND_USB_AUDIO=y`.

## Build verification performed

* The patch applies to QEMU 9.2.3.
* `qemu-system-aarch64` builds with zero errors.
* `-device usb-audio` instantiates on `qemu-xhci` (monitor `info usb` shows
  `QEMU USB Audio Interface`).
* End-to-end capture has **not** been tested; see `MILESTONES.md`.

## Why not virtio-snd?

`virtio-snd` is an alternative, but the requirement was specifically a virtual
USB headset handled by the guest's USB audio driver, so the USB path was
chosen. `virtio-snd` remains a fallback if `snd-usb-audio` misbehaves under
HVF.
