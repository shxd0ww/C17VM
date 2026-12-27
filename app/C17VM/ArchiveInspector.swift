import Foundation

enum ArchiveKind: String {
    case androidBase
    case gsi
    case emulator
    case platformTools
    case unknown

    var title: String {
        switch self {
        case .androidBase: return "Android 17 ARM64 base images"
        case .gsi: return "ColorOS GSI system image"
        case .emulator: return "Android Emulator"
        case .platformTools: return "ADB platform tools"
        case .unknown: return "Unrecognised archive"
        }
    }
}

/// What an archive contains, worked out from the bytes of its members.
struct ArchiveInventory {
    struct Member {
        let entry: String
        let role: PayloadRole
        let size: UInt64
        let kind: FileKind
    }

    let kind: ArchiveKind
    let members: [Member]

    func entry(for role: PayloadRole) -> String? {
        // Prefer the shortest path when several members share a role; archives
        // often repeat the payload in a nested folder.
        members.filter { $0.role == role }
            .min { $0.entry.count < $1.entry.count }?
            .entry
    }

    var roles: Set<PayloadRole> { Set(members.map(\.role)) }
}

enum ArchiveInspector {
    /// Names that never carry a payload.
    static let noiseExtensions: Set<String> = [
        "txt", "ini", "xml", "textproto", "prop", "json", "md", "cfg", "conf", "so", "dylib",
    ]

    static func inspect(_ archive: URL,
                        log: ((String) -> Void)? = nil) throws -> ArchiveInventory {
        if ZipPeek.toolMissing {
            throw SetupError.toolMissing(SetupCore.unzipPath)
        }
        guard let info = try? ZipInfo.read(archive) else {
            return ArchiveInventory(kind: .unknown, members: [])
        }
        let entries = info.entries.filter { !$0.name.hasSuffix("/") && $0.uncompressedSize > 0 }
        var members: [ArchiveInventory.Member] = []

        for entry in entries {
            let base = (entry.name as NSString).lastPathComponent
            let ext = (base as NSString).pathExtension.lowercased()
            let looksLikePayload = !noiseExtensions.contains(ext)
                && !entry.name.contains("/data/")
                && !entry.name.contains("data/misc")
            let namedRole = roleHint(for: base)
            let big = entry.uncompressedSize > 1_000_000

            if !looksLikePayload { continue }
            // Peek when the name says nothing, when the size suggests a disk
            // image, or when the name is generic ("system" can be super or ext4).
            let needsPeek = namedRole == nil || big
            var head: Data?
            if needsPeek, entry.uncompressedSize > 4096 {
                head = ZipPeek.firstBytes(archive: archive, entry: entry.name, count: 8192)
            }

            let kind = classify(head: head)
            let role = namedRole ?? ArtifactIdentity.role(for: kind, suggestedName: base)
            guard role != .other else { continue }
            members.append(.init(entry: entry.name, role: role, size: entry.uncompressedSize, kind: kind))
            log?("  \(role.rawValue)\t\(entry.uncompressedSize)\t\(entry.name) [\(kind.rawValue)]")
        }

        return ArchiveInventory(kind: archiveKind(members: members, entries: entries),
                                members: members)
    }

    /// Cheap name hints; the magic check still decides.
    static func roleHint(for base: String) -> PayloadRole? {
        let lower = base.lowercased()
        if lower == "adb" { return .adb }
        if lower == "emulator" || lower == "emulator.exe" { return .emulator }
        if lower.contains("kernel") || lower.hasPrefix("image") { return .kernel }
        if lower.contains("ramdisk") || lower.contains("initrd") { return .ramdisk }
        if lower.contains("encryptionkey") || lower.contains("metadata") { return .metadataKey }
        if lower.contains("vbmeta") { return .vbmeta }
        return nil
    }

    static func classify(head: Data?) -> FileKind {
        guard let head else { return .unknown }
        if head.count > 520, head.subdata(in: 512..<520) == Data("EFI PART".utf8) {
            let names = DiskImage.partitionNames(fromHead: head)
            if names.contains("super") { return .superDiskImage }
            if names.contains("vendor") { return .vendorDiskImage }
            if names.contains("metadata") { return .metadataDiskImage }
            return .unknown
        }
        if ArtifactIdentity.isExt4(head) { return .rawExt4 }
        if ArtifactIdentity.isArm64Kernel(head) { return .androidKernel }
        if head.starts(with: ArtifactIdentity.Magic.vbmeta) { return .vbmeta }
        if head.starts(with: ArtifactIdentity.Magic.sparse) { return .sparseImage }
        if ArtifactIdentity.isRamdisk(head) { return .androidRamdisk }
        if head.starts(with: ArtifactIdentity.Magic.zipLocal) { return .zip }
        return .unknown
    }

    static func archiveKind(members: [ArchiveInventory.Member],
                            entries: [ZipEntry]) -> ArchiveKind {
        let roles = Set(members.map(\.role))
        if roles.contains(.adb) { return .platformTools }
        if roles.contains(.emulator) { return .emulator }
        let payloads = members.filter { $0.size > 1_000_000 }
        if members.contains(where: { $0.role == .gsiSystem })
            && !roles.contains(.kernel) && !roles.contains(.system) {
            return .gsi
        }
        if members.contains(where: { $0.role == .system }) && payloads.count >= 2 { return .androidBase }
        if roles.contains(.vendor) && roles.contains(.system) { return .androidBase }
        if payloads.isEmpty, entries.contains(where: { $0.name.hasSuffix("qemu-system-aarch64") }) {
            return .emulator
        }
        return .unknown
    }
}
