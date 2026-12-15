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
    var writableSystem: Bool = false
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
        case .gsi: return "The ColorOS GSI on top of the base."
        }
    }
}

enum EmulatorError: LocalizedError {
    case notInstalled
    case baseNotInstalled
    case gsiNotInstalled
    case gsiNeedsSuper
    case noFreeDisplay
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            return "The Android Emulator is not installed. Run Set Up C17VM."
        case .baseNotInstalled:
            return "The Android 17 ARM64 base is not installed. Run Set Up C17VM."
        case .gsiNotInstalled:
            return "The ColorOS 17 GSI is not installed. Run Set Up C17VM or import a GSI."
        case .gsiNeedsSuper:
            return "The ColorOS GSI is a raw system image, but the Android 17 base mounts /system from a super partition. Booting the GSI needs a super image; see docs/GSI-BOOT.md."
        case .noFreeDisplay:
            return "No free VNC display port in 5901–5999."
        case .launchFailed(let reason):
            return "The emulator failed to launch: \(reason)"
        }
    }
}

/// Runs Google's Android Emulator with an AVD that points at the downloaded
/// API 37 base. The emulator is the only engine that supports these images
/// (they need the `ranchu` machine and goldfish devices).
final class EmulatorLauncher {
    private var process: Process?
    private var outPipe: Pipe?
    private var errPipe: Pipe?
    private var logHandle: FileHandle?
    private var display = 0
    private var emulatorLogURL: URL?

    var onLog: ((String) -> Void)?
    var onExit: ((Int32) -> Void)?

    var isRunning: Bool { process?.isRunning ?? false }

    // MARK: - AVD

    func prepareAVD(paths: AppPaths, config: DeviceConfig) throws {
        try paths.ensure()
        let fm = FileManager.default

        // The emulator derives ANDROID_SDK_ROOT from its location, so the
        // storage root is laid out as an SDK: emulator/, system-images/,
        // platform-tools/.
        try fm.createDirectory(at: paths.platformToolsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.avdDir, withIntermediateDirectories: true)

        let ini = """
        avd.ini.encoding=UTF-8
        path=\(paths.avdDir.path)
        path.rel=avd/C17VM.avd
        target=android-37.0
        """
        try ini.write(to: paths.avdIniURL, atomically: true, encoding: .utf8)

        let avdConfig = """
        AvdId=C17VM
        avd.ini.displayname=C17VM
        abi.type=arm64-v8a
        hw.cpu.arch=arm64
        hw.cpu.ncore=\(config.cpuCount)
        image.sysdir.1=system-images/android-37.0/default/arm64-v8a/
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
        hw.lcd.width=1080
        hw.lcd.height=1920
        hw.lcd.density=420
        hw.sdCard=no
        fastboot.forceColdBoot=yes
        showDeviceFrame=no
        """
        try avdConfig.write(to: paths.avdConfigURL, atomically: true, encoding: .utf8)
    }

    // MARK: - Start / stop

    func start(mode: BootMode, paths: AppPaths, config: DeviceConfig,
               wipeData: Bool = false) throws -> Int {
        guard FileManager.default.isExecutableFile(atPath: paths.emulatorBinary.path) else {
            throw EmulatorError.notInstalled
        }
        guard let (displayNumber, port) = Self.freeDisplay() else { throw EmulatorError.noFreeDisplay }

        switch mode {
        case .base:
            for name in ["kernel-ranchu", "ramdisk.img", "system.img", "vendor.img"] {
                let file = paths.systemImageDir.appendingPathComponent(name)
                guard FileManager.default.fileExists(atPath: file.path) else {
                    throw EmulatorError.baseNotInstalled
                }
            }
        case .gsi:
            let gsi = SetupCatalog.gsi.installPath(paths).appendingPathComponent("system.img")
            guard FileManager.default.fileExists(atPath: gsi.path) else {
                throw EmulatorError.gsiNotInstalled
            }
            // A raw ext4 system image cannot be mounted by an Android 17
            // vendor fstab that expects a logical partition in `super`.
            throw EmulatorError.gsiNeedsSuper
        }

        try prepareAVD(paths: paths, config: config)
        display = displayNumber

        try launch(paths: paths, port: displayNumber, wipeData: wipeData, vnc: true,
                   accelOff: false, notifyExit: false)
        settle()
        if !(process?.isRunning ?? false) {
            if logContains("HVF") || logContains("HV_UNSUPPORTED") {
                // Nested virtualisation is unavailable (for example inside a
                // VM). TCG still boots, but slowly.
                onLog?("Hardware virtualisation is unavailable; retrying with software emulation. This is slow.")
                try launch(paths: paths, port: displayNumber, wipeData: wipeData, vnc: true,
                           accelOff: true, notifyExit: false)
                settle()
            }
            if !(process?.isRunning ?? false) {
                // Some builds refuse QEMU's -vnc passthrough. Boot anyway; the
                // screen is then unavailable but the logs are not.
                onLog?("VNC passthrough unavailable; restarting the emulator without a screen.")
                try launch(paths: paths, port: displayNumber, wipeData: wipeData, vnc: false,
                           accelOff: false, notifyExit: true)
            } else {
                wireExit()
            }
        } else {
            wireExit()
        }
        return port
    }

