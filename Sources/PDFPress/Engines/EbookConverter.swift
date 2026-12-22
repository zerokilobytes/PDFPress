import Foundation

/// E-books → PDF with calibre's command-line converter. Chapters become bookmarks.
struct EbookConverter: Converter {
    let name = "calibre"
    let requiredTools = ["ebook-convert"]
    static let types: Set<String> = [
        "epub", "kepub",
        // Kindle and Mobipocket
        "mobi", "azw", "azw3", "azw4", "prc",
        // Older readers
        "fb2", "fbz", "lit", "lrf", "pdb", "snb", "chm", "htmlz", "txtz",
    ]
    var fileExtensions: Set<String> { Self.types }

    func convert(_ source: URL, into folder: URL, context: JobContext) async throws -> URL {
        try await Self.convert(source, into: folder, paper: "letter", fontSize: 12, pageNumbers: false, context: context)
    }

    static func convert(_ source: URL, into folder: URL, paper: String, fontSize: Int, pageNumbers: Bool, context: JobContext) async throws -> URL {
        guard let exe = Tools.path("ebook-convert") else { throw ToolError("calibre isn't installed. Choose PDF Press → Check Tools… to add it.") }
        let out = folder.appendingPathComponent(source.stem).appendingPathExtension("pdf")
        context.log("Converting \(source.lastPathComponent) with calibre")
        // Its own settings folder, so nothing in the calibre app changes the result or gets changed.
        let settings = context.workDir.appendingPathComponent("calibre", isDirectory: true)
        var args = ["CALIBRE_CONFIG_DIRECTORY=\(settings.path)", exe, source.path, out.path,
                    "--paper-size", paper, "--base-font-size", "\(fontSize)", "--pdf-page-margin-left", "54", "--pdf-page-margin-right", "54",
                    "--pdf-page-margin-top", "54", "--pdf-page-margin-bottom", "54"]
        if pageNumbers { args.append("--pdf-page-numbers") }
        let r = await runTool("/usr/bin/env", args) { line in
            // Lines such as "67% Running transforms on e-book..."
            if let percent = line.split(separator: "%").first.flatMap({ Double($0) }), percent <= 100 { context.progress(percent / 100) }
        }
        try Task.checkCancellation()
        guard r.ok, out.byteCount > 0 else {
            context.log(String(r.output.suffix(1500)))
            if r.output.contains("DRM") { throw ToolError("This book has copy protection (DRM), so it can't be converted") }
            throw ToolError("calibre couldn't convert this book. The log has the details.")
        }
        return out
    }
}
