import Foundation

/// The files the emulator needs, each validated as its own kind of image.
/// Nothing is judged by file name alone: a file named `vendor.img` that turns
/// out to be a raw ext4 system image is reported as wrong instead of passing.
enum ImageSet {
    struct Requirement {
        let role: PayloadRole
        let title: String
        let canonicalName: String?
        let isRequired: Bool
        let expected: Expected

        enum Expected {
            case kind(FileKind)
            case executable
            case superWithPartitions(required: [String], preferred: [String])
        }
    }

    static let baseRequirements: [Requirement] = [
        .init(role: .system, title: "system image (super partition)",
              canonicalName: "system.img", isRequired: true,
              expected: .superWithPartitions(required: ["super"], preferred: ["vbmeta"])),
        .init(role: .vendor, title: "vendor image", canonicalName: "vendor.img",
              isRequired: true, expected: .kind(.vendorDiskImage)),
        .init(role: .kernel, title: "kernel", canonicalName: "kernel-ranchu",
              isRequired: true, expected: .kind(.androidKernel)),
        .init(role: .ramdisk, title: "ramdisk", canonicalName: "ramdisk.img",
              isRequired: true, expected: .kind(.androidRamdisk)),
        .init(role: .metadataKey, title: "encryption key image",
              canonicalName: "encryptionkey.img", isRequired: true,
              expected: .kind(.metadataDiskImage)),
    ]

    static let gsiRequirements: [Requirement] = [
        .init(role: .gsiSystem, title: "ColorOS GSI system image",
              canonicalName: "system.img", isRequired: true, expected: .kind(.rawExt4)),
    ]

    static let toolRequirements: [Requirement] = [
        .init(role: .emulator, title: "emulator binary", canonicalName: nil,
              isRequired: true, expected: .executable),
        .init(role: .adb, title: "adb", canonicalName: nil, isRequired: true, expected: .executable),
    ]

    struct Check: Identifiable {
        enum Status: String { case ok, missing, invalid, optional }
        var id: String { "\(role.rawValue)-\(path.path)" }
        let role: PayloadRole
        let title: String
        let path: URL
        let status: Status
        let detail: String
        let isRequired: Bool
        var isFailure: Bool { isRequired && status != .ok }
    }

    /// Location of each check. Base files live in the system image directory,
    /// the GSI in its own folder, the tools next to the emulator.
    static func check(_ requirement: Requirement, paths: AppPaths) -> Check {
        let path: URL
        switch requirement.role {
        case .emulator:
            path = paths.emulatorBinary
        case .adb:
            path = paths.adbBinary
        case .gsiSystem:
            path = SetupCatalog.gsi.installPath(paths)
                .appendingPathComponent(requirement.canonicalName ?? "system.img")
        default:
            path = paths.systemImageDir
                .appendingPathComponent(requirement.canonicalName ?? "")
        }

        let fm = FileManager.default
        guard fm.fileExists(atPath: path.path) else {
            return Check(role: requirement.role, title: requirement.title, path: path,
                         status: requirement.isRequired ? .missing : .optional,
                         detail: "Not installed.", isRequired: requirement.isRequired)
        }
        if case .executable = requirement.expected {
            let executable = fm.isExecutableFile(atPath: path.path)
            return Check(role: requirement.role, title: requirement.title, path: path,
                         status: executable ? .ok : .invalid,
                         detail: executable ? "Executable." : "File is not executable.",
                         isRequired: requirement.isRequired)
        }
        guard let kind = FileKind.detect(path) else {
            return Check(role: requirement.role, title: requirement.title, path: path,
                         status: .invalid, detail: "Unreadable file.", isRequired: requirement.isRequired)
        }
        switch requirement.expected {
        case .kind(let expected):
            let ok = kind == expected
            return Check(role: requirement.role, title: requirement.title, path: path,
                         status: ok ? .ok : .invalid,
                         detail: ok ? kind.reason : "Found \(kind.reason); expected \(expected.reason).",
                         isRequired: requirement.isRequired)
        case .superWithPartitions(let required, let preferred):
            guard let layout = DiskImage.layout(path) else {
                return Check(role: requirement.role, title: requirement.title, path: path,
                             status: .invalid, detail: "Not a GPT disk image.",
                             isRequired: requirement.isRequired)
            }
            let names = layout.partitionNames
            let missing = required.filter { !names.contains($0) }
            let hasSuper = missing.isEmpty && DiskImage.hasSuperLayout(path)
            if hasSuper {
                let extras = preferred.filter { names.contains($0) && !required.contains($0) }
                let suffix = extras.isEmpty ? "" : "; also \(extras.joined(separator: ", "))"
                return Check(role: requirement.role, title: requirement.title, path: path,
                             status: .ok,
                             detail: "GPT with \(names.joined(separator: ", "))\(suffix), liblp geometry intact.",
                             isRequired: requirement.isRequired)
            }
            let detail = missing.isEmpty
                ? "GPT has \(names.joined(separator: ", ")) but no super geometry."
                : "GPT has \(names.joined(separator: ", ")); missing \(missing.joined(separator: ", "))."
            return Check(role: requirement.role, title: requirement.title, path: path,
                         status: .invalid, detail: detail, isRequired: requirement.isRequired)
        case .executable:
            return Check(role: requirement.role, title: requirement.title, path: path,
                         status: .ok, detail: "Executable.", isRequired: requirement.isRequired)
        }
    }

