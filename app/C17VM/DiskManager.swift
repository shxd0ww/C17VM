import Foundation

enum DiskError: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message): return "Disk error: \(message)"
        }
    }
}

/// The emulator owns its own userdata/cache images inside the AVD. DiskManager
/// only creates the directories and implements "Reset".
struct DiskManager {
    func prepare(config: DeviceConfig, paths: AppPaths) throws {
        do {
            try paths.ensure()
        } catch {
            throw DiskError.failed(error.localizedDescription)
        }
    }

    func eraseUserData(at paths: AppPaths) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.avdDir.path) else { return }
        let names = ["userdata-qemu.img", "userdata-qemu.img.qcow2", "cache.img",
                     "cache.img.qcow2", "encryptionkey.img", "encryptionkey.img.qcow2",
                     "snapshots", "hardware-qemu.ini.lock", "multiinstance.lock"]
        for name in names {
            let url = paths.avdDir.appendingPathComponent(name)
            try? fm.removeItem(at: url)
        }
        try? fm.removeItem(at: paths.logcatURL)
    }

    func userDataBytes(at paths: AppPaths) -> Int64 {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: paths.avdDir,
                                                      includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        return files.reduce(0) { total, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return total + Int64(size)
        }
    }
}
