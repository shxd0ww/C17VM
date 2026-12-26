import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct DeviceConfig {
    var memoryMB: Int = 4096
    var cpuCount: Int = 4
    var userDataGB: Int = 8
}

enum BootMode: String, CaseIterable, Identifiable {
    case base
    case gsi

    var id: String { rawValue }

    var title: String {
        switch self {
        case .base: return "Android 17 base"
        case .gsi: return "ColorOS 17 GSI"
        }
    }

    var subtitle: String {
        switch self {
        case .base: return "The plain Google system image. Boot this first."
        case .gsi: return "The ColorOS GSI inside a super partition."
        }
    }

    var avdName: String {
        switch self {
        case .base: return "C17VM"
        case .gsi: return "C17VM-GSI"
        }
    }

    var systemImageDirectory: (AppPaths) -> URL {
        switch self {
        case .base: return { $0.systemImageDir }
        case .gsi: return { $0.gsiSystemImageDir }
        }
    }
}

enum EmulatorError: LocalizedError {
    case notInstalled
    case baseNotInstalled
    case gsiNotInstalled
    case adbNotInstalled
    case launchFailed(String)
    case noHypervisor(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            return "The Android Emulator is not installed. Run Set Up C17VM."
        case .baseNotInstalled:
            return "The Android 17 ARM64 base is not installed. Run Set Up C17VM."
        case .gsiNotInstalled:
            return "The ColorOS super image is not built yet. Run Set Up C17VM."
        case .adbNotInstalled:
            return "adb is not installed. Run Set Up C17VM."
        case .launchFailed(let reason):
            return "The emulator failed to launch: \(reason)"
        case .noHypervisor(let detail):
            return "This Mac cannot virtualise an arm64 guest (\(detail)), so the emulator "
                + "never starts a CPU. C17VM needs Hypervisor.framework, which a Mac running "
                + "inside a virtual machine without nested virtualisation does not have. "
                + "Software emulation was attempted and the emulator still chose HVF."
        }
    }
}

/// Runs Google's Android Emulator against an AVD that points at the downloaded
/// API 37 base, or at the super image built from the ColorOS GSI. The screen is
/// read over adb, so no VNC server is involved.
final class EmulatorLauncher {
    private var process: Process?
    private var outPipe: Pipe?
    private var errPipe: Pipe?
    private var logHandle: FileHandle?
    private var emulatorLogURL: URL?
    private var lineBuffers: [ObjectIdentifier: String] = [:]
    private(set) var avdName = "C17VM"
    private(set) var lastArguments: [String] = []
    private(set) var usedSoftwareEmulation = false

    var onLog: ((String) -> Void)?
    var onExit: ((Int32) -> Void)?

    var isRunning: Bool { process?.isRunning ?? false }

    // MARK: - AVD

    func prepareAVD(mode: BootMode, paths: AppPaths, config: DeviceConfig,
                    display: DisplayProfile = PhoneProfiles.current) throws {
        try paths.ensure()
        let fm = FileManager.default
        let name = mode.avdName
        avdName = name

        // The emulator derives ANDROID_SDK_ROOT from its location, so the
        // storage root is laid out as an SDK: emulator/, system-images/,
        // platform-tools/.
        try fm.createDirectory(at: paths.platformToolsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.avdDir(name), withIntermediateDirectories: true)

        let ini = """
        avd.ini.encoding=UTF-8
        path=\(paths.avdDir(name).path)
        path.rel=avd/\(name).avd
        target=android-37.0
        """
        try ini.write(to: paths.avdIniURL(name), atomically: true, encoding: .utf8)

        let relative = mode.systemImageDirectory(paths).path
            .replacingOccurrences(of: paths.sdkRoot.path + "/", with: "")
        let avdConfig = """
        AvdId=\(name)
        avd.ini.displayname=\(name)
        abi.type=arm64-v8a
        hw.cpu.arch=arm64
        hw.cpu.ncore=\(config.cpuCount)
        image.sysdir.1=\(relative)/
        tag.id=default
        tag.display=Default Android System Image
        hw.ramSize=\(config.memoryMB)
        vm.heapSize=256
        disk.dataPartition.size=\(config.userDataGB)G
        hw.audioInput=yes
        hw.audioOutput=yes
        hw.gpu.enabled=yes
        hw.gpu.mode=swiftshader_indirect
        hw.keyboard=yes
        hw.mainKeys=no
        hw.lcd.width=\(display.widthPixels)
        hw.lcd.height=\(display.heightPixels)
        hw.lcd.density=\(display.densityDPI)
        hw.initialOrientation=Portrait
        hw.lcd.vsync=60
        hw.sdCard=no
        fastboot.forceColdBoot=yes
        showDeviceFrame=no
        """
        try avdConfig.write(to: paths.avdConfigURL(name), atomically: true, encoding: .utf8)
    }

