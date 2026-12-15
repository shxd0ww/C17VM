# Architecture

## Process model

C17VM is a single SwiftUI application. It never links QEMU; it spawns the
bundled `qemu-system-aarch64` as a child process and supervises it.

```
C17VM.app
├── Contents/MacOS/C17VM                 (SwiftUI executable)
├── Contents/Resources/qemu-system-aarch64 (patched, HVF, signed w/ hypervisor)
├── Contents/Resources/qemu-img
└── Contents/Resources/base/…            (kernel, vendor.img, vbmeta.img, optional)
```

The app owns:

* **Import** — unzip the GSI, verify SHA-256, validate the ext4 `system.img`
  and use it as the read-only system disk (raw, no conversion).
* **Disk preparation** — create `userdata` (qcow2, resizable), a copy-on-write
  overlay for `/system` if writable mode is requested, and a `vendor` disk
  from the base.
* **Lifecycle** — Start / Stop / Reset, `SIGTERM` then `SIGKILL`, log capture.
* **Screen** — QEMU runs with `-display none` and `-vnc 127.0.0.1:<ephemeral>`;
  the app embeds an RFB client and renders into a SwiftUI view. Input events
  go back over the same RFB socket.
* **Virtual sensors** — fingerprint/camera events are written to a
  virtio-serial port; the guest HAL stubs consume them.

## QEMU command line (canonical)

```
qemu-system-aarch64 \
  -machine virt,highmem=on,accel=hvf \
  -cpu host -smp 4 -m 4096 \
  -kernel .../base/kernel \
  -append "console=ttyAMA0 androidboot.hardware=cutf_cvm androidboot.selinux=permissive androidboot.verifiedbootstate=orange androidboot.vbmeta.device=PARTUUID=... loglevel=7" \
  -drive if=none,id=system,file=system.img,format=raw,readonly=on \
  -device virtio-blk-pci,drive=system \
  -drive if=none,id=vendor,file=vendor.img,format=raw,readonly=on \
  -device virtio-blk-pci,drive=vendor \
  -drive if=none,id=userdata,file=userdata.qcow2,format=qcow2 \
  -device virtio-blk-pci,drive=userdata \
  -device virtio-gpu-pci \
  -device virtio-keyboard-pci \
  -device virtio-multitouch-pci \
  -device qemu-xhci,id=xhci \
  -device usb-audio,bus=xhci.0,audiodev=snd0 \
  -audiodev coreaudio,id=snd0,out.frequency=48000,out.channels=2,in.frequency=48000,in.channels=1 \
  -device virtio-serial-pci \
  -chardev socket,id=c17vm0,path=.../events.sock,server=on,wait=off \
  -device virtserialport,chardev=c17vm0,name=c17vm.events \
  -fsdev local,id=c17vmfs,path=.../share,security_model=none \
  -device virtio-9p-pci,fsdev=c17vmfs,mount_tag=c17vm_share \
  -display none -vnc 127.0.0.1:5901 \
  -serial file:serial.log -monitor none
```

Notes:

* `-cpu host` requires HVF on Apple Silicon. On an x86_64 host QEMU cannot run
  an arm64 guest with HVF at all; that is why the app targets Apple Silicon.
* `androidboot.verifiedbootstate=orange` and a vbmeta with verification
  disabled are the "disable verified boot for the emulator images only"
  requirement. It is applied to the generated vbmeta, never to a physical
  device.
* `-vnc` is loopback-only. The RFB client is in-process, so no VNC password is
  needed; bind to `127.0.0.1` and pick an ephemeral port at launch.

## Storage layout

```
~/Library/Application Support/C17VM/
├── gsi/<sha256>/system.img       imported, verified
├── disks/userdata.qcow2          created on first Start
├── disks/system-rw.qcow2         optional writable overlay
├── base/kernel, vendor.img, vbmeta.img
├── share/                        files staged for the virtual camera
└── logs/serial.log, qemu.log
```

Nothing is stored in the app bundle; the bundle is read-only and signed. The
GSI is never copied into the repository.

## Why an embedded VNC client

QEMU on macOS can only open its own window (`-display cocoa`) or run headless.
To satisfy "the phone screen appears inside the app window", C17VM runs
headless and speaks RFB to QEMU. RFB carries both the framebuffer and input
events, so a single socket gives screen, keyboard and touch. The implementation
(`app/C17VM/VNCClient.swift`) supports RFB 3.8, Raw and DesktopSize encodings,
and sends `PointerEvent`/`KeyEvent`.

## Audio path

```
Android AudioFlinger → tinyalsa → snd-usb-audio (guest kernel)
      → USB isochronous endpoints on xHCI
      → QEMU usb-audio (patched: EP1 OUT playback, EP2 IN capture)
      → QEMU coreaudio backend (48 kHz stereo out / 48 kHz mono in)
      → Mac speaker / Mac microphone
```

The guest sees a real ALSA card (`card 0: Audio [QEMU USB Audio]`) with a
playback PCM and a capture PCM. See `AUDIO.md`.

## Fingerprint and camera path

```
C17VM UI buttons ──write──▶ virtio-serial port "c17vm.events"
                                   │
                       guest: c17vm-bridge (daemon)
                         ├── fingerprint HAL (vendor.oplus.hardware.biometrics.fingerprint@2.1)
                         └── camera config (virtual_camera provider)
```

Fingerprint events are newline-delimited JSON such as
`{"event":"finger.touch"}` and `{"event":"finger.wrong"}`. Camera selection
(`test-pattern`, image path, video path) is sent the same way; the guest camera
HAL reads the file from a 9p share (`c17vm_share`, mounted at `/mnt/c17vm`) and
feeds frames to the AOSP virtual camera provider. See `FINGERPRINT.md` and
`CAMERA.md`.

## Threading and lifecycle

* QEMU runs on a `Process`; stdout/stderr are piped to a ring buffer and to
  `logs/`.
* The RFB client uses blocking BSD sockets on a dedicated read queue and a
  separate write queue; frames are published to SwiftUI on the main actor.
* Start is refused while another instance is running. Stop sends `SIGTERM`,
  waits up to five seconds, then `SIGKILL`.
