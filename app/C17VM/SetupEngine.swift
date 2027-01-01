import Foundation
import SwiftUI
import Combine

/// Main-actor façade over `SetupCore` for SwiftUI.
@MainActor
final class SetupEngine: ObservableObject {
    @Published private(set) var items: [SetupItem: ItemState] = [:]
    @Published private(set) var progress: [SetupItem: SetupProgress] = [:]
    @Published private(set) var isBusy = false
    @Published private(set) var current: SetupItem?
    @Published private(set) var freeSpace: Int64 = 0
    @Published var errorMessage: String?

    let core: SetupCore
    private var task: Task<Void, Never>?

    init(paths: AppPaths) {
        core = SetupCore(paths: paths)
        refresh()
    }

    var allReady: Bool { SetupItem.allCases.allSatisfy { items[$0]?.status == "ready" } }

    func isReady(_ item: SetupItem) -> Bool { items[item]?.status == "ready" }

    func refresh() {
        core.loadState()
        for item in SetupItem.allCases {
            var state = core.itemState(item)
            if core.isReady(item) {
                state.status = "ready"
                state.message = "Installed."
            }
            items[item] = state
        }
        freeSpace = SetupCore.freeSpace(at: core.paths.root)
    }

    func startAll() {
        guard !isBusy else { return }
        let missing = SetupItem.allCases.filter { !isReady($0) }
        guard !missing.isEmpty else { refresh(); return }
        task = Task { [weak self] in
            guard let self else { return }
            self.isBusy = true
            defer {
                self.isBusy = false
                self.current = nil
                self.refresh()
            }
            for item in missing {
                if Task.isCancelled { break }
                self.current = item
                do {
                    try await self.core.prepare(item) { update in
                        Task { @MainActor in self.progress[item] = update }
                    }
                    self.progress[item] = SetupProgress(stage: .ready, fraction: 1,
                                                        message: "Installed.", bytesPerSecond: 0)
                } catch {
                    self.errorMessage = error.localizedDescription
                    self.items[item] = self.core.itemState(item)
                    break
                }
                self.items[item] = self.core.itemState(item)
                self.freeSpace = SetupCore.freeSpace(at: self.core.paths.root)
            }
        }
    }

    func prepare(_ item: SetupItem) {
        guard !isBusy else { return }
        task = Task { [weak self] in
            guard let self else { return }
            self.isBusy = true
            self.current = item
            defer {
                self.isBusy = false
                self.current = nil
                self.refresh()
            }
            do {
                try await self.core.prepare(item) { update in
                    Task { @MainActor in self.progress[item] = update }
                }
            } catch {
                self.errorMessage = error.localizedDescription
            }
            self.items[item] = self.core.itemState(item)
            self.freeSpace = SetupCore.freeSpace(at: self.core.paths.root)
        }
    }

    func pause() {
        core.pause()
        task?.cancel()
        task = nil
        isBusy = false
        current = nil
        refresh()
    }

    func remove(_ item: SetupItem) {
        guard !isBusy else { return }
        try? core.remove(item)
        progress[item] = nil
        refresh()
    }

    func clearError() { errorMessage = nil }
}
