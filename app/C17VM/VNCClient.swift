import Foundation
import CoreGraphics
import AppKit
import Darwin

/// Minimal RFB (VNC) 3.8 client: Raw + DesktopSize encodings, 16/32 bpp
/// true-colour. Enough to display QEMU's framebuffer and inject input.
final class VNCClient {
    private let readQueue = DispatchQueue(label: "c17vm.vnc.read")
    private let writeQueue = DispatchQueue(label: "c17vm.vnc.write")

    private var sock: Int32 = -1
    private var running = false
    private var width = 0
    private var height = 0
    private var fb = [UInt8]()
    private var bytesPerPixel = 4
    private var bigEndian = false
    private var redMax: UInt32 = 255
    private var greenMax: UInt32 = 255
    private var blueMax: UInt32 = 255
    private var redShift: UInt32 = 16
    private var greenShift: UInt32 = 8
    private var blueShift: UInt32 = 0

    var onFrame: ((CGImage) -> Void)?
    var onConnectionChange: ((Bool) -> Void)?

    var framebufferSize: (Int, Int) { (width, height) }

    // MARK: - Public API

    func connect(port: Int) {
        running = true
        readQueue.async { [weak self] in self?.run(port: port) }
    }

    func disconnect() {
        running = false
        if sock >= 0 {
            shutdown(sock, SHUT_RDWR)
            close(sock)
            sock = -1
        }
        onConnectionChange?(false)
    }

    func sendPointer(x: Int, y: Int, buttons: UInt8) {
        writeQueue.async { [weak self] in
            guard let self, self.sock >= 0 else { return }
            var msg = [UInt8](repeating: 0, count: 6)
            msg[0] = 5
            msg[1] = buttons
            msg[2] = UInt8((x >> 8) & 0xff); msg[3] = UInt8(x & 0xff)
            msg[4] = UInt8((y >> 8) & 0xff); msg[5] = UInt8(y & 0xff)
            self.rawSend(msg)
        }
    }

    func sendKey(keysym: UInt32, down: Bool) {
        writeQueue.async { [weak self] in
            guard let self, self.sock >= 0 else { return }
            var msg = [UInt8](repeating: 0, count: 8)
            msg[0] = 4
            msg[1] = down ? 1 : 0
            msg[4] = UInt8((keysym >> 24) & 0xff)
            msg[5] = UInt8((keysym >> 16) & 0xff)
            msg[6] = UInt8((keysym >> 8) & 0xff)
            msg[7] = UInt8(keysym & 0xff)
            self.rawSend(msg)
        }
    }

    // MARK: - Connection

    private func run(port: Int) {
        guard let fd = connectWithRetry(port: port) else {
            onConnectionChange?(false)
            return
        }
        sock = fd
        onConnectionChange?(true)
        defer {
            if sock >= 0 { close(sock); sock = -1 }
            onConnectionChange?(false)
        }
        do {
            try handshake()
            requestUpdate(incremental: false)
            try loop()
        } catch {
            // Connection ended; surface as disconnected.
        }
    }

    private func connectWithRetry(port: Int) -> Int32? {
        for _ in 0..<120 {
            if !running { return nil }
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(port).bigEndian
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if ok == 0 { return fd }
            close(fd)
            usleep(100_000)
        }
        return nil
    }

    private func handshake() throws {
        guard let version = readExact(12),
              String(data: version, encoding: .ascii)?.hasPrefix("RFB ") == true else {
            throw VNCError.protocolError
        }
        rawSend(Array("RFB 003.008\n".utf8))

        guard let countByte = readExact(1) else { throw VNCError.protocolError }
        let count = Int(countByte[0])
        if count == 0 {
            _ = readExact(4)
            throw VNCError.authFailed
        }
        guard let types = readExact(count) else { throw VNCError.protocolError }
        guard types.contains(1) else { throw VNCError.authFailed }
        rawSend([1])

        guard let result = readExact(4), be32(result, 0) == 0 else {
            throw VNCError.authFailed
        }

        rawSend([1]) // ClientInit, shared

        guard let initHdr = readExact(24) else { throw VNCError.protocolError }
        width = Int(be16(initHdr, 0))
        height = Int(be16(initHdr, 2))
        parsePixelFormat(initHdr.subdata(in: 4..<20))
        let nameLen = Int(be32(initHdr, 20))
        _ = readExact(nameLen)

        fb = [UInt8](repeating: 0, count: max(1, width * height * 4))

        // SetEncodings: Raw (0) and DesktopSize (-223).
        var enc: [UInt8] = [2, 0, 0, 2]
        enc += [0, 0, 0, 0]
        enc += [0xff, 0xff, 0xff, 0x21]
        rawSend(enc)
    }

