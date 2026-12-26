import Foundation

enum SetupItem: String, CaseIterable, Codable, Identifiable {
    case base
    case emulator
    case gsi
    case platformTools

    var id: String { rawValue }

    var title: String {
        switch self {
        case .base: return "Android 17 ARM64 base"
        case .emulator: return "Android Emulator"
        case .gsi: return "ColorOS 17 GSI"
        case .platformTools: return "ADB platform tools"
        }
    }

    var detail: String {
        switch self {
        case .base: return "Official API 37 images: kernel, ramdisk, super, vendor and the encryption key."
        case .emulator: return "Google's emulator for Apple Silicon. It is the engine that boots the base."
        case .gsi: return "ColorOS 17 PLG110 system image from AxisGSI."
        case .platformTools: return "adb, used to read the screen and send touches."
        }
    }

    var archiveKind: ArchiveKind {
        switch self {
        case .base: return .androidBase
        case .emulator: return .emulator
        case .gsi: return .gsi
        case .platformTools: return .platformTools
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
        installPath: { $0.systemImageDir }
    )

    static let gsi = SetupArtifact(
        item: .gsi,
        url: URL(string: "https://axisgsi.dolbaeb.me/storage/coloros/ColorOS-17-PLG110-1789230151842-18092026-AxisGSI.zip")!,
        size: 3_435_589_433,
        expandedSize: 6_851_592_192,
        sha256: "13919439e823d0df07cd644c15bf875d537fe2d2d139d62dbba19f29d1345552",
        sha1: nil,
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
            installPath: { $0.emulatorDir }
        )
        #endif
    }

    /// Pinned to platform-tools r37.0.3. The `platform-tools-latest-*.zip`
    /// URL changes content, so a pinned hash would break on Google's next
    /// release.
    static var platformTools: SetupArtifact {
        #if os(macOS)
        return SetupArtifact(
            item: .platformTools,
            url: URL(string: "https://dl.google.com/android/repository/platform-tools_r37.0.3-darwin.zip")!,
            size: 16_597_626,
            expandedSize: 65_000_000,
            sha256: "df21339b9371fef9b19264404338dc686f59a88a1dce634b963da344909001d6",
            sha1: nil,
            installPath: { $0.platformToolsDir }
        )
        #else
        return SetupArtifact(
            item: .platformTools,
            url: URL(string: "https://dl.google.com/android/repository/platform-tools_r37.0.3-linux.zip")!,
            size: 9_571_024,
            expandedSize: 45_000_000,
            sha256: "214548146cadb2ca3508143d8a1d4be4c59de5bb837253e3ede89ed74cf450d1",
            sha1: nil,
            installPath: { $0.platformToolsDir }
        )
        #endif
    }

    static var all: [SetupArtifact] { [base, emulator, gsi, platformTools] }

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
        case .platformTools: return platformTools
        }
    }

    /// The payloads an archive of this item must contain.
    static func requirements(for item: SetupItem) -> [ImageSet.Requirement] {
        switch item {
        case .base: return ImageSet.baseRequirements
        case .gsi: return ImageSet.gsiRequirements
        case .emulator: return [ImageSet.toolRequirements[0]]
        case .platformTools: return [ImageSet.toolRequirements[1]]
        }
    }

    static func isInstalled(_ item: SetupItem, paths: AppPaths) -> Bool {
        switch item {
        case .base: return ImageSet.baseChecks(paths: paths).allSatisfy { $0.status == .ok }
        case .gsi: return ImageSet.gsiChecks(paths: paths).allSatisfy { $0.status == .ok }
        case .emulator: return FileManager.default.isExecutableFile(atPath: paths.emulatorBinary.path)
        case .platformTools: return FileManager.default.isExecutableFile(atPath: paths.adbBinary.path)
        }
    }
}
