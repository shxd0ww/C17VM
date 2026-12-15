# C17VM
C17VM is an experimental macOS app that aims to run the ColorOS 17 (Android 17) GSI as a virtual phone on Apple Silicon Macs. It is developed in the ColorOS17-EmuGSI repository, short for ColorOS 17 GSI Emulator.

It uses a patched QEMU with HVF acceleration and an Android 17 virtual device base, with stubs and small patches for the hardware services ColorOS expects from a real phone.

Planned features:
- Phone screen inside a native SwiftUI window
- Full keyboard input, with the mouse acting as touch
- Virtual USB headset with 48 kHz stereo output and mono microphone input
- Virtual fingerprint sensor and virtual front and rear cameras, which never use real biometric or camera hardware
- Start, Stop, Reset and log viewing controls

Not included in version 1: modem and other phone hardware.

The GSI is not bundled. You download it yourself and import it into the app.

Status: in development. Booting ColorOS 17 is not yet confirmed.

C17VM is an unofficial project and is not affiliated with or endorsed by OPPO.
