import Foundation
import Darwin

enum QEMUError: LocalizedError {
    case binaryMissing
    case noFreeDisplay
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .binaryMissing: return "Bundled qemu-system-aarch64 was not found. Run scripts/build-qemu.sh."
        case .noFreeDisplay: return "No free VNC display port in 5901–5999."
        case .launchFailed(let reason): return "QEMU failed to launch: \(reason)"
        }
    }
}

final class QEMULauncher {
    private var process: Process?
    private var stdoutPipe: Pipe?
    private var stderrPipe: Pipe?
    private var eventSocket: Int32 = -1
    private var eventSocketPath: String = ""
    private var logHandle: FileHandle?

    var onLog: ((String) -> Void)?

    var isRunning: Bool { process?.isRunning ?? false }

    // MARK: - Start / stop

    func start(image: ImportedImage, config: DeviceConfig, paths: AppPaths) throws -> Int {
        let qemu = try binaryPath()
        let base = paths.baseDir
        guard let (display, port) = Self.freeDisplay() else { throw QEMUError.noFreeDisplay }

        try paths.ensure()
        eventSocketPath = paths.root.appendingPathComponent("events.sock").path
        try? FileManager.default.removeItem(atPath: eventSocketPath)

        var args = [
            "-machine", "virt,highmem=on,accel=hvf",
            "-cpu", "host",
            "-smp", "\(config.cpuCount)",
            "-m", "\(config.memoryMB)",
            "-L", Bundle.main.resourceURL?.appendingPathComponent("qemu-data").path ?? "",
            "-kernel", base.appendingPathComponent("kernel").path,
            "-append", kernelCommandLine(),
            "-drive", "if=none,id=system,file=\(image.systemImagePath),format=raw,readonly=on",
            "-device", "virtio-blk-pci,drive=system",
            "-drive", "if=none,id=vendor,file=\(base.appendingPathComponent("vendor.img").path),format=raw,readonly=on",
            "-device", "virtio-blk-pci,drive=vendor",
            "-drive", "if=none,id=userdata,file=\(paths.userDataURL.path),format=qcow2",
            "-device", "virtio-blk-pci,drive=userdata",
            "-device", "virtio-gpu-pci",
            "-device", "virtio-keyboard-pci",
            "-device", "virtio-multitouch-pci",
            "-device", "qemu-xhci,id=xhci",
            "-device", "usb-audio,bus=xhci.0,audiodev=snd0",
            "-audiodev", "coreaudio,id=snd0,out.frequency=48000,out.channels=2,in.frequency=48000,in.channels=1",
            "-device", "virtio-serial-pci",
            "-chardev", "socket,id=c17vm0,path=\(eventSocketPath),server=on,wait=off",
            "-device", "virtserialport,chardev=c17vm0,name=c17vm.events",
            "-object", "rng-random,filename=/dev/urandom,id=rng0",
            "-device", "virtio-rng-pci,rng=rng0",
            "-device", "virtio-net-pci,netdev=net0",
            "-netdev", "user,id=net0,hostfwd=tcp::5555-:5555",
            "-fsdev", "local,id=c17vmfs,path=\(paths.shareDir.path),security_model=none",
            "-device", "virtio-9p-pci,fsdev=c17vmfs,mount_tag=c17vm_share",
            "-display", "none",
            "-vnc", "127.0.0.1:\(display)",
            "-serial", "file:\(paths.serialLogURL.path)",
            "-monitor", "none",
        ]
        if config.writableSystem {
            args += ["-drive", "if=none,id=systemrw,file=\(paths.systemOverlayURL.path),format=qcow2"]
            args += ["-device", "virtio-blk-pci,drive=systemrw"]
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: qemu)
        process.arguments = args

        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        stdoutPipe = outPipe
        stderrPipe = errPipe

        if !FileManager.default.fileExists(atPath: paths.qemuLogURL.path) {
            FileManager.default.createFile(atPath: paths.qemuLogURL.path, contents: nil)
        }
        logHandle = try? FileHandle(forWritingTo: paths.qemuLogURL)
        logHandle?.seekToEndOfFile()

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            text.split(separator: "\n").forEach { self?.onLog?(String($0)) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            text.split(separator: "\n").forEach { self?.onLog?(String($0)) }
        }

        process.terminationHandler = { [weak self] proc in
            self?.onLog?("QEMU exited with status \(proc.terminationStatus)")
        }

        do {
            try process.run()
        } catch {
            throw QEMUError.launchFailed(error.localizedDescription)
        }
        self.process = process
        return port
    }

    func stop() {
        closeEventSocket()
        guard let process, process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline {
            usleep(100_000)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stderrPipe?.fileHandleForReading.readabilityHandler = nil
        logHandle?.closeFile()
        logHandle = nil
        self.process = nil
    }

    // MARK: - Event channel

    func sendEvent(_ json: String) {
        if eventSocket < 0 { connectEventSocket() }
        guard eventSocket >= 0 else { return }
        let bytes = Array(json.utf8)
        let written = bytes.withUnsafeBytes { write(eventSocket, $0.baseAddress, bytes.count) }
        if written <= 0 { closeEventSocket() }
    }

    private func connectEventSocket() {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = eventSocketPath
        guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd); return
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: path.utf8.count + 1) { dest in
                _ = path.withCString { strcpy(dest, $0) }
            }
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, len)
            }
        }
        if result == 0 { eventSocket = fd } else { close(fd) }
    }

    private func closeEventSocket() {
        if eventSocket >= 0 { close(eventSocket); eventSocket = -1 }
    }

    func appendToLogFile(_ line: String) {
        guard let handle = logHandle else { return }
        if let data = (line + "\n").data(using: .utf8) {
            handle.write(data)
        }
    }

    // MARK: - Helpers

    private func binaryPath() throws -> String {
        if let env = ProcessInfo.processInfo.environment["C17VM_QEMU"], !env.isEmpty { return env }
        if let bundled = Bundle.main.url(forResource: "qemu-system-aarch64", withExtension: nil) {
            return bundled.path
        }
        throw QEMUError.binaryMissing
    }

    private func kernelCommandLine() -> String {
        [
            "console=ttyAMA0",
            "earlycon=pl011,0x9000000",
            "androidboot.hardware=cutf_cvm",
            "androidboot.selinux=permissive",
            "androidboot.verifiedbootstate=orange",
            "androidboot.force_normal_boot=1",
            "androidboot.vbmeta.device=PARTUUID=00000000-0000-0000-0000-000000000000",
            "loglevel=7",
        ].joined(separator: " ")
    }

    /// Reserve a VNC display number by binding 5900+d, then release it for QEMU.
    static func freeDisplay() -> (display: Int, port: Int)? {
        for display in 1...99 {
            let port = 5900 + display
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { continue }
            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(port).bigEndian
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            close(fd)
            if bound == 0 { return (display, port) }
        }
        return nil
    }
}
