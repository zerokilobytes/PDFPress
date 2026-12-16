import AppKit
import SwiftUI

/// The file list, output settings and status. Convert and Merge live in
/// AppModel+Convert.swift and AppModel+Merge.swift.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    static let individualFolderName = "Individual PDFs"
    static let mergedFolderName = "Merged"
    static let idleStatus = "Drop files or a folder to get started"

    /// Types picked up when a folder is dropped. Text-like files only count when dropped
    /// one by one, so a .txt from an earlier run isn't added back in.
    static var folderTypes: Set<String> {
        Converters.inputExtensions.subtracting(["txt", "md", "csv", "html", "htm"])
    }

    @Published var items: [DocItem] = []
    @Published var selection = Set<UUID>()
    @Published var logLines: [String] = []
    @Published var busy = false
    @Published var progress: Double = 0
    @Published var status = AppModel.idleStatus
    @Published var outputName = ""
    @Published var outputFolder: URL?
    @Published var outputs: [OutputFile] = []

    // Remembered between runs. The output folder is not: it follows the files.
    @Published var enabledExports: Set<String> {
        didSet {
            guard !headless else { return }   // the self-test doesn't change saved settings
            for e in Exporters.all { UserDefaults.standard.set(enabledExports.contains(e.id), forKey: e.id) }
        }
    }
    @Published var autoSort = pref("autoSort", true) { didSet { UserDefaults.standard.set(autoSort, forKey: "autoSort") } }
    @Published var reviewFirst = pref("reviewFirst", true) { didSet { UserDefaults.standard.set(reviewFirst, forKey: "reviewFirst") } }

    /// Set by the self-test: print the log and don't open Finder.
    var headless = false
    /// Scratch space for converted files; deleted when the app quits.
    let workDir: URL
    var dropRoots: [URL] = []
    var folderPinned = false
    var namePinned = false

    var setup: SetupModel { .shared }

    private static func pref(_ key: String, _ fallback: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? fallback
    }

    init() {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PDFPress-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        enabledExports = Set(Exporters.all.filter { Self.pref($0.id, $0.defaultEnabled) }.map(\.id))
    }

    func log(_ s: String) {
        if headless { print(s) }
        logLines.append(s)
        if logLines.count > 3000 { logLines.removeFirst(1000) }
    }

    func index(_ id: UUID) -> Int? { items.firstIndex { $0.id == id } }

    // MARK: Step state

    var toConvertCount: Int { items.filter { $0.state == .needsConversion || $0.isFailed }.count }
    var totalPages: Int { items.reduce(0) { $0 + $1.pages } }

    var canConvert: Bool {
        setup.isReady && !setup.isInstalling && !busy && !items.isEmpty && outputFolder != nil
    }
    var canMerge: Bool {
        canConvert && items.allSatisfy { $0.state == .ready }
    }
    /// Which step button is highlighted: 1 = Convert, 2 = Merge.
    var nextStep: Int { items.isEmpty ? 0 : (items.allSatisfy { $0.state == .ready } ? 2 : 1) }

    func updateStatus() {
        guard !busy else { return }
        if items.isEmpty { status = Self.idleStatus; return }
        let failed = items.filter(\.isFailed).count
        let toConvert = toConvertCount
        if failed > 0 {
            status = "\(failed) file\(failed == 1 ? "" : "s") failed to convert. Hover over the red icon to see why."
        } else if toConvert > 0 {
            status = "\(items.count) files · \(toConvert) need converting. Next: ① Convert"
        } else {
            status = "\(items.count) PDFs ready · \(totalPages) pages. Next: ② Merge"
        }
    }

    // MARK: Output location

    func setOutputName(_ name: String) {
        guard name != outputName else { return }
        outputName = name
        namePinned = !name.isEmpty   // clearing the field goes back to the folder's name
    }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Choose"
        if let f = outputFolder { p.directoryURL = f }
        if p.runModal() == .OK, let url = p.url {
            outputFolder = url
            folderPinned = true
            if !namePinned { outputName = url.lastPathComponent }
        }
    }

    /// The folder all the files came from, or the folder that was dropped.
    /// Files from different folders: the deepest folder they share.
    func updateDefaultOutput() {
        guard !folderPinned, let first = dropRoots.first else { return }
        var common = first.standardizedFileURL.pathComponents
        for root in dropRoots.dropFirst() {
            let comps = root.standardizedFileURL.pathComponents
            var n = 0
            while n < min(common.count, comps.count) && common[n] == comps[n] { n += 1 }
            common = Array(common.prefix(n))
        }
        guard !common.isEmpty else { return }
        let folder = URL(fileURLWithPath: NSString.path(withComponents: common), isDirectory: true)
        outputFolder = folder
        if !namePinned { outputName = folder.lastPathComponent }
    }

    var baseName: String {
        let b = outputName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return b.isEmpty ? "Combined" : b
    }

    // MARK: File helpers

    func unique(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        let dir = url.deletingLastPathComponent()
        var n = 2
        while true {
            let c = dir.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            if !fm.fileExists(atPath: c.path) { return c }
            n += 1
        }
    }

    /// Inside our own output folders a re-run replaces its earlier result instead of adding "name 2".
    func replacing(_ url: URL) -> URL {
        try? FileManager.default.removeItem(at: url)
        return url
    }

    func fileSize(_ url: URL) -> String {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func record(_ url: URL, _ note: String) {
        outputs.append(OutputFile(url: url, note: note))
        log("✓ \(url.path)  \(note)")
    }

    func fail(_ message: String) {
        log("✗ " + message)
        status = "Something went wrong. Open the log for details."
        progress = 0
    }

    /// Lets converters and exporters log and report progress back on the main thread.
    func jobContext(progress: @escaping @MainActor (Double) -> Void = { _ in }) -> JobContext {
        JobContext(
            workDir: workDir,
            log: { [weak self] line in Task { @MainActor in self?.log(line) } },
            progress: { fraction in Task { @MainActor in progress(fraction) } }
        )
    }
}
