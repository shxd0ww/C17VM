# Guest-side virtual devices

These are the Android-side pieces that make the virtual hardware usable and
keep ColorOS's OPPO-specific framework from bootlooping. None of them are
compiled or run in this repository; they are written against Android 17
interfaces and must be built inside an Android 17 source tree.

## Layout

```
common/
  c17vm_events.[ch]     virtio-serial event protocol (compiles standalone)
  c17vm_bridge.c        daemon: c17vm.events -> /data/c17vm files
  Android.bp, c17vm-bridge.rc
fingerprint/
  FingerprintVirtual.cpp  vendor.oplus.hardware.biometrics.fingerprint@2.1 skeleton
  fingerprint.c17vm.rc, manifest_fragment.xml, Android.bp
camera/
  virtual_camera.rc      enables AOSP virtual_camera
  camera_config.xml      rear/front virtual cameras
  OplusCameraShim.cpp    OPPO provider name -> virtual provider (skeleton)
  oplus_camera_shim.rc, Android.bp
overlay/
  vendor.prop            safe virtual-device properties
  init.c17vm.rc          /data/c17vm dirs, 9p share mount
sepolicy/
  c17vm.te, file_contexts
apply-overlay.sh         push prebuilt artifacts over adb
```

## Event protocol

Newline-delimited JSON on the `c17vm.events` virtio-serial port:

```
{"event":"finger.touch"}
{"event":"finger.wrong"}
{"event":"finger.cancel"}
{"event":"camera.mode","value":"test-pattern"}
{"event":"camera.mode","value":"image","path":"/mnt/c17vm/camera.jpg"}
{"event":"camera.mode","value":"video","path":"/mnt/c17vm/camera.mp4"}
```

`c17vm_bridge` reads the port and writes:

* `/data/c17vm/finger/event` — `touch`, `wrong` or `cancel`
* `/data/c17vm/finger/events.log` — append-only history
* `/data/c17vm/camera/current.json` — the latest camera command

The fingerprint HAL and the camera HAL poll these files. The host stages camera
files in `~/Library/Application Support/C17VM/share`, mounted at `/mnt/c17vm`.

## Building

Put these directories into an Android 17 vendor tree (for example under
`vendor/c17vm/`) and add them to the build:

```bash
m c17vm-bridge \
  vendor.oplus.hardware.biometrics.fingerprint@2.1-service-c17vm \
  c17vm-oplus-camera-shim
```

The fingerprint HAL needs the `vendor.oplus.hardware.biometrics.fingerprint@2.1`
HIDL interface package from the ColorOS vendor tree. If your tree only has the
AOSP AIDL fingerprint interface, implement the AIDL service instead and keep the
same event bridge; the app side does not change.

## Bring-up order

1. Boot with `androidboot.selinux=permissive`.
2. Push the bridge with `./apply-overlay.sh`; confirm
   `adb logcat -s c17vm-bridge` shows `connected to c17vm.events`.
3. Press **Touch Sensor** in C17VM; confirm the bridge logs `fingerprint touch`.
4. Start the fingerprint HAL; enroll in Settings.
5. Enable `virtual_camera`; check `dumpsys media.camera`.

## Honest status

* `c17vm_events.c` / `c17vm_bridge.c` compile with gcc (verified).
* The HAL skeletons have not been compiled against Android 17.
* No enrollment, unlock, camera preview, photo or video has been verified.
