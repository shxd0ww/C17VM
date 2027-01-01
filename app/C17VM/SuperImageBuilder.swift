import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

enum SuperImageError: LocalizedError {
    case noBaseForTemplate
    case write(String)
    case verification(String)

    var errorDescription: String? {
        switch self {
        case .noBaseForTemplate:
            return "The plain base is needed first: its GPT provides the vbmeta partition."
        case .write(let detail):
            return "Could not write the super image: \(detail)"
        case .verification(let detail):
            return "The super image failed verification: \(detail)"
        }
    }
}

/// Builds an Android `super` partition that holds the ColorOS GSI system image
/// unchanged, and wraps it in a GPT disk image shaped like the emulator's own
/// `system.img` (a `vbmeta` partition followed by `super`).
///
/// The format is AOSP liblp v1.0, cross-checked against the API 37 base image:
/// 4 KiB reserved, two geometry copies with SHA-256 checksums, `slot_count`
/// metadata slots (each with a backup), then the logical partition data on a
/// 1 MiB boundary.
enum SuperImageBuilder {
    static let sector: Int64 = 512
    static let reservedBytes: Int64 = 4096
    static let geometryBytes: Int64 = 4096
    static let metadataMaxSize: Int64 = 65536
    static let metadataSlots: Int64 = 2
    static let alignment: Int64 = 1 << 20
    static let headerSize = 128

    struct Layout {
        let gsiBytes: Int64
        let superBytes: Int64
        let diskBytes: Int64
        let dataOffset: Int64
        let vbmetaSectors: Int64
    }

    /// A logical partition taken unchanged from the base's `super`.
    struct BasePartition {
        let name: Data                  // 36 bytes, as stored
        let attributes: UInt32
        /// Sector counts and sector offsets inside the base `super`.
        var extents: [(sectors: Int64, source: Int64)]
        /// Sector offsets chosen for the new `super`.
        var targets: [Int64] = []
    }

    /// Every partition in the base except `system`: the vendor fstab mounts
    /// them from `super`, so first-stage init fails without them.
    static func basePartitions(_ image: URL, superOffset: Int64) throws -> [BasePartition] {
        let metadataOffset = superOffset + reservedBytes + geometryBytes * 2
        guard let handle = try? FileHandle(forReadingFrom: image) else {
            throw SuperImageError.write("cannot read \(image.path)")
        }
        defer { try? handle.close() }
        guard let header = DiskImage.read(handle, at: metadataOffset, count: headerSize),
              DiskImage.uint32(header, 0) == 0x414C_5030 else {
            throw SuperImageError.write("the base super has no readable metadata")
        }
        func field(_ offset: Int) -> Int { Int(DiskImage.uint32(header, offset) ?? 0) }
        guard let tables = DiskImage.read(handle, at: metadataOffset + Int64(field(8)),
                                          count: field(44)),
              tables.count == field(44) else {
            throw SuperImageError.write("cannot read the base super tables")
        }

        var result: [BasePartition] = []
        for index in 0..<field(84) {
            let start = field(80) + index * field(88)
            guard start + 52 <= tables.count else {
                throw SuperImageError.write("the base partition table is truncated")
            }
            let entry = tables.subdata(in: start..<(start + 52))
            let name = entry.subdata(in: 0..<36)
            if cString(name) == "system" { continue }
            let first = Int(DiskImage.uint32(entry, 40) ?? 0)
            var extents: [(sectors: Int64, source: Int64)] = []
            for e in 0..<Int(DiskImage.uint32(entry, 44) ?? 0) {
                let offset = field(92) + (first + e) * field(100)
                guard offset + 24 <= tables.count else {
                    throw SuperImageError.write("the base extent table is truncated")
                }
                let extent = tables.subdata(in: offset..<(offset + 24))
                guard DiskImage.uint32(extent, 8) == 0,
                      let sectors = DiskImage.uint64(extent, 0),
                      let data = DiskImage.uint64(extent, 12) else {
                    throw SuperImageError.write("the base has a non-linear extent")
                }
                extents.append((Int64(sectors), Int64(data)))
            }
            result.append(BasePartition(name: name,
                                        attributes: DiskImage.uint32(entry, 36) ?? 1,
                                        extents: extents))
        }
        guard result.contains(where: { cString($0.name) == "vendor" }) else {
            throw SuperImageError.write("the base super has no vendor partition")
        }
        return result
    }

