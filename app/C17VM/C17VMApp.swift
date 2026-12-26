import SwiftUI

/// Quitting the app must not leave a QEMU child running in the background.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() -> Void)?

    func applicationWillTerminate(_ notification: Notification) {
        onTerminate?()
    }
}

@main
@MainActor
struct C17VMApp: App {
    @StateObject private var controller = VMController()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("C17VM") {
            ContentView()
                .environmentObject(controller)
                .onAppear { delegate.onTerminate = { controller.stop() } }
        }
        .defaultSize(width: 1180, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Virtual Machine") {
                Button("Start") { controller.start() }
                    .keyboardShortcut("r", modifiers: [.command])
                Button("Stop") { controller.stop() }
                    .keyboardShortcut(".", modifiers: [.command])
                Button("Reset User Data") { controller.reset() }
                Divider()
                Button("Touch Fingerprint Sensor") { controller.fingerprint(.touch) }
                Button("Send Wrong Finger") { controller.fingerprint(.wrong) }
            }
        }
    }
}
