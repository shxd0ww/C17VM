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

/// All mutable app state. Every UI mutation happens on the main actor.
@MainActor
final class VMController: ObservableObject {
    @Published private(set) var state: VMState = .idle
    @Published private(set) var frame: CGImage?
    @Published private(set) var logs: [String] = []
    @Published var config = DeviceConfig()
    @Published private(set) var image: ImportedImage?
    @Published private(set) var baseReady = false
    @Published private(set) var gsiReady = false
    @Published var bootMode: BootMode = .base
    @Published var errorMessage: String?
    @Published private(set) var vncConnected = false

    let paths: AppPaths
    let setup: SetupEngine
    private let installer = GSIInstaller()
    private let disks = DiskManager()
    private lazy var emulator = EmulatorLauncher()
    private lazy var vnc = VNCClient()

    init() {
        let paths = AppPaths()
        self.paths = paths
        self.setup = SetupEngine(paths: paths)
        refreshEnvironment()
        emulator.onLog = { [weak self] line in
            Task { @MainActor in self?.appendLog(line) }
        }
        emulator.onExit = { [weak self] status in
            Task { @MainActor in
                self?.appendLog("Emulator exited with status \(status)")
                self?.state = .idle
                self?.frame = nil
                self?.vnc.disconnect()
                self?.vncConnected = false
            }
        }
        vnc.onFrame = { [weak self] image in
            Task { @MainActor in self?.frame = image }
        }
        vnc.onConnectionChange = { [weak self] connected in
            Task { @MainActor in self?.vncConnected = connected }
        }
    }

    func refreshEnvironment() {
        setup.refresh()
        baseReady = setup.isReady(.base) && setup.isReady(.emulator)
        gsiReady = setup.isReady(.gsi)
        image = (try? installer.loadImportedImage(at: paths)) ?? nil
    }

    var canStart: Bool {
        switch bootMode {
        case .base: return baseReady
        case .gsi: return baseReady && gsiReady
        }
    }

    // MARK: - Setup

    func runSetup() {
        setup.startAll()
    }

    // MARK: - GSI import (backup path)

    func importGSI(from url: URL) {
        errorMessage = nil
        state = .preparing
        Task {
            do {
                let imported = try await installer.importGSI(from: url, into: paths) { line in
                    Task { @MainActor in self.appendLog(line) }
                }
                self.image = imported
                self.setup.core.set(.gsi, status: "ready",
                                    message: "Imported from \(imported.sourceName).")
                self.setup.refresh()
                self.gsiReady = true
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
        guard canStart else {
            errorMessage = bootMode == .base
                ? "Run Set Up C17VM first: the Android 17 base and the emulator are required."
                : "Run Set Up C17VM first: the base, the emulator and the ColorOS GSI are required."
            return
        }
        errorMessage = nil
        state = .preparing
        appendLog("Preparing the \(bootMode.title) virtual device…")

        Task {
            do {
                try disks.prepare(config: config, paths: paths)
                state = .starting
                let port = try emulator.start(mode: bootMode, paths: paths, config: config)
                appendLog("Emulator started; screen on 127.0.0.1:\(port)")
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
        emulator.stop()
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

    // MARK: - Input and virtual sensors

    func pointer(x: Int, y: Int, buttons: UInt8) {
        vnc.sendPointer(x: x, y: y, buttons: buttons)
    }

    func key(keysym: UInt32, down: Bool) {
        vnc.sendKey(keysym: keysym, down: down)
    }

    func fingerprint(_ event: FingerprintEvent) {
        guard state == .running else { return }
        let command: String
        switch event {
        case .touch: command = "finger touch"
        case .wrong: command = "finger touch 0"
        case .cancel: command = "finger remove"
        }
        let reply = emulator.consoleCommand(command)
        let trimmed = reply?.trimmingCharacters(in: .whitespacesAndNewlines)
        appendLog("fingerprint → \(command)\(trimmed.map { " · \($0)" } ?? "")")
    }

    // MARK: - Logs

    func appendLog(_ line: String) {
        let stamped = "[\(Self.timeFormatter.string(from: Date()))] \(line)"
        logs.append(stamped)
        if logs.count > 4000 { logs.removeFirst(logs.count - 4000) }
        emulator.appendToLogFile(stamped)
    }

    func clearLogs() { logs.removeAll() }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}

enum FingerprintEvent: String {
    case touch = "finger.touch"
    case wrong = "finger.wrong"
    case cancel = "finger.cancel"
}