    // MARK: - Build

    static func build(gsi: URL,
                      baseSystemImage: URL,
                      output: URL,
                      progress: ((Double, String) -> Void)? = nil) throws -> Layout {
        let fm = FileManager.default
        let gsiBytes = (try? gsi.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard gsiBytes > 0, gsiBytes % sector == 0 else {
            throw SuperImageError.write("the GSI is not a whole number of 512-byte sectors")
        }
        guard let baseLayout = DiskImage.layout(baseSystemImage) else {
            throw SuperImageError.noBaseForTemplate
        }

        let geometryBytes2 = geometryBytes * 2
        let metadataArea = metadataMaxSize * metadataSlots * 2
        let dataOffset = roundUp(reservedBytes + geometryBytes2 + metadataArea, alignment)
        guard let baseSuper = baseLayout.superPartition else {
            throw SuperImageError.noBaseForTemplate
        }
        var extras = try basePartitions(baseSystemImage, superOffset: baseSuper.offset)
        // The base partitions go after the GSI, each on a 1 MiB boundary.
        var end = roundUp(dataOffset + gsiBytes, alignment)
        for i in extras.indices {
            for extent in extras[i].extents {
                extras[i].targets.append(end / sector)
                end = roundUp(end + extent.sectors * sector, alignment)
            }
        }
        let superBytes = end
        let vbmeta = baseLayout.partitions.first { $0.name == "vbmeta" }
        let vbmetaSectors = max(vbmeta?.byteCount ?? 0, 2048) / sector
        let superStartSector = 2048 + vbmetaSectors
        let totalSectors = superStartSector + superBytes / sector + 34

        try? fm.removeItem(at: output)
        guard fm.createFile(atPath: output.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: output) else {
            throw SuperImageError.write("cannot create \(output.path)")
        }
        defer { try? handle.close() }

        do {
            try handle.truncate(atOffset: UInt64(totalSectors * sector))
            let typeGUID = baseLayout.partitions.first { $0.name == "super" }?.typeGUID
                ?? defaultTypeGUID
            let gpt = makeGPT(totalSectors: totalSectors, vbmetaSectors: vbmetaSectors,
                              superSectors: superBytes / sector, typeGUID: typeGUID)
            try write(gpt.mbr, to: handle, at: 0)
            try write(gpt.header, to: handle, at: sector)
            try write(gpt.entries, to: handle, at: 2 * sector)
            try write(gpt.backupEntries, to: handle, at: (totalSectors - 33) * sector)
            try write(gpt.backupHeader, to: handle, at: (totalSectors - 1) * sector)

            // vbmeta comes from the plain base so Verified Boot keeps the
            // expectations the base was signed with.
            if let vbmeta {
                progress?(0.02, "Copying vbmeta…")
                try copy(baseSystemImage, handle: handle, from: vbmeta.offset,
                         to: superStartSector * sector, length: vbmetaSectors * sector)
            }

            let superOffset = superStartSector * sector
            progress?(0.04, "Writing super metadata…")
            try write(makeSuperArea(superBytes: superBytes, gsiBytes: gsiBytes,
                                    dataOffset: dataOffset, extras: extras),
                      to: handle, at: superOffset)

            progress?(0.06, "Copying vendor and the other base partitions…")
            for partition in extras {
                for (extent, target) in zip(partition.extents, partition.targets) {
                    try copy(baseSystemImage, handle: handle,
                             from: baseSuper.offset + extent.source * sector,
                             to: superOffset + target * sector,
                             length: extent.sectors * sector)
                }
            }

            progress?(0.08, "Copying the ColorOS system image…")
            try copyStreaming(gsi, handle: handle, at: superOffset + dataOffset,
                              length: gsiBytes) { copied in
                let fraction = 0.08 + 0.90 * (Double(copied) / Double(gsiBytes))
                progress?(fraction, "Copying the ColorOS system image…")
            }
            try handle.synchronize()
        } catch let error as SuperImageError {
            throw error
        } catch {
            throw SuperImageError.write(error.localizedDescription)
        }

        progress?(0.99, "Verifying the super image…")
        _ = try verify(output, gsiBytes: gsiBytes, gsi: gsi)
        progress?(1.0, "Super image ready.")
        return Layout(gsiBytes: gsiBytes, superBytes: superBytes,
                      diskBytes: totalSectors * sector, dataOffset: dataOffset,
                      vbmetaSectors: vbmetaSectors)
    }

    // MARK: - Verify

    /// Reads the result back: GPT, both geometry copies, the metadata header
    /// and table checksums, the logical partition table, and a byte comparison
    /// of the GSI at the start and the end of the extent.
    @discardableResult
    static func verify(_ url: URL, gsiBytes: Int64, gsi: URL? = nil) throws -> String {
        guard let layout = DiskImage.layout(url) else {
            throw SuperImageError.verification("no GPT")
        }
        guard let head = try? FileHandle(forReadingFrom: url),
              let mbr = try? head.read(upToCount: 512) else {
            throw SuperImageError.verification("cannot read the partition table")
        }
        try? head.close()
        guard mbr.count == 512, mbr[mbr.startIndex + 450] == 0xEE else {
            throw SuperImageError.verification(
                "the protective MBR does not mark the disk as GPT")
        }
        guard let superPartition = layout.superPartition else {
            throw SuperImageError.verification("no super partition in the GPT")
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw SuperImageError.verification("cannot read the image")
        }
        defer { try? handle.close() }

        for geometryOffset in [reservedBytes, reservedBytes + geometryBytes] {
            guard let geometry = DiskImage.read(handle, at: superPartition.offset + geometryOffset,
                                                count: Int(geometryBytes)),
                  geometry.prefix(4) == DiskImage.superGeometryMagic else {
                throw SuperImageError.verification("no liblp geometry at \(geometryOffset)")
            }
            let structSize = Int(DiskImage.uint32(geometry, 4) ?? 0)
            guard structSize >= 52, structSize <= geometry.count else {
                throw SuperImageError.verification("geometry struct size is \(structSize)")
            }
            let stored = geometry.subdata(in: 8..<40)
            var zeroed = geometry.subdata(in: 0..<structSize)
            zeroed.replaceSubrange(8..<40, with: Data(repeating: 0, count: 32))
            guard sha256(zeroed) == stored else {
                throw SuperImageError.verification("geometry checksum mismatch")
            }
        }

        let metadataOffset = superPartition.offset + reservedBytes + geometryBytes * 2
        guard let header = DiskImage.read(handle, at: metadataOffset, count: headerSize) else {
            throw SuperImageError.verification("cannot read the metadata header")
        }
        guard DiskImage.uint32(header, 0) == 0x414C_5030 else {
            throw SuperImageError.verification("metadata magic mismatch")
        }
        guard let headerSizeField = DiskImage.uint32(header, 8).map(Int.init),
              headerSizeField == headerSize else {
            throw SuperImageError.verification("metadata header size is not \(headerSize)")
        }
        var headerCheck = header
        headerCheck.replaceSubrange(12..<44, with: Data(repeating: 0, count: 32))
        guard sha256(headerCheck) == header.subdata(in: 12..<44) else {
            throw SuperImageError.verification("metadata header checksum mismatch")
        }
        guard let tablesSize = DiskImage.uint32(header, 44).map(Int.init),
              let tables = DiskImage.read(handle, at: metadataOffset + Int64(headerSize),
                                          count: tablesSize) else {
            throw SuperImageError.verification("cannot read the metadata tables")
        }
        guard sha256(tables) == header.subdata(in: 48..<80) else {
            throw SuperImageError.verification("metadata tables checksum mismatch")
        }

        func descriptor(_ offset: Int) -> (offset: Int, count: Int, size: Int) {
            let o = Int(DiskImage.uint32(header, offset) ?? 0)
            let c = Int(DiskImage.uint32(header, offset + 4) ?? 0)
            let s = Int(DiskImage.uint32(header, offset + 8) ?? 0)
            return (o, c, s)
        }
        let partitions = descriptor(80)
        let extents = descriptor(92)
        guard partitions.count > 0, extents.count > 0 else {
            throw SuperImageError.verification("the metadata holds no partitions")
        }

        var found = false
        var covered: Int64 = 0
        var dataStart: Int64?
        for index in 0..<partitions.count {
            let base = partitions.offset + index * partitions.size
            guard base + 52 <= tables.count else { break }
            let entry = tables.subdata(in: base..<(base + 52))
            guard cString(entry.subdata(in: 0..<36)) == "system" else { continue }
            found = true
            let firstExtent = Int(DiskImage.uint32(entry, 40) ?? 0)
            let extentCount = Int(DiskImage.uint32(entry, 44) ?? 0)
            for e in 0..<extentCount {
                let offset = extents.offset + (firstExtent + e) * extents.size
                guard offset + extents.size <= tables.count else { break }
                let extent = tables.subdata(in: offset..<(offset + extents.size))
                guard let sectors = DiskImage.uint64(extent, 0),
                      let targetType = DiskImage.uint32(extent, 8), targetType == 0,
                      DiskImage.uint32(extent, 20) == 0,
                      let targetData = DiskImage.uint64(extent, 12) else {
                    throw SuperImageError.verification("system has a non-linear extent")
                }
                if dataStart == nil { dataStart = Int64(targetData) * sector }
                if let gsi {
                    try compare(handle: handle,
                                at: superPartition.offset + Int64(targetData) * sector,
                                with: gsi, gsiOffset: covered, length: min(Int64(sectors) * sector, 1 << 20))
                    if Int64(sectors) * sector > (1 << 20) {
                        try compare(handle: handle,
                                    at: superPartition.offset + Int64(targetData) * sector
                                        + Int64(sectors) * sector - (1 << 20),
                                    with: gsi, gsiOffset: gsiBytes - (1 << 20),
                                    length: 1 << 20)
                    }
                }
                covered += Int64(sectors) * sector
            }
        }
        guard found else { throw SuperImageError.verification("no logical system partition") }
        guard covered == gsiBytes else {
            throw SuperImageError.verification(
                "system covers \(covered) bytes, the GSI has \(gsiBytes)")
        }
        return "super \(superPartition.byteCount) bytes, system \(covered) bytes at "
            + "\(dataStart ?? 0), \(partitions.count) partition(s)"
    }

    static func compare(handle: FileHandle, at offset: Int64, with gsi: URL,
                        gsiOffset: Int64, length: Int64) throws {
        guard let expected = try? FileHandle(forReadingFrom: gsi) else {
            throw SuperImageError.verification("cannot read the GSI")
        }
        defer { try? expected.close() }
        guard let mine = DiskImage.read(handle, at: offset, count: Int(length)),
              mine.count == Int(length) else {
            throw SuperImageError.verification("short read at \(offset)")
        }
        try? expected.seek(toOffset: UInt64(gsiOffset))
        let theirs = (try? expected.read(upToCount: Int(length))) ?? Data()
        guard mine == theirs else {
            throw SuperImageError.verification("the GSI bytes inside super differ")
        }
    }

    // MARK: - GPT

    static let defaultTypeGUID = Data([
        0xaf, 0x3d, 0xc6, 0x0f, 0x83, 0x84, 0x72, 0x47,
        0x8e, 0x79, 0x3d, 0x69, 0xd8, 0x47, 0x7d, 0xe4,
    ])

    static let diskGUID = Data([
        0x43, 0x31, 0x37, 0x56, 0x4d, 0x00, 0x4a, 0x8f,
        0x9a, 0x11, 0xc1, 0x7b, 0x6d, 0x33, 0x00, 0x01,
    ])

    struct GPT {
        let mbr: Data
        let header: Data
        let entries: Data
        let backupHeader: Data
        let backupEntries: Data
    }

    static func makeGPT(totalSectors: Int64, vbmetaSectors: Int64, superSectors: Int64,
                        typeGUID: Data) -> GPT {
        // A protective MBR, not a DOS one: one entry of type 0xEE covering the
        // disk. Linux picks the DOS parser when that type is anything else and
        // then exposes a single partition, so Android never sees `super`.
        var mbr = Data(repeating: 0, count: 512)
        mbr.replaceSubrange(446..<454, with: [0x00, 0x00, 0x02, 0x00, 0xEE, 0xFF, 0xFF, 0xFF])
        put32(&mbr, 454, 1)
        put32(&mbr, 458, UInt32(min(totalSectors - 1, 0xFFFF_FFFF)))
        mbr[510] = 0x55; mbr[511] = 0xaa

        var entries = Data(repeating: 0, count: 128 * 128)
        putEntry(&entries, index: 0, typeGUID: typeGUID, name: "vbmeta",
                 first: 2048, last: 2048 + vbmetaSectors - 1)
        putEntry(&entries, index: 1, typeGUID: typeGUID, name: "super",
                 first: 2048 + vbmetaSectors, last: 2048 + vbmetaSectors + superSectors - 1)

        let entriesCRC = crc32(entries)
        return GPT(
            mbr: mbr,
            header: makeHeader(current: 1, backup: totalSectors - 1,
                               firstUsable: 34, lastUsable: totalSectors - 34,
                               entriesLBA: 2, entriesCRC: entriesCRC),
            entries: entries,
            backupHeader: makeHeader(current: totalSectors - 1, backup: 1,
                                     firstUsable: 34, lastUsable: totalSectors - 34,
                                     entriesLBA: totalSectors - 33, entriesCRC: entriesCRC),
            backupEntries: entries)
    }

    static func makeHeader(current: Int64, backup: Int64, firstUsable: Int64,
                           lastUsable: Int64, entriesLBA: Int64, entriesCRC: UInt32) -> Data {
        var header = Data(repeating: 0, count: 512)
        header.replaceSubrange(0..<8, with: Data("EFI PART".utf8))
        put32(&header, 8, 0x0001_0000)
        put32(&header, 12, 92)
        put64(&header, 24, UInt64(current))
        put64(&header, 32, UInt64(backup))
        put64(&header, 40, UInt64(firstUsable))
        put64(&header, 48, UInt64(lastUsable))
        header.replaceSubrange(56..<72, with: diskGUID)
        put64(&header, 72, UInt64(entriesLBA))
        put32(&header, 80, 128)
        put32(&header, 84, 128)
        put32(&header, 88, entriesCRC)
        put32(&header, 16, crc32(header.subdata(in: 0..<92)))
        return header
    }

    static func putEntry(_ entries: inout Data, index: Int, typeGUID: Data, name: String,
                         first: Int64, last: Int64) {
        let base = index * 128
        entries.replaceSubrange(base..<(base + 16), with: typeGUID)
        var unique = diskGUID
        unique[15] = UInt8(index & 0xff)
        unique[14] = 0xa0
        entries.replaceSubrange((base + 16)..<(base + 32), with: unique)
        put64(&entries, base + 32, UInt64(first))
        put64(&entries, base + 40, UInt64(last))
        var units: [UInt8] = []
        for unit in name.utf16 { units.append(UInt8(unit & 0xff)); units.append(UInt8(unit >> 8)) }
        entries.replaceSubrange((base + 56)..<(base + 56 + units.count), with: units)
    }

    // MARK: - liblp metadata

    /// The beginning of the super partition: reserved bytes, both geometry
    /// copies, the two metadata slots with their backups, and padding up to
    /// the first logical sector.
    static func makeSuperArea(superBytes: Int64, gsiBytes: Int64, dataOffset: Int64,
                              extras: [BasePartition]) -> Data {
        var area = Data(repeating: 0, count: Int(reservedBytes))
        let geometry = makeGeometry()
        area.append(geometry)
        area.append(geometry)
        let metadata = makeMetadata(superBytes: superBytes, gsiBytes: gsiBytes,
                                    dataOffset: dataOffset, extras: extras)
        var slot = metadata
        if slot.count < Int(metadataMaxSize) {
            slot.append(Data(repeating: 0, count: Int(metadataMaxSize) - slot.count))
        }
        // Slot 0 and slot 1, each followed by its backup.
        area.append(slot)
        area.append(slot)
        area.append(slot)
        area.append(slot)
        if area.count < Int(dataOffset) {
            area.append(Data(repeating: 0, count: Int(dataOffset) - area.count))
        }
        return area
    }

    static func makeGeometry() -> Data {
        var geometry = Data(repeating: 0, count: Int(geometryBytes))
        geometry.replaceSubrange(0..<4, with: DiskImage.superGeometryMagic)
        put32(&geometry, 4, 52)
        put32(&geometry, 40, UInt32(metadataMaxSize))
        put32(&geometry, 44, UInt32(metadataSlots))
        put32(&geometry, 48, 4096)
        var zeroed = geometry.subdata(in: 0..<52)
        zeroed.replaceSubrange(8..<40, with: Data(repeating: 0, count: 32))
        geometry.replaceSubrange(8..<40, with: sha256(zeroed))
        return geometry
    }

    static func makeMetadata(superBytes: Int64, gsiBytes: Int64, dataOffset: Int64,
                             extras: [BasePartition]) -> Data {
        let partitionEntry = 52
        let extentEntry = 24
        let groupEntry = 48
        let deviceEntry = 64
        var tables = Data()

        var partition = Data(repeating: 0, count: partitionEntry)
        partition.replaceSubrange(0..<6, with: Data("system".utf8))
        put32(&partition, 36, 0x1)          // readonly
        put32(&partition, 40, 0)            // first extent
        put32(&partition, 44, 1)            // one extent
        put32(&partition, 48, 1)            // group 1, as the API 37 image does
        tables.append(partition)

        var extentIndex = 1                 // 0 belongs to system
        for extra in extras {
            var entry = Data(repeating: 0, count: partitionEntry)
            entry.replaceSubrange(0..<36, with: extra.name)
            put32(&entry, 36, extra.attributes)
            put32(&entry, 40, UInt32(extentIndex))
            put32(&entry, 44, UInt32(extra.extents.count))
            put32(&entry, 48, 1)
            tables.append(entry)
            extentIndex += extra.extents.count
        }

        let extentsOffset = tables.count
        var extent = Data(repeating: 0, count: extentEntry)
        put64(&extent, 0, UInt64(gsiBytes / sector))
        put32(&extent, 8, 0)                        // LP_TARGET_TYPE_LINEAR
        put64(&extent, 12, UInt64(dataOffset / sector))
        put32(&extent, 20, 0)                       // index of the only block device
        tables.append(extent)

        var groupBytes = gsiBytes
        for extra in extras {
            for (source, target) in zip(extra.extents, extra.targets) {
                var more = Data(repeating: 0, count: extentEntry)
                put64(&more, 0, UInt64(source.sectors))
                put64(&more, 12, UInt64(target))
                tables.append(more)         // linear, block device 0
                groupBytes += source.sectors * sector
            }
        }

        let groupsOffset = tables.count
        var defaultGroup = Data(repeating: 0, count: groupEntry)
        defaultGroup.replaceSubrange(0..<7, with: Data("default".utf8))
        tables.append(defaultGroup)

        var emulatorGroup = Data(repeating: 0, count: groupEntry)
        let groupName = "emulator_dynamic_partitions"
        emulatorGroup.replaceSubrange(0..<groupName.utf8.count, with: Data(groupName.utf8))
        put64(&emulatorGroup, 40, UInt64(groupBytes))
        tables.append(emulatorGroup)

        let devicesOffset = tables.count
        var device = Data(repeating: 0, count: deviceEntry)
        put64(&device, 0, UInt64(dataOffset / sector))   // first logical sector
        put32(&device, 8, UInt32(alignment))
        put32(&device, 12, 0)
        put64(&device, 16, UInt64(superBytes))
        device.replaceSubrange(24..<29, with: Data("super".utf8))
        tables.append(device)

        var header = Data(repeating: 0, count: headerSize)
        put32(&header, 0, 0x414C_5030)
        put16(&header, 4, 10)
        put16(&header, 6, 0)
        put32(&header, 8, UInt32(headerSize))
        put32(&header, 44, UInt32(tables.count))
        put32(&header, 80, 0); put32(&header, 84, UInt32(1 + extras.count)); put32(&header, 88, UInt32(partitionEntry))
        put32(&header, 92, UInt32(extentsOffset)); put32(&header, 96, UInt32(extentIndex))
        put32(&header, 100, UInt32(extentEntry))
        put32(&header, 104, UInt32(groupsOffset)); put32(&header, 108, 2)
        put32(&header, 112, UInt32(groupEntry))
        put32(&header, 116, UInt32(devicesOffset)); put32(&header, 120, 1)
        put32(&header, 124, UInt32(deviceEntry))
        header.replaceSubrange(48..<80, with: sha256(tables))
        var zeroed = header
        zeroed.replaceSubrange(12..<44, with: Data(repeating: 0, count: 32))
        header.replaceSubrange(12..<44, with: sha256(zeroed))
        return header + tables
    }

    // MARK: - IO helpers

    static func roundUp(_ value: Int64, _ to: Int64) -> Int64 {
        ((value + to - 1) / to) * to
    }

    static func write(_ data: Data, to handle: FileHandle, at offset: Int64) throws {
        try handle.seek(toOffset: UInt64(offset))
        try handle.write(contentsOf: data)
    }

    static func copy(_ source: URL, handle: FileHandle, from offset: Int64,
                     to destination: Int64, length: Int64) throws {
        guard let input = try? FileHandle(forReadingFrom: source) else {
            throw SuperImageError.write("cannot read \(source.path)")
        }
        defer { try? input.close() }
        try input.seek(toOffset: UInt64(offset))
        try handle.seek(toOffset: UInt64(destination))
        var remaining = length
        while remaining > 0 {
            let want = Int(min(remaining, 4 << 20))
            guard let chunk = try input.read(upToCount: want), !chunk.isEmpty else { break }
            try handle.write(contentsOf: chunk)
            remaining -= Int64(chunk.count)
        }
    }

    static func copyStreaming(_ source: URL, handle: FileHandle, at destination: Int64,
                              length: Int64, progress: (Int64) -> Void) throws {
        guard let input = try? FileHandle(forReadingFrom: source) else {
            throw SuperImageError.write("cannot read \(source.path)")
        }
        defer { try? input.close() }
        try handle.seek(toOffset: UInt64(destination))
        var copied: Int64 = 0
        while copied < length {
            let want = Int(min(length - copied, 8 << 20))
            guard let chunk = try input.read(upToCount: want), !chunk.isEmpty else { break }
            try handle.write(contentsOf: chunk)
            copied += Int64(chunk.count)
            progress(copied)
        }
        guard copied == length else {
            throw SuperImageError.write("the GSI ended after \(copied) of \(length) bytes")
        }
    }

    static func sha256(_ data: Data) -> Data {
        #if canImport(CryptoKit)
        return Data(CryptoKit.SHA256.hash(data: data))
        #else
        var hasher = SHA256()
        hasher.update(data)
        let hex = hasher.finalize()
        var bytes = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        return bytes
        #endif
    }

    static func put16(_ data: inout Data, _ offset: Int, _ value: UInt16) {
        data[offset] = UInt8(value & 0xff)
        data[offset + 1] = UInt8(value >> 8)
    }

    static func put32(_ data: inout Data, _ offset: Int, _ value: UInt32) {
        for i in 0..<4 { data[offset + i] = UInt8((value >> (8 * UInt32(i))) & 0xff) }
    }

    static func put64(_ data: inout Data, _ offset: Int, _ value: UInt64) {
        for i in 0..<8 { data[offset + i] = UInt8((value >> (8 * UInt64(i))) & 0xff) }
    }

    static func cString(_ data: Data) -> String {
        String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ (0xedb8_8320 & (0 &- (crc & 1)))
            }
        }
        return ~crc
    }
}
