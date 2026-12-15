import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var vm: VMController
    @State private var showLogs = false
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
            HStack(spacing: 0) {
                screen
                if showLogs {
                    Divider()
                    LogView(lines: vm.logs)
                        .frame(minWidth: 340, idealWidth: 420)
                }
            }
            Divider()
            VirtualSensorsView()
        }
        .frame(minWidth: 960, minHeight: 700)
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
            .onChange(of: vm.bootMode) { _, _ in vm.errorMessage = nil }

            Spacer()

            if !vm.setup.allReady {
                Button {
                    showSetup = true
                } label: {
                    Label("Set Up C17VM", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(vm.state == .running || vm.state == .starting)
            }

            stateBadge

            Button("Import GSI…") { showImporter = true }
                .disabled(vm.state == .running || vm.state == .starting)

            Button("Start") { vm.start() }
                .keyboardShortcut(.return, modifiers: [])
                .disabled(vm.state == .running || vm.state == .starting || !vm.canStart)

            Button("Stop") { vm.stop() }
                .disabled(vm.state != .running && vm.state != .starting)

            Button("Reset") { vm.reset() }
                .disabled(vm.state == .preparing || vm.state == .starting)

            Toggle("Logs", isOn: $showLogs)
                .toggleStyle(.button)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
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
        case .running: return .green
        case .stopping: return .orange
        case .failed: return .red
        }
    }

    // MARK: - Screen

    private var screen: some View {
        ZStack {
            Color.black
            if let frame = vm.frame {
                ScreenView(image: frame,
                           onPointer: { x, y, buttons in vm.pointer(x: x, y: y, buttons: buttons) },
                           onKey: { keysym, down in vm.key(keysym: keysym, down: down) })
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
            Text(vm.state == .running ? "Waiting for the guest display…" : "No signal")
                .foregroundStyle(.white.opacity(0.7))
            if !vm.baseReady {
                Text("Run Set Up C17VM to download the Android 17 ARM64 base and the emulator.")
                    .font(.caption).foregroundStyle(.orange.opacity(0.9))
                Button("Set Up C17VM") { showSetup = true }
                    .controlSize(.small)
                    .padding(.top, 2)
            } else if vm.bootMode == .gsi && !vm.gsiReady {
                Text("Download the ColorOS 17 GSI to boot this mode.")
                    .font(.caption).foregroundStyle(.orange.opacity(0.9))
                Button("Set Up C17VM") { showSetup = true }
                    .controlSize(.small)
                    .padding(.top, 2)
            }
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
                Button("Open Log Folder") {
                    NSWorkspace.shared.open(vm.paths.logsDir)
                }
                .controlSize(.small)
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
