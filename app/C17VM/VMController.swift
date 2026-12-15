import Foundation
import SwiftUI
import Combine
import AppKit
import CoreGraphics

enum VMState: String {
    case idle
    case preparing
    case starting
    case running
    case stopping
    case failed
}

struct DeviceConfig {
    var memoryMB: Int = 4096
    var cpuCount: Int = 4
    var userDataGB: Int = 8
    var writableSystem: Bool = false
}

struct ImportedImage: Codable, Identifiable {
    var id: String { sha256 }
    let sha256: String
    let sourceName: String
    let importedAt: Date
    let systemImagePath: String
    let sizeBytes: UInt64
}

/// All mutable app state. Every UI mutation happens on the main actor.
@MainActor
final class VMController: ObservableObject {
    @Published private(set) var state: VMState = .idle
    @Published private(set) var frame: CGImage?
    @Published private(set) var logs: [String] = []
    @Published var config = DeviceConfig()
    @Published private(set) var image: ImportedImage?
    @Published private(set) var baseReady = false
    @Published var errorMessage: String?
    @Published private(set) var vncConnected = false

    let paths = AppPaths()
    private let installer = GSIInstaller()
    private let disks = DiskManager()
    private lazy var qemu = QEMULauncher()
    private lazy var vnc = VNCClient()

    init() {
        refreshEnvironment()
        qemu.onLog = { [weak self] line in
            Task { @MainActor in self?.appendLog(line) }
        }
        vnc.onFrame = { [weak self] image in
            Task { @MainActor in self?.frame = image }
        }
        vnc.onConnectionChange = { [weak self] connected in
            Task { @MainActor in self?.vncConnected = connected }
        }
    }

    func refreshEnvironment() {
        image = (try? installer.loadImportedImage(at: paths)) ?? nil
        baseReady = disks.baseImagesPresent(at: paths)
    }

    // MARK: - GSI import

    func importGSI(from url: URL) {
        errorMessage = nil
        state = .preparing
        Task {
            do {
                let imported = try await installer.importGSI(from: url, into: paths) { line in
                    Task { @MainActor in self.appendLog(line) }
                }
                self.image = imported
                self.state = .idle
                self.appendLog("Imported GSI: \(imported.sourceName) sha256=\(imported.sha256)")
            } catch {
                self.state = .failed
                self.errorMessage = error.localizedDescription
                self.appendLog("Import failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard state == .idle || state == .failed else { return }
        guard let image else {
            errorMessage = "Import a ColorOS 17 GSI first."
            return
        }
        guard baseReady else {
            errorMessage = "Android 17 base images are missing. Run scripts/fetch-base.sh."
            return
        }
        errorMessage = nil
        state = .preparing
        appendLog("Preparing disks…")

        Task {
            do {
                try disks.prepare(image: image, config: config, paths: paths)
                state = .starting
                let port = try qemu.start(image: image, config: config, paths: paths)
                appendLog("QEMU started, VNC on 127.0.0.1:\(port)")
                state = .running
                vnc.connect(port: port)
            } catch {
                state = .failed
                errorMessage = error.localizedDescription
                appendLog("Start failed: \(error.localizedDescription)")
            }
        }
    }

    func stop() {
        guard state == .running || state == .starting else { return }
        state = .stopping
        vnc.disconnect()
        qemu.stop()
        state = .idle
        frame = nil
        vncConnected = false
        appendLog("Stopped.")
    }

    func reset() {
        let wasRunning = state == .running
        stop()
        do {
            try disks.eraseUserData(at: paths)
            appendLog("User data erased.")
        } catch {
            errorMessage = error.localizedDescription
        }
        if wasRunning {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.start() }
        }
    }

    // MARK: - Virtual devices

    func pointer(x: Int, y: Int, buttons: UInt8) {
        vnc.sendPointer(x: x, y: y, buttons: buttons)
    }

    func key(keysym: UInt32, down: Bool) {
        vnc.sendKey(keysym: keysym, down: down)
    }

    func fingerprint(_ event: FingerprintEvent) {
        guard state == .running else { return }
        qemu.sendEvent(event.json)
        appendLog("fingerprint event → \(event.rawValue)")
    }

    func setCamera(mode: CameraMode, path: String? = nil) {
        guard state == .running else { return }
        var guestPath: String?
        if let path, mode != .testPattern {
            let name = mode == .image ? "camera.jpg" : "camera.mp4"
            let dst = paths.shareDir.appendingPathComponent(name)
            do {
                try? FileManager.default.removeItem(at: dst)
                try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: dst)
                guestPath = "/mnt/c17vm/\(name)"
            } catch {
                errorMessage = "Could not stage the camera file: \(error.localizedDescription)"
                return
            }
        }
        qemu.sendEvent(CameraCommand(mode: mode, path: guestPath).json)
        appendLog("camera mode → \(mode.rawValue)\(guestPath.map { " (\($0))" } ?? "")")
    }

    // MARK: - Logs

    func appendLog(_ line: String) {
        let stamped = "[\(Self.timeFormatter.string(from: Date()))] \(line)"
        logs.append(stamped)
        if logs.count > 4000 { logs.removeFirst(logs.count - 4000) }
        qemu.appendToLogFile(stamped)
    }

    func clearLogs() { logs.removeAll() }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

// MARK: - Event payloads

enum FingerprintEvent: String {
    case touch = "finger.touch"
    case wrong = "finger.wrong"
    case cancel = "finger.cancel"
    var json: String { "{\"event\":\"\(rawValue)\"}\n" }
}

enum CameraMode: String {
    case testPattern = "test-pattern"
    case image
    case video
}

struct CameraCommand {
    let mode: CameraMode
    let path: String?
    var json: String {
        var dict: [String: String] = ["event": "camera.mode", "value": mode.rawValue]
        if let path { dict["path"] = path }
        let data = try! JSONSerialization.data(withJSONObject: dict)
        return String(data: data, encoding: .utf8)! + "\n"
    }
}
