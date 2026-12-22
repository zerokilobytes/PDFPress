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
        .defaultSize(width: 1120, height: 760)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check Tools…") {
                    setup.refresh()
                    setup.showWizard = true
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Add Files…") {
                    if model.current == nil { model.open(Toolbox.mergeAnything) }
                    model.current?.openPanel()
                }.keyboardShortcut("o")
                Button("All Tools") { model.home() }.keyboardShortcut("0")
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) { Snapshot.startIfAsked() }

    /// Files dropped on the Dock icon or opened with "Open With".
    func application(_ application: NSApplication, open urls: [URL]) {
        AppModel.shared.receive(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard AppModel.shared.isRunning else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "PDF Press is still working"
        alert.informativeText = "If you quit now, the current job stops and nothing from it is saved."
        alert.addButton(withTitle: "Keep Working")
        alert.addButton(withTitle: "Quit")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        try? FileManager.default.removeItem(at: AppModel.shared.workDir)
    }
}
