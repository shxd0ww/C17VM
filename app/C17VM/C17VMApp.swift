import SwiftUI

@main
@MainActor
struct C17VMApp: App {
    @StateObject private var controller = VMController()

    var body: some Scene {
        WindowGroup("C17VM") {
            ContentView()
                .environmentObject(controller)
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
