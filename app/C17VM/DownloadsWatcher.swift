import Foundation

/// Watches the user's Downloads folder. When a file that C17VM recognises as a
/// base, GSI, emulator or adb archive appears, it is offered for import so the
/// user never has to browse for it.
final class DownloadsWatcher {
    struct Candidate: Identifiable, Equatable {
        let url: URL
        let kind: ArchiveKind
        let size: Int64

        var id: String { url.path }
        var title: String { kind.title }

        static func == (lhs: Candidate, rhs: Candidate) -> Bool {
            lhs.url == rhs.url && lhs.size == rhs.size
        }
    }

    private(set) var candidates: [Candidate] = [] {
        didSet {
            if candidates != oldValue { onChange?(candidates) }
        }
    }
    private(set) var watching: [String] = []
    /// Called on the main run loop whenever the list changes.
    var onChange: (([Candidate]) -> Void)?

    private var timer: Timer?
    private var seen: [String: Int64] = [:]      // path -> size at first sight
    private var identified: [String: ArchiveKind] = [:]
    private var dismissed: Set<String> = []
    private var folders: [URL] = []
    private var scanning = false
    /// The command-line tool turns this off: it cannot receive results posted
    /// back to the main queue.
    var scansInBackground = true

    deinit { timer?.invalidate() }

    /// Watches ~/Downloads plus an optional extra folder (used by tests).
    func start() {
        stop()
        var folders = [FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads", isDirectory: true)]
        if let extra = ProcessInfo.processInfo.environment["C17VM_DOWNLOADS"], !extra.isEmpty {
            folders.append(URL(fileURLWithPath: extra, isDirectory: true))
        }
        self.folders = folders.filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
        watching = self.folders.map(\.path)
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            self?.scan()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        scan()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Looking inside large archives is slow, so it happens off the main
    /// thread; doing it there froze the app at launch.
    func scan() {
        guard !scanning else { return }
        scanning = true
        let folders = self.folders
        var seen = self.seen
        var identified = self.identified

        let work = { [weak self] in
            let fm = FileManager.default
            var found: [Candidate] = []
            for folder in folders {
                let contents = (try? fm.contentsOfDirectory(at: folder,
                                                            includingPropertiesForKeys: [.fileSizeKey],
                                                            options: [.skipsHiddenFiles])) ?? []
                for url in contents {
                    let ext = url.pathExtension.lowercased()
                    guard ext == "zip" || ext == "img" else { continue }
                    guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
                        .map(Int64.init), size > 1_000_000 else { continue }
                    // Wait until the size stops changing: a browser download
                    // that is still in flight must not be identified.
                    if seen[url.path] != size {
                        seen[url.path] = size
                        identified[url.path] = nil
                        continue
                    }
                    // Unrelated files are remembered too, so each is only
                    // opened once.
                    let kind = identified[url.path] ?? self?.identify(url) ?? .unknown
                    identified[url.path] = kind
                    if kind != .unknown {
                        found.append(Candidate(url: url, kind: kind, size: size))
                    }
                }
            }

            let apply = {
                guard let self else { return }
                self.seen = seen
                self.identified = identified
                self.scanning = false
                self.candidates = found
                    .filter { !self.dismissed.contains($0.url.path) }
                    .sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
            }
            if self?.scansInBackground == true {
                DispatchQueue.main.async(execute: apply)
            } else {
                apply()
            }
        }
        if scansInBackground {
            DispatchQueue.global(qos: .utility).async(execute: work)
        } else {
            work()
        }
    }

    private func identify(_ url: URL) -> ArchiveKind? {
        if url.pathExtension.lowercased() == "zip" {
            return try? ArchiveInspector.inspect(url).kind
        }
        let kind = ArtifactIdentity.kind(of: url)
        if kind == .rawExt4 { return .gsi }
        if kind == .superDiskImage { return .androidBase }
        return nil
    }

    func dismiss(_ url: URL) {
        dismissed.insert(url.path)
        candidates.removeAll { $0.url == url }
    }

    /// Called by the UI when the user asks for the next candidate.
    func url(for id: String) -> URL? {
        candidates.first { $0.id == id }?.url
    }

    /// Forget a file so a re-download is offered again.
    func forget(_ url: URL) {
        dismissed.remove(url.path)
        identified[url.path] = nil
        seen[url.path] = nil
    }
}
