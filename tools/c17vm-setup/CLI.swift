import Foundation

// Command-line front end for the same SetupCore the app uses. It exists so the
// download, resume, disk-space and SHA-256 paths can be exercised on a real
// machine (and in CI) without driving the GUI.
//
// Everything lives inside `main()`. Top-level `await` with local bindings in a
// `main.swift` produced an uninitialised array on macOS (`items.count` came out
// negative and the loop fetched the wrong artifact), so this file uses @main.

@main
struct C17VMSetup {
    static func usage() -> Never {
        print("""
        usage: c17vm-setup <command> [item]

          status              show what is installed
          prepare <item|all>  download, verify and install
          verify <item>       re-check installed files
          remove <item>       delete an installed item
          verify-hash <item>  hash a downloaded archive and compare
          paths               print the storage layout
          avd                 write the AVD the app uses
          identify <path>     say what a file is, from its bytes
          checklist           every required file, with the reason when missing
          boot [seconds] [gsi] report console markers while the emulator runs
          capture <png> <seconds> [gsi]
                              boot, wait for adb, and save a guest screenshot
          import <path>       install a base, GSI or emulator you already have
          super               build the ColorOS super image and verify it
          diagnostics         print the report behind Copy Diagnostics
          watch [seconds]     list base/GSI files found in Downloads
          validate <item>    run the install checks for one item
          kill-orphans [gsi]  stop emulator children left behind
          launch-args [gsi] [--software]
                              print the emulator command line and environment
          screen <out.png>    save one guest screenshot through adb
          boot [seconds] [gsi]  start the emulator and watch the serial console

        items: base, emulator, gsi, platformTools (or tools), all
        Storage root: \(AppPaths().root.path) (override with C17VM_HOME)
        """)
        exit(2)
    }

