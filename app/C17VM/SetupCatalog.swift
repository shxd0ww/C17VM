import Foundation

enum SetupItem: String, CaseIterable, Codable, Identifiable {
    case base
    case emulator
    case gsi

    var id: String { rawValue }

    var title: String {
        switch self {
        case .base: return "Android 17 ARM64 base"
        case .emulator: return "Android Emulator"
        case .gsi: return "ColorOS 17 GSI"
        }
    }

    var detail: String {
        switch self {
        case .base: return "Official API 37 system image: kernel, ramdisk, system and vendor."
        case .emulator: return "Google's emulator for Apple Silicon. It is the engine that boots the base."
        case .gsi: return "ColorOS 17 PLG110 system image from AxisGSI."
        }
    }
}

struct SetupArtifact {
    let item: SetupItem
    let url: URL
    let size: Int64
    /// Approximate bytes after extraction, used for the disk-space estimate.
    let expandedSize: Int64
    let sha256: String
    let sha1: String?
    /// Directory inside the archive to lift into the install location.
    let archiveRoot: String
    let archiveEntry: String?
    let installPath: (AppPaths) -> URL

    var fileName: String { url.lastPathComponent }
}

enum SetupCatalog {
    static let base = SetupArtifact(
        item: .base,
        url: URL(string: "https://dl.google.com/android/repository/sys-img/android/arm64-v8a-37.0_r06.zip")!,
        size: 865_756_849,
        expandedSize: 2_200_000_000,
        sha256: "ffccd67f6e26b1f4911854ba4e8510b2990ab6c71af33f71864d38bf5d80c57e",
        sha1: "f94cb780748169b5944b7c2e5c0693e5077ec8c4",
        archiveRoot: "arm64-v8a",
        archiveEntry: nil,
        installPath: { $0.systemImageDir }
    )

    static let gsi = SetupArtifact(
        item: .gsi,
        url: URL(string: "https://axisgsi.dolbaeb.me/storage/coloros/ColorOS-17-PLG110-1789230151842-18092026-AxisGSI.zip")!,
        size: 3_435_589_433,
        expandedSize: 6_851_592_192,
        sha256: "13919439e823d0df07cd644c15bf875d537fe2d2d139d62dbba19f29d1345552",
        sha1: nil,
        archiveRoot: "",
        archiveEntry: "system.img",
        installPath: { paths in
            paths.gsiDir.appendingPathComponent(
                "13919439e823d0df07cd644c15bf875d537fe2d2d139d62dbba19f29d1345552",
                isDirectory: true)
        }
    )

    static var emulator: SetupArtifact {
        #if os(macOS)
        #if arch(arm64)
        return SetupArtifact(
            item: .emulator,
            url: URL(string: "https://dl.google.com/android/repository/emulator-darwin_aarch64-17110731.zip")!,
            size: 417_393_611,
            expandedSize: 950_000_000,
            sha256: "382365c32934c77b786143bc5f01b651af57a2a32899982cfc8e8b39b75c0566",
            sha1: "3021ce634bac69d983560e1df57e0dc931d4c275",
            archiveRoot: "emulator",
            archiveEntry: nil,
            installPath: { $0.emulatorDir }
        )
        #else
        // The GSI and the base are arm64. An Intel Mac cannot run them.
        return SetupArtifact(
            item: .emulator,
            url: URL(string: "https://dl.google.com/android/repository/emulator-darwin_x64-17110731.zip")!,
            size: 490_948_674,
            expandedSize: 1_100_000_000,
            sha256: "",
            sha1: "6bb02458fc58a5ed424beb876c8735aaeaa9a106",
            archiveRoot: "emulator",
            archiveEntry: nil,
            installPath: { $0.emulatorDir }
        )
        #endif
        #else
        return SetupArtifact(
            item: .emulator,
            url: URL(string: "https://dl.google.com/android/repository/emulator-linux_x64-17110731.zip")!,
            size: 353_571_953,
            expandedSize: 902_000_000,
            sha256: "8e33adf9ca5e666320ef1e2a9f8cd793f0833b676d7dd58c4f7a45971aa8d1ff",
            sha1: "18ba7cb78633468f25efbe01744c380dd90195e1",
            archiveRoot: "emulator",
            archiveEntry: nil,
            installPath: { $0.emulatorDir }
        )
        #endif
    }

    static var all: [SetupArtifact] { [base, emulator, gsi] }

    /// Downloads are deleted after a successful install, so the peak is the
    /// largest single archive plus its extracted contents, plus headroom.
    static var peakBytes: Int64 {
        (all.map { $0.size + $0.expandedSize }.max() ?? 0) + 1_000_000_000
    }

    static func artifact(for item: SetupItem) -> SetupArtifact {
        switch item {
        case .base: return base
        case .emulator: return emulator
        case .gsi: return gsi
        }
    }

    /// Files that must exist after extraction.
    static func requiredFiles(for item: SetupItem, paths: AppPaths) -> [URL] {
        switch item {
        case .base:
            let dir = paths.systemImageDir
            return ["kernel-ranchu", "ramdisk.img", "system.img", "vendor.img"]
                .map { dir.appendingPathComponent($0) }
        case .emulator:
            return [paths.emulatorBinary]
        case .gsi:
            return [gsi.installPath(paths).appendingPathComponent("system.img")]
        }
    }
}
