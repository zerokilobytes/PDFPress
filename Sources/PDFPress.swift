// PDF Press — drag in Office files, images and PDFs; get one ordered PDF,
// smaller copies and a text version. Runs LibreOffice, Poppler and
// Ghostscript (installed with Homebrew) behind the scenes.

import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers

// MARK: - External tools

enum Tools {
    static let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    static func path(_ name: String) -> String? {
        let fm = FileManager.default
        for d in dirs {
            let p = "\(d)/\(name)"
            if fm.isExecutableFile(atPath: p) { return p }
        }
        if name == "soffice" {
            let p = "/Applications/LibreOffice.app/Contents/MacOS/soffice"
            if fm.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (dirs + [env["PATH"] ?? ""]).joined(separator: ":")
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        env["NONINTERACTIVE"] = "1"
        return env
    }
}

final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var partial = ""

    func append(_ d: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        data.append(d)
        partial += String(decoding: d, as: UTF8.self)
        var parts = partial.components(separatedBy: CharacterSet.newlines)
        partial = parts.removeLast()
        return parts.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    func finish(_ d: Data) -> String {
        lock.lock(); defer { lock.unlock() }
        data.append(d)
        return String(decoding: data, as: UTF8.self)
    }
}

struct ProcResult {
    let status: Int32
    let output: String
    var ok: Bool { status == 0 }
}

func runTool(_ exe: String, _ args: [String], onLine: (@Sendable (String) -> Void)? = nil) async -> ProcResult {
    await withCheckedContinuation { cont in
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = Tools.environment
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        let buf = OutputBuffer()
        let reader = pipe.fileHandleForReading
        reader.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            for line in buf.append(d) { onLine?(line) }
        }
        p.terminationHandler = { proc in
            reader.readabilityHandler = nil
            let rest = reader.readDataToEndOfFile()
            cont.resume(returning: ProcResult(status: proc.terminationStatus, output: buf.finish(rest)))
        }
        do { try p.run() } catch {
            reader.readabilityHandler = nil
            cont.resume(returning: ProcResult(status: -1, output: error.localizedDescription))
        }
    }
}

// MARK: - Model

enum ItemState: Equatable {
    case needsConversion, queued, converting, ready, failed(String)
}

struct DocItem: Identifiable, Equatable {
    let id = UUID()
    let source: URL
    var pdf: URL?
    var savedCopy: URL?
    var pages = 0
    var title = ""
    var number: Int?
    var state: ItemState

    var name: String { source.lastPathComponent }
    var isPDF: Bool { source.pathExtension.lowercased() == "pdf" }
    var isBusy: Bool { state == .queued || state == .converting }
    var isFailed: Bool { if case .failed = state { return true } else { return false } }
}

struct Dependency: Identifiable {
    let id: String
    let label: String
    let tools: [String]
    let brewArgs: [String]
    var installed = false
}

struct OutputFile: Identifiable {
    let id = UUID()
    let url: URL
    let note: String
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    static let supported: Set<String> = [
        "pdf",
        "ppt", "pptx", "pps", "ppsx", "pot", "potx", "odp",
        "doc", "docx", "dot", "dotx", "odt", "rtf", "txt", "md", "html", "htm",
        "xls", "xlsx", "ods", "csv",
        "png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff", "webp", "svg",
    ]
    static let individualFolderName = "Individual PDFs"
    static let mergedFolderName = "Merged"

    @Published var items: [DocItem] = []
    @Published var selection = Set<UUID>()
    @Published var deps: [Dependency] = []
    @Published var logLines: [String] = []
    @Published var busy = false
    @Published var installing = false
    @Published var progress: Double = 0
    @Published var status = "Drop files or a folder to get started"
    @Published var outputName = ""
    @Published var outputFolder: URL?
    @Published var outputs: [OutputFile] = []

