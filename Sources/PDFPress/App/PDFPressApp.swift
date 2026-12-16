import SwiftUI

struct PDFPressApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel.shared
    @StateObject private var setup = SetupModel.shared

    var body: some Scene {
        Window("PDF Press", id: "main") {
            ContentView()
                .environmentObject(model)
                .environmentObject(setup)
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check Tools…") {
                    setup.refresh()
                    setup.showWizard = true
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Add Files…") { model.openPanel() }.keyboardShortcut("o")
            }
            CommandGroup(after: .windowArrangement) {
                if Snapshot.dir != nil {
                    Button("Save Window Snapshot") { Snapshot.save() }
                        .keyboardShortcut("s", modifiers: [.command, .option])
                }
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Files dropped on the Dock icon or opened with "Open With".
    func application(_ application: NSApplication, open urls: [URL]) {
        AppModel.shared.add(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        try? FileManager.default.removeItem(at: AppModel.shared.workDir)
    }
}
