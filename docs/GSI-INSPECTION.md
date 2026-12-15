# GSI inspection record

This document records exactly what the imported image contains. It is
reproducible with `tools/inspect-gsi.py`.

## Artifact

| Field | Value |
| --- | --- |
| Source URL | `https://axisgsi.dolbaeb.me/storage/coloros/ColorOS-17-PLG110-1789230151842-18092026-AxisGSI.zip` |
| HTTP | 200, `content-type: application/zip`, `content-length: 3435589433` |
| Last-Modified | `Fri, 18 Sep 2026 09:33:39 GMT` |
| Local file | `ColorOS-17-PLG110.zip` |
| Size | `3,435,589,433` bytes |
| SHA-256 | `13919439e823d0df07cd644c15bf875d537fe2d2d139d62dbba19f29d1345552` |
| Zip integrity | `unzip -t` → `No errors detected in compressed data` |

## Archive contents

```
  Length      Date    Time    Name
---------  ---------- -----   ----
6851592192  2026-09-18 19:37   system.img
```

One file only. There is **no** `vendor.img`, `boot.img`, `vbmeta.img` or
`userdata.img`. This is a system-only GSI: it must be paired with a separate
ARM64 virtual-device base (Cuttlefish-style kernel + vendor + vbmeta).

## `system.img` format

* Raw **ext4** (superblock magic `0x53ef` at offset 1080), not Android sparse.
* Size `6,851,592,192` bytes.
* Read-only inspection was done with `debugfs`; the image was never mounted
  read-write and never modified.

### Root layout

Standard Android root plus OPPO's split partitions:

```
/system   /system_ext   /product   /vendor   /odm   /odm_dlkm
/apex  /bootstrap-apex  /linkerconfig  /metadata
/my_bigball  /my_carrier  /my_company  /my_engineering  /my_heytap
/my_manifest  /my_preload  /my_product  /my_region  /my_reserve  /my_stock
/init  /init.environ.rc  /init.environ.rc.patch
```

The `my_*` directories are OPPO/ColorOS partition mounts. A generic
Cuttlefish vendor will not mount them, which is one reason the framework can
bootloop; see `FRAMEWORK-FIXES.md`.

### Key build properties (`/system/build.prop`)

```
ro.system.build.fingerprint=alps/sys_mssi_64_cn_armv82/mssi_64_cn_armv82:17/CP2A.260605.016/1789230151842:user/release-keys
ro.build.version.release=17
ro.build.version.sdk=37
ro.build.version.sdk_full=37.0
ro.build.version.security_patch=2026-09-01
ro.build.tags=release-keys
ro.treble.enabled=true
ro.build.type=user
ro.debuggable=1
ro.build.display.id=Ported.by.AxisGSI
ro.product.system.name=ossi
ro.mediatek.version.release=alps-mp-a17q2.mp1.tc16sp-pr1-V1
```

Observations:

* Android **17**, API level **37**.
* Base is **MediaTek** (`alps`, `mssi_64_cn_armv82`, `mediatek.version`).
* Product `ossi` = OPPO Find X9 Pro (PLG110).
* `ro.debuggable=1` makes `adb root` and logcat access straightforward.
* `ro.treble.enabled=true` means the system side is a proper GSI, but the
  ColorOS framework still links OPPO vendor interfaces.

### Framework and vendor interfaces

`/system/framework` contains:

```
oplus-framework.jar
oplus-services.jar
oplus-service-jobscheduler.jar
boot-oplus-framework.vdex
android.hardware.biometrics.face-V1.0-java.jar
android.hardware.biometrics.fingerprint-V2.3-java.jar
vendor.oplus.hardware.biometrics.fingerprint-V2.1-java.jar
vendor.oplus.hardware.commondcs-V1-java.jar
vendor.oplus.hardware.display.MixLut3D-V1-java.jar
vendor.oplus.hardware.lmvibrator-V1.0-java.jar
vendor.oplus.hardware.nfcExtns-V1-java.jar
vendor.oplus.hardware.olc2-V3-java.jar
vendor.oplus.hardware.opluslights-V1-java.jar
vendor.oplus.hardware.osense.client-V1-java.jar
vendor.oplus.hardware.pogo_keyboard-V1-java.jar
vendor.oplus.hardware.rpmh-V1-java.jar
```

