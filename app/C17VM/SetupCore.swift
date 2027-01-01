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
    case invalidPayload(String)
    case unrecognisedArchive(String)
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
        case .invalidPayload(let message):
            return message
        case .unrecognisedArchive(let name):
            return "\(name) is not a C17VM component: it holds no Android base, GSI, emulator or adb."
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
    /// Size and modification date of the archive the hash above belongs to, so
    /// an interrupted setup does not hash several gigabytes again.
    var archiveBytes: Int64 = 0
    var archiveModified: Double = 0
    var sourceName: String = ""
    var updatedAt: Date = Date()
}

struct SetupState: Codable {
    var items: [String: ItemState] = [:]
    var version: Int = 2
    /// Archives that were imported by the user, keyed by item.
    var imported: [String: String] = [:]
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
        SetupCatalog.isInstalled(item, paths: paths)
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

    // MARK: - Prepare (download then install)

    func prepare(_ item: SetupItem,
                 progress: @escaping (SetupProgress) -> Void) async throws {
        paused = false
        try paths.ensure()

        if isReady(item) {
            progress(SetupProgress(stage: .ready, fraction: 1,
                                   message: "Already installed.", bytesPerSecond: 0))
            return
        }

        let artifact = SetupCatalog.artifact(for: item)
        let archive = paths.artifactFile(item.rawValue)

        // 1. Reuse a complete archive only if its hash matches.
        if FileManager.default.fileExists(atPath: archive.path) {
            set(item, status: "verifying", message: "Checking the existing download…")
            progress(SetupProgress(stage: .verifying, fraction: 0,
                                   message: "Checking the existing download…", bytesPerSecond: 0))
            if try await matches(archive, artifact: artifact, item: item, progress: progress) {
                try await install(archive: archive, item: item, progress: progress)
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

        // 3. Verify the archive, once.
        set(item, status: "verifying", message: "Verifying SHA-256…")
        guard try await matches(archive, artifact: artifact, item: item, progress: progress) else {
            try? FileManager.default.removeItem(at: archive)
            let message = "The download did not match the expected SHA-256 and was deleted. Try again."
            set(item, status: "failed", message: message)
            throw SetupError.checksumMismatch(artifact.sha256, "different", artifact.fileName)
        }

        // 4. Identify the payloads by content, unpack and validate.
        try await install(archive: archive, item: item, progress: progress)
    }

    func pause() {
        paused = true
        downloader.pause()
    }

    // MARK: - Import of files the user already has

    /// Installs an archive or image the user downloaded themselves. The item
    /// is decided from the bytes, not from the file name.
    @discardableResult
    func installLocal(_ url: URL,
                      progress: @escaping (SetupProgress) -> Void) async throws -> SetupItem {
        paused = false
        trace("ensure")
        try paths.ensure()
        let name = url.lastPathComponent

        trace("kind")
        let kind = ArtifactIdentity.kind(of: url)
        trace("kind=\(kind.rawValue)")
        if kind == .zip || url.pathExtension.lowercased() == "zip" {
            let inventory = try ArchiveInspector.inspect(url)
            trace("inventory=\(inventory.kind.rawValue) members=\(inventory.members.count)")
            guard let item = Self.item(for: inventory.kind) else {
                throw SetupError.unrecognisedArchive(name)
            }
            if SetupCatalog.isInstalled(item, paths: paths) {
                progress(SetupProgress(stage: .ready, fraction: 1,
                                       message: "Already installed.", bytesPerSecond: 0))
                return item
            }
            trace("space")
            try requireSpaceForArchive(url, item: item)
            trace("space ok")
            set(item, status: "verifying", message: "Checking \(name)…")
            progress(SetupProgress(stage: .verifying, fraction: 0,
                                   message: "Checking \(name)…", bytesPerSecond: 0))
            // Hash once, for the record; the pinned hash only applies to the
            // file C17VM would have downloaded.
            trace("hash")
            let hash = try SHA256.hash(fileAt: url) { read in
                let total = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let fraction = total > 0 ? Double(read) / Double(total) : 0
                progress(SetupProgress(stage: .verifying, fraction: fraction,
                                       message: "Verifying SHA-256…", bytesPerSecond: 0))
            }
            let expected = SetupCatalog.artifact(for: item).sha256
            if !expected.isEmpty, expected.caseInsensitiveCompare(hash) != .orderedSame,
               item != .gsi {
                // A different base or emulator build is not interchangeable:
                // the emulator and the base must belong together.
                throw SetupError.checksumMismatch(expected, hash, name)
            }
            trace("install")
            try await install(archive: url, item: item, progress: progress, hash: hash,
                              sourceName: name)
            trace("installed")
            return item
        }

        // A loose image file: a GSI system image is the only useful one.
        let looseKind = ArtifactIdentity.kind(of: url, head: ArtifactIdentity.firstBytes(of: url, count: 4096))
        guard looseKind == .rawExt4 else { throw SetupError.unrecognisedArchive(name) }
        if SetupCatalog.isInstalled(.gsi, paths: paths) {
            progress(SetupProgress(stage: .ready, fraction: 1,
                                   message: "GSI already installed.", bytesPerSecond: 0))
            return .gsi
        }
        progress(SetupProgress(stage: .verifying, fraction: 0,
                               message: "Copying \(name)…", bytesPerSecond: 0))
        let destination = paths.gsiSystemImageURL
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: url, to: destination)
        try validateInstalled(.gsi)
        state.imported[SetupItem.gsi.rawValue] = name
        set(.gsi, status: "ready", message: "Imported \(name).")
        progress(SetupProgress(stage: .ready, fraction: 1,
                               message: "GSI installed.", bytesPerSecond: 0))
        return .gsi
    }

    private func trace(_ line: String) {
        guard ProcessInfo.processInfo.environment["C17VM_TRACE"] != nil else { return }
        FileHandle.standardError.write(Data("[trace] \(line)\n".utf8))
    }

    static func item(for kind: ArchiveKind) -> SetupItem? {
        switch kind {
        case .androidBase: return .base
        case .gsi: return .gsi
        case .emulator: return .emulator
        case .platformTools: return .platformTools
        case .unknown: return nil
        }
    }

    // MARK: - Verification

    private func matches(_ archive: URL,
                         artifact: SetupArtifact,
                         item: SetupItem,
                         progress: @escaping (SetupProgress) -> Void) async throws -> Bool {
        let expected = artifact.sha256
        guard !expected.isEmpty else { return true }
        let size = (try? archive.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let modified = (try? archive.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate?.timeIntervalSince1970) ?? 0
        let recorded = itemState(item)
        if recorded.sha256.caseInsensitiveCompare(expected) == .orderedSame,
           recorded.archiveBytes == size, recorded.archiveModified == modified {
            // Same file, already hashed.
            return true
        }

        // Hashing several gigabytes on the main actor would freeze the sheet.
        let hash: String = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let value = try SHA256.hash(fileAt: archive) { read in
                        let fraction = size > 0 ? Double(read) / Double(size) : 0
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
        itemState.archiveBytes = size
        itemState.archiveModified = modified
        itemState.status = "verifying"
        state.items[item.rawValue] = itemState
        try? saveState()
        return hash.caseInsensitiveCompare(expected) == .orderedSame
    }

    /// Unpacks an archive, finds the payloads by content, installs them under
    /// their canonical names and validates each one as its own kind of image.
    private func install(archive: URL,
                         item: SetupItem,
                         progress: @escaping (SetupProgress) -> Void,
                         hash: String = "",
                         sourceName: String = "") async throws {
        set(item, status: "extracting", message: "Identifying the contents…")
        progress(SetupProgress(stage: .extracting, fraction: 0,
                               message: "Identifying the contents…", bytesPerSecond: 0))

        let inventory = try ArchiveInspector.inspect(archive) { line in
            self.appendNote(item, line)
        }
        guard inventory.kind != .unknown else {
            throw SetupError.unrecognisedArchive(archive.lastPathComponent)
        }

        let installURL = SetupCatalog.artifact(for: item).installPath(paths)
        try requireSpaceForArchive(archive, item: item)

        let staging = paths.downloadsDir.appendingPathComponent("extract-\(item.rawValue)",
                                                                isDirectory: true)
        try? FileManager.default.removeItem(at: staging)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        if item == .gsi {
            guard let entry = inventory.entry(for: .gsiSystem)
                    ?? inventory.members.filter({ $0.kind == .rawExt4 })
                        .max(by: { $0.size < $1.size })?.entry else {
                throw SetupError.invalidPayload(
                    "No raw ext4 system image inside \(archive.lastPathComponent).")
            }
            progress(SetupProgress(stage: .extracting, fraction: 0,
                                   message: "Extracting the system image…", bytesPerSecond: 0))
            try await runUnzip(["-q", "-o", archive.path, entry, "-d", staging.path])
            let extracted = staging.appendingPathComponent(entry)
            guard FileManager.default.fileExists(atPath: extracted.path) else {
                throw SetupError.missingFiles([entry])
            }
            try FileManager.default.createDirectory(at: installURL, withIntermediateDirectories: true)
            let destination = installURL.appendingPathComponent("system.img")
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: extracted, to: destination)
        } else {
            progress(SetupProgress(stage: .extracting, fraction: 0,
                                   message: "Unpacking…", bytesPerSecond: 0))
            try await runUnzip(["-q", "-o", archive.path, "-d", staging.path])
            let root = payloadRoot(inventory: inventory, staging: staging)
            try? FileManager.default.removeItem(at: installURL)
            try FileManager.default.createDirectory(at: installURL, withIntermediateDirectories: true)
            for child in try FileManager.default.contentsOfDirectory(at: root,
                                                                     includingPropertiesForKeys: nil) {
                try FileManager.default.moveItem(at: child,
                                                 to: installURL.appendingPathComponent(child.lastPathComponent))
            }
            renameToCanonical(item: item, inventory: inventory, installURL: installURL)
        }

        try validateInstalled(item)
        if item == .emulator || item == .platformTools { try makeExecutable(item) }

        var itemState = self.itemState(item)
        itemState.status = "ready"
        itemState.message = sourceName.isEmpty ? "Installed." : "Installed from \(sourceName)."
        itemState.received = SetupCatalog.artifact(for: item).size
        itemState.total = itemState.received
        if !hash.isEmpty { itemState.sha256 = hash }
        itemState.sourceName = sourceName
        itemState.updatedAt = Date()
        state.items[item.rawValue] = itemState
        try saveState()

        // Delete only C17VM's own download; a file the user imported stays
        // where it is until they choose to remove it.
        let keep = ProcessInfo.processInfo.environment["C17VM_KEEP_ARCHIVE"] != nil
        if !keep, isOwnedArchive(archive) {
            try? FileManager.default.removeItem(at: archive)
        }
        progress(SetupProgress(stage: .ready, fraction: 1,
                               message: itemState.message, bytesPerSecond: 0))
    }

    /// True when the archive lives in C17VM's downloads folder.
    func isOwnedArchive(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(paths.downloadsDir.standardizedFileURL.path + "/")
    }

    private func appendNote(_ item: SetupItem, _ line: String) {
        var state = itemState(item)
        state.message = line.trimmingCharacters(in: .whitespaces)
        self.state.items[item.rawValue] = state
    }

    /// The directory inside the staging area that holds the payloads.
    private func payloadRoot(inventory: ArchiveInventory, staging: URL) -> URL {
        let entries = inventory.members
            .filter { $0.role != .other }
            .map { ($0.entry as NSString).deletingLastPathComponent }
        guard var common = entries.first else { return staging }
        for path in entries.dropFirst() {
            let a = common.split(separator: "/")
            let b = path.split(separator: "/")
            var shared: [Substring] = []
            for (left, right) in zip(a, b) where left == right { shared.append(left) }
            common = shared.joined(separator: "/")
        }
        return common.isEmpty ? staging : staging.appendingPathComponent(common)
    }

    /// Files with unfamiliar names are renamed to what the emulator expects.
    private func renameToCanonical(item: SetupItem, inventory: ArchiveInventory, installURL: URL) {
        let fm = FileManager.default
        for requirement in SetupCatalog.requirements(for: item) {
            guard let canonical = requirement.canonicalName,
                  let entry = inventory.entry(for: requirement.role) else { continue }
            let extractedName = (entry as NSString).lastPathComponent
            guard extractedName != canonical else { continue }
            let source = installURL.appendingPathComponent(extractedName)
            let destination = installURL.appendingPathComponent(canonical)
            guard fm.fileExists(atPath: source.path) else { continue }
            try? fm.removeItem(at: destination)
            try? fm.moveItem(at: source, to: destination)
        }
    }

    func validateInstalled(_ item: SetupItem) throws {
        let checks: [ImageSet.Check]
        switch item {
        case .base: checks = ImageSet.baseChecks(paths: paths)
        case .gsi: checks = ImageSet.gsiChecks(paths: paths)
        case .emulator, .platformTools: checks = ImageSet.toolChecks(paths: paths)
            .filter { check in
                item == .emulator ? check.role == .emulator : check.role == .adb
            }
        }
        // Optional rows (the super image, the shared boot files before the
        // first GSI boot) are not install failures.
        let failures = checks.filter(\.isFailure)
        guard failures.isEmpty else {
            let lines = failures.map { "\($0.title): \($0.detail)" }
            throw SetupError.invalidPayload(lines.joined(separator: "\n"))
        }
    }

    func remove(_ item: SetupItem) throws {
        let fm = FileManager.default
        switch item {
        case .base: try? fm.removeItem(at: paths.baseDir)
        case .emulator: try? fm.removeItem(at: paths.emulatorDir)
        case .gsi:
            try? fm.removeItem(at: SetupCatalog.gsi.installPath(paths))
            try? fm.removeItem(at: paths.gsiSuperImageURL)
        case .platformTools: try? fm.removeItem(at: paths.platformToolsDir)
        }
        try? fm.removeItem(at: paths.artifactFile(item.rawValue))
        state.imported[item.rawValue] = nil
        set(item, status: "idle", message: "")
    }

    // MARK: - Helpers

    private func requireSpace(for artifact: SetupArtifact, extracting: Bool, at url: URL) throws {
        let available = Self.freeSpace(at: url)
        let required: Int64
        if extracting {
            let archive = paths.artifactFile(artifact.item.rawValue)
            let expanded = (try? ZipInfo.read(archive).uncompressedBytes).map(Int64.init)
                ?? artifact.size * 2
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

    private func requireSpaceForArchive(_ archive: URL, item: SetupItem) throws {
        let expanded = (try? ZipInfo.read(archive).uncompressedBytes).map(Int64.init) ?? 0
        let available = Self.freeSpace(at: paths.root)
        let required = expanded + 500_000_000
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

    static func hasGPT(_ url: URL) -> Bool { DiskImage.layout(url) != nil }

    static func isExt4(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        try? handle.seek(toOffset: 1080)
        let magic = (try? handle.read(upToCount: 2)) ?? Data()
        return magic == Data([0x53, 0xEF])
    }

    private func makeExecutable(_ item: SetupItem) throws {
        let fm = FileManager.default
        func chmod(_ url: URL) {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        switch item {
        case .emulator:
            chmod(paths.emulatorBinary)
            let qemuDir = paths.emulatorDir.appendingPathComponent("qemu", isDirectory: true)
            if let enumerator = fm.enumerator(at: qemuDir, includingPropertiesForKeys: nil) {
                for case let file as URL in enumerator {
                    let name = file.lastPathComponent
                    if name.hasPrefix("qemu-system-") || name == "qemu-img" { chmod(file) }
                }
            }
        case .platformTools:
            for name in ["adb", "fastboot", "etc1tool", "make_f2fs", "mke2fs", "sqlite3"] {
                chmod(paths.platformToolsDir.appendingPathComponent(name))
            }
            let lib = paths.platformToolsDir.appendingPathComponent("lib64", isDirectory: true)
            if let enumerator = fm.enumerator(at: lib, includingPropertiesForKeys: nil) {
                for case let file as URL in enumerator { chmod(file) }
            }
        default:
            break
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
    private func runUnzip(_ arguments: [String]) async throws {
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