    /// The command line that will be used, for the diagnostics report.
    func launchArguments(mode: BootMode, paths: AppPaths, config: DeviceConfig) -> [String] {
        var args = [
            "-avd", mode.avdName,
            "-no-window",
            "-no-snapshot",
            "-no-metrics",
            "-no-boot-anim",
            "-gpu", "swiftshader_indirect",
            "-show-kernel",
            "-logcat-output", paths.logcatURL.path,
            "-port", "5554",
        ]
        if usedSoftwareEmulation {
            // -accel off alone was not enough: the emulator still initialised
            // HVF and died in hvf_init_vcpu, so the HVF feature is turned off
            // as well and QEMU is told to use TCG explicitly.
            args += ["-accel", "off", "-feature", "-HVF", "-qemu", "-accel", "tcg"]
        }
        return args
    }

    /// Forces the software-emulation command line, for diagnostics and tests.
    func preferSoftwareEmulation() {
        usedSoftwareEmulation = true
    }

    /// The environment the emulator is started with, for diagnostics.
    func launchEnvironment(paths: AppPaths) -> [String: String] {
        var environment = baselineEnvironment(paths: paths)
        if usedSoftwareEmulation { environment["ANDROID_I_WANT_MY_TCG"] = "yes" }
        return environment
    }

    // MARK: - Start / stop

    /// Starts the emulator and returns once it survived its first seconds.
    /// Falls back to software emulation when the host has no hypervisor.
    func start(mode: BootMode, paths: AppPaths, config: DeviceConfig,
               wipeData: Bool = false) throws -> Int {
        guard FileManager.default.isExecutableFile(atPath: paths.emulatorBinary.path) else {
            throw EmulatorError.notInstalled
        }
        switch mode {
        case .base:
            for name in ["kernel-ranchu", "ramdisk.img", "system.img", "vendor.img"] {
                let file = paths.systemImageDir.appendingPathComponent(name)
                guard FileManager.default.fileExists(atPath: file.path) else {
                    throw EmulatorError.baseNotInstalled
                }
            }
        case .gsi:
            for name in ["kernel-ranchu", "ramdisk.img", "vendor.img", "system.img"] {
                let file = paths.gsiSystemImageDir.appendingPathComponent(name)
                guard FileManager.default.fileExists(atPath: file.path) else {
                    throw EmulatorError.gsiNotInstalled
                }
            }
        }

        try prepareAVD(mode: mode, paths: paths, config: config)
        usedSoftwareEmulation = false

        try launch(mode: mode, paths: paths, config: config, wipeData: wipeData, notifyExit: false)
        settle()
        if process?.isRunning ?? false {
            wireExit()
            return 5554
        }

        let tail = logTail(from: 0)
        let missingHypervisor = tail.contains("HV_UNSUPPORTED") || tail.contains("HVF error")
        guard missingHypervisor else {
            wireExit()
            throw EmulatorError.launchFailed(Self.fatalDiagnostic(in: tail)
                ?? "the emulator exited during start-up")
        }
        onLog?("Hardware virtualisation is unavailable; retrying with software emulation. This is slow.")
        killOrphans()
        let retryFrom = logSize
        usedSoftwareEmulation = true
        try launch(mode: mode, paths: paths, config: config, wipeData: wipeData, notifyExit: true)
        settle()
        if process?.isRunning ?? false { return 5554 }
        let retryTail = logTail(from: retryFrom)
        if retryTail.contains("HV_UNSUPPORTED") || retryTail.contains("HVF error") {
            throw EmulatorError.noHypervisor(Self.hypervisorSupport() ?? "kern.hv_support unknown")
        }
        throw EmulatorError.launchFailed(Self.fatalDiagnostic(in: retryTail)
            ?? "software emulation also exited")
    }

