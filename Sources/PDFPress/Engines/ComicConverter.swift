import Foundation

/// Comic book archives → PDF, one page per picture. macOS's own bsdtar opens all of them.
struct ComicConverter: Converter {
    let name = "macOS"
    let requiredTools = ["bsdtar"]
    static let types: Set<String> = ["cbz", "cbr", "cb7", "cbt"]
    var fileExtensions: Set<String> { Self.types }

    func convert(_ source: URL, into folder: URL, context: JobContext) async throws -> URL {
        let pages = try context.scratchFolder()
        defer { try? FileManager.default.removeItem(at: pages) }
        // bsdtar refuses paths that lead outside the folder.
        let r = await runTool("/usr/bin/bsdtar", ["-x", "-f", source.path, "-C", pages.path])
        try Task.checkCancellation()
        let all = FileManager.default.enumerator(at: pages, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])?
            .compactMap { $0 as? URL } ?? []
        let pictures = all.filter {
            ImageConverter.types.contains($0.ext) && !$0.path.contains("__MACOSX")
                && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        guard r.ok, !pictures.isEmpty else {
            context.log(String(r.output.suffix(800)))
            throw ToolError(r.ok ? "There are no pictures in this comic" : "This comic couldn't be opened. It may be damaged or locked.")
        }
        let out = folder.appendingPathComponent(source.stem).appendingPathExtension("pdf")
        try ImageConverter.write(pictures, to: out, paper: "fit", orientation: "auto", margin: 0, context: context)
        return out
    }
}
