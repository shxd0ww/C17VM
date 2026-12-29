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
    @Published private(set) var baseReady = false
    @Published private(set) var gsiReady = false
    @Published private(set) var superReady = false
    @Published var bootMode: BootMode = .base
    @Published var errorMessage: String?
    @Published private(set) var adbOnline = false
    @Published private(set) var guestSize: String?
    @Published private(set) var guestDensity: String?
    @Published private(set) var bootCompleted = false
    @Published private(set) var checks: [ImageSet.Check] = []
    @Published private(set) var superMessage = ""
    @Published var lastImportedName: String?
    @Published var lastImportedURL: URL?
    @Published var offerToDeleteDownloads = false
    @Published private(set) var downloadCandidates: [DownloadsWatcher.Candidate] = []

    let paths: AppPaths
    let setup: SetupEngine
    let downloads = DownloadsWatcher()
    private let installer = GSIInstaller()
    private let disks = DiskManager()
    private lazy var emulator = EmulatorLauncher()
    private lazy var adb = ADBClient(paths: paths)

    private var screenTimer: Timer?
    private var pollTimer: Timer?
    private var dragStart: (Int, Int)?
    private var lastFrameAt = Date.distantPast
    private var frameFailures = 0
    private var ethernetFixStarted = false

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
                self?.teardown()
            }
        }
        downloads.onChange = { [weak self] candidates in
            Task { @MainActor in self?.downloadCandidates = candidates }
        }
        downloads.start()
    }

    func refreshEnvironment() {
        setup.refresh()
        checks = ImageSet.allChecks(paths: paths)
        baseReady = ImageSet.blockingReason(for: .base, paths: paths) == nil
        gsiReady = !ImageSet.gsiChecks(paths: paths).contains(where: \.isFailure)
        superReady = ImageSet.superChecks(paths: paths).allSatisfy { $0.status == .ok }
        if let imported = try? installer.loadImportedImage(at: paths) {
            lastImportedName = imported.sourceName
        }
        if superReady {
            superMessage = "Super image built from the ColorOS GSI."
        } else if gsiReady {
            superMessage = "Built on the first ColorOS boot (about 8 GB)."
        } else {
            superMessage = "Needs the ColorOS GSI."
        }
    }

    // MARK: - Readiness

    /// Why Start is disabled, or nil when it is ready.
    var startBlockReason: String? {
        if let reason = ImageSet.blockingReason(for: bootMode, paths: paths) { return reason }
        if bootMode == .gsi && !superReady {
            return "The super image is built automatically on the first ColorOS boot."
        }
        return nil
    }

    var canStart: Bool {
        guard state == .idle || state == .failed else { return false }
        if bootMode == .gsi && !superReady { return true }   // built on start
        return startBlockReason == nil
    }

    // MARK: - Setup

    func runSetup() {
        setup.startAll()
        Task { @MainActor in
            // Checklist and readiness track the setup items as they land.
            while setup.isBusy {
                try? await Task.sleep(nanoseconds: 500_000_000)
                refreshEnvironment()
            }
            refreshEnvironment()
        }
    }

    // MARK: - Import (backup path and Downloads watcher)

    func importCandidate(_ candidate: DownloadsWatcher.Candidate) {
        importLocal(candidate.url)
    }

    func importGSI(from url: URL) {
        importLocal(url)
    }

    func importLocal(_ url: URL) {
        errorMessage = nil
        state = .preparing
        Task {
            do {
                let item = try await setup.core.installLocal(url) { update in
                    Task { @MainActor in
                        self.appendLog("\(update.stage) \(Int(update.fraction * 100))% \(update.message)")
                    }
                }
                self.setup.refresh()
                self.refreshEnvironment()
                self.state = .idle
                self.lastImportedName = url.lastPathComponent
                self.lastImportedURL = url
                self.downloads.dismiss(url)
                self.appendLog("Imported \(url.lastPathComponent) as \(item.title).")
                self.offerToDeleteDownloads = !self.setup.core.isOwnedArchive(url)
            } catch {
                self.state = .failed
                self.errorMessage = error.localizedDescription
                self.appendLog("Import failed: \(error.localizedDescription)")
            }
        }
    }

    /// Deletes a zip the user imported, after they asked for it.
    func dismissCandidate(_ candidate: DownloadsWatcher.Candidate) {
        downloads.dismiss(candidate.url)
    }

    func deleteImportedFile(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        downloads.forget(url)
        offerToDeleteDownloads = false
        appendLog("Deleted \(url.lastPathComponent).")
    }

    // MARK: - Lifecycle

    func start() {
        guard state == .idle || state == .failed else { return }
        if let reason = startBlockReason, !(bootMode == .gsi && !superReady) {
            errorMessage = reason
            return
        }
        errorMessage = nil
        state = .preparing
        appendLog("Preparing the \(bootMode.title) virtual device…")

        Task {
            do {
                try disks.prepare(config: config, paths: paths)
                if bootMode == .gsi {
                    superMessage = "Building the super image…"
                    state = .preparing
                    let detail = try GSIBoot.prepare(paths: paths) { fraction, message in
                        Task { @MainActor in
                            self.superMessage = "\(message) \(Int(fraction * 100))%"
                        }
                    }
                    appendLog("Super image ready: \(detail)")
                    refreshEnvironment()
                }
                state = .starting
                _ = try emulator.start(mode: bootMode, paths: paths, config: config)
                appendLog("Emulator started. The screen is read over adb.")
                state = .running
                adb.startServer()
                startScreenLoop()
                startStatusLoop()
            } catch {
                state = .failed
                errorMessage = error.localizedDescription
                appendLog("Start failed: \(error.localizedDescription)")
                teardown()
            }
        }
    }

    func stop() {
        guard state == .running || state == .starting || state == .preparing else { return }
        state = .stopping
        emulator.stop()
        teardown()
        appendLog("Stopped.")
    }

    private func teardown() {
        screenTimer?.invalidate()
        screenTimer = nil
        pollTimer?.invalidate()
        pollTimer = nil
        state = .idle
        frame = nil
        adbOnline = false
        ethernetFixStarted = false
        bootCompleted = false
        guestSize = nil
        guestDensity = nil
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

    // MARK: - Screen

    private func startScreenLoop() {
        screenTimer?.invalidate()
        // Only a preview when the emulator has its own window: frequent
        // screenshots slow the guest down.
        let interval: TimeInterval = emulator.usedSoftwareEmulation ? 0.2 : 3
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.grabFrame()
        }
        RunLoop.main.add(timer, forMode: .common)
        screenTimer = timer
        appendLog("Using adb screencap for the display.")
    }

    private func grabFrame() {
        guard state == .running, emulator.isRunning else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let image = self.adb.screenshot()
            Task { @MainActor in
                if let image {
                    if self.frame == nil {
                        self.appendLog("First frame: \(image.width)x\(image.height) from the guest.")
                    }
                    self.frame = image
                    self.adbOnline = true
                    self.frameFailures = 0
                } else {
                    self.frameFailures += 1
                    if self.frameFailures == 40 {
                        self.appendLog("No frames yet: the guest has not finished booting.")
                    }
                }
            }
        }
    }

    private func startStatusLoop() {
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            self?.pollStatus()
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func pollStatus() {
        guard state == .running else { return }
        DispatchQueue.global(qos: .utility).async {
            let online = self.adb.isOnline()
            let size = online ? self.adb.wmSize() : nil
            let density = online ? self.adb.wmDensity() : nil
            let booted = online ? (self.adb.shell("getprop sys.boot_completed")?
                .trimmingCharacters(in: .whitespacesAndNewlines) == "1") : false
            Task { @MainActor in
                if online && !self.adbOnline { self.appendLog("adb connected to the guest.") }
                self.adbOnline = online
                if online && !self.ethernetFixStarted
                    && self.emulator.avdName == BootMode.gsi.avdName {
                    self.ethernetFixStarted = true
                    let client = self.adb
                    DispatchQueue.global(qos: .utility).async { [weak self] in
                        client.declareEthernet(avd: BootMode.gsi.avdName) { line in
                            Task { @MainActor in self?.appendLog(line) }
                        }
                    }
                }
                self.guestSize = size
                self.guestDensity = density
                if booted && !self.bootCompleted {
                    self.bootCompleted = true
                    self.appendLog("Android reports boot_completed=1 at \(size ?? "unknown size").")
                }
            }
        }
    }

    // MARK: - Input

    func tap(x: Int, y: Int) {
        guard state == .running else { return }
        adb.tap(x: x, y: y)
    }

    func swipe(from: (Int, Int), to: (Int, Int)) {
        guard state == .running else { return }
        adb.swipe(from: from, to: to)
    }

    func keyEvent(_ code: Int) {
        guard state == .running else { return }
        adb.keyEvent(code)
    }

    func typeText(_ text: String) {
        guard state == .running else { return }
        adb.text(text)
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

    // MARK: - Diagnostics

    func diagnosticsText() -> String {
        Diagnostics.report(paths: paths,
                           mode: bootMode,
                           state: state.rawValue,
                           lastArguments: emulator.lastArguments
                               .isEmpty ? [] : emulator.lastArguments,
                           adbOnline: adbOnline,
                           guestSize: guestSize,
                           guestDensity: guestDensity,
                           extraLog: logs)
    }

    func copyDiagnostics() {
        let text = diagnosticsText()
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        try? paths.ensure()
        try? text.write(to: paths.diagnosticsURL, atomically: true, encoding: .utf8)
        appendLog("Diagnostics copied to the clipboard (\(text.count) characters).")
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
