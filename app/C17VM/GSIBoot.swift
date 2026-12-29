import Foundation

struct SuperManifest: Codable {
    var gsiBytes: Int64
    var gsiModified: Double
    var baseModified: Double
    var builtAt: Date
    var note: String
    var format: Int?
}

/// Turns the installed ColorOS GSI into something the Android 17 base can boot:
/// a copy of the base's kernel, ramdisk, vendor and key, plus a `system.img`
/// that is a super partition containing the GSI byte for byte.
enum GSIBoot {
    /// Files the GSI image directory must have. Google's arm64-v8a base ships
    /// `data/empty_data_disk`, not `userdata.img`; the emulator builds
    /// `userdata-qemu.img` from the `data` tree, and without it QEMU stops with
    /// "Could not open …/userdata-qemu.img".
    static let linkedFiles = ["kernel-ranchu", "ramdisk.img", "vendor.img",
                              "encryptionkey.img", "data"]
    static let copiedFiles = ["build.prop", "kernel_cmdline.txt", "advancedFeatures.ini",
                              "VerifiedBootParams.textproto"]

    static func needsBuild(paths: AppPaths) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.gsiSuperImageURL.path),
              fm.fileExists(atPath: paths.gsiSystemImageURL.path),
              let data = try? Data(contentsOf: paths.superManifestURL),
              let manifest = try? JSONDecoder().decode(SuperManifest.self, from: data) else {
            return true
        }
        let gsiBytes = (try? paths.gsiSystemImageURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            .map(Int64.init) ?? 0
        // Older formats have a broken table or lack the vendor partition.
        return manifest.format != 3 || gsiBytes != manifest.gsiBytes || gsiModified(paths) != manifest.gsiModified
            || baseModified(paths) != manifest.baseModified
    }

    static func gsiModified(_ paths: AppPaths) -> Double {
        (try? paths.gsiSystemImageURL.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate?.timeIntervalSince1970) ?? 0
    }

    static func baseModified(_ paths: AppPaths) -> Double {
        let base = paths.systemImageDir.appendingPathComponent("system.img")
        return (try? base.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate?.timeIntervalSince1970) ?? 0
    }

    /// Builds the super image when needed and populates the GSI system image
    /// directory. Safe to call before every GSI boot.
    @discardableResult
    static func prepare(paths: AppPaths,
                        progress: ((Double, String) -> Void)? = nil) throws -> String {
        let fm = FileManager.default
        try paths.ensure()
        try fm.createDirectory(at: paths.gsiSystemImageDir, withIntermediateDirectories: true)

        if needsBuild(paths: paths) {
            guard fm.fileExists(atPath: paths.gsiSystemImageURL.path) else {
                throw SuperImageError.verification("the ColorOS GSI is not installed")
            }
            let base = paths.systemImageDir.appendingPathComponent("system.img")
            progress?(0, "Building the super image from the ColorOS GSI…")
            _ = try SuperImageBuilder.build(gsi: paths.gsiSystemImageURL,
                                            baseSystemImage: base,
                                            output: paths.gsiSuperImageURL,
                                            progress: progress)
            let manifest = SuperManifest(
                gsiBytes: (try? paths.gsiSystemImageURL.resourceValues(forKeys: [.fileSizeKey])
                    .fileSize).map(Int64.init) ?? 0,
                gsiModified: gsiModified(paths),
                baseModified: baseModified(paths),
                builtAt: Date(),
                note: "system.img holds the GSI unchanged",
                format: 3)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(manifest).write(to: paths.superManifestURL, options: .atomic)
        }

        for name in linkedFiles {
            let source = paths.systemImageDir.appendingPathComponent(name)
            guard fm.fileExists(atPath: source.path) else {
                throw SuperImageError.verification("the base is missing \(name)")
            }
            try link(source, paths.gsiSystemImageDir.appendingPathComponent(name))
        }
        // Anything else in the base sysdir (local.prop, source.properties, the
        // data tree) is linked too, so the GSI directory looks like a base.
        let skip = Set(["system.img"] + copiedFiles)
        let entries = (try? fm.contentsOfDirectory(at: paths.systemImageDir,
                                                   includingPropertiesForKeys: nil)) ?? []
        for entry in entries where !skip.contains(entry.lastPathComponent) {
            try link(entry, paths.gsiSystemImageDir.appendingPathComponent(entry.lastPathComponent))
        }
        for name in copiedFiles {
            let source = paths.systemImageDir.appendingPathComponent(name)
            let destination = paths.gsiSystemImageDir.appendingPathComponent(name)
            guard fm.fileExists(atPath: source.path) else { continue }
            if !fm.fileExists(atPath: destination.path) {
                try? fm.copyItem(at: source, to: destination)
            }
        }
        try link(paths.gsiSuperImageURL,
                 paths.gsiSystemImageDir.appendingPathComponent("system.img"))

        let detail = try SuperImageBuilder.verify(paths.gsiSuperImageURL,
                                                  gsiBytes: (try? paths.gsiSystemImageURL
                                                    .resourceValues(forKeys: [.fileSizeKey])
                                                    .fileSize).map(Int64.init) ?? 0)
        progress?(1, "Super image ready.")
        return detail
    }

    /// Hard links share the 1.9 GB system image instead of copying it. A
    /// symlink is the fallback when the two paths are on different volumes.
    static func link(_ source: URL, _ destination: URL) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue {
            if fm.fileExists(atPath: destination.path) { return }
            try? fm.createSymbolicLink(at: destination, withDestinationURL: source)
            return
        }
        if fm.fileExists(atPath: destination.path) {
            let same = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize)
                == (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            if same { return }
            try? fm.removeItem(at: destination)
        }
        do {
            try fm.linkItem(at: source, to: destination)
        } catch {
            try? fm.createSymbolicLink(at: destination, withDestinationURL: source)
        }
    }
}
