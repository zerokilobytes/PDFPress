import Foundation

/// A smaller copy of the merged PDF, made with Ghostscript. Saved in "Merged/" as "<name> - <suffix>.pdf".
struct CompressedPDFExporter: Exporter {
    let id: String
    let title: String
    let suffix: String
    /// Ghostscript PDFSETTINGS preset: "ebook" (about 150 dpi images) or "screen" (about 72 dpi).
    let preset: String
    let resultNote: String
    let defaultEnabled: Bool
    let requiredTools = ["gs"]

    var progressTitle: String { "Compressing (\(suffix))" }

    func destination(for input: ExportInput) -> URL {
        input.mergedFolder.appendingPathComponent("\(input.baseName) - \(suffix)").appendingPathExtension("pdf")
    }

    func export(_ input: ExportInput, to destination: URL, context: JobContext) async throws {
        guard let gs = Tools.path("gs") else { throw ToolError("Ghostscript isn't installed") }
        let pages = max(input.pages, 1)
        let r = await runTool(gs, [
            "-dNOPAUSE", "-dBATCH", "-dSAFER", "-sDEVICE=pdfwrite", "-dCompatibilityLevel=1.5",
            "-dPDFSETTINGS=/\(preset)", "-dDetectDuplicateImages=true",
            "-sOutputFile=\(destination.path)", input.merged.path,
        ]) { line in
            // Ghostscript prints "Page N" as it goes.
            guard line.hasPrefix("Page "), let n = Int(line.dropFirst(5).trimmingCharacters(in: .whitespaces)) else { return }
            context.progress(Double(n) / Double(pages))
        }
        guard r.ok, FileManager.default.fileExists(atPath: destination.path) else {
            context.log(String(r.output.suffix(2000)))
            throw ToolError("Ghostscript failed (exit \(r.status))")
        }
    }
}