    static func baseChecks(paths: AppPaths) -> [Check] {
        baseRequirements.map { check($0, paths: paths) }
    }

    static func gsiChecks(paths: AppPaths) -> [Check] {
        var checks = gsiRequirements.map { check($0, paths: paths) }
        checks.append(bootFileCheck(paths: paths))
        return checks
    }

    /// The emulator needs every file from GSIBoot.linkedFiles in the GSI system
    /// image directory. A missing userdata.img stops QEMU with "Could not open
    /// …/userdata-qemu.img", which used to surface only after the launch.
    static func bootFileCheck(paths: AppPaths) -> Check {
        let fm = FileManager.default
        // Nothing is prepared before the first GSI boot; the folder is created
        // by GSIBoot.prepare, so an absent folder is not a failure.
        guard fm.fileExists(atPath: paths.gsiSystemImageDir.path) else {
            return Check(role: .gsiSystem, title: "Shared boot files for the GSI",
                         path: paths.gsiSystemImageDir, status: .optional,
                         detail: "Copied from the base on the first GSI boot.",
                         isRequired: false)
        }
        let missing = GSIBoot.linkedFiles.filter {
            !fm.fileExists(atPath: paths.gsiSystemImageDir.appendingPathComponent($0).path)
        }
        let detail = missing.isEmpty
            ? "Kernel, ramdisk, vendor, key and the data tree are in place."
            : "Missing from the GSI folder: \(missing.joined(separator: ", "))."
        return Check(role: .gsiSystem, title: "Shared boot files for the GSI",
                     path: paths.gsiSystemImageDir,
                     status: missing.isEmpty ? .ok : .missing,
                     detail: detail, isRequired: true)
    }

    static func toolChecks(paths: AppPaths) -> [Check] {
        toolRequirements.map { check($0, paths: paths) }
    }

    static func superChecks(paths: AppPaths) -> [Check] {
        let path = paths.gsiSuperImageURL
        guard FileManager.default.fileExists(atPath: path.path) else {
            return [Check(role: .system, title: "ColorOS super image", path: path,
                          status: .optional, detail: "Not built yet. Made on the first ColorOS boot.",
                          isRequired: false)]
        }
        let layout = DiskImage.layout(path)
        let hasSuper = DiskImage.hasSuperLayout(path)
        let detail: String
        if let layout, hasSuper {
            detail = "GPT with \(layout.partitionNames.joined(separator: ", "))."
        } else {
            detail = "Missing super geometry."
        }
        return [Check(role: .system, title: "ColorOS super image", path: path,
                      status: layout != nil && hasSuper ? .ok : .invalid,
                      detail: detail, isRequired: false)]
    }

    static func allChecks(paths: AppPaths) -> [Check] {
        baseChecks(paths: paths) + gsiChecks(paths: paths) + superChecks(paths: paths)
            + toolChecks(paths: paths)
    }

    /// Human-readable reason a boot mode cannot start, or nil when it can.
    static func blockingReason(for mode: BootMode, paths: AppPaths) -> String? {
        var failures = baseChecks(paths: paths).filter(\.isFailure)
        failures += toolChecks(paths: paths).filter(\.isFailure)
        if mode == .gsi {
            failures += gsiChecks(paths: paths).filter(\.isFailure)
            if FileManager.default.fileExists(atPath: paths.gsiSuperImageURL.path) {
                failures += superChecks(paths: paths).filter(\.isFailure)
            }
        }
        guard let first = failures.first else { return nil }
        let more = failures.count > 1 ? " (and \(failures.count - 1) more)" : ""
        return "\(first.title): \(first.detail)\(more)"
    }
}

extension FileKind {
    static func detect(_ url: URL) -> FileKind? {
        ArtifactIdentity.kind(of: url)
    }

    /// Short phrase used in the checklist.
    var reason: String {
        switch self {
        case .androidKernel: return "ARM64 kernel"
        case .androidRamdisk: return "compressed ramdisk"
        case .superDiskImage: return "super disk image"
        case .vendorDiskImage: return "vendor disk image"
        case .metadataDiskImage: return "metadata (encryption key) disk image"
        case .rawExt4: return "raw ext4 filesystem"
        case .sparseImage: return "Android sparse image"
        case .vbmeta: return "vbmeta image"
        case .zip: return "ZIP archive"
        case .unknown: return "unknown data"
        }
    }
}
