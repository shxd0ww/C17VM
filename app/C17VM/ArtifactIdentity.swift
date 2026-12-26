import Foundation

/// What a file is, decided from its bytes rather than from its name.
enum FileKind: String {
    case androidKernel
    case androidRamdisk
    case superDiskImage
    case vendorDiskImage
    case metadataDiskImage
    case rawExt4
    case sparseImage
    case vbmeta
    case zip
    case unknown
}

/// The fixed part of the Android 17 emulator image set. These names are what
/// the emulator reads from the system image directory, so an archive with
/// different file names is mapped onto them after the bytes are identified.
enum PayloadRole: String, Codable, CaseIterable {
    case kernel
    case ramdisk
    case system
    case vendor
    case metadataKey
    case gsiSystem
    case vbmeta
    case emulator
    case adb
    case other

    var canonicalName: String? {
        switch self {
        case .kernel: return "kernel-ranchu"
        case .ramdisk: return "ramdisk.img"
        case .system: return "system.img"
        case .vendor: return "vendor.img"
        case .metadataKey: return "encryptionkey.img"
        case .gsiSystem: return "system.img"
        case .vbmeta: return "vbmeta.img"
        case .emulator: return "emulator"
        case .adb: return "adb"
        case .other: return nil
        }
    }
}

enum ArtifactIdentity {
    /// Magic numbers that identify Android image payloads.
    enum Magic {
        static let gzip = Data([0x1f, 0x8b])
        static let lz4Legacy = Data([0x02, 0x21, 0x4c, 0x18])
        static let lz4Frame = Data([0x04, 0x22, 0x4d, 0x18])
        static let zstd = Data([0x28, 0xb5, 0x2f, 0xfd])
        static let sparse = Data([0x3a, 0xff, 0x26, 0xed])
        static let cpioNewc = Data("070701".utf8)
        static let vbmeta = Data("AVB0".utf8)
        static let vbmetaFooter = Data("AVBf".utf8)
        static let zipLocal = Data([0x50, 0x4b, 0x03, 0x04])
        static let ext4 = Data([0x53, 0xef])
        static let elf = Data([0x7f, 0x45, 0x4c, 0x46])
    }

    /// arm64 Linux `Image` magic (`ARM\x64`) sits at 0x38 in an uncompressed
    /// kernel, and at the same offset inside the gzip'd kernel the emulator
    /// ships.
    static func isArm64Kernel(_ head: Data) -> Bool {
        if head.count >= 0x3c, head.subdata(in: 0x38..<0x3c) == Data([0x41, 0x52, 0x4d, 0x64]) {
            return true
        }
        // gzip'd kernel: the member name is "Image".
        if head.starts(with: Magic.gzip), head.count > 12,
           let end = head[10...].firstIndex(of: 0), end - 10 <= 8 {
            let name = String(decoding: head[10..<end], as: UTF8.self)
            return name == "Image" || name.lowercased().contains("kernel")
        }
        return false
    }

    static func isRamdisk(_ head: Data) -> Bool {
        if head.starts(with: Magic.lz4Legacy) || head.starts(with: Magic.lz4Frame)
            || head.starts(with: Magic.zstd) || head.starts(with: Magic.cpioNewc) {
            return true
        }
        if head.starts(with: Magic.gzip) { return true }
        // An uncompressed ramdisk is a cpio archive that may start with padding.
        let window = head.prefix(2048)
        return window.range(of: Magic.cpioNewc) != nil
    }

    static func isExt4(_ head: Data) -> Bool {
        head.count >= 1082 && head.subdata(in: 1080..<1082) == Magic.ext4
    }

    /// Classifies a file on disk from its first bytes plus, for disk images,
    /// the GPT partition names.
    static func kind(of url: URL, head: Data? = nil) -> FileKind {
        guard let head = head ?? firstBytes(of: url, count: 4096) else { return .unknown }
        if head.starts(with: Magic.zipLocal) || head.prefix(4) == Data([0x50, 0x4b, 0x05, 0x06]) {
            return .zip
        }
        if isArm64Kernel(head) { return .androidKernel }
        if head.starts(with: Magic.vbmeta) || head.starts(with: Magic.vbmetaFooter) { return .vbmeta }
        if head.starts(with: Magic.sparse) { return .sparseImage }
        if head.starts(with: Magic.elf) { return .unknown }
        if isRamdisk(head) { return .androidRamdisk }
        if head.count > 520, head.subdata(in: 512..<520) == Data("EFI PART".utf8) {
            guard let layout = DiskImage.layout(url) else { return .unknown }
            if layout.superPartition != nil, DiskImage.hasSuperLayout(url) { return .superDiskImage }
            if layout.partitionNames.contains("vendor") { return .vendorDiskImage }
            if layout.partitionNames.contains("metadata") { return .metadataDiskImage }
            return .unknown
        }
        if isExt4(head) { return .rawExt4 }
        return .unknown
    }

    /// Maps an identified file onto the role it plays in the emulator image.
    static func role(for kind: FileKind, suggestedName: String) -> PayloadRole {
        switch kind {
        case .androidKernel: return .kernel
        case .androidRamdisk: return .ramdisk
        case .superDiskImage: return .system
        case .vendorDiskImage: return .vendor
        case .metadataDiskImage: return .metadataKey
        case .rawExt4: return .gsiSystem
        case .vbmeta: return .vbmeta
        default:
            break
        }
        switch suggestedName.lowercased() {
        case "adb": return .adb
        case "emulator": return .emulator
        default: return .other
        }
    }

    static func firstBytes(of url: URL, count: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: count)) ?? Data()
    }

    /// Reads the first bytes of an unsigned file without trusting its size.
    static func diskPartitionNames(_ url: URL) -> [String] {
        DiskImage.layout(url)?.partitionNames ?? []
    }
}

/// Peeking inside a ZIP without unpacking it. Uses `unzip -p`, which streams a
/// single member to stdout, and stops reading as soon as enough bytes arrived.
enum ZipPeek {
    /// Reads at most `count` bytes of one ZIP member. The parent closes its own
    /// copy of the pipe's write end, otherwise the read blocks forever waiting
    /// for an EOF that never comes once the member is smaller than `count`.
    static func firstBytes(archive: URL, entry: String, count: Int = 4096) -> Data? {
        let tool = SetupCore.unzipPath
        guard FileManager.default.isExecutableFile(atPath: tool) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["-p", archive.path, entry]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        try? pipe.fileHandleForWriting.close()
        let handle = pipe.fileHandleForReading
        var data = Data()
        let deadline = Date().addingTimeInterval(20)
        while data.count < count, Date() < deadline {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        try? handle.close()
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        return data.isEmpty ? nil : data
    }
}