    static func human(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func freeSpaceText(_ paths: AppPaths) -> String {
        let free = SetupCore.freeSpace(at: paths.root)
        return free < 0 ? "unknown" : human(free)
    }

    static func describe(_ core: SetupCore, _ item: SetupItem) {
        let state = core.itemState(item)
        let status = core.isReady(item) ? "ready" : state.status
        print("  \(item.rawValue.padding(toLength: 14, withPad: " ", startingAt: 0))"
              + "\(status.padding(toLength: 12, withPad: " ", startingAt: 0))"
              + state.message)
    }

    static func spinRunLoop(seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    static func item(named name: String) -> SetupItem? {
        switch name.lowercased() {
        case "tools", "adb", "platform-tools": return .platformTools
        default:
            let wanted = name.lowercased()
            return SetupItem.allCases.first { $0.rawValue.lowercased() == wanted }
        }
    }

    static func main() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let command = arguments.first else { usage() }

        let paths = AppPaths()
        let core = SetupCore(paths: paths)

        switch command {
        case "paths":
            print("root:       \(paths.root.path)")
            print("downloads:  \(paths.downloadsDir.path)")
            print("base:       \(paths.systemImageDir.path)")
            print("emulator:   \(paths.emulatorBinary.path)")
            print("gsi:        \(SetupCatalog.gsi.installPath(paths).path)")
            print("logs:       \(paths.logsDir.path)")
            print("free disk:  \(freeSpaceText(paths))")

        case "status":
            print("C17VM storage: \(paths.root.path)")
            print("free disk: \(freeSpaceText(paths))")
            for item in SetupItem.allCases { describe(core, item) }
            exit(core.allReady ? 0 : 1)

        case "prepare":
            let target = arguments.count > 1 ? arguments[1] : "all"
            let items: [SetupItem]
            if target == "all" {
                items = SetupItem.allCases
            } else if let item = item(named: target) {
                items = [item]
            } else {
                usage()
            }
            for item in items {
                let artifact = SetupCatalog.artifact(for: item)
                print("==> \(item.title)")
                print("    url:     \(artifact.url.absoluteString)")
                print("    size:    \(artifact.size) bytes")
                print("    archive: \(paths.artifactFile(item.rawValue).path)")
                fflush(stdout)
                do {
                    try await core.prepare(item) { progress in
                        let percent = Int(progress.fraction * 100)
                        let speed = progress.bytesPerSecond > 0
                            ? " (\(human(Int64(progress.bytesPerSecond)))/s)" : ""
                        print("    \(percent)% \(progress.message)\(speed)")
                        fflush(stdout)
                    }
                    let state = core.itemState(item)
                    print("    done (\(state.status) \(state.message))")
                    fflush(stdout)
                } catch {
                    FileHandle.standardError.write(
                        Data("    failed: \(error.localizedDescription)\n".utf8))
                    exit(1)
                }
            }
            for item in SetupItem.allCases { describe(core, item) }

        case "verify":
            guard arguments.count > 1, let item = item(named: arguments[1]) else { usage() }
            do {
                try core.validateInstalled(item)
                print("\(item.rawValue): installed files present")
            } catch {
                FileHandle.standardError.write(
                    Data("\(item.rawValue): \(error.localizedDescription)\n".utf8))
                exit(1)
            }

        case "remove":
            guard arguments.count > 1, let item = item(named: arguments[1]) else { usage() }
            try? core.remove(item)
            print("\(item.rawValue): removed")

        case "verify-hash":
            guard arguments.count > 1, let item = item(named: arguments[1]) else { usage() }
            let artifact = SetupCatalog.artifact(for: item)
            let archive = paths.artifactFile(item.rawValue)
            guard FileManager.default.fileExists(atPath: archive.path) else {
                FileHandle.standardError.write(Data("no archive at \(archive.path)\n".utf8))
                exit(1)
            }
            let actual = try SHA256.hash(fileAt: archive)
            print("expected \(artifact.sha256)")
            print("actual   \(actual)")
            exit(actual.caseInsensitiveCompare(artifact.sha256) == .orderedSame ? 0 : 1)

        case "avd":
            do {
                let mode = arguments.count > 1
                    ? (BootMode(rawValue: arguments[1]) ?? .base) : .base
                try EmulatorLauncher().prepareAVD(mode: mode, paths: paths,
                                                  config: DeviceConfig())
                print("AVD ready: \(paths.avdConfigURL(mode.avdName).path)")
                let display = PhoneProfiles.current
                print("display: \(display.name) \(display.widthPixels)x\(display.heightPixels) "
                      + "@\(display.densityDPI) dpi, \(display.aspectLabel), "
                      + String(format: "%.2f\" (%.1f x %.1f mm)", display.diagonalInches,
                               display.activeWidthMM, display.activeHeightMM))
            } catch {
                FileHandle.standardError.write(Data("avd: \(error.localizedDescription)\n".utf8))
                exit(1)
            }

        case "boot":
            let seconds = arguments.count > 1 ? (Int(arguments[1]) ?? 900) : 900
            let launcher = EmulatorLauncher()
            var markers = Set<String>()
            var guestLines = 0
            launcher.onLog = { line in
                guestLines += 1
                print(line)
                fflush(stdout)
                for marker in ["init: init first stage started", "init: Starting service 'zygote'",
                               "init: Starting service 'surfaceflinger'", "sys.boot_completed"] {
                    if line.contains(marker) { markers.insert(marker) }
                }
            }
            do {
                let bootMode = arguments.contains("gsi") ? BootMode.gsi : BootMode.base
                if bootMode == .gsi {
                    let detail = try GSIBoot.prepare(paths: paths) { fraction, message in
                        print("  \(Int(fraction * 100))% \(message)")
                        fflush(stdout)
                    }
                    print("boot: super image ready (\(detail))")
                }
                // Armed before the start: a start that blocks must not hang a
                // caller that gave this command a time limit.
                let started = Date()
                DispatchQueue.global().asyncAfter(deadline: .now() + Double(seconds) + 90) {
                    print("boot: watchdog fired after \(seconds + 90)s; exiting")
                    fflush(stdout)
                    exit(2)
                }
                let port = try launcher.start(mode: bootMode, paths: paths,
                                              config: DeviceConfig())
                print("boot: emulator started (console port \(port)), waiting up to \(seconds)s")
                fflush(stdout)
                let deadline = started.addingTimeInterval(Double(seconds))
                var nextReport = started.addingTimeInterval(30)
                while Date() < deadline && launcher.isRunning {
                    spinRunLoop(seconds: 1)
                    if Date() >= nextReport {
                        nextReport = Date().addingTimeInterval(30)
                        let elapsed = Int(Date().timeIntervalSince(started))
                        print("boot: \(elapsed)s/\(seconds)s, \(guestLines) console lines, "
                              + "emulator \(launcher.isRunning ? "running" : "exited")")
                        fflush(stdout)
                    }
                    if markers.contains("init: Starting service 'surfaceflinger'") { break }
                }
                print("boot: stopping")
                fflush(stdout)
                launcher.stop()
                print("boot: stopped after \(Int(Date().timeIntervalSince(started)))s")
                print("boot: markers: " + markers.sorted().joined(separator: ", "))
                exit(markers.isEmpty ? 1 : 0)
            } catch {
                FileHandle.standardError.write(Data("boot: \(error.localizedDescription)\n".utf8))
                exit(1)
            }

        case "capture":
            // Boots, waits for adb, and keeps the last screenshot. This is the
            // app's own path: a frame from the guest, not a log line.
            guard arguments.count > 2 else { usage() }
            let out = URL(fileURLWithPath: arguments[1])
            let seconds = Int(arguments[2]) ?? 1800
            let bootMode: BootMode = arguments.contains("gsi") ? BootMode.gsi : BootMode.base
            let launcher = EmulatorLauncher()
            var markers = Set<String>()
            var consoleLines = 0
            launcher.onLog = { line in
                consoleLines += 1
                if consoleLines <= 40 || line.localizedCaseInsensitiveContains("init:")
                    || line.contains("boot_completed") {
                    print(line)
                    fflush(stdout)
                }
                for marker in ["init: init first stage started", "init: Starting service 'zygote'",
                               "init: Starting service 'surfaceflinger'", "sys.boot_completed"] {
                    if line.contains(marker) { markers.insert(marker) }
                }
            }
            let started = Date()
            DispatchQueue.global().asyncAfter(deadline: .now() + Double(seconds) + 120) {
                print("capture: watchdog fired after \(seconds + 120)s; exiting")
                fflush(stdout)
                exit(2)
            }
            do {
                if bootMode == .gsi {
                    let detail = try GSIBoot.prepare(paths: paths) { fraction, message in
                        print("  \(Int(fraction * 100))% \(message)")
                        fflush(stdout)
                    }
                    print("capture: super image ready (\(detail))")
                }
                let port = try launcher.start(mode: bootMode, paths: paths, config: DeviceConfig())
                print("capture: emulator started (console port \(port)), waiting up to \(seconds)s")
                fflush(stdout)

                let adb = ADBClient(paths: paths)
                adb.startServer()
                var shot: Data?
                var online = false
                var finished = false
                let deadline = started.addingTimeInterval(Double(seconds))
                var nextReport = started.addingTimeInterval(30)
                var nextShot = started
                while Date() < deadline && launcher.isRunning {
                    spinRunLoop(seconds: 2)
                    let elapsed = Int(Date().timeIntervalSince(started))
                    if !online && adb.isOnline() {
                        online = true
                        print("capture: adb online after \(elapsed)s")
                        fflush(stdout)
                    }
                    if online {
                        let booted = (adb.shell("getprop sys.boot_completed") ?? "")
                            .trimmingCharacters(in: .whitespacesAndNewlines) == "1"
                        if booted { finished = true }
                        if booted || Date() >= nextShot {
                            nextShot = Date().addingTimeInterval(20)
                            if let png = adb.screenshotPNG(), png.count > 4096 {
                                shot = png
                                print("capture: screenshot after \(elapsed)s, "
                                      + "\(png.count) bytes, boot_completed=\(booted)")
                                fflush(stdout)
                            }
                        }
                        if finished { break }
                    }
                    if Date() >= nextReport {
                        nextReport = Date().addingTimeInterval(30)
                        print("capture: \(elapsed)s/\(seconds)s, \(consoleLines) console lines, "
                              + "adb \(online ? "online" : "offline")")
                        fflush(stdout)
                    }
                }
                let size = adb.wmSize() ?? "unknown"
                let density = adb.wmDensity() ?? "unknown"
                launcher.stop()
                guard let shot else {
                    FileHandle.standardError.write(Data("capture: no screenshot was taken\n".utf8))
                    exit(1)
                }
                try shot.write(to: out)
                print("capture: saved \(shot.count) bytes to \(out.path)")
                print("capture: guest \(size) @\(density)")
                print("capture: boot_completed=\(finished)")
                print("capture: markers: " + markers.sorted().joined(separator: ", "))
                exit(finished ? 0 : 1)
            } catch {
                launcher.stop()
                FileHandle.standardError.write(Data("capture: \(error.localizedDescription)\n".utf8))
                exit(1)
            }

        case "identify":
            guard arguments.count > 1 else { usage() }
            let url = URL(fileURLWithPath: arguments[1])
            let kind = ArtifactIdentity.kind(of: url)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            print("\(url.lastPathComponent): \(size) bytes")
            print("kind: \(kind.rawValue) (\(kind.reason))")
            if let layout = DiskImage.layout(url) {
                print("gpt: \(layout.partitionNames.joined(separator: ", "))"
                      + (DiskImage.hasSuperLayout(url) ? " · liblp super" : ""))
            }
            if kind == .zip {
                do {
                    let inventory = try ArchiveInspector.inspect(url) { print($0) }
                    print("archive: \(inventory.kind.rawValue) (\(inventory.kind.title))")
                    for role in PayloadRole.allCases where inventory.entry(for: role) != nil {
                        print("  \(role.rawValue) → \(inventory.entry(for: role)!)")
                    }
                } catch {
                    print("archive: cannot read the contents: \(error.localizedDescription)")
                    exit(1)
                }
            }

        case "checklist":
            let base = ImageSet.baseChecks(paths: paths)
            let gsi = ImageSet.gsiChecks(paths: paths)
            let superImage = ImageSet.superChecks(paths: paths)
            let tools = ImageSet.toolChecks(paths: paths)
            func line(_ check: ImageSet.Check) {
                let mark = check.status == .ok ? "OK  " : (check.status == .optional ? "----" : "MISS")
                print("  [\(mark)] \(check.title.padding(toLength: 30, withPad: " ", startingAt: 0)) \(check.detail)")
            }
            print("base images")
            base.forEach(line)
            print("gsi")
            gsi.forEach(line)
            print("super")
            superImage.forEach(line)
            print("tools")
            tools.forEach(line)
            print("display: \(PhoneProfiles.current.name) "
                  + "\(PhoneProfiles.current.widthPixels)x\(PhoneProfiles.current.heightPixels) "
                  + "@\(PhoneProfiles.current.densityDPI) dpi")
            for mode in BootMode.allCases {
                if let reason = ImageSet.blockingReason(for: mode, paths: paths) {
                    print("\(mode.title): cannot start — \(reason)")
                } else {
                    print("\(mode.title): ready to start")
                }
            }

        case "import":
            guard arguments.count > 1 else { usage() }
            let url = URL(fileURLWithPath: arguments[1])
            do {
                let item = try await core.installLocal(url) { progress in
                    print("    \(Int(progress.fraction * 100))% \(progress.message)")
                    fflush(stdout)
                }
                print("imported \(item.rawValue): \(core.itemState(item).message)")
                exit(core.isReady(item) ? 0 : 1)
            } catch {
                FileHandle.standardError.write(Data("import failed: \(error.localizedDescription)\n".utf8))
                exit(1)
            }

        case "super":
            do {
                let detail = try GSIBoot.prepare(paths: paths) { fraction, message in
                    print("  \(Int(fraction * 100))% \(message)")
                    fflush(stdout)
                }
                print("super: \(paths.gsiSuperImageURL.path)")
                print("super: \(detail)")
                let size = (try? paths.gsiSuperImageURL.resourceValues(forKeys: [.fileSizeKey])
                    .fileSize) ?? 0
                print("super: \(human(Int64(size))) on disk")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("super failed: \(error.localizedDescription)\n".utf8))
                exit(1)
            }

        case "diagnostics":
            print(Diagnostics.report(paths: paths, mode: .base, state: "cli",
                                     lastArguments: EmulatorLauncher().launchArguments(
                                        mode: .base, paths: paths, config: DeviceConfig()),
                                     adbOnline: ADBClient(paths: paths).isOnline(),
                                     guestSize: nil, guestDensity: nil))

        case "watch":
            let seconds = arguments.count > 1 ? (Double(arguments[1]) ?? 6) : 6
            let watcher = DownloadsWatcher()
            watcher.scansInBackground = false
            watcher.start()
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline, watcher.candidates.isEmpty {
                spinRunLoop(seconds: 0.5)
            }
            print("watching: " + watcher.watching.joined(separator: ", "))
            if watcher.candidates.isEmpty {
                print("no importable files found")
            }
            for candidate in watcher.candidates {
                print("  \(candidate.kind.rawValue)\t\(candidate.size)\t\(candidate.url.path)")
            }

        case "validate":
            guard arguments.count > 1, let item = item(named: arguments[1]) else { usage() }
            do {
                try core.validateInstalled(item)
                print("validate: \(item.rawValue) passes")
            } catch {
                print("validate: \(item.rawValue) fails: \(error.localizedDescription)")
                exit(1)
            }

        case "kill-orphans":
            let mode: BootMode = arguments.contains("gsi") ? .gsi : .base
            let count = EmulatorLauncher().killOrphans(named: mode.avdName)
            print("kill-orphans: \(count) process(es) named \(mode.avdName)")

        case "launch-args":
            let mode: BootMode = arguments.contains("gsi") ? .gsi : .base
            let launcher = EmulatorLauncher()
            if arguments.contains("--software") { launcher.preferSoftwareEmulation() }
            print("mode: \(mode.rawValue)  avd: \(mode.avdName)")
            print("argv: " + ([paths.emulatorBinary.path]
                              + launcher.launchArguments(mode: mode, paths: paths,
                                                         config: DeviceConfig())).joined(separator: " "))
            let environment = launcher.launchEnvironment(paths: paths).sorted { $0.key < $1.key }
            for (key, value) in environment where key.hasPrefix("ANDROID") || key == "QT_QPA_PLATFORM" {
                print("env: \(key)=\(value)")
            }

        case "screen":
            guard arguments.count > 1 else { usage() }
            let out = URL(fileURLWithPath: arguments[1])
            let adb = ADBClient(paths: paths)
            guard adb.isOnline() else {
                FileHandle.standardError.write(Data("adb is not online\n".utf8))
                exit(1)
            }
            guard let png = adb.screenshotPNG() else {
                FileHandle.standardError.write(Data("screencap returned nothing\n".utf8))
                exit(1)
            }
            try png.write(to: out)
            print("saved \(png.count) bytes to \(out.path)")
            print("guest size: \(adb.wmSize() ?? "unknown") density: \(adb.wmDensity() ?? "unknown")")

        case "hash":
            guard arguments.count > 1 else { usage() }
            let url = URL(fileURLWithPath: arguments[1])
            print(try SHA256.hash(fileAt: url))

        case "inspect":
            guard arguments.count > 1 else { usage() }
            let url = URL(fileURLWithPath: arguments[1])
            let archive = try ZipInfo.read(url)
            print("entries: \(archive.entries.count)")
            print("uncompressed: \(human(Int64(archive.uncompressedBytes)))")
            for entry in archive.entries.prefix(40) {
                print("  \(entry.uncompressedSize)\t\(entry.name)")
            }

        default:
            usage()
        }
    }
}
