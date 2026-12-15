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
          boot [seconds]      start the base and watch the kernel log

        items: base, emulator, gsi, all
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
        print("  \(item.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0))"
              + "\(status.padding(toLength: 12, withPad: " ", startingAt: 0))"
              + state.message)
    }

    static func spinRunLoop(seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    static func item(named name: String) -> SetupItem? {
        SetupItem(rawValue: name.lowercased())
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
                try EmulatorLauncher().prepareAVD(paths: paths, config: DeviceConfig())
                print("AVD ready: \(paths.avdConfigURL.path)")
            } catch {
                FileHandle.standardError.write(Data("avd: \(error.localizedDescription)\n".utf8))
                exit(1)
            }

        case "boot":
            let seconds = arguments.count > 1 ? (Int(arguments[1]) ?? 900) : 900
            let launcher = EmulatorLauncher()
            var markers = Set<String>()
            launcher.onLog = { line in
                print(line)
                fflush(stdout)
                for marker in ["init: init first stage started", "init: Starting service 'zygote'",
                               "init: Starting service 'surfaceflinger'", "sys.boot_completed"] {
                    if line.contains(marker) { markers.insert(marker) }
                }
            }
            do {
                let port = try launcher.start(mode: .base, paths: paths, config: DeviceConfig())
                print("boot: emulator started, VNC 127.0.0.1:\(port), waiting up to \(seconds)s")
                let deadline = Date().addingTimeInterval(Double(seconds))
                while Date() < deadline && launcher.isRunning {
                    spinRunLoop(seconds: 1)
                    if markers.contains("init: Starting service 'surfaceflinger'") { break }
                }
                launcher.stop()
                print("boot: markers: " + markers.sorted().joined(separator: ", "))
                exit(markers.isEmpty ? 1 : 0)
            } catch {
                FileHandle.standardError.write(Data("boot: \(error.localizedDescription)\n".utf8))
                exit(1)
            }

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