    // Remembered between runs (the output folder is not: it follows the files).
    @Published var makeSmall = pref("makeSmall", true) { didSet { save("makeSmall", makeSmall) } }
    @Published var makeSmallest = pref("makeSmallest", false) { didSet { save("makeSmallest", makeSmallest) } }
    @Published var makeText = pref("makeText", true) { didSet { save("makeText", makeText) } }
    @Published var autoSort = pref("autoSort", true) { didSet { save("autoSort", autoSort) } }
    @Published var reviewFirst = pref("reviewFirst", true) { didSet { save("reviewFirst", reviewFirst) } }

    var headless = false
    let workDir: URL
    private var dropRoots: [URL] = []
    private var folderPinned = false
    private var namePinned = false

    private static func pref(_ key: String, _ fallback: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? fallback
    }
    private func save(_ key: String, _ value: Bool) { UserDefaults.standard.set(value, forKey: key) }

    init() {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PDFPress-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        refreshDeps()
    }

    // MARK: Dependencies

    var missingDeps: [Dependency] { deps.filter { !$0.installed } }
    var brewPath: String? { Tools.path("brew") }

    func refreshDeps() {
        deps = [
            Dependency(id: "libreoffice", label: "LibreOffice (converts Office files)",
                       tools: ["soffice"], brewArgs: ["install", "--cask", "libreoffice"]),
            Dependency(id: "poppler", label: "Poppler (merges PDFs, extracts text)",
                       tools: ["pdfunite", "pdftotext"], brewArgs: ["install", "poppler"]),
            Dependency(id: "ghostscript", label: "Ghostscript (shrinks PDFs)",
                       tools: ["gs"], brewArgs: ["install", "ghostscript"]),
        ].map { d in
            var d = d
            d.installed = d.tools.allSatisfy { Tools.path($0) != nil }
            return d
        }
    }

    func installMissing() async {
        guard let brew = brewPath else {
            log("Homebrew isn't installed. Get it from https://brew.sh, then click Recheck.")
            return
        }
        installing = true
        for d in missingDeps {
            status = "Installing \(d.label)…"
            log("$ brew \(d.brewArgs.joined(separator: " "))")
            let r = await runTool(brew, d.brewArgs) { [weak self] line in
                Task { @MainActor in self?.log(line) }
            }
            log(r.ok ? "✓ Installed \(d.id)" : "✗ Installing \(d.id) failed (exit \(r.status))")
        }
        refreshDeps()
        installing = false
        status = missingDeps.isEmpty ? "All tools are installed" : "Some tools are still missing. Open the log for details."
    }

    func log(_ s: String) {
        if headless { print(s) }
        logLines.append(s)
        if logLines.count > 3000 { logLines.removeFirst(1000) }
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
    private func updateDefaultOutput() {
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

    // MARK: Adding files

    func openPanel() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.prompt = "Add"
        if p.runModal() == .OK { add(p.urls) }
    }

    /// Picked up when a folder is dropped. Text-like files only count when dropped one by one,
    /// so a .txt from an earlier run isn't added back in.
    static let folderTypes = supported.subtracting(["txt", "md", "csv", "html", "htm"])

    func add(_ urls: [URL]) {
        // Let a focused text field commit before the name changes under it.
        NSApp?.keyWindow?.makeFirstResponder(nil)
        let fm = FileManager.default
        var files: [URL] = []
        var roots: [URL] = []
        let skipDirs = Set([Self.individualFolderName, Self.mergedFolderName])
        for u in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                var found: [URL] = []
                let en = fm.enumerator(at: u, includingPropertiesForKeys: nil,
                                       options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let f = en?.nextObject() as? URL {
                    // Don't pick up what an earlier run created.
                    if skipDirs.contains(f.lastPathComponent) { en?.skipDescendants(); continue }
                    if Self.folderTypes.contains(f.pathExtension.lowercased()) { found.append(f) }
                }
                files += found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                roots.append(u)
            } else if Self.supported.contains(u.pathExtension.lowercased()) {
                files.append(u)
                roots.append(u.deletingLastPathComponent())
            } else {
                log("Skipped \(u.lastPathComponent): file type not supported")
            }
        }

        let existing = Set(items.map { $0.source.standardizedFileURL.path })
        var newIDs: [UUID] = []
        for f in files where !existing.contains(f.standardizedFileURL.path) && !f.lastPathComponent.hasPrefix("~$") {
            let isPDF = f.pathExtension.lowercased() == "pdf"
            var item = DocItem(source: f, state: isPDF ? .ready : .needsConversion)
            if isPDF { item.pdf = f }
            items.append(item)
            newIDs.append(item.id)
        }
        guard !newIDs.isEmpty else { return }

        dropRoots += roots
        updateDefaultOutput()
        outputs = []
        progress = 0
        for id in newIDs { inspect(id) }
        if autoSort { smartSort() }
        log("Added \(newIDs.count) file\(newIDs.count == 1 ? "" : "s")")
        updateStatus()
    }

