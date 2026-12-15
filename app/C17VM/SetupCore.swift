import Foundation

enum SetupError: LocalizedError {
    case invalidArchive(String)
    case http(Int, URL?)
    case network(String)
    case disk(String)
    case sizeMismatch(expected: Int64, actual: Int64)
    case checksumMismatch(String, String, String)
    case notEnoughSpace(required: Int64, available: Int64)
    case missingFiles([String])
    case toolFailed(String, Int32)
    case toolMissing(String)
    case cancelled
    case unsupportedHost(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive(let name):
            return "\(name) is not a valid ZIP archive."
        case .http(let code, let url):
            return "The server returned HTTP \(code)\(url.map { " for \($0.host ?? "")" } ?? "")."
        case .network(let message):
            return "Network error: \(message)"
        case .disk(let message):
            return "Could not write to disk: \(message)"
        case .sizeMismatch(let expected, let actual):
            return "Download ended early: expected \(expected) bytes, received \(actual)."
        case .checksumMismatch(let expected, let actual, let file):
            return "SHA-256 mismatch for \(file). Expected \(expected), got \(actual). The download was discarded."
        case .notEnoughSpace(let required, let available):
            return "Not enough free disk space: need \(Self.gb(required)), have \(Self.gb(available))."
        case .missingFiles(let files):
            return "The archive did not contain: \(files.joined(separator: ", "))."
        case .toolFailed(let tool, let code):
            return "\(tool) failed with exit code \(code)."
        case .toolMissing(let tool):
            return "\(tool) is missing. It ships with macOS; reinstall the command line tools."
        case .cancelled:
            return "Setup was cancelled."
        case .unsupportedHost(let message):
            return message
        }
    }

    static func gb(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

enum SetupStage {
    case downloading
    case verifying
    case extracting
    case ready
}

struct SetupProgress {
    let stage: SetupStage
    let fraction: Double
    let message: String
    let bytesPerSecond: Double
}

struct ItemState: Codable {
    var status: String = "idle"     // idle, downloading, verifying, extracting, ready, paused, failed
    var received: Int64 = 0
    var total: Int64 = 0
    var message: String = ""
    var sha256: String = ""
    var updatedAt: Date = Date()
}

struct SetupState: Codable {
    var items: [String: ItemState] = [:]
    var version: Int = 1
}

/// Setup work shared by the SwiftUI app and the `c17vm-setup` CLI.
/// One operation at a time; the caller serialises calls.
final class SetupCore {
    let paths: AppPaths
    private let downloader = ResumableDownloader()
    private var paused = false
    private(set) var state = SetupState()

    init(paths: AppPaths) {
        self.paths = paths
        loadState()
    }

    // MARK: - State

    func loadState() {
        guard let data = try? Data(contentsOf: paths.setupStateURL),
              let decoded = try? JSONDecoder().decode(SetupState.self, from: data) else {
            state = SetupState()
            return
        }
        state = decoded
    }

    func saveState() throws {
        try paths.ensure()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: paths.setupStateURL, options: .atomic)
    }

    func itemState(_ item: SetupItem) -> ItemState {
        state.items[item.rawValue] ?? ItemState()
    }

    func isReady(_ item: SetupItem) -> Bool {
        let required = SetupCatalog.requiredFiles(for: item, paths: paths)
        guard required.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
            return false
        }
        return itemState(item).status == "ready"
    }

    var allReady: Bool { SetupItem.allCases.allSatisfy(isReady) }

    func set(_ item: SetupItem, status: String, message: String = "") {
        var itemState = self.itemState(item)
        itemState.status = status
        itemState.message = message
        itemState.updatedAt = Date()
        state.items[item.rawValue] = itemState
        try? saveState()
    }

    // MARK: - Prepare

    func prepare(_ item: SetupItem,
                 progress: @escaping (SetupProgress) -> Void) async throws {
        paused = false
        let artifact = SetupCatalog.artifact(for: item)
        try paths.ensure()

        if isReady(item) {
            progress(SetupProgress(stage: .ready, fraction: 1,
                                   message: "Already installed.", bytesPerSecond: 0))
            return
        }

        let archive = paths.artifactFile(item.rawValue)
        let installURL = artifact.installPath(paths)

        // 1. Reuse a complete archive only if its hash matches.
        if FileManager.default.fileExists(atPath: archive.path) {
            set(item, status: "verifying", message: "Checking the existing download…")
            progress(SetupProgress(stage: .verifying, fraction: 0,
                                   message: "Checking the existing download…", bytesPerSecond: 0))
            if try await matches(archive, artifact: artifact, item: item, progress: progress) {
                try await install(archive: archive, artifact: artifact, installURL: installURL,
                                  item: item, progress: progress)
                return
            }
            try? FileManager.default.removeItem(at: archive)
        }

        // 2. Download (resuming a .part file when one exists).
        try requireSpace(for: artifact, extracting: false, at: paths.downloadsDir)
        set(item, status: "downloading", message: "Starting…")
        var lastSaved = Date()
        var outcome: ResumableDownloader.Outcome
        do {
            outcome = try await downloader.download(url: artifact.url, to: archive,
                                                   expectedSize: artifact.size) { update in
                let fraction = update.total > 0 ? Double(update.received) / Double(update.total) : 0
                progress(SetupProgress(stage: .downloading, fraction: fraction,
                                       message: Self.downloadMessage(update),
                                       bytesPerSecond: update.bytesPerSecond))
                var itemState = self.itemState(item)
                itemState.status = "downloading"
                itemState.received = update.received
                itemState.total = update.total
                itemState.message = Self.downloadMessage(update)
                self.state.items[item.rawValue] = itemState
                if Date().timeIntervalSince(lastSaved) > 2 {
                    lastSaved = Date()
                    try? self.saveState()
                }
            }
        } catch {
            set(item, status: "failed", message: error.localizedDescription)
            throw error
        }

        if outcome == .paused || paused {
            set(item, status: "paused", message: "Paused. Resume when you are ready.")
            progress(SetupProgress(stage: .downloading, fraction: 0,
                                   message: "Paused.", bytesPerSecond: 0))
            return
        }

        // 3. Verify the archive.
        set(item, status: "verifying", message: "Verifying SHA-256…")
        guard try await matches(archive, artifact: artifact, item: item, progress: progress) else {
            try? FileManager.default.removeItem(at: archive)
            let message = "The download did not match the expected SHA-256 and was deleted. Try again."
            set(item, status: "failed", message: message)
            throw SetupError.checksumMismatch(artifact.sha256, "different", artifact.fileName)
        }

        // 4. Extract and validate.
        try await install(archive: archive, artifact: artifact, installURL: installURL,
                          item: item, progress: progress)
    }

    func pause() {
        paused = true
        downloader.pause()
    }

    private func matches(_ archive: URL,
                         artifact: SetupArtifact,
                         item: SetupItem,
                         progress: @escaping (SetupProgress) -> Void) async throws -> Bool {
        let expected = artifact.sha256
        guard !expected.isEmpty else { return true }
        let total = (try? archive.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        // Hashing several gigabytes on the main actor would freeze the sheet.
        let hash: String = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let value = try SHA256.hash(fileAt: archive) { read in
                        let fraction = total > 0 ? Double(read) / Double(total) : 0
                        progress(SetupProgress(stage: .verifying, fraction: fraction,
                                               message: "Verifying SHA-256…", bytesPerSecond: 0))
                    }
                    continuation.resume(returning: value)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        var itemState = self.itemState(item)
        itemState.sha256 = hash
        itemState.status = "verifying"
        state.items[item.rawValue] = itemState
        try? saveState()
        return hash.caseInsensitiveCompare(expected) == .orderedSame
    }

    private func install(archive: URL,
                         artifact: SetupArtifact,
                         installURL: URL,
                         item: SetupItem,
                         progress: @escaping (SetupProgress) -> Void) async throws {
        set(item, status: "extracting", message: "Reading the archive…")
        let info = try ZipInfo.read(archive)
        guard !info.entries.isEmpty else { throw SetupError.invalidArchive(artifact.fileName) }
        try requireSpace(for: artifact, extracting: true, at: paths.root)

        progress(SetupProgress(stage: .extracting, fraction: 0,
                               message: "Extracting…", bytesPerSecond: 0))
        let staging = paths.downloadsDir.appendingPathComponent("extract-\(item.rawValue)",
                                                                isDirectory: true)
        try? FileManager.default.removeItem(at: staging)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        if let entry = artifact.archiveEntry {
            try await runUnzip(archive, arguments: ["-q", "-o", archive.path, entry, "-d", staging.path])
            let extracted = staging.appendingPathComponent(entry)
            guard FileManager.default.fileExists(atPath: extracted.path) else {
                throw SetupError.missingFiles([entry])
            }
            try FileManager.default.createDirectory(at: installURL, withIntermediateDirectories: true)
            let destination = installURL.appendingPathComponent(entry)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: extracted, to: destination)
        } else {
            try await runUnzip(archive, arguments: ["-q", "-o", archive.path, "-d", staging.path])
            let root = staging.appendingPathComponent(artifact.archiveRoot, isDirectory: true)
            guard FileManager.default.fileExists(atPath: root.path) else {
                throw SetupError.missingFiles([artifact.archiveRoot])
            }
            try? FileManager.default.removeItem(at: installURL)
            try FileManager.default.createDirectory(at: installURL, withIntermediateDirectories: true)
            for child in try FileManager.default.contentsOfDirectory(at: root,
                                                                     includingPropertiesForKeys: nil) {
                try FileManager.default.moveItem(at: child,
                                                 to: installURL.appendingPathComponent(child.lastPathComponent))
            }
        }
        try? FileManager.default.removeItem(at: staging)

        try validateInstalled(item)
        if item == .emulator { try makeExecutable() }
        // The extracted files are verified and recorded, so the archive is no
        // longer needed. This saves several gigabytes.
        try? FileManager.default.removeItem(at: archive)

        var itemState = self.itemState(item)
        itemState.status = "ready"
        itemState.message = "Installed."
        itemState.received = artifact.size
        itemState.total = artifact.size
        itemState.updatedAt = Date()
        state.items[item.rawValue] = itemState
        try saveState()
        progress(SetupProgress(stage: .ready, fraction: 1,
                               message: "Installed.", bytesPerSecond: 0))
    }

    func validateInstalled(_ item: SetupItem) throws {
        let required = SetupCatalog.requiredFiles(for: item, paths: paths)
        let missing = required.filter { !FileManager.default.fileExists(atPath: $0.path) }
        guard missing.isEmpty else {
            throw SetupError.missingFiles(missing.map(\.lastPathComponent))
        }
        if item == .base {
            let system = paths.systemImageDir.appendingPathComponent("system.img")
            guard Self.hasGPT(system) else {
                throw SetupError.invalidArchive("system.img is not a GPT disk image")
            }
        }
        if item == .gsi {
            let system = SetupCatalog.gsi.installPath(paths).appendingPathComponent("system.img")
            guard Self.isExt4(system) else {
                throw SetupError.invalidArchive("system.img is not a raw ext4 image")
            }
        }
    }

    func remove(_ item: SetupItem) throws {
        switch item {
        case .base:
            try? FileManager.default.removeItem(at: paths.baseDir)
        case .emulator:
            try? FileManager.default.removeItem(at: paths.emulatorDir)
        case .gsi:
            try? FileManager.default.removeItem(at: SetupCatalog.gsi.installPath(paths))
        }
        try? FileManager.default.removeItem(at: paths.artifactFile(item.rawValue))
        set(item, status: "idle", message: "")
    }

    // MARK: - Helpers

    private func requireSpace(for artifact: SetupArtifact, extracting: Bool, at url: URL) throws {
        let available = Self.freeSpace(at: url)
        let required: Int64
        if extracting {
            let archive = paths.artifactFile(artifact.item.rawValue)
            let expanded = (try? ZipInfo.read(archive).uncompressedBytes).map(Int64.init) ?? artifact.size * 2
            required = expanded + 1_000_000_000
        } else {
            let part = paths.artifactFile(artifact.item.rawValue)
                .appendingPathExtension("part")
            let existing = (try? part.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            required = max(0, artifact.size - existing) + 1_500_000_000
        }
        guard available < 0 || available >= required else {
            throw SetupError.notEnoughSpace(required: required, available: available)
        }
    }

    /// Returns -1 when the volume cannot be queried (for example because the
    /// directory does not exist yet).
    static func freeSpace(at url: URL) -> Int64 {
        let fm = FileManager.default
        var candidate = url
        while !fm.fileExists(atPath: candidate.path) {
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path { return -1 }
            candidate = parent
        }
        guard let attributes = try? fm.attributesOfFileSystem(forPath: candidate.path),
              let free = attributes[.systemFreeSize] as? NSNumber else {
            return -1
        }
        return free.int64Value
    }

    static func hasGPT(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        try? handle.seek(toOffset: 512)
        let data = (try? handle.read(upToCount: 8)) ?? Data()
        return data == Data("EFI PART".utf8)
    }

    static func isExt4(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        try? handle.seek(toOffset: 1080)
        let magic = (try? handle.read(upToCount: 2)) ?? Data()
        return magic == Data([0x53, 0xEF])
    }

    private func makeExecutable() throws {
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.emulatorBinary.path)
        let qemuDir = paths.emulatorDir.appendingPathComponent("qemu", isDirectory: true)
        if let enumerator = fm.enumerator(at: qemuDir, includingPropertiesForKeys: nil) {
            for case let file as URL in enumerator {
                let name = file.lastPathComponent
                if name.hasPrefix("qemu-system-") || name == "qemu-img" {
                    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
                }
            }
        }
    }

    static var unzipPath: String {
        if let override = ProcessInfo.processInfo.environment["C17VM_UNZIP"],
           !override.isEmpty, FileManager.default.isExecutableFile(atPath: override) {
            return override
        }
        return "/usr/bin/unzip"
    }

    /// Extraction of a 6.85 GB entry must not block the main actor.
    private func runUnzip(_ archive: URL, arguments: [String]) async throws {
        let tool = Self.unzipPath
        guard FileManager.default.isExecutableFile(atPath: tool) else {
            throw SetupError.toolMissing(tool)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: tool)
                process.arguments = arguments
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: SetupError.toolFailed("unzip",
                                                                        process.terminationStatus))
                }
            }
        }
    }

    private static func downloadMessage(_ update: DownloadProgress) -> String {
        let received = ByteCountFormatter.string(fromByteCount: update.received, countStyle: .file)
        if update.total > 0 {
            let total = ByteCountFormatter.string(fromByteCount: update.total, countStyle: .file)
            let speed = ByteCountFormatter.string(fromByteCount: Int64(update.bytesPerSecond),
                                                  countStyle: .file)
            return "\(received) of \(total) · \(speed)/s"
        }
        return received
    }
}
