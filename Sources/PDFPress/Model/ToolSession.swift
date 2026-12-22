import AppKit
import PDFKit
import SwiftUI

/// One open tool: its files, settings, progress and results.
@MainActor
final class ToolSession: ObservableObject, Identifiable {
    let tool: PDFTool
    nonisolated var id: String { tool.id }

    @Published var files: [FileEntry] = []
    @Published var selection = Set<UUID>()
    @Published var values: ToolValues { didSet { saveValues(oldValue) } }
    @Published var outputFolder: URL?
    @Published private(set) var running = false
    @Published private(set) var progress = 0.0
    @Published private(set) var status = ""
    @Published var report: ToolReport?
    /// Why the last run couldn't start or finish.
    @Published var problem: String?

    // Smart Sort, for tools where the order matters.
    @AppStorage("autoSort") var autoSort = true
    @AppStorage("reviewFirst") var reviewFirst = true

    // Pages arranged by hand, for tools that have a page plan.
    struct PageItem: Identifiable, Equatable { let id = UUID(); let file: UUID; var page: Int; var turn = 0 }
    @Published var showsPages = false
    @Published private(set) var pageItems: [PageItem] = []
    @Published private(set) var pagesEdited = false
    /// The PDF of each file whose pages are in `pageItems`.
    @Published private(set) var pdfs: [UUID: URL] = [:]
    /// The file being converted so its pages can be shown.
    @Published private(set) var preparing: String?
    private var prepareTask: Task<Void, Never>?

    private var roots: [URL] = []
    private var folderPinned = false
    private var namePinned = false
    private var settingName = false
    /// Once files are put in order by hand, adding more doesn't reshuffle them.
    private var orderedByHand = false
    private var task: Task<Void, Never>?

    init(_ tool: PDFTool) {
        self.tool = tool
        var v = tool.defaults
        if !AppModel.shared.headless {
            for o in tool.options where o.remembered {
                if let saved = UserDefaults.standard.string(forKey: Self.key(tool, o)) { v[o.key] = saved }
            }
        }
        values = v
    }

    private static func key(_ tool: PDFTool, _ o: ToolOption) -> String { "tool.\(tool.id).\(o.key)" }

    private func saveValues(_ old: ToolValues) {
        if values["name"] != old["name"], !settingName { namePinned = !values.trimmed("name").isEmpty }
        guard !AppModel.shared.headless else { return }
        for o in tool.options where o.remembered && values[o.key] != old[o.key] {
            UserDefaults.standard.set(values[o.key], forKey: Self.key(tool, o))
        }
    }

    var isOrdered: Bool { if case .list(true) = tool.layout { return true } else { return false } }
    /// Smart Sort is about lectures and chapters, so it's only for merging.
    var canSmartSort: Bool { tool.id.hasPrefix("merge") }
    var arrangesPages: Bool { tool.options.contains { $0.key == "plan" } }
    var totalPages: Int { files.reduce(0) { $0 + $1.pages } }
    var takesAddress: Bool { if case .address = tool.layout { return true } else { return false } }
    var canRun: Bool { !running && preparing == nil && (takesAddress ? !values.trimmed("url").isEmpty : !files.isEmpty) }

    // MARK: Files