    func remove(_ ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        updateStatus()
    }

    func clear() {
        items = []
        selection = []
        outputs = []
        dropRoots = []
        outputName = ""
        outputFolder = nil
        folderPinned = false
        namePinned = false
        progress = 0
        status = "Drop files or a folder to get started"
    }

    func move(_ id: UUID, toTop: Bool) {
        guard let i = index(id) else { return }
        let it = items.remove(at: i)
        if toTop { items.insert(it, at: 0) } else { items.append(it) }
    }

    private func index(_ id: UUID) -> Int? { items.firstIndex { $0.id == id } }

    // MARK: Step state

    var toConvertCount: Int { items.filter { $0.state == .needsConversion || $0.isFailed }.count }
    var isConverting: Bool { items.contains { $0.isBusy } }
    var canConvert: Bool { !busy && !installing && !items.isEmpty && outputFolder != nil }
    var canMerge: Bool {
        !busy && !installing && !items.isEmpty && outputFolder != nil
            && items.allSatisfy { $0.state == .ready }
    }
    var nextStep: Int { items.isEmpty ? 0 : (canMerge ? 2 : 1) }
    var totalPages: Int { items.reduce(0) { $0 + $1.pages } }

    func updateStatus() {
        guard !busy else { return }
        if items.isEmpty { status = "Drop files or a folder to get started"; return }
        let n = toConvertCount
        let failed = items.filter(\.isFailed).count
        if failed > 0 {
            status = "\(failed) file\(failed == 1 ? "" : "s") failed to convert. Hover over the red icon to see why."
        } else if n > 0 {
            status = "\(items.count) files · \(n) need converting. Next: ① Convert"
        } else {
            status = "\(items.count) PDFs ready · \(totalPages) pages. Next: ② Merge"
        }
    }

    // MARK: Ordering

    static func lectureNumber(in s: String, atStart: Bool = false) -> Int? {
        let text = s.replacingOccurrences(of: "_", with: " ")
        let pattern = (atStart ? "^" : "") + #"(?i)\b(?:modules?|weeks?|lectures?|chapters?|units?|lessons?|wk|lec)\b\.?\s*[-:#]?\s*(\d{1,3})\b"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return Int(text[r])
    }

    /// Reads page count, title and lecture number. Before conversion only the file name is known.
    private func inspect(_ id: UUID) {
        guard let i = index(id) else { return }
        let item = items[i]
        let fromName = Self.lectureNumber(in: item.source.deletingPathExtension().lastPathComponent)
        guard let pdf = item.pdf, let doc = PDFDocument(url: pdf) else {
            items[i].number = fromName
            return
        }
        var text = ""
        for p in 0..<min(2, doc.pageCount) { text += (doc.page(at: p)?.string ?? "") + "\n" }
        let lines = text.replacingOccurrences(of: "\u{FFFC}", with: "")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        // Trust only short, title-style lines that start with Week/Module/Lecture…
        // ("Module 1:"), not body text like "chapter 12 of the book".
        let titleNumber = lines.prefix(8)
            .filter { $0.count <= 40 }
            .lazy.compactMap { Self.lectureNumber(in: $0, atStart: true) }.first
        items[i].pages = doc.pageCount
        items[i].title = String(lines.prefix(3).joined(separator: " · ").prefix(140))
        items[i].number = titleNumber ?? fromName
    }

