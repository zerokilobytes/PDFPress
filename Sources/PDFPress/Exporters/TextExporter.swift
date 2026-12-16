import Foundation

/// The text of every page, with "===== Page N =====" markers, made with pdftotext.
/// Saved next to the "Merged/" folder as "<name>.txt".
struct TextExporter: Exporter {
    static let firstMarker = "===== Page 1 ====="

    let id = "makeText"
    let title = "Text file (.txt) with page markers"
    let progressTitle = "Extracting text"
    let resultNote = "text"
    let defaultEnabled = true
    let requiredTools = ["pdftotext"]

    func destination(for input: ExportInput) -> URL {
        input.outputFolder.appendingPathComponent(input.baseName).appendingPathExtension("txt")
    }

    /// The .txt sits in the user's own folder: replace it only if PDF Press wrote it.
    func mayReplace(_ existing: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: existing) else { return false }
        defer { try? h.close() }
        let head = String(decoding: h.readData(ofLength: 24), as: UTF8.self)
        return head.hasPrefix(Self.firstMarker)
    }

    func export(_ input: ExportInput, to destination: URL, context: JobContext) async throws {
        guard let pdftotext = Tools.path("pdftotext") else { throw ToolError("pdftotext isn't installed") }
        let tmp = context.workDir.appendingPathComponent(UUID().uuidString + ".txt")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let r = await runTool(pdftotext, ["-layout", input.merged.path, tmp.path])
        guard let raw = try? String(contentsOf: tmp, encoding: .utf8) else {
            context.log(r.output)
            throw ToolError("pdftotext couldn't read the PDF")
        }
        // pdftotext ends every page with a form feed.
        var pages = raw.components(separatedBy: "\u{0C}")
        if pages.count > 1, pages.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            pages.removeLast()
        }
        var out = ""
        for (i, p) in pages.enumerated() {
            out += "===== Page \(i + 1) =====\n\n" + p.trimmingCharacters(in: .newlines) + "\n\n"
        }
        try out.write(to: destination, atomically: true, encoding: .utf8)
    }
}
