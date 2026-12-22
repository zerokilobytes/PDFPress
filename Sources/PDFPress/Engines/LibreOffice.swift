import Foundation

/// Office documents, spreadsheets and slides → PDF, using LibreOffice in headless mode.
struct LibreOfficeConverter: Converter {
    let name = "LibreOffice"
    let requiredTools = ["soffice"]
    let fileExtensions: Set<String> = [
        // Slides
        "ppt", "pptx", "pps", "ppsx", "pot", "potx", "odp", "key",
        // Documents
        "doc", "docx", "dot", "dotx", "odt", "rtf", "txt", "md", "pages",
        // Spreadsheets
        "xls", "xlsx", "ods", "csv", "tsv",
        // Drawings
        "svg",
    ]

    func convert(_ source: URL, into folder: URL, context: JobContext) async throws -> URL {
        guard let soffice = Tools.path("soffice") else { throw ToolError("LibreOffice isn't installed") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A private profile lets this run even while the LibreOffice app is open.
        let profile = context.workDir.appendingPathComponent("lo-profile", isDirectory: true).absoluteString
        context.log("Converting \(source.lastPathComponent) with LibreOffice")
        let r = await runTool(soffice, [
            "-env:UserInstallation=\(profile)", "--headless", "--norestore",
            "--convert-to", "pdf", "--outdir", folder.path, source.path,
        ])
        let out = folder.appendingPathComponent(source.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("pdf")
        guard FileManager.default.fileExists(atPath: out.path) else {
            context.log(String(r.output.suffix(1500)))
            throw ToolError("LibreOffice couldn't convert this file")
        }
        return out
    }

    /// Opens a PDF as slides and saves it as PowerPoint, with the text still editable.
    static func powerPoint(from pdf: URL, into folder: URL, context: JobContext) async throws -> URL {
        guard let soffice = Tools.path("soffice") else { throw ToolError("LibreOffice isn't installed") }
        let profile = context.workDir.appendingPathComponent("lo-profile", isDirectory: true).absoluteString
        let r = await runTool(soffice, [
            "-env:UserInstallation=\(profile)", "--headless", "--norestore", "--infilter=impress_pdf_import",
            "--convert-to", "pptx:Impress MS PowerPoint 2007 XML", "--outdir", folder.path, pdf.path,
        ])
        try Task.checkCancellation()
        let out = folder.appendingPathComponent(pdf.stem).appendingPathExtension("pptx")
        guard FileManager.default.fileExists(atPath: out.path) else {
            context.log(String(r.output.suffix(1500)))
            throw ToolError("LibreOffice couldn't turn this PDF into slides")
        }
        return out
    }
}