    func smartSort() {
        let extras = ["cheat", "example", "rules", "reference", "worksheet", "exercise", "handout", "quiz", "solution"]
        func key(_ it: DocItem) -> (Int, Int, Int) {
            let hay = (it.name + " " + it.title).lowercased()
            let review = reviewFirst && hay.contains("review")
            let group = review ? 0 : (it.number == nil ? 2 : 1)
            let extra = extras.contains { hay.contains($0) } ? 1 : 0
            return (group, it.number ?? Int.max, extra)
        }
        items.sort { a, b in
            let ka = key(a), kb = key(b)
            if ka != kb { return ka < kb }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    // MARK: Helpers

    private func unique(_ url: URL) -> URL {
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
    private func replacing(_ url: URL) -> URL {
        try? FileManager.default.removeItem(at: url)
        return url
    }

    /// The .txt sits in the user's folder: replace it only if it's one we wrote.
    private func textDestination(_ url: URL) -> URL {
        guard let h = try? FileHandle(forReadingFrom: url) else { return url }
        defer { try? h.close() }
        let head = String(decoding: h.readData(ofLength: 24), as: UTF8.self)
        return head.hasPrefix("===== Page 1 =====") ? replacing(url) : unique(url)
    }

    private func fileSize(_ url: URL) -> String {
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func record(_ url: URL, _ note: String) {
        outputs.append(OutputFile(url: url, note: note))
        log("✓ \(url.path)  \(note)")
    }

    private func fail(_ message: String) {
        log("✗ " + message)
        status = "Something went wrong. Open the log for details."
        progress = 0
    }

    private var baseName: String {
        let b = outputName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return b.isEmpty ? "Combined" : b
    }

    // MARK: Step 1 — Convert

    /// Converts everything that isn't a PDF yet and saves every file, in list order,
    /// into "<output>/Individual PDFs/".
    func convert() async {
        guard let outDir = outputFolder, !items.isEmpty else { return }
        if toConvertCount > 0 && Tools.path("soffice") == nil {
            return fail("LibreOffice isn't installed. Use the Install button at the top.")
        }
        busy = true
        defer { busy = false; updateStatus() }
        outputs = []
        progress = 0

        let folder = outDir.appendingPathComponent(Self.individualFolderName, isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            return fail("Couldn't create \(folder.path): \(error.localizedDescription)")
        }
        for i in items.indices where items[i].state == .needsConversion || items[i].isFailed {
            items[i].state = .queued
        }

        let ids = items.map(\.id)
        var saved = 0
        for (n, id) in ids.enumerated() {
            progress = Double(n) / Double(ids.count)
            guard let i = index(id) else { continue }
            if items[i].state == .queued { await convertOne(id) }
            guard let j = index(id), items[j].state == .ready, let pdf = items[j].pdf else { continue }
            if let copy = items[j].savedCopy, FileManager.default.fileExists(atPath: copy.path) {
                saved += 1
                continue
            }
            status = "Saving \(items[j].name)…"
            let dest = replacing(folder.appendingPathComponent(items[j].source.deletingPathExtension().lastPathComponent)
                .appendingPathExtension("pdf"))
            do {
                try FileManager.default.copyItem(at: pdf, to: dest)
                items[j].savedCopy = dest
                saved += 1
            } catch {
                log("✗ Couldn't save \(dest.lastPathComponent): \(error.localizedDescription)")
            }
        }
        progress = 1
        if autoSort { smartSort() }
        record(folder, "\(saved) PDF\(saved == 1 ? "" : "s")")
    }

    private func convertOne(_ id: UUID) async {
        guard let i = index(id), let soffice = Tools.path("soffice") else { return }
        items[i].state = .converting
        let item = items[i]
        status = "Converting \(item.name)…"
        let outDir = workDir.appendingPathComponent(id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let profile = workDir.appendingPathComponent("lo-profile", isDirectory: true).absoluteString
        log("Converting \(item.name)")
        let r = await runTool(soffice, [
            "-env:UserInstallation=\(profile)", "--headless", "--norestore",
            "--convert-to", "pdf", "--outdir", outDir.path, item.source.path,
        ])
        let expected = outDir.appendingPathComponent(item.source.deletingPathExtension().lastPathComponent + ".pdf")
        guard let j = index(id) else { return }
        if FileManager.default.fileExists(atPath: expected.path), PDFDocument(url: expected) != nil {
            items[j].pdf = expected
            items[j].state = .ready
            inspect(id)
        } else {
            items[j].state = .failed("Couldn't convert this file")
            log("✗ \(item.name) couldn't be converted\n\(r.output.suffix(1500))")
        }
    }

    // MARK: Step 2 — Merge

    /// Merges the list (in its current order) into "<output>/Merged/<name>.pdf",
    /// plus optional smaller copies there and a text version in "<output>/".
    func merge() async {
        let docs = items.filter { $0.state == .ready && $0.pdf != nil }
        guard let outDir = outputFolder, !docs.isEmpty, docs.count == items.count else { return }
        busy = true
        defer { busy = false }
        outputs = []
        let base = baseName
        let steps = 1 + (makeText ? 1 : 0) + (makeSmall ? 1 : 0) + (makeSmallest ? 1 : 0)
        var done = 0.0
        func step(_ fraction: Double = 0) { progress = min(1, (done + fraction) / Double(steps)) }
        step()

        let folder = outDir.appendingPathComponent(Self.mergedFolderName, isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            return fail("Couldn't create \(folder.path): \(error.localizedDescription)")
        }

        status = "Merging \(docs.count) files…"
        let merged = replacing(folder.appendingPathComponent(base).appendingPathExtension("pdf"))
        if docs.count == 1 {
            do { try FileManager.default.copyItem(at: docs[0].pdf!, to: merged) } catch {
                return fail("Couldn't save \(merged.lastPathComponent): \(error.localizedDescription)")
            }
        } else {
            guard let pdfunite = Tools.path("pdfunite") else { return fail("pdfunite is missing. Install Poppler first.") }
            let r = await runTool(pdfunite, docs.map { $0.pdf!.path } + [merged.path])
            guard FileManager.default.fileExists(atPath: merged.path) else { return fail("Merging failed:\n\(r.output)") }
        }
        let pages = docs.reduce(0) { $0 + $1.pages }
        record(merged, "\(fileSize(merged)) · \(pages) pages")
        done += 1; step()

        let mergedName = merged.deletingPathExtension().lastPathComponent
        if makeText {
            status = "Extracting text…"
            let dest = textDestination(outDir.appendingPathComponent(mergedName).appendingPathExtension("txt"))
            if await writeText(from: merged, to: dest) { record(dest, "\(fileSize(dest)) · text") }
            done += 1; step()
        }
        for (on, preset, suffix, note) in [(makeSmall, "ebook", "small", "good quality"),
                                           (makeSmallest, "screen", "smallest", "lower-quality images")] where on {
            status = "Compressing (\(suffix))…"
            let dest = replacing(folder.appendingPathComponent("\(mergedName) - \(suffix)").appendingPathExtension("pdf"))
            if await compress(merged, to: dest, preset: preset, pages: pages, onProgress: { step($0) }) {
                record(dest, "\(fileSize(dest)) · \(note)")
            }
            done += 1; step()
        }

        progress = 1
        status = "Done: saved to \(Self.mergedFolderName)/\(makeText ? " and the .txt next to it" : "")"
        if !headless {
            NSWorkspace.shared.activateFileViewerSelecting(outputs.map(\.url))
        }
    }

    private func writeText(from pdf: URL, to dest: URL) async -> Bool {
        guard let pdftotext = Tools.path("pdftotext") else { fail("pdftotext is missing. Install Poppler first."); return false }
        let tmp = workDir.appendingPathComponent(UUID().uuidString + ".txt")
        let r = await runTool(pdftotext, ["-layout", pdf.path, tmp.path])
        guard let raw = try? String(contentsOf: tmp, encoding: .utf8) else {
            log("✗ Text extraction failed: \(r.output)")
            return false
        }
        var pages = raw.components(separatedBy: "\u{0C}")
        if pages.count > 1, pages.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { pages.removeLast() }
        var out = ""
        for (i, p) in pages.enumerated() {
            out += "===== Page \(i + 1) =====\n\n" + p.trimmingCharacters(in: .newlines) + "\n\n"
        }
        do { try out.write(to: dest, atomically: true, encoding: .utf8) } catch {
            log("✗ Couldn't save \(dest.lastPathComponent): \(error.localizedDescription)")
            return false
        }
        try? FileManager.default.removeItem(at: tmp)
        return true
    }

    private func compress(_ pdf: URL, to dest: URL, preset: String, pages: Int,
                          onProgress: @escaping @MainActor (Double) -> Void) async -> Bool {
        guard let gs = Tools.path("gs") else { fail("Ghostscript is missing. Install it first."); return false }
        let r = await runTool(gs, [
            "-dNOPAUSE", "-dBATCH", "-dSAFER", "-sDEVICE=pdfwrite", "-dCompatibilityLevel=1.5",
            "-dPDFSETTINGS=/\(preset)", "-dDetectDuplicateImages=true",
            "-sOutputFile=\(dest.path)", pdf.path,
        ]) { line in
            guard line.hasPrefix("Page "), let n = Int(line.dropFirst(5).trimmingCharacters(in: .whitespaces)) else { return }
            Task { @MainActor in onProgress(Double(n) / Double(max(pages, 1))) }
        }
        guard r.ok, FileManager.default.fileExists(atPath: dest.path) else {
            log("✗ Compression failed:\n\(r.output.suffix(2000))")
            return false
        }
        return true
    }
}

// MARK: - Views

struct ContentView: View {
    @EnvironmentObject var m: AppModel
    @State private var dropTargeted = false
    @State private var showLog = false

    var body: some View {
        VStack(spacing: 0) {
            if !m.missingDeps.isEmpty { DependencyBanner() }
            HStack(spacing: 0) {
                filesPane.frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                OptionsPane().frame(width: 340)
            }
            Divider()
            footer
            if showLog {
                Divider()
                LogView().frame(height: 170)
            }
        }
        .frame(minWidth: 900, minHeight: 620)
    }

    private var filesPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Files").font(.headline)
                if !m.items.isEmpty {
                    Text("\(m.items.count)\(m.totalPages > 0 ? " · \(m.totalPages) pages" : "")").foregroundStyle(.secondary)
                }
                Spacer()
                Button { m.openPanel() } label: { Label("Add…", systemImage: "plus") }
                    .disabled(m.busy)
                Button { m.smartSort() } label: { Label("Smart Sort", systemImage: "arrow.up.arrow.down") }
                    .disabled(m.items.count < 2 || m.busy)
                    .help("Order by the Week / Module / Lecture number on each title slide, falling back to the file name")
                Button(role: .destructive) { m.clear() } label: { Label("Clear", systemImage: "trash") }
                    .disabled(m.items.isEmpty || m.busy)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()

            ZStack {
                if m.items.isEmpty {
                    DropPlaceholder(targeted: dropTargeted)
                } else {
                    List(selection: $m.selection) {
                        ForEach(Array(m.items.enumerated()), id: \.element.id) { idx, item in
                            ItemRow(index: idx, item: item)
                                .tag(item.id)
                                .contextMenu {
                                    Button("Move to Top") { m.move(item.id, toTop: true) }
                                    Button("Move to Bottom") { m.move(item.id, toTop: false) }
                                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.source]) }
                                    Divider()
                                    Button("Remove") { m.remove(m.selection.contains(item.id) ? m.selection : [item.id]) }
                                }
                        }
                        .onMove { m.items.move(fromOffsets: $0, toOffset: $1) }
                    }
                    .disabled(m.busy)
                    .onDeleteCommand { m.remove(m.selection) }
                    .overlay(alignment: .bottom) {
                        Text("Drag rows to reorder · Press Delete to remove")
                            .font(.caption).foregroundStyle(.secondary)
                            .padding(6).background(.bar, in: Capsule()).padding(8)
                    }
                }
                if dropTargeted && !m.items.isEmpty {
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.accentColor, lineWidth: 3)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard !m.busy else { return false }
                m.add(urls)
                return true
            } isTargeted: { dropTargeted = $0 }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if m.busy || m.installing {
                ProgressView(value: m.progress).frame(width: 180)
            }
            Text(m.status).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button(showLog ? "Hide Log" : "Show Log") { showLog.toggle() }
                .buttonStyle(.link)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

struct DropPlaceholder: View {
    let targeted: Bool
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.and.arrow.down.on.square")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(targeted ? Color.accentColor : .secondary)
            Text("Drop files or a folder here").font(.title2.weight(.semibold))
            Text("PowerPoint, Word, Excel, images and PDFs.\nNothing happens until you choose a step on the right.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Choose Files…") { AppModel.shared.openPanel() }
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.4))
                .background(RoundedRectangle(cornerRadius: 16).fill(targeted ? Color.accentColor.opacity(0.08) : .clear))
                .padding(20)
        )
    }
}

