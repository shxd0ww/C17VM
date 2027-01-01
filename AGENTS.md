# Repository notes

C17VM is a SwiftUI app (macOS 14+, Apple Silicon) plus a CLI that installs and
boots Google's Android 17 ARM64 emulator image. All code lives in `app/C17VM/`
and `tools/c17vm-setup/`; both compile from the same sources.

## Build and test

```bash
./scripts/build-app.sh    # dist/C17VM.app (app + CLI), macOS only
./scripts/make-dmg.sh     # dist/C17VM.dmg
./scripts/build-cli.sh    # dist/c17vm-setup, also builds on Linux
```

On Linux the Swift runtime libraries are not on the default loader path, and the
toolchain is not installed in the sandbox image. It lives outside the repo and
`/tmp` is wiped between sessions, so reinstall it first:

```bash
cd /tmp && curl -sL -o swift.tar.gz \
  https://download.swift.org/swift-6.2-release/ubuntu2404/swift-6.2-RELEASE/swift-6.2-RELEASE-ubuntu24.04.tar.gz \
  && tar xzf swift.tar.gz && mv swift-6.2-RELEASE-ubuntu24.04 swift
export PATH=/tmp/swift/usr/bin:$PATH
export LD_LIBRARY_PATH=/workspace/libs/usr/lib/x86_64-linux-gnu:/tmp/swift/usr/lib/swift/linux
./scripts/build-cli.sh
```

It is the ubuntu24.04 build on a Debian 13 host; the ncurses libraries it wants
come from `/workspace/libs`.

`C17VM_HOME` overrides the storage root (default
`~/Library/Application Support/C17VM`), `C17VM_UNZIP` overrides `/usr/bin/unzip`.

## Things that have bitten us

* The CLI must stay inside a `@main` type. Top-level `await` in `main.swift`
  with local `let` bindings produced an uninitialised array (`items.count` was
  negative) and fetched the wrong artifact. See fix 7 in
  `docs/FRAMEWORK-FIXES-LOG.md`.
* `EmulatorLauncher` reads `emulator.log` to decide retries, so the pipe
  readers must write to `logHandle` and `settle()` must pump the run loop.
* The emulator refuses `-accel off` unless `ANDROID_I_WANT_MY_TCG=yes` is set,
  and QEMU still picks HVF unless `-qemu -accel tcg` is passed as well.
* CI runs each job in a different environment: `swift:6.2` has no `xxd`, and
  `status` exits 1 until every item is installed, so never pipe it into grep
  under `pipefail`.
* GitHub's `macos-15` arm64 runners have no nested virtualisation
  (`HVF error: HV_UNSUPPORTED`), so Android cannot boot there.

## Verification rules

`docs/MILESTONES.md` marks a milestone verified only when the log is quoted.
Setup (base, emulator, GSI) is verified; Android boot is not. Keep that split
honest when editing docs.
