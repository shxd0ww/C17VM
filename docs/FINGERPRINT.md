# Fingerprint: virtual sensor, no real biometrics

> **Legacy design.** This document describes the retired custom-QEMU
> (`-M virt`) backend. The app now runs Google's Android Emulator; see
> [`ARCHITECTURE.md`](ARCHITECTURE.md) for the current design.

## Guarantees

* No Touch ID, no Secure Enclave, no real fingerprint sensor, no biometric data
  is read or stored.
* The app never asks for biometric permission.
* "Enrollment" is a simulated event stream; the template stored by Android is
  the normal Android template for a synthetic finger, created inside the guest.

## What ColorOS expects

The image contains `vendor.oplus.hardware.biometrics.fingerprint-V2.1-java.jar`
and `android.hardware.biometrics.fingerprint-V2.3-java.jar`. ColorOS binds the
**OPPO HIDL 2.1** service, not the AOSP AIDL one. So the virtual sensor must be
surfaced as:

```
vendor.oplus.hardware.biometrics.fingerprint@2.1::IBiometricsFingerprint
```

with the usual HIDL callback flow (`setNotify`, `preEnroll`, `enroll`,
`postEnroll`, `authenticate`, `cancel`).

## Design

```
C17VM "Touch Sensor" ──┐
C17VM "Wrong Finger" ──┤  virtio-serial "c17vm.events"
                       ▼
             guest c17vm_bridge
                       │  writes /dev/c17vm-finger (or a socket)
                       ▼
        vendor.oplus.hardware.biometrics.fingerprint@2.1-service-c17vm
                       │  HIDL callbacks
                       ▼
                 Android BiometricService
```

### Events

| App action | Event on the wire | HAL behavior |
| --- | --- | --- |
| Touch Sensor (during enroll) | `{"event":"finger.touch"}` | deliver one good sample |
| Touch Sensor (during unlock) | `{"event":"finger.touch"}` | report `acquired` then `authenticated` (id 1) |
| Wrong Finger | `{"event":"finger.wrong"}` | report `acquired` then `rejected` / `not recognized` |
| Cancel | `{"event":"finger.cancel"}` | cancel current operation |

The HAL generates a fixed synthetic template for the good finger and a
different one for the wrong finger. Android's own enrollment/authentication
logic decides success or rejection, so the test is meaningful: the wrong finger
must fail because the template differs, not because the HAL hardcodes a failure.

### Buttons in the app

`VirtualSensorsView` has **Touch Sensor** and **Wrong Finger**, plus an
enrollment hint. They are enabled only while the VM is running and the guest
bridge is connected.

## Files

| File | Purpose |
| --- | --- |
| `guest/fingerprint/FingerprintVirtual.cpp` | HIDL 2.1 service skeleton. |
| `guest/fingerprint/fingerprint.c17vm.rc` | init service definition. |
| `guest/fingerprint/android.hardware.biometrics.fingerprint@2.1-service-c17vm.xml` | VINTF manifest fragment. |
| `guest/fingerprint/Android.bp` | Build rules. |

## Honest status

The HAL skeleton, the event protocol and the app buttons exist, but none of it
has been compiled against an Android 17 tree or run. Enrollment, unlock and
rejection are **not** verified. See `MILESTONES.md` item 7.
