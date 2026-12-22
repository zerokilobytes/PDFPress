import SwiftUI

/// The groups in the sidebar.
enum ToolCategory: String, CaseIterable, Identifiable {
    case organize = "Merge & Organize"
    case optimize = "Compress & Repair"
    case toPDF = "Convert to PDF"
    case fromPDF = "Convert from PDF"
    case edit = "Edit Pages"
    case security = "Security"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .organize: return "square.stack.3d.up"
        case .optimize: return "gauge.with.dots.needle.33percent"
        case .toPDF: return "arrow.down.doc"
        case .fromPDF: return "arrow.up.doc"
        case .edit: return "pencil.and.outline"
        case .security: return "lock.shield"
        }
    }

    var tint: Color {
        switch self {
        case .organize: return .indigo
        case .optimize: return .teal
        case .toPDF: return .blue
        case .fromPDF: return .orange
        case .edit: return .purple
        case .security: return .green
        }
    }
}

/// A tool's settings while it runs. Everything is kept as text so the settings can be
/// saved, passed on the command line and shown by one generic options pane.
struct ToolValues: Equatable, Sendable {
    var raw: [String: String] = [:]
    subscript(_ key: String) -> String {
        get { raw[key] ?? "" }
        set { raw[key] = newValue }
    }
    func bool(_ key: String) -> Bool { self[key] == "true" }
    func double(_ key: String, _ fallback: Double = 0) -> Double { Double(self[key]) ?? fallback }
    func int(_ key: String, _ fallback: Int = 0) -> Int { Int(double(key, Double(fallback)).rounded()) }
    func trimmed(_ key: String) -> String { self[key].trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// One setting in a tool's options pane.
struct ToolOption: Identifiable, Sendable {
    struct Choice: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        var detail = ""
    }
    enum Kind: Sendable {
        /// Radio cards with an explanation under each title.
        case cards([Choice])
        /// A pop-up menu.
        case menu([Choice])
        case toggle
        case text(prompt: String)
        case secret(prompt: String)
        case slider(ClosedRange<Double>, step: Double, unit: String)
        case image
        case color
        /// Set by a custom view, not shown in the pane.
        case hidden
    }
    let key: String
    let label: String
    let kind: Kind
    var initial = ""
    var help = ""
    var section = ""
    var showIf: @Sendable (ToolValues) -> Bool = { _ in true }

    var id: String { key }
    /// Passwords and page selections belong to one job, so they aren't remembered.
    var remembered: Bool {
        switch kind {
        case .secret, .hidden, .image: return false
        case .text: return !Self.perJobText.contains(key)
        default: return true
        }
    }
    private static let perJobText: Set<String> = ["pages", "name", "url", "terms", "ranges"]
}

/// What a tool gets when it runs.
struct ToolJob: Sendable {
    let files: [URL]
    let values: ToolValues
    /// Results are written here first and moved to the output folder once the job succeeds,
    /// so a failed or cancelled job leaves nothing behind.
    let staging: URL
    let context: JobContext

    /// A free path in the staging folder.
    func output(_ name: String, _ ext: String, folder: String? = nil) throws -> URL {
        var dir = staging
        if let folder {
            dir.appendPathComponent(folder.safeFileName, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return FileManager.default.freeURL(dir.appendingPathComponent("\(name.safeFileName).\(ext)"))
    }
}

struct ToolOutput: Sendable {
    /// Where the finished file is saved.
    enum Place: Sendable {
        /// The tool's own folder, such as "Compressed".
        case toolFolder
        case folder(String)
        /// Next to the source files.
        case beside
    }
    let url: URL
    var note = ""
    var place: Place = .toolFolder
}

struct ToolReport: Sendable {
    var outputs: [ToolOutput] = []
    /// Files that couldn't be processed, with the reason.
    var failures: [(file: URL, message: String)] = []
    var headline = ""
}

/// One tool on the home screen.
///
/// To add a tool, describe it here-style in `Tools/` and list it in `Toolbox.all`.
/// Its card, options pane, saved settings and command-line access all come from this description.
struct PDFTool: Identifiable, Sendable {
    enum Layout: Sendable {
        /// A list of files; `ordered` means the order matters.
        case list(ordered: Bool)
        /// Page thumbnails of one PDF that can be clicked to select pages.
        case pages
        /// Page thumbnails of all files that can be reordered, rotated and deleted.
        case organizer
        /// A live preview of the result.
        case preview
        /// No input file: a web address.
        case address
    }
    let id: String
    let title: String
    let blurb: String
    let icon: String
    let category: ToolCategory
    let accepts: Set<String>
    var layout: Layout = .list(ordered: false)
    /// Ids of `SetupModel.dependencies` it can't run without.
    var requires: [String] = []
    /// The folder results are saved in.
    let folder: String
    let action: String
    var options: [ToolOption] = []
    /// Shown at the bottom of the options pane: limits worth knowing.
    var footnote = ""
    let run: @Sendable (ToolJob) async throws -> ToolReport

    var singleFile: Bool {
        switch layout {
        case .pages: return true
        default: return false
        }
    }
    var defaults: ToolValues {
        ToolValues(raw: Dictionary(uniqueKeysWithValues: options.map { ($0.key, $0.initial) }))
    }
}

/// Runs `body` on each file. One bad file doesn't stop the rest.
func eachFile(_ job: ToolJob, _ body: (URL, JobContext) async throws -> [ToolOutput]) async throws -> ToolReport {
    var report = ToolReport()
    for (i, file) in job.files.enumerated() {
        try Task.checkCancellation()
        job.context.status(job.files.count > 1 ? "\(file.lastPathComponent) (\(i + 1) of \(job.files.count))" : file.lastPathComponent)
        do {
            report.outputs += try await body(file, job.context.part(i, of: job.files.count))
        } catch {
            try Task.checkCancellation()
            job.context.log("✗ \(file.lastPathComponent): \(error.localizedDescription)")
            report.failures.append((file, error.localizedDescription))
        }
        job.context.progress(Double(i + 1) / Double(job.files.count))
    }
    return report
}

extension String {
    var safeFileName: String {
        let s = replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty || s.hasPrefix(".") ? "Untitled" + s : String(s.prefix(180))
    }
}

extension URL {
    var stem: String { deletingPathExtension().lastPathComponent }
    var ext: String { pathExtension.lowercased() }
    var byteCount: Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0
    }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file) }
}

extension FileManager {
    /// `url`, or "name 2", "name 3"… if it's taken.
    func freeURL(_ url: URL) -> URL {
        var candidate = url
        var n = 2
        while fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent().appendingPathComponent("\(url.stem) \(n)")
            if !url.pathExtension.isEmpty { candidate.appendPathExtension(url.pathExtension) }
            n += 1
        }
        return candidate
    }
}

func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

extension Array where Element: Identifiable, Element.ID == UUID {
    /// Puts the dragged element (or the whole selection it belongs to) in the target's place, or last without a target.
    mutating func place(_ id: UUID, with selection: Set<UUID>, on target: UUID?) {
        guard let from = firstIndex(where: { $0.id == id }) else { return }
        let moving = selection.contains(id) ? filter { selection.contains($0.id) } : [self[from]]
        let ids = Set(moving.map(\.id))
        if let target, ids.contains(target) { return }
        let after = target.flatMap { t in firstIndex { $0.id == t } }.map { from < $0 } ?? true
        removeAll { ids.contains($0.id) }
        let at = target.flatMap { t in firstIndex { $0.id == t } }.map { $0 + (after ? 1 : 0) } ?? count
        insert(contentsOf: moving, at: at)
    }
}
