import Foundation

struct ImportedImage: Codable, Identifiable {
    var id: String { sha256 }
    let sha256: String
    let sourceName: String
    let importedAt: Date
    let systemImagePath: String
    let sizeBytes: UInt64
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

/// Manual GSI import. Automatic setup is the default; this is the backup path
/// for users who already have the zip, or when the download server is down.
struct GSIInstaller {
    func loadImportedImage(at paths: AppPaths) throws -> ImportedImage? {
        guard FileManager.default.fileExists(atPath: paths.importedManifestURL.path) else { return nil }
        let data = try Data(contentsOf: paths.importedManifestURL)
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
        let archiveHash = try SHA256.hash(fileAt: url)
        log("SHA-256: \(archiveHash)")

        let workDir = SetupCatalog.gsi.installPath(paths)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let dest = workDir.appendingPathComponent("system.img")

        if ext == "img" {
            if !FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.copyItem(at: url, to: dest)
            }
        } else {
            log("Extracting system.img…")
            let tmp = paths.downloadsDir.appendingPathComponent("import-\(archiveHash.prefix(12))",
                                                                isDirectory: true)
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

        let size = (try FileManager.default.attributesOfItem(atPath: dest.path)[.size]
            as? NSNumber)?.uint64Value ?? 0
        let imported = ImportedImage(sha256: archiveHash,
                                     sourceName: url.lastPathComponent,
                                     importedAt: Date(),
                                     systemImagePath: dest.path,
                                     sizeBytes: size)
        let data = try JSONEncoder().encode(imported)
        try data.write(to: paths.importedManifestURL, options: .atomic)
        log("Verified ext4 system.img (\(size) bytes).")
        return imported
    }

    /// Raw ext4 superblock magic 0xEF53 at byte offset 1080.
    static func isExt4(_ url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: 1080)
        let magic = try handle.read(upToCount: 2) ?? Data()
        return magic == Data([0x53, 0xEF])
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
