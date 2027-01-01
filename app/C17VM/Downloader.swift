import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct DownloadProgress {
    let received: Int64
    let total: Int64
    let bytesPerSecond: Double
}

/// A resumable HTTP download. Bytes are appended to `<destination>.part`, and a
/// sidecar stores the validator (ETag / Last-Modified) so a later resume can
/// send `If-Range` and refuse to splice a changed remote file.
final class ResumableDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Outcome {
        case completed
        case paused
    }

    private struct Sidecar: Codable {
        var url: String
        var etag: String?
        var lastModified: String?
        var totalBytes: Int64?
    }

    private var continuation: CheckedContinuation<Outcome, Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var handle: FileHandle?
    private var received: Int64 = 0
    private var total: Int64 = 0
    private var lastSample = Date()
    private var lastSampleBytes: Int64 = 0
    private var speed: Double = 0
    private var progress: ((DownloadProgress) -> Void)?
    private var destination: URL!
    private var partURL: URL!
    private var sidecarURL: URL!
    private var paused = false
    private var expectedSize: Int64 = 0
    private static var retainedSessions: [URLSession] = []

    var partSize: Int64 {
        let values = try? partURL.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    func download(url: URL,
                  to destination: URL,
                  expectedSize: Int64 = 0,
                  progress: @escaping (DownloadProgress) -> Void) async throws -> Outcome {
        self.expectedSize = expectedSize
        self.destination = destination
        self.partURL = destination.appendingPathExtension("part")
        self.sidecarURL = destination.appendingPathExtension("part.json")
        self.progress = progress
        self.paused = false

        let sidecar = readSidecar()
        let existing = partSize
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        // Keep the byte count equal to the file size so progress and the
        // truncation check are meaningful.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if existing > 0, let sidecar, sidecar.url == url.absoluteString {
            request.setValue("bytes=\(existing)-", forHTTPHeaderField: "Range")
            if let etag = sidecar.etag {
                request.setValue(etag, forHTTPHeaderField: "If-Range")
            } else if let modified = sidecar.lastModified {
                request.setValue(modified, forHTTPHeaderField: "If-Range")
            }
            received = existing
        } else {
            try? FileManager.default.removeItem(at: partURL)
            try? FileManager.default.removeItem(at: sidecarURL)
            received = 0
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60 * 6
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        self.session = session

        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let task = session.dataTask(with: request)
            self.task = task
            task.resume()
        }
    }

    func pause() {
        paused = true
        task?.cancel()
    }

    func cancelAndDelete() {
        paused = true
        task?.cancel()
        try? FileManager.default.removeItem(at: partURL)
        try? FileManager.default.removeItem(at: sidecarURL)
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(_ session: URLSession,
                    dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            finish(.failure(SetupError.network("The server did not return an HTTP response.")))
            completionHandler(.cancel)
            return
        }
        total = http.expectedContentLength > 0 ? http.expectedContentLength + received : 0
        if let range = http.value(forHTTPHeaderField: "Content-Range"),
           let totalPart = range.split(separator: "/").last, let value = Int64(totalPart) {
            total = value
        }
        if expectedSize > 0 { total = expectedSize }

        switch http.statusCode {
        case 206:
            break
        case 200:
            received = 0
            try? FileManager.default.removeItem(at: partURL)
        case 416:
            // Already have the whole file.
            let expected = expectedSize > 0 ? expectedSize : (readSidecar()?.totalBytes ?? 0)
            if expected > 0 && partSize == expected {
                finish(.success(.completed))
            } else {
                try? FileManager.default.removeItem(at: partURL)
                finish(.failure(SetupError.network("The server rejected the resume range. Restarting the download.")))
            }
            completionHandler(.cancel)
            return
        default:
            finish(.failure(SetupError.http(http.statusCode, dataTask.currentRequest?.url)))
            completionHandler(.cancel)
            return
        }

        if !FileManager.default.fileExists(atPath: partURL.path) {
            _ = FileManager.default.createFile(atPath: partURL.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: partURL)
        handle?.seekToEndOfFile()

        let sidecar = Sidecar(url: dataTask.currentRequest?.url?.absoluteString ?? "",
                              etag: http.value(forHTTPHeaderField: "ETag"),
                              lastModified: http.value(forHTTPHeaderField: "Last-Modified"),
                              totalBytes: total > 0 ? total : nil)
        if let data = try? JSONEncoder().encode(sidecar) {
            try? data.write(to: sidecarURL, options: .atomic)
        }
        lastSample = Date()
        lastSampleBytes = received
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let handle else { return }
        do {
            try handle.write(contentsOf: data)
        } catch {
            finish(.failure(SetupError.disk(error.localizedDescription)))
            dataTask.cancel()
            return
        }
        received += Int64(data.count)

        let now = Date()
        let elapsed = now.timeIntervalSince(lastSample)
        if elapsed >= 0.4 {
            speed = Double(received - lastSampleBytes) / elapsed
            lastSample = now
            lastSampleBytes = received
            progress?(DownloadProgress(received: received, total: total, bytesPerSecond: speed))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            if paused || (error as NSError).code == NSURLErrorCancelled {
                finish(.success(.paused))
            } else {
                finish(.failure(SetupError.network(error.localizedDescription)))
            }
            return
        }
        if total > 0 && received < total {
            finish(.failure(SetupError.sizeMismatch(expected: total, actual: received)))
            return
        }
        finish(.success(.completed))
    }

    private func finish(_ result: Result<Outcome, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        task = nil
        try? handle?.close()
        handle = nil
        progress?(DownloadProgress(received: received, total: total, bytesPerSecond: speed))
        if case .success(.completed) = result {
            try? FileManager.default.removeItem(at: sidecarURL)
            try? FileManager.default.removeItem(at: destination)
            try? FileManager.default.moveItem(at: partURL, to: destination)
        }
        // swift-corelibs-foundation crashes when a delegate-backed URLSession is
        // invalidated from its own completion callback, so sessions are kept
        // alive until the process exits. Setup performs at most three
        // downloads, so this is a bounded amount of memory.
        if let session = self.session {
            Self.retainedSessions.append(session)
        }
        self.session = nil
        continuation.resume(with: result)
    }

    private func readSidecar() -> Sidecar? {
        guard let data = try? Data(contentsOf: sidecarURL) else { return nil }
        return try? JSONDecoder().decode(Sidecar.self, from: data)
    }
}
