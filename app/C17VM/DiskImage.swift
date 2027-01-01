import Foundation

/// Minimal GPT reader. The Android 17 emulator images are disk images whose
/// partitions carry names ("super", "vendor", "metadata", "vbmeta"), which is
/// how the files are told apart without trusting their file names.
struct DiskImageLayout {
    struct Partition {
        let name: String
        let typeGUID: Data
        let firstLBA: UInt64
        let lastLBA: UInt64
        var offset: Int64 { Int64(firstLBA) * 512 }
        var byteCount: Int64 { Int64(lastLBA - firstLBA + 1) * 512 }
    }

    let partitions: [Partition]
    /// The partition called "super", the one holding the logical partitions.
    var superPartition: Partition? { partitions.first { $0.name == "super" } }
    var partitionNames: [String] { partitions.map(\.name) }
    var hasSuperLayout: Bool { superPartition != nil }
}

enum DiskImage {
    static let sectorSize: Int64 = 512
    /// AOSP liblp writes a geometry header at 4096 bytes into a `super`
    /// partition; the magic spells "gDla" in little endian.
    static let superGeometryMagic = Data([0x67, 0x44, 0x6c, 0x61])

    static func layout(_ url: URL) -> DiskImageLayout? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let header = read(handle, at: 512, count: 92), header.prefix(8) == Data("EFI PART".utf8),
              let entriesLBA = uint64(header, 72),
              let count = uint32(header, 80),
              let entrySize = uint32(header, 84),
              entrySize >= 128, entrySize <= 4096, count <= 256 else { return nil }

        guard let table = read(handle, at: Int64(entriesLBA) * sectorSize,
                               count: Int(count) * Int(entrySize)) else { return nil }

        var partitions: [DiskImageLayout.Partition] = []
        for index in 0..<Int(count) {
            let base = index * Int(entrySize)
            guard base + Int(entrySize) <= table.count else { break }
            let entry = table.subdata(in: base..<(base + Int(entrySize)))
            let typeGUID = entry.prefix(16)
            guard typeGUID.contains(where: { $0 != 0 }) else { continue }
            guard let first = uint64(entry, 32), let last = uint64(entry, 40) else { continue }
            let name = partitionName(entry)
            partitions.append(.init(name: name, typeGUID: typeGUID, firstLBA: first, lastLBA: last))
        }
        return partitions.isEmpty ? nil : DiskImageLayout(partitions: partitions)
    }

    /// True when the disk image's `super` partition carries liblp geometry.
    static func hasSuperLayout(_ url: URL) -> Bool {
        guard let layout = layout(url), let superPartition = layout.superPartition,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return read(handle, at: superPartition.offset + 4096, count: 4) == superGeometryMagic
    }

    /// Partition names parsed from the first 8 KiB of a disk image, which is
    /// all a ZIP member peek gives us.
    static func partitionNames(fromHead head: Data) -> [String] {
        guard head.count > 1024 else { return [] }
        var names: [String] = []
        var index = 1024
        while index + 128 <= head.count, index < 1024 + 128 * 16 {
            let entry = head.subdata(in: index..<(index + 128))
            if entry.prefix(16).contains(where: { $0 != 0 }) {
                let name = partitionName(entry)
                if !name.isEmpty { names.append(name) }
            }
            index += 128
        }
        return names
    }

    static func partitionName(_ entry: Data) -> String {
        guard entry.count >= 128 else { return "" }
        let raw = entry.subdata(in: 56..<128)
        var units: [UInt16] = []
        var index = 0
        while index + 1 < raw.count {
            let unit = UInt16(raw[index]) | (UInt16(raw[index + 1]) << 8)
            if unit == 0 { break }
            units.append(unit)
            index += 2
        }
        return String(decoding: units, as: UTF16.self)
    }

    static func read(_ handle: FileHandle, at offset: Int64, count: Int) -> Data? {
        guard offset >= 0 else { return nil }
        do {
            try handle.seek(toOffset: UInt64(offset))
            return try handle.read(upToCount: count)
        } catch {
            return nil
        }
    }

    static func uint32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        return data.subdata(in: offset..<(offset + 4)).withUnsafeBytes {
            UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))
        }
    }

    static func uint64(_ data: Data, _ offset: Int) -> UInt64? {
        guard offset + 8 <= data.count else { return nil }
        return data.subdata(in: offset..<(offset + 8)).withUnsafeBytes {
            UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self))
        }
    }
}
