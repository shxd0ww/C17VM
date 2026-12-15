# Framework fixes — ColorOS 17 on a virtual device

## Method (crash-driven, not guesswork)

The ColorOS system image is MediaTek/OPPO, so `system_server` will try to bind
vendor services that a generic ARM64 virtual-device base does not provide. The
workflow for each failure is:

1. Watch the **serial console** (`-serial file:serial.log`, `console=ttyAMA0`).
2. When `system_server` dies, read `adb logcat -b all -d`, `adb logcat -b crash`,
   `/data/tombstones/`, and `adb shell dumpsys activity` / `dumpsys -l`.
3. Identify the exact missing service, library or property from the exception
   (`ServiceNotFoundException`, `UnsatisfiedLinkError`, `getprop` default, …).
4. Add the smallest fix: a stub HAL, a property, a bind mount, or a targeted
   patch. Never disable the whole subsystem unless nothing else works.
5. Re-run and confirm `system_server` stays up past the previous crash point.

The table below is the **anticipated** first pass, derived from the actual
contents of the image (VINTF manifest, `oplus-services.jar`,
`vendor.oplus.hardware.*-java.jar`). These entries are hypotheses to confirm
against the console; they are **not** reported as observed crashes.

Only the fingerprint and camera items have code in this repository. The
telemetry/sensor/power stubs (rows 2–6) are **planned, not written**: their
exact AIDL method sets have to be read from the image's VINTF fragments and
generated jars, then confirmed against a real crash. Writing them blind would
produce code that cannot compile or cannot satisfy the interface, which is worse
than an honest gap.

## Anticipated fixes

| # | Missing thing (evidence) | Symptom if absent | Fix | Where |
| --- | --- | --- | --- | --- |
| 1 | `vendor.oplus.hardware.biometrics.fingerprint@2.1` (HIDL jar in `/system/framework`) | `system_server` / `OplusFingerprintService` throws, biometrics unavailable | HIDL 2.1 stub backed by the virtual sensor channel | `guest/fingerprint/` |
| 2 | `vendor.oplus.hardware.commondcs` `ICommonDcsAidlHalService` (VINTF) | DCS telemetry service crash-loops | Minimal AIDL stub returning empty config | `guest/common/stubs/` (planned) |
| 3 | `vendor.oplus.hardware.oplusSensor` `ISensorFeature` (VINTF) | Sensor feature queries fail | AIDL stub returning fixed capabilities | `guest/common/stubs/` (planned) |
| 4 | `vendor.oplus.hardware.osense.client` (VINTF) | osense reporter death | AIDL stub, no-op | `guest/common/stubs/` (planned) |
| 5 | `vendor.oplus.hardware.urcc` `IUrcc` (VINTF) | power/thermal controller missing | AIDL stub returning defaults | `guest/common/stubs/` (planned) |
| 6 | `vendor.oplus.hardware.hummingbird` (VINTF) | display feature service missing | AIDL stub, no-op | `guest/common/stubs/` (planned) |
| 7 | OPPO camera SDK `com.oplus.camera.unit.sdk` expects OPPO camera provider | Camera app exits or shows black | Map to AOSP `virtual_camera` provider instance `virtual` and enable its `.rc` | `guest/camera/` |
| 8 | `/my_product`, `/my_heytap`, `/my_bigball`, … partitions | `FileNotFoundException` on OPPO resources; launcher/theme crashes | Bind-mount the in-system `my_*` directories or create symlinks in the vendor `fstab` | `guest/overlay/` |
| 9 | MediaTek props (`ro.mediatek.*`, `ro.vendor.mediatek.*`) | framework falls back to unknown platform paths | Set harmless defaults in `vendor.prop` overlay | `guest/overlay/vendor.prop` |
| 10 | Verified boot / dm-verity on modified images | boot refuses with `dm-verity` errors | `vbmeta` with `--disable-verity --disable-verification`, `androidboot.verifiedbootstate=orange` | `scripts/fetch-base.sh` |
| 11 | SELinux denials for the new stubs | stub service killed with `avc: denied` | permissive during bring-up, then targeted `sepolicy` | `guest/sepolicy/` |
| 12 | Missing `persist.sys.*` OPPO defaults | features read `null`/0 | property overlay | `guest/overlay/vendor.prop` |

## Stub philosophy

Every stub is deliberately small and returns a fixed, honest answer. None of
them pretend to be real hardware:

* The fingerprint stub reports "no enrolled fingers" until the app sends an
  enrollment event, then reports the virtual finger. It never reads biometric
  data.
* The camera stub produces a generated test pattern, or frames from a file the
  user chose, and labels the device as virtual.
* The telemetry/thermal stubs return static values and do not touch hardware.

## If `system_server` still bootloops

Escalation order:

1. Confirm the crash is not an artifact of a missing `my_*` mount (fix 8) or a
   property (fix 9).
2. Check for 32/64-bit or linker namespace issues in `logcat` (`CANNOT LINK
   EXECUTABLE`, `library ... not found`). Add the library to the vendor image
   or patch the `-java.jar` consumer.
3. Check apex compatibility (`com.android.runtime` version mismatch). Use a
   base built from the same Android 17 branch.
4. Only then consider disabling a specific OPPO service via a targeted
   `init` override, and document exactly what was disabled and why.

## Reporting

Every fix that is actually applied must be appended to
[`FRAMEWORK-FIXES-LOG.md`](FRAMEWORK-FIXES-LOG.md) with:

* the exact log line that triggered it,
* the change,
* the re-test result.

That log is empty today because no boot has been attempted. Do not fill it
with guesses.
