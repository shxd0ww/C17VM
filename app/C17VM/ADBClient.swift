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
private final class DataBox {
    private let lock = NSLock()
    private var storage = Data()

    func append(_ chunk: Data) {
        lock.lock()
        storage.append(chunk)
        lock.unlock()
    }

    var value: Data {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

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

        let data = Self.read(pipe.fileHandleForReading, timeout: timeout)
        if process.isRunning {
            process.terminate()
        }
        let exitDeadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < exitDeadline {
            usleep(100_000)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        process.waitUntilExit()
        if process.terminationStatus != 0, let question {
            let text = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(message: "\(question) failed (\(process.terminationStatus)): \(text)")
        }
        return data
    }

    /// Reads until EOF or the deadline. `availableData` blocks with no timeout
    /// of its own, so a stalled adb (device present, not booted) used to hang
    /// the caller forever; the read runs on its own thread and is abandoned.
    static func read(_ handle: FileHandle, timeout: TimeInterval) -> Data {
        let collected = DataBox()
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                collected.append(chunk)
            }
            finished.signal()
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            try? handle.close()
        }
        return collected.value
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
        var data = Data()
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        process.waitUntilExit()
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
