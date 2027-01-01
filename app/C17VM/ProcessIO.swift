import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Bounded reads from a child process's pipe.
///
/// `FileHandle.availableData` has no timeout of its own, so a `while Date() <
/// deadline` loop around it only checks the clock after a read returns. When a
/// child forks a helper that inherits the write end (adb starts its server that
/// way) the pipe never reaches EOF and the caller waits forever. Every such
/// read here runs on its own thread and is abandoned at the deadline.
enum ProcessIO {
    final class Buffer {
        private let lock = NSLock()
        private var storage = Data()
        private let limit: Int

        init(limit: Int = Int.max) { self.limit = limit }

        func append(_ chunk: Data) {
            lock.lock()
            if storage.count < limit { storage.append(chunk) }
            lock.unlock()
        }

        var value: Data {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    /// Reads until EOF, `limit` bytes or the deadline, whichever comes first.
    @discardableResult
    static func read(_ handle: FileHandle, limit: Int = Int.max,
                     timeout: TimeInterval) -> Data {
        let buffer = Buffer(limit: limit)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                if buffer.value.count >= limit { break }
            }
            finished.signal()
        }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            try? handle.close()
        }
        return buffer.value
    }

    /// Terminates a child, escalating to SIGKILL, and reaps it.
    static func terminate(_ process: Process, grace: TimeInterval = 5) {
        guard process.isRunning else {
            process.waitUntilExit()
            return
        }
        process.terminate()
        let deadline = Date().addingTimeInterval(grace)
        while process.isRunning && Date() < deadline {
            usleep(100_000)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        process.waitUntilExit()
    }
}