    private func settle() {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline && (process?.isRunning ?? false) {
            usleep(100_000)
        }
    }

    private func logContains(_ needle: String) -> Bool {
        guard let url = emulatorLogURL,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return text.contains(needle)
    }

    private func wireExit() {
        process?.terminationHandler = { [weak self] proc in
            self?.onExit?(proc.terminationStatus)
        }
    }

    private func launch(paths: AppPaths, port: Int, wipeData: Bool, vnc: Bool,
                        accelOff: Bool, notifyExit: Bool) throws {
        var args = [
            "-avd", "C17VM",
            "-no-window",
            "-no-snapshot",
            "-no-metrics",
            "-no-boot-anim",
            "-gpu", "swiftshader_indirect",
            "-show-kernel",
            "-logcat-output", paths.logcatURL.path,
            "-port", "5554",
        ]
        if wipeData { args.append("-wipe-data") }
        if accelOff { args += ["-accel", "off"] }
        if vnc { args += ["-qemu", "-vnc", "127.0.0.1:\(port)"] }

        var environment = ProcessInfo.processInfo.environment
        environment["ANDROID_SDK_ROOT"] = paths.sdkRoot.path
        environment["ANDROID_HOME"] = paths.sdkRoot.path
        environment["ANDROID_AVD_HOME"] = paths.avdHome.path
        environment["ANDROID_EMULATOR_HOME"] = paths.androidHome.path
        environment["ANDROID_USER_HOME"] = paths.androidHome.path
        environment["QT_QPA_PLATFORM"] = "offscreen"

        let process = Process()
        process.executableURL = paths.emulatorBinary
        process.arguments = args
        process.environment = environment
        process.currentDirectoryURL = paths.emulatorDir

        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        self.outPipe = outPipe
        self.errPipe = errPipe

        if !FileManager.default.fileExists(atPath: paths.emulatorLogURL.path) {
            _ = FileManager.default.createFile(atPath: paths.emulatorLogURL.path, contents: nil)
        }
        logHandle = try? FileHandle(forWritingTo: paths.emulatorLogURL)
        logHandle?.seekToEndOfFile()
        emulatorLogURL = paths.emulatorLogURL

        func pump(_ pipe: Pipe) {
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                text.split(separator: "\n").forEach { self?.onLog?(String($0)) }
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
        guard let process, process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(6)
        while process.isRunning && Date() < deadline {
            usleep(150_000)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        outPipe?.fileHandleForReading.readabilityHandler = nil
        errPipe?.fileHandleForReading.readabilityHandler = nil
        try? logHandle?.close()
        logHandle = nil
        self.process = nil
    }

    func appendToLogFile(_ line: String) {
        if let data = (line + "\n").data(using: .utf8) {
            logHandle?.write(data)
        }
    }

    // MARK: - Emulator console (fingerprint, etc.)

    /// Sends a command to the emulator console on 127.0.0.1:5554.
    /// Returns the console's reply, or nil when it is not reachable yet.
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

    static func freeDisplay() -> (display: Int, port: Int)? {
        for display in 1...99 {
            let port = 5900 + display
            let fd = socket(AF_INET, Self.streamSocketType, 0)
            guard fd >= 0 else { continue }
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(port).bigEndian
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            close(fd)
            if bound == 0 { return (display, port) }
        }
        return nil
    }
}
