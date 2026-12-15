# Camera: purely virtual front and rear cameras

> **Legacy design.** This document describes the retired custom-QEMU
> (`-M virt`) backend. The app now runs Google's Android Emulator; see
> [`ARCHITECTURE.md`](ARCHITECTURE.md) for the current design.

## Guarantees

* C17VM never opens the Mac camera, an iPhone Continuity Camera, or any real
  camera device.
* The app does **not** declare `NSCameraUsageDescription` and does **not**
  request camera permission.
* All frames are generated (test pattern) or read from a file the user selects.
* The guest camera HAL reports the devices as virtual.

## Two halves

### Guest: AOSP `virtual_camera` provider

The imported image already ships `/system/bin/virtual_camera`, an AIDL
`android.hardware.camera.provider.ICameraProvider/virtual/0` provider. It
renders an EGL test pattern and accepts stream configurations from the
framework. It is `disabled` in `virtual_camera.hal.rc`; C17VM's guest overlay:

1. removes `disabled` (or starts it explicitly),
2. adds `virtual` to the camera provider instance list seen by `cameraserver`,
3. exposes two logical cameras (rear `0`, front `1`) so ColorOS's camera app can
   switch lenses.

The provider's own strings confirm the test pattern and stream-config behavior
(`Test pattern EGL shader program initialization failed.`,
`Requested stream configuration is not supported`).

### Host: C17VM controls

The app sends commands over the `c17vm.events` virtio-serial port:

```json
{"event":"camera.mode","value":"test-pattern"}
{"event":"camera.mode","value":"image","path":"/data/c17vm/camera/front.jpg"}
{"event":"camera.mode","value":"video","path":"/data/c17vm/camera/loop.mp4"}
{"event":"camera.facing","value":"front"}
```

The guest bridge (`guest/common/c17vm_bridge.c`) writes the selected file into
the 9p share consumed by the camera HAL, or tells it to use the built-in test
pattern. The user picks an image or video in the app; the file is copied into
the share, never streamed from a real camera.

## Preview, photo, video

* **Preview** — the provider renders its configured stream continuously; the
  embedded VNC view shows it.
* **Photo** — the camera app requests a BLOB/JPEG stream. The HAL encodes the
  current pattern/frame as JPEG. This can be done in the guest with
  `libjpeg-turbo` or by returning a pre-encoded JPEG for image mode.
* **Video** — the camera app records the preview stream through MediaCodec.
  The HAL keeps producing frames at the requested rate; a selected video file is
  looped as the frame source.

## OPPO camera service

`oplus-services.jar` and `com.oplus.camera.unit.sdk` expect an OPPO camera
provider. `guest/camera/OplusCameraShim.cpp` is a thin shim that forwards the
OPPO provider entry points to the AOSP `virtual` provider instance. If the
framework binds a provider name other than `virtual`, the shim registers that
name and forwards. This is the "small patch" required by the brief; it is a
shim, not a reimplementation of OPPO's camera pipeline.

## Files

| File | Purpose |
| --- | --- |
| `guest/camera/virtual_camera.rc` | Enables the provider and exposes `virtual`. |
| `guest/camera/OplusCameraShim.cpp` | Maps OPPO provider names to `virtual`. |
| `guest/camera/camera_config.xml` | Declares rear/front virtual cameras and formats. |
| `guest/camera/Android.bp` | Build rules for an Android tree. |

## Honest status

The provider is stock AOSP and is present in the image, but the enablement,
the two-camera config, the OPPO shim and the file-fed frames have **not** been
built or run. No camera preview, photo or video has been verified. See
`MILESTONES.md` item 8.
