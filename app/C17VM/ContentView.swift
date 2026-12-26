import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var vm: VMController
    @State private var showLogs = false
    @State private var showChecklist = true
    @State private var showImporter = false
    @State private var showSetup = false

    private static let importTypes: [UTType] = {
        var types: [UTType] = [.zip]
        if let img = UTType(filenameExtension: "img") { types.append(img) }
        return types
    }()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let candidate = vm.downloadCandidates.first {
                importBanner(candidate)
                Divider()
            }
            HStack(spacing: 0) {
                screen
                if showChecklist || showLogs {
                    Divider()
                    sidebar
                }
            }
            Divider()
            VirtualSensorsView()
        }
        .frame(minWidth: 980, minHeight: 720)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showSetup) {
            SetupView(engine: vm.setup, paths: vm.paths)
                .environmentObject(vm)
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: Self.importTypes,
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                    vm.importGSI(from: url)
                }
            case .failure(let error):
                vm.errorMessage = error.localizedDescription
            }
        }
        .alert("C17VM", isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } })) {
            Button("OK", role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
        .alert("Delete the downloaded file?",
               isPresented: Binding(get: { vm.offerToDeleteDownloads },
                                    set: { if !$0 { vm.offerToDeleteDownloads = false } })) {
            Button("Keep it", role: .cancel) { vm.offerToDeleteDownloads = false }
            Button("Delete", role: .destructive) {
                if let url = vm.lastImportedURL { vm.deleteImportedFile(url) }
                vm.offerToDeleteDownloads = false
            }
        } message: {
            Text("The files are installed in Application Support. Removing the archive frees disk space.")
        }
        .onAppear { vm.refreshEnvironment() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "iphone.gen3")
                .font(.title2)
            VStack(alignment: .leading, spacing: 1) {
                Text("C17VM").font(.headline)
                Text("ColorOS 17 · Android 17 GSI")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Picker("Boot", selection: $vm.bootMode) {
                ForEach(BootMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 260)
            .disabled(vm.state == .running || vm.state == .starting)
            .onChange(of: vm.bootMode) { _, _ in
                vm.errorMessage = nil
                vm.refreshEnvironment()
            }

            Spacer()

            if !vm.baseReady || !vm.gsiReady {
                Button {
                    showSetup = true
                    vm.runSetup()
                } label: {
                    Label("Set Up C17VM", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(vm.state == .running || vm.state == .starting)
                .help("Downloads the Android 17 base, the emulator, adb and the ColorOS GSI.")
            }

            stateBadge

            Button("Import File…") { showImporter = true }
                .disabled(vm.state == .running || vm.state == .starting)
                .help("Backup path: import a base, GSI or emulator archive you already have.")

            Button("Copy Diagnostics") { vm.copyDiagnostics() }
                .help("Copies the launch command, serial log, logcat and status.")

            Button("Start") { vm.start() }
                .keyboardShortcut(.return, modifiers: [])
                .disabled(!vm.canStart)

            Button("Stop") { vm.stop() }
                .disabled(vm.state != .running && vm.state != .starting)

            Button("Reset") { vm.reset() }
                .disabled(vm.state == .preparing || vm.state == .starting)

            Toggle("Checklist", isOn: $showChecklist)
                .toggleStyle(.button)
            Toggle("Logs", isOn: $showLogs)
                .toggleStyle(.button)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .overlay(alignment: .bottomLeading) {
            if let reason = vm.startBlockReason, !vm.canStart {
                Text("Start is disabled: \(reason)")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .padding(.leading, 16)
                    .padding(.bottom, -14)
            }
        }
    }

    private var stateBadge: some View {
        HStack(spacing: 6) {
            Circle().fill(stateColor).frame(width: 8, height: 8)
            Text(vm.state.rawValue.capitalized)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var stateColor: Color {
        switch vm.state {
        case .idle: return .gray
        case .preparing, .starting: return .orange
        case .running: return vm.bootCompleted ? .green : .yellow
        case .stopping: return .orange
        case .failed: return .red
        }
    }

    // MARK: - Import banner

    private func importBanner(_ candidate: DownloadsWatcher.Candidate) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.doc")
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Import into C17VM?")
                    .font(.subheadline.weight(.semibold))
                Text("\(candidate.url.lastPathComponent) · \(candidate.title) · "
                     + SetupError.gb(candidate.size))
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button("Import") { vm.importCandidate(candidate) }
                .buttonStyle(.borderedProminent)
                .disabled(vm.state != .idle)
            Button("Not now") { vm.dismissCandidate(candidate) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.08))
    }

    // MARK: - Screen

    private var screen: some View {
        ZStack {
            Color.black
            if let frame = vm.frame {
                ScreenView(image: frame,
                           onTap: { x, y in vm.tap(x: x, y: y) },
                           onSwipe: { from, to in vm.swipe(from: from, to: to) },
                           onKeyEvent: { code in vm.keyEvent(code) },
                           onText: { text in vm.typeText(text) })
            } else {
                placeholder
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            Image(systemName: vm.state == .running ? "hourglass" : "display")
                .font(.system(size: 44, weight: .thin))
                .foregroundStyle(.white.opacity(0.5))
            Text(vm.state == .running
                 ? (vm.adbOnline ? "Waiting for the first frame…" : "Waiting for Android to start adb…")
                 : "No signal")
                .foregroundStyle(.white.opacity(0.7))
            if let reason = vm.startBlockReason {
                Text(reason)
                    .font(.caption).foregroundStyle(.orange.opacity(0.9))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            if !vm.baseReady || !vm.gsiReady {
                Button("Set Up C17VM") {
                    showSetup = true
                    vm.runSetup()
                }
                .controlSize(.small)
                .padding(.top, 2)
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            if showChecklist {
                ChecklistView(checks: vm.checks,
                              bootMode: vm.bootMode,
                              superMessage: vm.superMessage,
                              guestSize: vm.guestSize,
                              guestDensity: vm.guestDensity,
                              bootCompleted: vm.bootCompleted)
                .frame(maxHeight: .infinity)
            }
            if showChecklist && showLogs { Divider() }
            if showLogs {
                LogView(lines: vm.logs)
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(minWidth: 340, idealWidth: 400, maxWidth: 520)
    }
}

// MARK: - Checklist

struct ChecklistView: View {
    let checks: [ImageSet.Check]
    let bootMode: BootMode
    let superMessage: String
    let guestSize: String?
    let guestDensity: String?
    let bootCompleted: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Files").font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(checks.filter { $0.status == .ok }.count)/\(checks.count) ready")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(checks) { check in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: symbol(check))
                                .foregroundStyle(color(check))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(check.title).font(.caption.weight(.medium))
                                Text(check.detail)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                Text("Mode: \(bootMode.title)").font(.caption.weight(.medium))
                Text(superMessage).font(.caption2).foregroundStyle(.secondary)
                Text("Guest screen: \(guestSize ?? "not reported")"
                     + (guestDensity.map { " at \($0)" } ?? ""))
                    .font(.caption2).foregroundStyle(.secondary)
                Text(bootCompleted ? "Android reported boot completed." : "Android has not reported boot completed.")
                    .font(.caption2)
                    .foregroundStyle(bootCompleted ? Color.green : Color.secondary)
            }
        }
        .padding(12)
    }

    private func symbol(_ check: ImageSet.Check) -> String {
        switch check.status {
        case .ok: return "checkmark.circle.fill"
        case .optional: return "minus.circle"
        case .missing: return "xmark.circle.fill"
        case .invalid: return "exclamationmark.triangle.fill"
        }
    }

    private func color(_ check: ImageSet.Check) -> Color {
        switch check.status {
        case .ok: return .green
        case .optional: return .secondary
        case .missing: return .red
        case .invalid: return .orange
        }
    }
}

// MARK: - Virtual sensors

struct VirtualSensorsView: View {
    @EnvironmentObject private var vm: VMController

    private var running: Bool { vm.state == .running }

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Virtual fingerprint", systemImage: "touchid")
                    .font(.subheadline.weight(.semibold))
                Text("Simulated sensor. No real biometric data is read.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button("Touch Sensor") { vm.fingerprint(.touch) }
                        .disabled(!running)
                    Button("Wrong Finger") { vm.fingerprint(.wrong) }
                        .disabled(!running)
                    Button("Cancel") { vm.fingerprint(.cancel) }
                        .disabled(!running)
                }
            }

            Divider().frame(height: 74)

            VStack(alignment: .leading, spacing: 6) {
                Label("Guest logs", systemImage: "text.alignleft")
                    .font(.subheadline.weight(.semibold))
                Text(vm.paths.logcatURL.path)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 8) {
                    Button("Open Log Folder") { NSWorkspace.shared.open(vm.paths.logsDir) }
                        .controlSize(.small)
                    Button("Copy Diagnostics") { vm.copyDiagnostics() }
                        .controlSize(.small)
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 4) {
                Text(vm.bootMode.subtitle)
                    .font(.caption).foregroundStyle(.secondary)
                Text(vm.baseReady ? "Base ready" : "Base missing")
                    .font(.caption2)
                    .foregroundStyle(vm.baseReady ? Color.secondary : Color.orange)
                Text(vm.gsiReady ? "GSI ready" : "GSI missing")
                    .font(.caption2)
                    .foregroundStyle(vm.gsiReady ? Color.secondary : Color.orange)
                Text(vm.superReady ? "Super image ready" : "Super image not built")
                    .font(.caption2)
                    .foregroundStyle(vm.superReady ? Color.secondary : Color.orange)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

// MARK: - Logs

struct LogView: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Logs").font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(lines.count) lines").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(lines.indices, id: \.self) { index in
                            Text(lines[index])
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: lines.count) { _, newCount in
                    guard newCount > 0 else { return }
                    withAnimation(.linear(duration: 0.1)) {
                        proxy.scrollTo(newCount - 1, anchor: .bottom)
                    }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}