The fingerprint path is especially important: ColorOS binds
`vendor.oplus.hardware.biometrics.fingerprint@2.1` (HIDL 2.1), **not** the
AOSP AIDL `android.hardware.biometrics.fingerprint` interface. A virtual
fingerprint therefore has to satisfy the OPPO 2.1 service, or the framework
must be redirected. This is documented in `FINGERPRINT.md`.

### VINTF manifest

`/system/etc/vintf/manifest.xml` declares, among others:

```
android.frameworks.sensorservice (AIDL + HIDL 1.0)
android.hidl.memory
android.system.net.netd
android.system.wifi.keystore
vendor.oplus.hardware.commondcs      ICommonDcsAidlHalService/default
vendor.oplus.hardware.hummingbird    IOplusHmbirdService/default
vendor.oplus.hardware.oplusSensor    ISensorFeature/default
vendor.oplus.hardware.osense.client  IosenseAidlHalReporter/default
vendor.oplus.hardware.urcc          IUrcc/default
```

It references `vendor/oplus/system/config/mtk/module_config/oplus_device_framework_manifest.xml`,
i.e. the full OPPO HAL set is expected to come from the **vendor** image, which
a generic base does not provide.

### Camera and input services present in the system image

```
/system/bin/virtual_camera           (600,344 bytes, AIDL provider)
/system/bin/virtual_keyboard         (52,824 bytes)
/system/etc/init/virtual_camera.hal.rc
/system/etc/init/cameraserver.rc
```

`virtual_camera.hal.rc`:

```
service virtual_camera /system/bin/virtual_camera
    class core
    user system
    group system
    capabilities SYS_NICE
    rlimit rtprio 10 10
    task_profiles CameraServiceCapacity CameraServicePerformance
    interface aidl virtual_camera
    interface aidl android.hardware.camera.provider.ICameraProvider/virtual/0
    oneshot
    disabled
```

This is AOSP's virtual camera provider. It renders an EGL test pattern
(strings include `Test pattern EGL shader program initialization failed.`) and
accepts stream configurations from the framework's virtual-device APIs. It is
`disabled` by default. C17VM's camera plan builds on this provider rather than
inventing a new camera pipeline; see `CAMERA.md`.

### `/system/phh`

PhhTreble support files: dozens of key layouts (`*-uinput-fpc.kl`,
`*-uinput-goodix.kl`, `bv9500plus-mtk-kpd.kl`, …), NFC configs and per-device
overrides. This confirms the GSI is a PhhTreble-derived port and that
fingerprint on some targets is surfaced through a `uinput` device.

### Apex

`/system/apex` includes `com.android.runtime`, `com.android.conscrypt`,
`com.android.media`, `com.android.media.swcodec`, `com.android.mediaprovider`
and others. A matching Android 17 vendor base must expose compatible apex
support.

## Consequences for the emulator

1. The image is **system-only**. C17VM must supply an Android 17 ARM64
   virtual-device base: kernel, vendor HALs (virtio graphics/input/audio),
   vbmeta with verification disabled, and an fstab that mounts `/system` from
   this GSI.
2. Because the framework is ColorOS/MediaTek, expect attempts to bind
   `vendor.oplus.hardware.*` services that a Cuttlefish vendor does not have.
   Those are the bootloop sources to fix one by one (see `FRAMEWORK-FIXES.md`).
3. The system image is `ro.debuggable=1`, so the serial console plus `logcat`
   are usable for the crash-driven workflow.
4. AOSP `virtual_camera` is already present; the camera work is mostly
   enabling and configuring it, not writing a driver from scratch.
