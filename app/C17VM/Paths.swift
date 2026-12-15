import Foundation

/// Every file C17VM owns lives under one directory:
/// ~/Library/Application Support/C17VM on macOS.
struct AppPaths {
    let root: URL

    init(root: URL? = nil) {
        if let root {
            self.root = root.standardizedFileURL
            return
        }
        if let override = ProcessInfo.processInfo.environment["C17VM_HOME"], !override.isEmpty {
            self.root = URL(fileURLWithPath: override, isDirectory: true).standardizedFileURL
            return
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask).first!
        self.root = support.appendingPathComponent("C17VM", isDirectory: true)
    }

    var downloadsDir: URL { root.appendingPathComponent("downloads", isDirectory: true) }
    var baseDir: URL { root.appendingPathComponent("system-images", isDirectory: true) }
    var emulatorDir: URL { root.appendingPathComponent("emulator", isDirectory: true) }
    var platformToolsDir: URL { root.appendingPathComponent("platform-tools", isDirectory: true) }
    var avdHome: URL { root.appendingPathComponent("avd", isDirectory: true) }
    var androidHome: URL { root.appendingPathComponent(".android", isDirectory: true) }
    var gsiDir: URL { root.appendingPathComponent("gsi", isDirectory: true) }
    var disksDir: URL { root.appendingPathComponent("disks", isDirectory: true) }
    var logsDir: URL { root.appendingPathComponent("logs", isDirectory: true) }
    var shareDir: URL { root.appendingPathComponent("share", isDirectory: true) }
    var toolsDir: URL { root.appendingPathComponent("tools", isDirectory: true) }

    var setupStateURL: URL { root.appendingPathComponent("setup.json") }
    var importedManifestURL: URL { root.appendingPathComponent("imported.json") }
    var serialLogURL: URL { logsDir.appendingPathComponent("kernel.log") }
    var logcatURL: URL { logsDir.appendingPathComponent("logcat.log") }
    var emulatorLogURL: URL { logsDir.appendingPathComponent("emulator.log") }
    var userDataURL: URL { disksDir.appendingPathComponent("userdata.img") }
    var systemOverlayURL: URL { disksDir.appendingPathComponent("system-rw.qcow2") }
    var avdDir: URL { avdHome.appendingPathComponent("C17VM.avd", isDirectory: true) }
    var avdIniURL: URL { avdHome.appendingPathComponent("C17VM.ini") }
    var avdConfigURL: URL { avdDir.appendingPathComponent("config.ini") }

    /// The directory the emulator treats as ANDROID_SDK_ROOT.
    var sdkRoot: URL { root }
    var systemImageDir: URL {
        baseDir.appendingPathComponent("android-37.0/default/arm64-v8a", isDirectory: true)
    }
    var emulatorBinary: URL { emulatorDir.appendingPathComponent("emulator") }

    func ensure() throws {
        let fm = FileManager.default
        for dir in [root, downloadsDir, baseDir, emulatorDir, platformToolsDir,
                    avdHome, androidHome, gsiDir, disksDir, logsDir, shareDir, toolsDir,
                    systemImageDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func artifactFile(_ id: String) -> URL {
        downloadsDir.appendingPathComponent("\(id).zip")
    }
}
