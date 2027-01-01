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
    var avdDir: URL { self.avdDir("C17VM") }
    var avdIniURL: URL { self.avdIniURL("C17VM") }
    var avdConfigURL: URL { self.avdConfigURL("C17VM") }

    func avdDir(_ name: String) -> URL {
        avdHome.appendingPathComponent("\(name).avd", isDirectory: true)
    }
    func avdIniURL(_ name: String) -> URL {
        avdHome.appendingPathComponent("\(name).ini")
    }
    func avdConfigURL(_ name: String) -> URL {
        avdDir(name).appendingPathComponent("config.ini")
    }

    /// The directory the emulator treats as ANDROID_SDK_ROOT.
    var sdkRoot: URL { root }
    var systemImageDir: URL {
        baseDir.appendingPathComponent("android-37.0/default/arm64-v8a", isDirectory: true)
    }
    /// The GSI AVD's system image directory: the base kernel, ramdisk, vendor
    /// and key, plus the super image built from the ColorOS GSI.
    var gsiSystemImageDir: URL {
        baseDir.appendingPathComponent("android-37.0/c17gsi/arm64-v8a", isDirectory: true)
    }
    var superManifestURL: URL { gsiDir.appendingPathComponent("super.json") }
    var emulatorBinary: URL { emulatorDir.appendingPathComponent("emulator") }
    var adbBinary: URL { platformToolsDir.appendingPathComponent("adb") }

    /// The ColorOS GSI as shipped (raw ext4) and the super image built from it.
    var gsiSystemImageURL: URL {
        SetupCatalog.gsi.installPath(self).appendingPathComponent("system.img")
    }
    var gsiSuperImageURL: URL { gsiDir.appendingPathComponent("super.img") }
    var gsiSuperAVDSystemURL: URL { disksDir.appendingPathComponent("super-system.img") }
    var screenshotsDir: URL { root.appendingPathComponent("screenshots", isDirectory: true) }
    var diagnosticsURL: URL { logsDir.appendingPathComponent("diagnostics.txt") }
    var canonicalArchiveURL: URL { downloadsDir.appendingPathComponent("c17vm-download.zip") }

    func ensure() throws {
        let fm = FileManager.default
        for dir in [root, downloadsDir, baseDir, emulatorDir, platformToolsDir,
                    avdHome, androidHome, gsiDir, disksDir, logsDir, shareDir, toolsDir,
                    screenshotsDir, systemImageDir] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func artifactFile(_ id: String) -> URL {
        downloadsDir.appendingPathComponent("\(id).zip")
    }
}