struct ItemRow: View {
    let index: Int
    let item: DocItem

    var body: some View {
        HStack(spacing: 10) {
            Text("\(index + 1)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.source.path))
                .resizable()
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Text(item.title.isEmpty ? subtitle : item.title)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let n = item.number {
                Text("#\(n)")
                    .font(.caption.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                    .help("Detected Week / Module / Lecture number")
            }
            stateView.frame(width: 70, alignment: .trailing)
        }
        .padding(.vertical, 3)
    }

    private var subtitle: String {
        switch item.state {
        case .needsConversion: return "Needs converting"
        case .queued: return "Waiting…"
        case .converting: return "Converting…"
        case .ready: return ""
        case .failed(let msg): return msg
        }
    }

    @ViewBuilder private var stateView: some View {
        switch item.state {
        case .needsConversion:
            Text("to convert").font(.caption).foregroundStyle(.secondary)
        case .queued:
            Image(systemName: "clock").foregroundStyle(.secondary)
        case .converting:
            ProgressView().controlSize(.small)
        case .ready:
            HStack(spacing: 4) {
                Text("\(item.pages) p").monospacedDigit().foregroundStyle(.secondary)
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        case .failed(let msg):
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).help(msg)
        }
    }
}

struct StepButton: View {
    let title: String
    let systemImage: String
    let primary: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        if primary {
            Button(action: action) { Label(title, systemImage: systemImage).frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(!enabled)
        } else {
            Button(action: action) { Label(title, systemImage: systemImage).frame(maxWidth: .infinity) }
                .buttonStyle(.bordered).controlSize(.large).disabled(!enabled)
        }
    }
}

struct OptionsPane: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        Form {
            Section("Output") {
                TextField("Name", text: Binding(get: { m.outputName }, set: { m.setOutputName($0) }),
                          prompt: Text("Combined"))
                LabeledContent("Save to") {
                    HStack {
                        Text(m.outputFolder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "Add files first")
                            .lineLimit(1).truncationMode(.head)
                            .foregroundStyle(.secondary)
                        Button("Change…") { m.chooseFolder() }.disabled(m.busy)
                    }
                }
            }

            Section {
                StepButton(title: m.toConvertCount > 0 ? "Convert \(m.toConvertCount) file\(m.toConvertCount == 1 ? "" : "s")" : "Save individual PDFs",
                           systemImage: "doc.badge.arrow.up",
                           primary: m.nextStep == 1, enabled: m.canConvert) {
                    Task { await m.convert() }
                }
                Text("Each file is saved as its own PDF in \(AppModel.individualFolderName)/.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("① Convert")
            }

            Section {
                Toggle("Smaller copy (good quality)", isOn: $m.makeSmall)
                Toggle("Smallest copy (lower-quality images)", isOn: $m.makeSmallest)
                Toggle("Text file (.txt) with page markers", isOn: $m.makeText)
                StepButton(title: "Merge in list order", systemImage: "square.stack.3d.down.right",
                           primary: m.nextStep == 2, enabled: m.canMerge) {
                    Task { await m.merge() }
                }
                Text(m.canMerge || m.items.isEmpty
                     ? "PDFs go in \(AppModel.mergedFolderName)/. The .txt file goes next to that folder."
                     : "Convert first: every file needs to be a PDF.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("② Merge")
            }

            Section("Order") {
                Toggle("Sort automatically", isOn: $m.autoSort)
                Toggle("Put review and study guides first", isOn: $m.reviewFirst)
            }

            if !m.outputs.isEmpty {
                Section("Created") {
                    ForEach(m.outputs) { o in
                        Button {
                            NSWorkspace.shared.open(o.url)
                        } label: {
                            HStack {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: o.url.path))
                                    .resizable().frame(width: 20, height: 20)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(o.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                    Text(o.note).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .help("Open")
                    }
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(m.outputs.map(\.url))
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct DependencyBanner: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text("Some tools are missing").bold()
                Text(m.missingDeps.map(\.label).joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if m.brewPath == nil {
                Link("Get Homebrew", destination: URL(string: "https://brew.sh")!)
            } else {
                Button(m.installing ? "Installing…" : "Install with Homebrew") {
                    Task { await m.installMissing() }
                }
                .disabled(m.installing)
            }
            Button("Recheck") { m.refreshDeps() }.disabled(m.installing)
        }
        .padding(12)
        .background(Color.orange.opacity(0.12))
    }
}

struct LogView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(m.logLines.enumerated()), id: \.offset) { i, line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                    }
                }
                .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: m.logLines.count) { _, n in
                if n > 0 { proxy.scrollTo(n - 1, anchor: .bottom) }
            }
        }
    }
}

