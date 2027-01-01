# C17VM 0.1.0 Release

Run ColorOS 17 (Android 17) in a virtual phone on an Apple Silicon Mac.

## What it does

- Downloads and sets up Google’s Android Emulator, the Android 17 ARM64 base and the ColorOS 17 GSI.
- Boots the plain Android 17 base or ColorOS 17.
- Builds the ColorOS `super` image, including `vendor` and the other base partitions.
- Applies the Ethernet fix ColorOS needs to finish booting.
- Uses the Mac’s GPU and shows the phone in its own emulator window.

## Requirements

Apple Silicon Mac, macOS 14 or later, 8 GB of RAM and at least 30 GB of free disk space.

## Install

Download `C17VM.dmg`, drag C17VM to Applications and open it. The app is not notarised, so if macOS blocks it, go to **System Settings → Privacy & Security** and choose **Open Anyway**.

## Known issues

- ColorOS is slower than the plain Android base.
- The power button may not bring the lock screen back.
- The camera does not work.
- Features that need OPPO or MediaTek hardware may not work.
- Some apps, such as browsers, may show magenta blocks (graphics glitches).
