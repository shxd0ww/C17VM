import Foundation

/// Minimal ZIP central-directory reader. It only needs entry names and
/// uncompressed sizes so setup can check free disk space before extracting,
/// including ZIP64 archives (the ColorOS GSI expands past 4 GiB).
struct ZipEntry {
    let name: String
    let uncompressedSize: UInt64
}

enum ZipInfo {
    struct Archive {
        let entries: [ZipEntry]
        var uncompressedBytes: UInt64 { entries.reduce(0) { $0 + $1.uncompressedSize } }
    }

    static func read(_ url: URL) throws -> Archive {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        let tailLength = min(UInt64(65_557), size)
        try handle.seek(toOffset: size - tailLength)
        let tail = try handle.read(upToCount: Int(tailLength)) ?? Data()

        guard let eocdRange = tail.range(of: Data([0x50, 0x4b, 0x05, 0x06]),
                                         options: .backwards) else {
            throw SetupError.invalidArchive(url.lastPathComponent)
        }
        let eocdOffset = eocdRange.lowerBound
        let eocd = tail.subdata(in: eocdOffset..<min(eocdOffset + 22, tail.count))
        guard eocd.count >= 22 else { throw SetupError.invalidArchive(url.lastPathComponent) }

        var entryCount = UInt64(eocd.u32(10))
        var directoryOffset = UInt64(eocd.u32(16))
        var directorySize = UInt64(eocd.u32(12))

        // ZIP64 end-of-central-directory locator.
        if entryCount == 0xFFFF || directoryOffset == 0xFFFF_FFFF || directorySize == 0xFFFF_FFFF {
            if let locatorRange = tail.range(of: Data([0x50, 0x4b, 0x06, 0x07]), options: .backwards) {
                let locator = tail.subdata(in: locatorRange.lowerBound..<min(locatorRange.lowerBound + 20, tail.count))
                if locator.count >= 20 {
                    let zip64Offset = locator.u64(8)
                    try handle.seek(toOffset: zip64Offset)
                    let record = try handle.read(upToCount: 56) ?? Data()
                    if record.count >= 56 {
                        entryCount = record.u64(32)
                        directorySize = record.u64(40)
                        directoryOffset = record.u64(48)
                    }
                }
            }
        }

        try handle.seek(toOffset: directoryOffset)
        let directory = try handle.read(upToCount: Int(directorySize)) ?? Data()
        var entries: [ZipEntry] = []
        var offset = 0
        while offset + 46 <= directory.count, directory.u32(offset) == 0x0201_4b50 {
            let compressed = UInt64(directory.u32(offset + 20))
            var uncompressed = UInt64(directory.u32(offset + 24))
            let nameLength = Int(directory.u16(offset + 28))
            let extraLength = Int(directory.u16(offset + 30))
            let commentLength = Int(directory.u16(offset + 32))
            let nameStart = offset + 46
            guard nameStart + nameLength <= directory.count else { break }
            let nameData = directory.subdata(in: nameStart..<(nameStart + nameLength))
            let name = String(data: nameData, encoding: .utf8) ?? ""
            let extraStart = nameStart + nameLength
            let extraEnd = min(extraStart + extraLength, directory.count)
            let extra = directory.subdata(in: extraStart..<extraEnd)

            if uncompressed == 0xFFFF_FFFF || compressed == 0xFFFF_FFFF {
                var cursor = 0
                while cursor + 4 <= extra.count {
                    let id = extra.u16(cursor)
                    let length = Int(extra.u16(cursor + 2))
                    let body = cursor + 4
                    if id == 0x0001, body + length <= extra.count {
                        var field = body
                        if uncompressed == 0xFFFF_FFFF, field + 8 <= body + length {
                            uncompressed = extra.u64(field); field += 8
                        }
                    }
                    cursor = body + length
                }
            }
            entries.append(ZipEntry(name: name, uncompressedSize: uncompressed))
            offset = nameStart + nameLength + extraLength + commentLength
        }
        return Archive(entries: entries)
    }
}

private extension Data {
    func u16(_ offset: Int) -> UInt16 {
        guard offset + 2 <= count else { return 0 }
        return UInt16(self[startIndex + offset]) | (UInt16(self[startIndex + offset + 1]) << 8)
    }

    func u32(_ offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        return UInt32(self[startIndex + offset])
            | (UInt32(self[startIndex + offset + 1]) << 8)
            | (UInt32(self[startIndex + offset + 2]) << 16)
            | (UInt32(self[startIndex + offset + 3]) << 24)
    }

    func u64(_ offset: Int) -> UInt64 {
        UInt64(u32(offset)) | (UInt64(u32(offset + 4)) << 32)
    }
}
