import AppKit
import SwiftUI

/// What's on screen, the open tools and the log.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    enum Page: Hashable { case all, category(ToolCategory) }

    @Published var page: Page? = .all
    /// The tool on screen, or nil for the home screen.
    @Published var current: ToolSession?
    @Published var search = ""
    @Published var logLines: [String] = []
    @Published var showLog = false

    /// Set on the command line: print the log, keep saved settings as they are.
    var headless = false
    /// Scratch space, deleted when the app quits.
    let workDir: URL
    private var sessions: [String: ToolSession] = [:]

    init() {
        workDir = FileManager.default.temporaryDirectory.appendingPathComponent("PDFPress-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    func log(_ s: String) {
        if headless { print(s) }
        logLines.append(s)
        if logLines.count > 3000 { logLines.removeFirst(1000) }
    }

    /// Opens a tool, with its files still there from last time.
    func open(_ tool: PDFTool, adding urls: [URL] = []) {
        let session = sessions[tool.id] ?? ToolSession(tool)
        sessions[tool.id] = session
        search = ""
        current = session
        if !urls.isEmpty { session.add(urls) }
    }

    func home() { current = nil }

    /// Files dropped on the Dock icon or the home screen go to the open tool, or to Merge.
    func receive(_ urls: [URL]) {
        if let current, !current.running { current.add(urls) } else { open(Toolbox.mergeAnything, adding: urls) }
    }

    var isRunning: Bool { sessions.values.contains(where: \.running) }
}