    private func parsePixelFormat(_ data: Data) {
        guard data.count >= 16 else { return }
        bytesPerPixel = Int(data[0]) / 8
        bigEndian = data[2] != 0
        redMax = UInt32(be16(data, 4))
        greenMax = UInt32(be16(data, 6))
        blueMax = UInt32(be16(data, 8))
        redShift = UInt32(data[10])
        greenShift = UInt32(data[11])
        blueShift = UInt32(data[12])
    }

    private func requestUpdate(incremental: Bool) {
        var msg = [UInt8](repeating: 0, count: 10)
        msg[0] = 3
        msg[1] = incremental ? 1 : 0
        // x=0, y=0 at bytes 2..5; width at 6..7; height at 8..9.
        msg[6] = UInt8((width >> 8) & 0xff); msg[7] = UInt8(width & 0xff)
        msg[8] = UInt8((height >> 8) & 0xff); msg[9] = UInt8(height & 0xff)
        rawSend(msg)
    }

    private func loop() throws {
        while running {
            guard let typeByte = readExact(1) else { throw VNCError.protocolError }
            switch typeByte[0] {
            case 0:
                guard let pad = readExact(1), let nData = readExact(2) else { throw VNCError.protocolError }
                _ = pad
                let rectCount = Int(be16(nData, 0))
                for _ in 0..<rectCount {
                    guard let hdr = readExact(12) else { throw VNCError.protocolError }
                    let x = Int(be16(hdr, 0)), y = Int(be16(hdr, 2))
                    let w = Int(be16(hdr, 4)), h = Int(be16(hdr, 6))
                    let encoding = Int32(bitPattern: be32(hdr, 8))
                    if encoding == 0 {
                        guard let pixels = readExact(w * h * bytesPerPixel) else {
                            throw VNCError.protocolError
                        }
                        blit(x: x, y: y, w: w, h: h, pixels: pixels)
                    } else if encoding == -223 {
                        resize(w: w, h: h)
                    }
                }
                emitFrame()
                requestUpdate(incremental: true)
            case 1:
                guard let hdr = readExact(5) else { throw VNCError.protocolError }
                let colors = Int(be16(hdr, 3))
                _ = readExact(colors * 6)
            case 2:
                continue
            case 3:
                guard let hdr = readExact(7) else { throw VNCError.protocolError }
                _ = readExact(Int(be32(hdr, 3)))
            default:
                throw VNCError.protocolError
            }
        }
    }

    // MARK: - Framebuffer

    private func resize(w: Int, h: Int) {
        guard w > 0, h > 0 else { return }
        width = w; height = h
        fb = [UInt8](repeating: 0, count: w * h * 4)
    }

