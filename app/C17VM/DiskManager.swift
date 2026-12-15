import Foundation

enum DiskError: LocalizedError {
    case qemuImgMissing
    case baseMissing(String)
    case commandFailed(String, Int32)

    var errorDescription: String? {
        switch self {
        case .qemuImgMissing: return "Bundled qemu-img was not found. Run scripts/build-qemu.sh."
        case .baseMissing(let name): return "Missing base image: \(name). Run scripts/fetch-base.sh."
        case .commandFailed(let cmd, let code): return "\(cmd) failed with exit code \(code)."
        }
    }
}

struct DiskManager {
    private static let baseFiles = ["kernel", "vendor.img", "vbmeta.img"]

    func baseImagesPresent(at paths: AppPaths) -> Bool {
        Self.baseFiles.allSatisfy {
            FileManager.default.fileExists(atPath: paths.baseDir.appendingPathComponent($0).path)
        }
    }

    func prepare(image: ImportedImage, config: DeviceConfig, paths: AppPaths) throws {
        try paths.ensure()
        for name in Self.baseFiles {
            let url = paths.baseDir.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw DiskError.baseMissing(name)
            }
        }

        if !FileManager.default.fileExists(atPath: paths.userDataURL.path) {
            try createQcow2(at: paths.userDataURL, sizeGB: config.userDataGB)
        }

        if config.writableSystem {
            let overlay = paths.systemOverlayURL
            if !FileManager.default.fileExists(atPath: overlay.path) {
                try createOverlay(backing: image.systemImagePath, at: overlay)
            }
        }
    }

    func eraseUserData(at paths: AppPaths) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: paths.userDataURL.path) {
            try fm.removeItem(at: paths.userDataURL)
        }
        if fm.fileExists(atPath: paths.systemOverlayURL.path) {
            try fm.removeItem(at: paths.systemOverlayURL)
        }
    }

    // MARK: - qemu-img

    private func qemuImg() throws -> String {
        if let env = ProcessInfo.processInfo.environment["C17VM_QEMU_IMG"], !env.isEmpty {
            return env
        }
        if let bundled = Bundle.main.url(forResource: "qemu-img", withExtension: nil) {
            return bundled.path
        }
        throw DiskError.qemuImgMissing
    }

    private func createQcow2(at url: URL, sizeGB: Int) throws {
        try run(try qemuImg(), ["create", "-f", "qcow2", url.path, "\(sizeGB)G"])
    }

    private func createOverlay(backing: String, at url: URL) throws {
        try run(try qemuImg(), ["create", "-f", "qcow2", "-b", backing, "-F", "raw", url.path])
    }

    private func run(_ tool: String, _ args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw DiskError.commandFailed((tool as NSString).lastPathComponent,
                                          process.terminationStatus)
        }
    }
}