    func openPanel() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = !tool.singleFile
        p.canChooseDirectories = !tool.singleFile
        p.canChooseFiles = true
        p.prompt = "Add"
        if p.runModal() == .OK { add(p.urls) }
    }

    func add(_ urls: [URL]) {
        guard !running, !takesAddress else { return }
        // Let a focused text field commit before the name changes under it.
        NSApp?.keyWindow?.makeFirstResponder(nil)
        var found: [URL] = [], newRoots: [URL] = [], skipped = 0
        for u in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            // Pages and Keynote documents can be folders in disguise.
            if isDir.boolValue, !tool.accepts.contains(u.ext) {
                found += scan(u)
                newRoots.append(u)
            } else if tool.accepts.contains(u.ext) {
                found.append(u)
                newRoots.append(u.deletingLastPathComponent())
            } else {
                skipped += 1
                AppModel.shared.log("Skipped \(u.lastPathComponent): \(tool.title) doesn't take this type of file")
            }
        }
        if tool.singleFile, let one = found.first {
            files = []; roots = []
            found = [one]
            for key in ["pages", "ranges"] where values.raw[key] != nil { values[key] = "" }
        }
        let have = Set(files.map { $0.url.standardizedFileURL.path })
        var seen = have
        let fresh = found.filter { !$0.lastPathComponent.hasPrefix("~$") && seen.insert($0.standardizedFileURL.path).inserted }
        problem = nil
        if fresh.isEmpty {
            if found.isEmpty { problem = skipped > 0 ? "\(tool.title) can't use \(skipped == 1 ? "that file" : "those files")." : "No files this tool can use were found there." }
            return
        }
        report = nil
        roots += newRoots
        files += fresh.map { FileEntry(url: $0) }
        updateOutput()
        Task { await inspectNew() }
    }

    /// Supported files in a folder, leaving out what PDF Press made earlier.
    private func scan(_ folder: URL) -> [URL] {
        // Text files count only when dropped one by one.
        let types = tool.accepts.subtracting(["txt", "md", "csv", "tsv", "html", "htm", "pdb", "prc", "ico"])
        var found: [URL] = []
        let en = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        while let f = en?.nextObject() as? URL {
            if OutputPlacer.isOurs(f) { en?.skipDescendants(); continue }
            if types.contains(f.ext) { found.append(f) }
        }
        return found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// Reads page counts and titles in the background, then puts the files in order.
    func inspectNew() async {
        for f in files where f.title.isEmpty && f.pages == 0 && !f.locked {
            let url = f.url
            let info = await Task.detached { () -> FileEntry in
                var e = FileEntry(url: url)
                e.number = LectureOrder.number(in: url.stem)
                if url.ext == "pdf" {
                    if PDFDocument(url: url)?.isLocked == true { e.locked = true } else if let s = PDFSummary(url: url) {
                        e.pages = s.pages
                        e.title = s.title
                        e.number = s.titleNumber ?? e.number
                    }
                } else {
                    let lines = await OfficeTitle.lines(url)
                    e.title = String(lines.prefix(3).joined(separator: " · ").prefix(140))
                    e.number = LectureOrder.number(inTitle: lines) ?? e.number
                }
                return e
            }.value
            guard let i = files.firstIndex(where: { $0.id == f.id }) else { continue }
            (files[i].pages, files[i].title, files[i].number, files[i].locked) = (max(info.pages, files[i].pages), info.title, info.number, info.locked)
        }
        if canSmartSort, autoSort, !orderedByHand, !running { smartSort() }
    }

    func smartSort() {
        orderedByHand = false
        files = LectureOrder.sorted(files, reviewFirst: reviewFirst)
        regroupPages()
    }

    func move(from: IndexSet, to: Int) {
        orderedByHand = true
        files.move(fromOffsets: from, toOffset: to)
        regroupPages()
    }

    func place(_ id: UUID, on target: UUID?) {
        orderedByHand = true
        files.place(id, with: selection, on: target)
        regroupPages()
    }

    func remove(_ ids: Set<UUID>) {
        files.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        pageItems.removeAll { ids.contains($0.file) }
        for id in ids { pdfs[id] = nil }
        problem = nil
        if files.isEmpty { clear() }
    }

    func clear() {
        files = []; selection = []; roots = []
        stopPreparing()
        pageItems = []; pdfs = [:]; pagesEdited = false; showsPages = false
        report = nil; problem = nil; outputFolder = nil
        folderPinned = false; namePinned = false; orderedByHand = false
        for o in tool.options where !o.remembered { values[o.key] = o.initial }
    }

    // MARK: Pages

    func editPages(_ change: (inout [PageItem]) -> Void) {
        let old = pageItems
        change(&pageItems)
        guard pageItems != old else { return }
        pagesEdited = true
        orderedByHand = true
    }

    func resetPages() {
        pagesEdited = false
        pageItems = files.flatMap { f in pdfs[f.id] == nil ? [] : (0..<f.pages).map { PageItem(file: f.id, page: $0) } }
    }

    /// Follows a new file order: each file's pages come together, in the order they had.
    private func regroupPages() {
        pageItems = files.flatMap { f in pageItems.filter { $0.file == f.id } }
    }

    /// Lists the pages of every file, converting the ones that aren't PDFs yet.
    func preparePages() {
        if preparing != nil, prepareTask?.isCancelled == false { return }
        let old = prepareTask
        prepareTask = Task {
            await old?.value
            await prepare()
        }
    }

    func stopPreparing() { prepareTask?.cancel() }

    private func prepare() async {
        defer { preparing = nil }
        var tried = Set<UUID>()
        while !Task.isCancelled, let f = files.first(where: { pdfs[$0.id] == nil && !$0.locked && !tried.contains($0.id) }) {
            tried.insert(f.id)
            preparing = f.name
            let context = JobContext(workDir: AppModel.shared.workDir, log: { line in Task { @MainActor in AppModel.shared.log(line) } }, progress: { _ in })
            do {
                let pdf = try await Converters.pdf(for: f.url, context: context)
                let count = try await Task.detached { try PDFDocument.open(pdf).pageCount }.value
                guard let i = files.firstIndex(where: { $0.id == f.id }) else { continue }
                files[i].pages = count
                files[i].error = nil
                pdfs[f.id] = pdf
                pageItems += (0..<count).map { PageItem(file: f.id, page: $0) }
                if !pagesEdited { regroupPages() }
            } catch {
                guard !Task.isCancelled, let i = files.firstIndex(where: { $0.id == f.id }) else { continue }
                if !files[i].locked { files[i].error = error.localizedDescription }
            }
        }
        // A plan given with --set, for the README screenshots.
        if !pagesEdited, !values["plan"].isEmpty, files.allSatisfy({ pdfs[$0.id] != nil }),
           let plan = try? Toolbox.PagePlan.parse(values["plan"], counts: files.map(\.pages)) {
            editPages { $0 = plan.map { PageItem(file: files[$0.file].id, page: $0.page, turn: $0.turn) } }
        }
    }

    /// The arrangement as the tool's `plan` setting. Files whose pages were never listed are used whole.
    private var pagePlan: String {
        let at = Dictionary(uniqueKeysWithValues: files.enumerated().map { ($1.id, $0) })
        let listed = pageItems.compactMap { p in at[p.file].map { Toolbox.PagePlan(file: $0, page: p.page, turn: p.turn) } }
        let whole = files.enumerated().filter { pdfs[$1.id] == nil }.map { "\($0.offset + 1):*" }
        return ([Toolbox.PagePlan.text(listed)] + whole).filter { !$0.isEmpty }.joined(separator: ",")
    }

    // MARK: Output

    private func updateOutput() {
        if !folderPinned { outputFolder = OutputPlacer.defaultFolder(for: files.map(\.url), roots: roots) }
        if values.raw["name"] != nil, !namePinned, let outputFolder {
            settingName = true
            values["name"] = outputFolder.lastPathComponent
            settingName = false
        }
    }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Choose"
        p.directoryURL = outputFolder
        if p.runModal() == .OK, let url = p.url { setFolder(url) }
    }

    func setFolder(_ url: URL) {
        outputFolder = url
        folderPinned = true
    }

    // MARK: Run

    func start() {
        guard canRun, SetupModel.shared.missing(for: tool, files: files.map(\.url)).isEmpty else { return }
        NSApp?.keyWindow?.makeFirstResponder(nil)
        task = Task { await run() }
    }

    func cancel() {
        status = "Stopping…"
        task?.cancel()
    }

    func run() async {
        let app = AppModel.shared
        guard let folder = outputFolder ?? (takesAddress ? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first : nil) else {
            problem = "Choose where to save first."
            return
        }
        running = true; progress = 0; status = "Starting"; problem = nil; report = nil
        for i in files.indices { files[i].error = nil }
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: tool.title)
        let staging = app.workDir.appendingPathComponent("out-\(UUID().uuidString)", isDirectory: true)
        defer {
            running = false
            ProcessInfo.processInfo.endActivity(activity)
            try? FileManager.default.removeItem(at: staging)
        }
        let inputs = files.map(\.url)
        var values = values
        if pagesEdited { values["plan"] = pagePlan }
        let context = JobContext(
            workDir: app.workDir,
            log: { line in Task { @MainActor in app.log(line) } },
            progress: { [weak self] f in Task { @MainActor in if let self, self.running { self.progress = max(self.progress, min(f, 1)) } } },
            status: { [weak self] s in Task { @MainActor in if let self, self.running { self.status = s } } })
        app.log("▶ \(tool.title)")
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            var result = try await tool.run(ToolJob(files: inputs, values: values, staging: staging, context: context))
            try Task.checkCancellation()
            result.outputs = try OutputPlacer.place(result.outputs, tool: tool, in: folder, staging: staging, inputs: inputs)
            for f in result.failures {
                if let i = files.firstIndex(where: { $0.url == f.file }) { files[i].error = f.message }
            }
            for o in result.outputs { app.log("✓ \(o.url.path)  \(o.note)") }
            if result.outputs.isEmpty {
                problem = result.headline.isEmpty ? (result.failures.first?.message ?? "Nothing was made.") : result.headline
            } else {
                report = result
            }
        } catch {
            if Task.isCancelled || error is CancellationError {
                app.log("Stopped. Nothing was saved.")
            } else {
                problem = error.localizedDescription
                app.log("✗ \(error.localizedDescription)")
            }
        }
        if !NSApplicationActive { NSApp?.requestUserAttention(.informationalRequest) }
    }

    private var NSApplicationActive: Bool { AppModel.shared.headless || NSApp?.isActive ?? true }

    /// A picture of one page as it will come out with the current settings.
    nonisolated static func preview(_ tool: PDFTool, file: URL, values: ToolValues, page: Int) async throws -> CGImage {
        let staging = await AppModel.shared.workDir.appendingPathComponent("preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let context = JobContext(workDir: staging, log: { _ in }, progress: { _ in }, onlyPage: page)
        let report = try await tool.run(ToolJob(files: [file], values: values, staging: staging, context: context))
        if let f = report.failures.first { throw ToolError(f.message) }
        guard let out = report.outputs.first, let image = PDFDocument(url: out.url)?.page(at: 0)?.rendered(dpi: 130) else { throw ToolError("No preview") }
        return image
    }
}
