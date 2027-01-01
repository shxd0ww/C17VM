# C17VM

Run **ColorOS 17 (Android 17)** in a virtual phone on an Apple Silicon Mac.

C17VM is a native SwiftUI app. It downloads Google’s Android Emulator, the Android 17 ARM64 base image and the ColorOS 17 GSI, puts them together, and boots them.

## Requirements

- Apple Silicon Mac (M1 or newer). Intel Macs are not supported.
- macOS 14 or later.
- 8 GB of RAM or more. The virtual phone is given 4 GB.
- At least 30 GB of free disk space.
- An internet connection for setup.

## Install

1. Open the [Actions page](https://github.com/shxd0ww/C17VM/actions) while signed in to GitHub, pick the latest successful run, and download **C17VM-dmg**.
2. Unzip it, open the DMG and drag **C17VM** to Applications.
3. The app is not notarised. If macOS blocks it, go to **System Settings → Privacy & Security** and choose **Open Anyway**.
4. Open C17VM and click **Set Up C17VM**.

## Use

1. Choose **Android 17 base** and press **Start**. Boot this once first to check that your setup works.
2. Press **Stop**, choose **ColorOS 17 GSI** and press **Start**.
3. Give the first boot 5–10 minutes. ColorOS’s interface restarts once by itself.

The phone opens in its own emulator window.

## How it works

ColorOS is a GSI (Generic System Image), so it needs another system’s low-level files to run. C17VM builds a `super` disk image containing the ColorOS `system` partition plus `vendor` and the other partitions from the Android 17 base. The emulator boots that image with the base’s kernel and ramdisk.

ColorOS crashes at boot if Android has no Ethernet service. Once adb connects, C17VM declares the Ethernet feature inside the virtual phone and restarts its interface. This is repeated on every boot.

## Known limitations

- ColorOS is slower than the plain Android base.
- After turning the screen off, the power button may not bring the lock screen back.
- The camera does not work.
- Features that need OPPO or MediaTek hardware may be missing or crash.
- Microphone and fingerprint support are untested in ColorOS.

## Troubleshooting

| Problem | What to try |
| --- | --- |
| Black screen with only the status bar or navigation buttons | Wait 5 minutes. If it stays, use **Open Log Folder** and check `crash.txt`. |
| “Running multiple emulators with the same AVD” | Quit C17VM, run `pkill -9 -f 'qemu-system.*C17VM'` in Terminal, and reopen. |
| Anything else | Press **Copy Diagnostics** and include the text in an issue. Check it first, because it contains your Mac username. |

To uninstall, delete the app and `~/Library/Application Support/C17VM`.

## Build from source

Needs the Xcode command line tools.

```bash
./scripts/build-app.sh   # dist/C17VM.app
./scripts/make-dmg.sh    # dist/C17VM.dmg
```

## Licence and credits

- C17VM source is MIT licensed. See [`LICENSE`](LICENSE).
- Google’s emulator and system image are downloaded at setup and remain under Google’s terms.
- The ColorOS GSI is downloaded from AxisGSI and is not redistributed here.
- `qemu-patches/` is GPLv2.
- C17VM is not affiliated with OPPO, Google, AxisGSI or QEMU.