    /// The line that explains a failure, not the first line that mentions
    /// "error": the emulator always prints a harmless
    /// `Unable to connect to adb daemon on port: 5037` before it starts QEMU.
    /// Bytes written to the emulator log so far.
    var logSize: Int {
        guard let url = emulatorLogURL else { return 0 }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return values?.fileSize ?? 0
    }

    static func fatalDiagnostic(in log: String) -> String? {
        let lines = log.split(separator: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        let ordered = ["hv_unsupported", "failed to initialize", "main loop exits abnormally",
                       "crashhandler_die", "fatal", "error", "failed"]
        for needle in ordered {
            if let line = lines.last(where: { $0.lowercased().contains(needle) }) {
                return line
            }
        }
        return nil
    }

    /// `kern.hv_support` as the OS reports it, e.g. "0" inside a VM.
    static func hypervisorSupport() -> String? {
        #if os(macOS)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/sysctl")
        process.arguments = ["-n", "kern.hv_support"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : "kern.hv_support=\(text)"
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }

    /// True when `word` appears in `text` as a whole word, so
    /// `avd_name=C17VM` does not match `avd_name=C17VM-GSI`.
    static func commandLine(_ text: String, hasWord word: String) -> Bool {
        var search = text.startIndex
        while let found = text.range(of: word, range: search..<text.endIndex) {
            let after = found.upperBound
            if after == text.endIndex { return true }
            let next = text[after]
            if next == " " || next == "\t" || next == "\0" { return true }
            search = after
        }
        return false
    }

    private func baselineEnvironment(paths: AppPaths) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["ANDROID_SDK_ROOT"] = paths.sdkRoot.path
        environment["ANDROID_HOME"] = paths.sdkRoot.path
        environment["ANDROID_AVD_HOME"] = paths.avdHome.path
        environment["ANDROID_EMULATOR_HOME"] = paths.androidHome.path
        environment["ANDROID_USER_HOME"] = paths.androidHome.path
        environment["QT_QPA_PLATFORM"] = "offscreen"
        return environment
    }

    private func launch(mode: BootMode, paths: AppPaths, config: DeviceConfig, wipeData: Bool,
                        notifyExit: Bool) throws {
        avdName = mode.avdName
        var args = launchArguments(mode: mode, paths: paths, config: config)
        if wipeData { args.append("-wipe-data") }
        lastArguments = args

        var environment = baselineEnvironment(paths: paths)
        if usedSoftwareEmulation {
            // The emulator refuses -accel off unless this is set.
            environment["ANDROID_I_WANT_MY_TCG"] = "yes"
        }

        let process = Process()
        process.executableURL = paths.emulatorBinary
        process.arguments = args
        process.environment = environment
        process.currentDirectoryURL = paths.emulatorDir

        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice
        self.outPipe = outPipe
        self.errPipe = errPipe

        if !FileManager.default.fileExists(atPath: paths.emulatorLogURL.path) {
            _ = FileManager.default.createFile(atPath: paths.emulatorLogURL.path, contents: nil)
        }
        logHandle = try? FileHandle(forWritingTo: paths.emulatorLogURL)
        logHandle?.seekToEndOfFile()
        emulatorLogURL = paths.emulatorLogURL

        let header = "=== emulator \(args.joined(separator: " "))\n"
        logHandle?.write(Data(header.utf8))

        // A chunk does not end on a line boundary, so partial lines are kept
        // per pipe and only whole lines are reported. Without this the kernel
        // console arrived chopped ("init: init first stage s") and marker
        // detection missed it.
        func pump(_ pipe: Pipe) {
            let key = ObjectIdentifier(pipe)
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let self else { return }
                self.logHandle?.write(data)
                guard let text = String(data: data, encoding: .utf8) else { return }
                var buffer = self.lineBuffers[key] ?? ""
                buffer += text
                let parts = buffer.split(separator: "\n", omittingEmptySubsequences: false)
                self.lineBuffers[key] = parts.last.map(String.init) ?? ""
                for line in parts.dropLast() {
                    self.onLog?(String(line))
                }
            }
        }
        pump(outPipe)
        pump(errPipe)

        if notifyExit { wireExit() }

        do {
            try process.run()
        } catch {
            throw EmulatorError.launchFailed(error.localizedDescription)
        }
        self.process = process
    }