// MARK: - README screenshots

/// Launch with `--snapshot-dir <folder>` to get Debug ▸ Save Window Snapshot (⌥⌘S),
/// which writes the window as a PNG. Used for the screenshots in docs/.
enum Snapshot {
    static let dir: URL? = {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--snapshot-dir"), a.count > i + 1 else { return nil }
        return URL(fileURLWithPath: a[i + 1], isDirectory: true)
    }()
    static var count = 0

    @MainActor static func save() {
        guard let dir,
              let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "PDF Press" }),
              let view = window.contentView?.superview,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        count += 1
        let url = dir.appendingPathComponent("snapshot-\(count).png")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

// MARK: - App

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        AppModel.shared.add(urls)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        try? FileManager.default.removeItem(at: AppModel.shared.workDir)
    }
}

struct PDFPressApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        Window("PDF Press", id: "main") {
            ContentView().environmentObject(model)
        }
        .commands {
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

// MARK: - Entry point (with a headless self-test mode)

// PDFPress --selftest <file-or-folder>... : add → print order → convert → merge, using
// the default output folder. Used to check the app without clicking through the window.
@main
enum Launcher {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--selftest") {
            let inputs = args[(i + 1)...].map { URL(fileURLWithPath: $0) }
            Task { @MainActor in
                let m = AppModel.shared
                m.headless = true
                m.add(Array(inputs))
                print("OUTPUT FOLDER: \(m.outputFolder?.path ?? "-")  NAME: \(m.outputName)")
                print("AFTER ADD: canMerge=\(m.canMerge) toConvert=\(m.toConvertCount)")
                await m.convert()
                print("ORDER:")
                for (n, it) in m.items.enumerated() {
                    print(String(format: "%2d. [#%@] %3dp  %@", n + 1, it.number.map(String.init) ?? "-", it.pages, it.name))
                }
                await m.merge()
                print("STATUS: \(m.status)")
                try? FileManager.default.removeItem(at: m.workDir)
                exit(0)
            }
            dispatchMain()
        }
        PDFPressApp.main()
    }
}
