import Foundation

/// Office documents, spreadsheets, slides and images → PDF, using LibreOffice in headless mode.
struct LibreOfficeConverter: Converter {
    let name = "LibreOffice"
    let requiredTools = ["soffice"]
    let fileExtensions: Set<String> = [
        // Slides
        "ppt", "pptx", "pps", "ppsx", "pot", "potx", "odp", "key",
        // Documents
        "doc", "docx", "dot", "dotx", "odt", "rtf", "txt", "md", "html", "htm", "pages",
        // Spreadsheets
        "xls", "xlsx", "ods", "csv",
        // Images
        "png", "jpg", "jpeg", "gif", "bmp", "tif", "tiff", "webp", "svg",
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
}