    func stop() {
        guard let process, process.isRunning else {
            self.process = nil
            return
        }
        process.terminate()
        let deadline = Date().addingTimeInterval(6)
        while process.isRunning && Date() < deadline {
            usleep(150_000)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        killOrphans()
        outPipe?.fileHandleForReading.readabilityHandler = nil
        errPipe?.fileHandleForReading.readabilityHandler = nil
        try? logHandle?.close()
        logHandle = nil
        self.process = nil
    }

    /// The `emulator` binary execs `qemu-system-aarch64-headless`, and that
    /// child can outlive its launcher. A surviving child keeps the inherited
    /// stdout open, so a shell pipeline like `c17vm-setup boot | tee log` waits
    /// for it forever, and a stopped VM keeps burning CPU. Only processes whose
    /// command line names this launcher's AVD are touched.
    func killOrphans() { killOrphans(named: avdName) }

    /// Kills QEMU processes whose command line names `avd`. Returns how many.
    @discardableResult
    func killOrphans(named avd: String) -> Int {
        guard FileManager.default.isExecutableFile(atPath: "/bin/ps") else { return 0 }
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,command="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return 0 }
        let data = ProcessIO.read(pipe.fileHandleForReading, timeout: 5)
        try? pipe.fileHandleForWriting.close()
        ps.waitUntilExit()
        let needle = "avd_name=\(avd)"
        var victims: [Int32] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.contains("qemu-system-aarch64"),
                  Self.commandLine(text, hasWord: needle) else { continue }
            let pidText = text.prefix { $0 != " " }
            if let pid = Int32(pidText) { victims.append(pid) }
        }
        guard !victims.isEmpty else { return 0 }
        for pid in victims { kill(pid, SIGTERM) }
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            usleep(150_000)
            if victims.allSatisfy({ kill($0, 0) != 0 }) { return victims.count }
        }
        for pid in victims where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        return victims.count
    }

    func appendToLogFile(_ line: String) {
        if let data = (line + "\n").data(using: .utf8) {
            logHandle?.write(data)
        }
    }

    /// Waits for the emulator to survive its first seconds. The run loop must
    /// be pumped here: the pipe readers that copy the emulator's output into
    /// emulator.log only run on the main run loop.
    private func settle() {
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline && (process?.isRunning ?? false) {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }
        drainPipes()
        _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.2))
    }

    private func drainPipes() {
        for pipe in [outPipe, errPipe] {
            guard let handle = pipe?.fileHandleForReading else { continue }
            handle.readabilityHandler = nil
            if let data = try? handle.readToEnd(), !data.isEmpty {
                logHandle?.write(data)
            }
        }
    }

    private func wireExit() {
        process?.terminationHandler = { [weak self] proc in
            self?.onExit?(proc.terminationStatus)
        }
    }

    private func logTail(from offset: Int) -> String {
        guard let url = emulatorLogURL, let handle = try? FileHandle(forReadingFrom: url) else {
            return ""
        }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(offset))
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    }

    // MARK: - Emulator console (fingerprint)

    /// Sends a command to the emulator console on 127.0.0.1:5554.
    func consoleCommand(_ command: String) -> String? {
        let fd = socket(AF_INET, Self.streamSocketType, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(5554).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }

        func readAll() -> String {
            var result = ""
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = read(fd, &buffer, buffer.count)
                if count <= 0 { break }
                result += String(decoding: buffer[0..<count], as: UTF8.self)
                if count < buffer.count { break }
            }
            return result
        }

        _ = readAll() // banner
        let tokenURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".emulator_console_auth_token")
        if let token = try? String(contentsOf: tokenURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            _ = "auth \(token)\n".withCString { write(fd, $0, strlen($0)) }
            _ = readAll()
        }
        _ = "\(command)\n".withCString { write(fd, $0, strlen($0)) }
        return readAll()
    }

    private static var streamSocketType: Int32 {
        #if canImport(Darwin)
        return SOCK_STREAM
        #else
        return Int32(SOCK_STREAM.rawValue)
        #endif
    }
}
