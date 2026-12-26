import Foundation

/// Builds the text behind the "Copy Diagnostics" button: the launch command,
/// the serial console, logcat, the file checklist and the guest screen size.
enum Diagnostics {
    static let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        ?? "0.3.0"

    static func report(paths: AppPaths,
                       mode: BootMode,
                       state: String,
                       lastArguments: [String],
                       adbOnline: Bool,
                       guestSize: String?,
                       guestDensity: String?,
                       extraLog: [String] = []) -> String {
        var lines: [String] = []
        let display = PhoneProfiles.current
        lines.append("C17VM \(appVersion) diagnostics")
        lines.append("generated: \(ISO8601DateFormatter().string(from: Date()))")
        lines.append("host: \(ProcessInfo.processInfo.operatingSystemVersionString)")
        lines.append("boot mode: \(mode.title) (\(mode.avdName))")
        lines.append("app state: \(state)")
        lines.append("adb online: \(adbOnline ? "yes" : "no")")
        lines.append("guest screen: \(guestSize ?? "unknown") at \(guestDensity ?? "unknown")")
        lines.append("hypervisor: \(EmulatorLauncher.hypervisorSupport() ?? "not reported on this host")")
        lines.append("display profile: \(display.name) \(display.widthPixels)x\(display.heightPixels)"
            + " @\(display.densityDPI) dpi, \(display.aspectLabel), "
            + String(format: "%.1f x %.1f mm", display.activeWidthMM, display.activeHeightMM))
        lines.append("")
        lines.append("paths")
        lines.append("  root:      \(paths.root.path)")
        lines.append("  base:      \(paths.systemImageDir.path)")
        lines.append("  gsi:       \(paths.gsiSystemImageURL.path)")
        lines.append("  super:     \(paths.gsiSuperImageURL.path)")
        lines.append("  emulator:  \(paths.emulatorBinary.path)")
        lines.append("  adb:       \(paths.adbBinary.path)")
        lines.append("  logs:      \(paths.logsDir.path)")
        lines.append("  free disk: \(SetupError.gb(SetupCore.freeSpace(at: paths.root)))")
        lines.append("")
        lines.append("checklist")
        for check in ImageSet.allChecks(paths: paths) {
            let mark = check.status == .ok ? "OK  " : (check.status == .optional ? "--  " : "FAIL")
            lines.append("  [\(mark)] \(check.title): \(check.detail)")
        }
        if let reason = ImageSet.blockingReason(for: mode, paths: paths) {
            lines.append("  blocked: \(reason)")
        }
        lines.append("")
        lines.append("launch command")
        lines.append("  \(paths.emulatorBinary.path) " + lastArguments.joined(separator: " "))
        let launcher = EmulatorLauncher()
        let environment = launcher.launchEnvironment(paths: paths).sorted { $0.key < $1.key }
        lines.append("environment")
        for (key, value) in environment where key.hasPrefix("ANDROID") || key == "QT_QPA_PLATFORM" {
            lines.append("  \(key)=\(value)")
        }
        lines.append("")
        for (title, url, limit) in [("serial console (emulator.log)", paths.emulatorLogURL, 200),
                                    ("logcat", paths.logcatURL, 120),
                                    ("kernel log", paths.serialLogURL, 60)] {
            lines.append("\(title) — \(url.path)")
            lines.append(tail(of: url, limit: limit))
            lines.append("")
        }
        if !extraLog.isEmpty {
            lines.append("session log")
            lines.append(contentsOf: extraLog.suffix(120))
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    static func tail(of url: URL, limit: Int) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "  (no file)" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let window: UInt64 = 256 * 1024
        let start = size > window ? size - window : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.readToEnd()) ?? Data()
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(limit).map { "  " + $0 }.joined(separator: "\n")
    }
}