    private func blit(x: Int, y: Int, w: Int, h: Int, pixels: Data) {
        guard width > 0, height > 0 else { return }
        let bpp = bytesPerPixel
        pixels.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for row in 0..<h {
                let dy = y + row
                if dy < 0 || dy >= height { continue }
                for col in 0..<w {
                    let dx = x + col
                    if dx < 0 || dx >= width { continue }
                    let src = (row * w + col) * bpp
                    var value: UInt32 = 0
                    if bpp == 4 {
                        value = bigEndian ? be32raw(base, src) : le32raw(base, src)
                    } else if bpp == 2 {
                        value = bigEndian
                            ? (UInt32(base[src]) << 8 | UInt32(base[src + 1]))
                            : (UInt32(base[src + 1]) << 8 | UInt32(base[src]))
                    } else {
                        value = UInt32(base[src])
                    }
                    let r = scale((value >> redShift) & redMax, redMax)
                    let g = scale((value >> greenShift) & greenMax, greenMax)
                    let b = scale((value >> blueShift) & blueMax, blueMax)
                    let dst = (dy * width + dx) * 4
                    fb[dst] = r; fb[dst + 1] = g; fb[dst + 2] = b; fb[dst + 3] = 255
                }
            }
        }
    }

    private func emitFrame() {
        guard width > 0, height > 0, fb.count >= width * height * 4 else { return }
        let provider = CGDataProvider(data: Data(fb) as CFData)
        let image = provider.flatMap {
            CGImage(width: width, height: height, bitsPerComponent: 8,
                    bitsPerPixel: 32, bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider: $0, decode: nil, shouldInterpolate: false,
                    intent: .defaultIntent)
        }
        if let image { onFrame?(image) }
    }

    // MARK: - I/O

    private func rawSend(_ bytes: [UInt8]) {
        guard sock >= 0 else { return }
        var offset = 0
        while offset < bytes.count {
            let n = bytes.withUnsafeBytes {
                Darwin.send(sock, $0.baseAddress!.advanced(by: offset), bytes.count - offset, 0)
            }
            if n <= 0 { return }
            offset += n
        }
    }

    private func readExact(_ n: Int) -> Data? {
        guard n >= 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: n)
        var got = 0
        while got < n {
            let r = recv(sock, &buffer[got], n - got, 0)
            if r <= 0 { return nil }
            got += r
        }
        return Data(buffer)
    }

    // MARK: - Byte helpers

    private func be16(_ d: Data, _ o: Int) -> UInt16 {
        (UInt16(d[o]) << 8) | UInt16(d[o + 1])
    }
    private func be32(_ d: Data, _ o: Int) -> UInt32 {
        (UInt32(d[o]) << 24) | (UInt32(d[o + 1]) << 16) | (UInt32(d[o + 2]) << 8) | UInt32(d[o + 3])
    }
    private func be32raw(_ p: UnsafePointer<UInt8>, _ o: Int) -> UInt32 {
        (UInt32(p[o]) << 24) | (UInt32(p[o + 1]) << 16) | (UInt32(p[o + 2]) << 8) | UInt32(p[o + 3])
    }
    private func le32raw(_ p: UnsafePointer<UInt8>, _ o: Int) -> UInt32 {
        UInt32(p[o]) | (UInt32(p[o + 1]) << 8) | (UInt32(p[o + 2]) << 16) | (UInt32(p[o + 3]) << 24)
    }
    private func scale(_ v: UInt32, _ max: UInt32) -> UInt8 {
        guard max > 0 else { return 0 }
        return UInt8(min(255, (v * 255) / max))
    }
}

enum VNCError: Error {
    case protocolError
    case authFailed
}

// MARK: - macOS key codes → X11 keysyms

enum KeyMap {
    static func keysym(for event: NSEvent) -> UInt32? {
        if let mapped = table[event.keyCode] { return mapped }
        guard let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first else { return nil }
        return scalar.value
    }

    private static let table: [UInt16: UInt32] = [
        0x00: 0x61, 0x01: 0x73, 0x02: 0x64, 0x03: 0x66, 0x04: 0x68, 0x05: 0x67,
        0x06: 0x7a, 0x07: 0x78, 0x08: 0x63, 0x09: 0x76, 0x0b: 0x62, 0x0c: 0x71,
        0x0d: 0x77, 0x0e: 0x65, 0x0f: 0x72, 0x10: 0x79, 0x11: 0x74,
        0x12: 0x31, 0x13: 0x32, 0x14: 0x33, 0x15: 0x34, 0x17: 0x35,
        0x16: 0x36, 0x1a: 0x37, 0x1c: 0x38, 0x19: 0x39, 0x1d: 0x30,
        0x1b: 0x2d, 0x18: 0x3d, 0x21: 0x5b, 0x1e: 0x5d, 0x2a: 0x5c,
        0x29: 0x3b, 0x27: 0x27, 0x2b: 0x2c, 0x2f: 0x2e, 0x2c: 0x2f,
        0x32: 0x60,
        0x1f: 0x6f, 0x20: 0x75, 0x22: 0x69, 0x23: 0x70, 0x25: 0x6c,
        0x26: 0x6a, 0x28: 0x6b, 0x2d: 0x6e, 0x2e: 0x6d,
        0x31: 0x20, 0x24: 0xff0d, 0x30: 0xff09, 0x33: 0xff08, 0x35: 0xff1b,
        0x7b: 0xff51, 0x7c: 0xff53, 0x7d: 0xff54, 0x7e: 0xff52,
        0x73: 0xff50, 0x77: 0xff57, 0x74: 0xff55, 0x79: 0xff56, 0x75: 0xffff,
        0x36: 0xffeb, 0x37: 0xffeb, 0x38: 0xffe1, 0x3c: 0xffe2,
        0x3b: 0xffe3, 0x3e: 0xffe3, 0x3a: 0xffe9, 0x3d: 0xffe9, 0x39: 0xffe5,
    ]
}
