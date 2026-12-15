import Foundation
import CryptoKit

struct AppPaths {
    let root: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask).first!
        root = support.appendingPathComponent("C17VM", isDirectory: true)
    }

    var gsiDir: URL { root.appendingPathComponent("gsi", isDirectory: true) }
    var disksDir: URL { root.appendingPathComponent("disks", isDirectory: true) }
    var baseDir: URL { root.appendingPathComponent("base", isDirectory: true) }
    var logsDir: URL { root.appendingPathComponent("logs", isDirectory: true) }
    var shareDir: URL { root.appendingPathComponent("share", isDirectory: true) }
    var manifestURL: URL { root.appendingPathComponent("imported.json") }
    var userDataURL: URL { disksDir.appendingPathComponent("userdata.qcow2") }
    var systemOverlayURL: URL { disksDir.appendingPathComponent("system-rw.qcow2") }
    var serialLogURL: URL { logsDir.appendingPathComponent("serial.log") }
    var qemuLogURL: URL { logsDir.appendingPathComponent("qemu.log") }

    func ensure() throws {
        for dir in [root, gsiDir, disksDir, baseDir, logsDir, shareDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

enum InstallerError: LocalizedError {
    case unsupportedFile(String)
    case missingSystemImage
    case notExt4
    case toolFailed(String, Int32)

    var errorDescription: String? {
        switch self {
        case .unsupportedFile(let ext): return "Unsupported file type .\(ext). Choose the GSI .zip."
        case .missingSystemImage: return "The archive does not contain system.img."
        case .notExt4: return "system.img is not a raw ext4 image. Sparse images must be unsparsed first."
        case .toolFailed(let tool, let code): return "\(tool) failed with exit code \(code)."
        }
    }
}

struct GSIInstaller {
    /// Reads the import manifest, if a GSI has already been imported.
    func loadImportedImage(at paths: AppPaths) throws -> ImportedImage? {
        guard FileManager.default.fileExists(atPath: paths.manifestURL.path) else { return nil }
        let data = try Data(contentsOf: paths.manifestURL)
        let decoded = try JSONDecoder().decode(ImportedImage.self, from: data)
        guard FileManager.default.fileExists(atPath: decoded.systemImagePath) else { return nil }
        return decoded
    }

    func importGSI(from url: URL, into paths: AppPaths,
                   log: @escaping (String) -> Void) async throws -> ImportedImage {
        try paths.ensure()

        let ext = url.pathExtension.lowercased()
        guard ext == "zip" || ext == "img" else {
            throw InstallerError.unsupportedFile(ext)
        }

        log("Hashing \(url.lastPathComponent)…")
        let archiveHash = try Self.sha256(of: url)
        log("SHA-256: \(archiveHash)")

        let workDir = paths.gsiDir.appendingPathComponent(archiveHash, isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let dest = workDir.appendingPathComponent("system.img")

        if ext == "img" {
            if !FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.copyItem(at: url, to: dest)
            }
        } else {
            log("Extracting system.img…")
            let tmp = workDir.appendingPathComponent("extract", isDirectory: true)
            try? FileManager.default.removeItem(at: tmp)
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            try Self.run("/usr/bin/unzip", ["-o", "-q", url.path, "system.img", "-d", tmp.path])
            let extracted = tmp.appendingPathComponent("system.img")
            guard FileManager.default.fileExists(atPath: extracted.path) else {
                throw InstallerError.missingSystemImage
            }
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: extracted, to: dest)
            try? FileManager.default.removeItem(at: tmp)
        }

        guard try Self.isExt4(dest) else { throw InstallerError.notExt4 }

        let size = (try FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? NSNumber)?.uint64Value ?? 0
        let imported = ImportedImage(sha256: archiveHash,
                                     sourceName: url.lastPathComponent,
                                     importedAt: Date(),
                                     systemImagePath: dest.path,
                                     sizeBytes: size)
        let data = try JSONEncoder().encode(imported)
        try data.write(to: paths.manifestURL, options: .atomic)
        log("Verified ext4 system.img (\(size) bytes).")
        return imported
    }

    // MARK: - Helpers

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Raw ext4 superblock magic 0xEF53 at byte offset 1080.
    static func isExt4(_ url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: 1080)
        let magic = try handle.read(upToCount: 2) ?? Data()
        return magic.count == 2 && magic[0] == 0x53 && magic[1] == 0xEF
    }

    static func run(_ tool: String, _ args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw InstallerError.toolFailed((tool as NSString).lastPathComponent,
                                            process.terminationStatus)
        }
    }
}
