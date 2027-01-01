import SwiftUI

/// The "Set Up C17VM" sheet. Everything is downloaded into
/// ~/Library/Application Support/C17VM; no Terminal, no Homebrew.
struct SetupView: View {
    @ObservedObject var engine: SetupEngine
    let paths: AppPaths
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(SetupItem.allCases) { item in
                        row(for: item)
                    }
                }
                .padding(18)
            }
            Divider()
            footer
        }
        .frame(width: 640, height: 520)
        .onAppear { engine.refresh() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "shippingbox")
                .font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text("Set Up C17VM").font(.headline)
                Text("Downloads Android 17 ARM64, the emulator and the ColorOS GSI.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(18)
    }

    private func row(for item: SetupItem) -> some View {
        let state = engine.items[item] ?? ItemState()
        let progress = engine.progress[item]
        let busy = engine.isBusy && engine.current == item
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.subheadline.weight(.semibold))
                    Text(item.detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(Self.sizeText(item))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if busy {
                ProgressView(value: min(max(progress?.fraction ?? 0, 0), 1))
                HStack {
                    Text(progress?.message ?? "Working…")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if item == .base || item == .gsi || item == .emulator {
                        Button("Pause") { engine.pause() }
                            .controlSize(.small)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: state.status == "ready" ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(state.status == "ready" ? .green : .secondary)
                    Text(state.status == "ready" ? "Installed" : state.message.isEmpty
                         ? "Not installed" : state.message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    if state.status != "ready" && !engine.isBusy {
                        Button(state.status == "paused" ? "Resume" : "Download") {
                            engine.prepare(item)
                        }
                        .controlSize(.small)
                    }
                    if state.status == "ready" && !engine.isBusy {
                        Button("Remove", role: .destructive) { engine.remove(item) }
                            .controlSize(.small)
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10)
            .fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = engine.errorMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error).font(.caption).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Dismiss") { engine.clearError() }.controlSize(.small)
                }
            }
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Free disk: \(SetupError.gb(engine.freeSpace))")
                        .font(.caption)
                    Text("Peak need: about \(SetupError.gb(SetupCatalog.peakBytes)) · files stay in \(paths.root.path)")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if engine.isBusy {
                    Button("Pause") { engine.pause() }
                } else if engine.allReady {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Set Up C17VM") { engine.startAll() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(18)
    }

    private static func sizeText(_ item: SetupItem) -> String {
        let artifact = SetupCatalog.artifact(for: item)
        return SetupError.gb(artifact.size)
    }
}
