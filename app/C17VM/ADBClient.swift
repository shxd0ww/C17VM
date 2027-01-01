import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(ImageIO)
import ImageIO
import CoreGraphics
#endif

/// Screen and input through adb. The emulator's own framebuffer is read with
/// `adb exec-out screencap`, which works with any GPU mode and needs no VNC.
struct ADBClient {
    let adb: URL
    let serial: String

    init(paths: AppPaths, serial: String = "emulator-5554") {
        self.adb = paths.adbBinary
        self.serial = serial
    }

    var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: adb.path) }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["ADB_MDNS"] = "0"
        env["ADB_TRACE"] = ""
        return env
    }

    @discardableResult
    func run(_ arguments: [String], timeout: TimeInterval = 25,
             question: String? = nil) throws -> Data {
        guard isInstalled else {
            throw Failure(message: "adb is not installed at \(adb.path)")
        }
        let process = Process()
        process.executableURL = adb
        process.arguments = ["-s", serial] + arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        try? pipe.fileHandleForWriting.close()

        let data = ProcessIO.read(pipe.fileHandleForReading, timeout: timeout)
        ProcessIO.terminate(process)
        if process.terminationStatus != 0, let question {
            let text = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(message: "\(question) failed (\(process.terminationStatus)): \(text)")
        }
        return data
    }

    func startServer() {
        let process = Process()
        process.executableURL = adb
        process.arguments = ["start-server"]
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try? process.run()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            process.waitUntilExit()
            done.signal()
        }
        if done.wait(timeout: .now() + 20) == .timedOut {
            process.terminate()
        }
    }

    /// "device" once Android's adbd answers, "offline" while it is still
    /// starting, "" when nothing is listening.
    func state() -> String {
        guard isInstalled else { return "" }
        let process = Process()
        process.executableURL = adb
        process.arguments = ["-s", serial, "get-state"]
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        try? pipe.fileHandleForWriting.close()
        let data = ProcessIO.read(pipe.fileHandleForReading, timeout: 5)
        ProcessIO.terminate(process)
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("device") { return "device" }
        if text.contains("offline") { return "offline" }
        return ""
    }

    func isOnline() -> Bool { state() == "device" }

    func shell(_ command: String, timeout: TimeInterval = 15) -> String? {
        guard let data = try? run(["shell", command], timeout: timeout) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Raw PNG of the current guest screen.
    func screenshotPNG(timeout: TimeInterval = 20) -> Data? {
        guard let data = try? run(["exec-out", "screencap", "-p"], timeout: timeout),
              data.count > 8, data.prefix(8) == Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
        else { return nil }
        return data
    }

    #if canImport(ImageIO)
    static func image(fromPNG data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return image
    }

    func screenshot() -> CGImage? {
        guard let data = screenshotPNG() else { return nil }
        return Self.image(fromPNG: data)
    }
    #endif

    // MARK: - Input

    func tap(x: Int, y: Int) {
        _ = try? run(["shell", "input", "tap", "\(x)", "\(y)"])
    }

    func swipe(from: (Int, Int), to: (Int, Int), durationMS: Int = 200) {
        _ = try? run(["shell", "input", "swipe",
                      "\(from.0)", "\(from.1)", "\(to.0)", "\(to.1)", "\(durationMS)"])
    }

    func text(_ value: String) {
        guard !value.isEmpty else { return }
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: " ", with: "%s")
            .replacingOccurrences(of: "'", with: "\\'")
        _ = try? run(["shell", "input", "text", escaped])
    }

    func keyEvent(_ code: Int) {
        _ = try? run(["shell", "input", "keyevent", "\(code)"])
    }

    // MARK: - Facts about the guest

    /// "1256x2760" as the guest reports it.
    func wmSize() -> String? {
        guard let text = shell("wm size") else { return nil }
        for line in text.split(separator: "\n") {
            if let range = line.range(of: "size:") {
                return String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    func wmDensity() -> String? {
        guard let text = shell("wm density") else { return nil }
        for line in text.split(separator: "\n") {
            if let range = line.range(of: "density:") {
                return String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    func logcatTail(lines: Int = 400) -> String {
        guard let data = try? run(["logcat", "-d", "-t", "\(lines)"], timeout: 20) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

extension ADBClient {
    /// ColorOS's Wi-Fi code crashes system_server when Android has no Ethernet
    /// service, and Android only starts it on devices that declare the feature.
    /// The system partition cannot be remounted on this build, so a copy of
    /// the permissions folder is mounted over it and the framework restarted.
    /// The mount is lost on reboot, so this runs on every boot.
    func declareEthernet(avd: String, log: (String) -> Void) {
        // Only ever change ColorOS: ask the guest itself what it is. (The
        // emulator console's "avd name" needs a token and can answer nothing.)
        var fingerprint = ""
        for _ in 0..<90 where fingerprint.isEmpty {
            let data = (try? run(["shell", "getprop", "ro.build.fingerprint"])) ?? Data()
            fingerprint = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if fingerprint.isEmpty { Thread.sleep(forTimeInterval: 2) }
        }
        guard fingerprint.hasPrefix("OPPO/") else {
            log("Ethernet fix skipped: this is not ColorOS (\(fingerprint)).")
            return
        }
        log("Checking whether ColorOS needs the Ethernet fix…")

        _ = try? run(["root"])
        Thread.sleep(forTimeInterval: 3)
        for _ in 0..<60 where !isOnline() { Thread.sleep(forTimeInterval: 2) }

        let target = "/system/etc/permissions/c17vm.ethernet.xml"
        if (try? run(["shell", "ls", target], question: "check")) == nil {
            applyEthernetMount(log: log)
        }
        wakeAndSaveLogs(log: log)
    }

    private func applyEthernetMount(log: (String) -> Void) {
        let script = """
        set -e
        mkdir -p /dev/c17perm
        cp -r /system/etc/permissions/. /dev/c17perm/
        echo '<permissions><feature name="android.hardware.ethernet" /></permissions>' > /dev/c17perm/c17vm.ethernet.xml
        chmod 755 /dev/c17perm
        chmod 644 /dev/c17perm/*.xml
        mount -o bind /dev/c17perm /system/etc/permissions
        stop
        setprop sys.boot_completed 0
        start
        """
        do {
            try run(["shell", script], timeout: 90, question: "Ethernet fix")
            log("Ethernet fix applied. Android's interface is restarting.")
        } catch {
            log(error.localizedDescription)
        }
    }

    /// Once ColorOS has booted, wakes and unlocks the screen, then saves the
    /// guest's logs next to the app's own, for when the screen stays black.
    private func wakeAndSaveLogs(log: (String) -> Void) {
        func booted() -> Bool {
            let value = (try? run(["shell", "getprop", "sys.boot_completed"])) ?? Data()
            return String(decoding: value, as: UTF8.self).hasPrefix("1")
        }
        for _ in 0..<60 where !booted() { Thread.sleep(forTimeInterval: 5) }

        _ = try? run(["shell", "input", "keyevent", "KEYCODE_WAKEUP"])
        _ = try? run(["shell", "wm", "dismiss-keyguard"])
        Thread.sleep(forTimeInterval: 10)

        // adb lives in <root>/platform-tools.
        let logs = adb.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("logs")
        for (file, extra) in [("crash.txt", ["-b", "crash"]), ("logcat.txt", [String]())] {
            if let data = try? run(["logcat", "-d"] + extra, timeout: 60) {
                try? data.write(to: logs.appendingPathComponent(file))
            }
        }
        log("Screen woken. crash.txt and logcat.txt are in the log folder.")
    }
}
