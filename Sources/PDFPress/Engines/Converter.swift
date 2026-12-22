import Foundation
import PDFKit

/// Turns one input file into a PDF.
///
/// To support a new input type, add a type that conforms to `Converter`
/// and list it in `Converters.all`. If it needs a new tool, add that tool to
/// `SetupModel.dependencies` so the setup wizard installs it.
protocol Converter: Sendable {
    /// Shown in the log.
    var name: String { get }
    /// Lower-case file extensions this converter accepts.
    var fileExtensions: Set<String> { get }
    /// Command-line tools it runs (see `Tools.path`).
    var requiredTools: [String] { get }
    /// Converts `source` and returns the PDF it wrote inside `folder`.
    func convert(_ source: URL, into folder: URL, context: JobContext) async throws -> URL
}

enum Converters {
    /// Earlier entries win when two converters accept the same extension.
    static let all: [any Converter] = [
        ImageConverter(),
        WebPageConverter(),
        ComicConverter(),
        EbookConverter(),
        LibreOfficeConverter(),
    ]

    static func converter(for url: URL) -> (any Converter)? {
        let ext = url.pathExtension.lowercased()
        return all.first { $0.fileExtensions.contains(ext) }
    }

    /// A PDF of any supported file. PDFs come back as they are; conversions are kept until
    /// the app quits, so merging again with other settings doesn't convert twice.
    static func pdf(for url: URL, context: JobContext) async throws -> URL {
        if url.ext == "pdf" { return url }
        guard let converter = converter(for: url) else { throw ToolError("PDF Press can't convert .\(url.ext) files") }
        let changed = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        let key = "\(url.path)|\(changed?.timeIntervalSince1970 ?? 0)|\(url.byteCount)"
        if let done = await cache.get(key), FileManager.default.fileExists(atPath: done.path) { return done }
        let out = try await converter.convert(url, into: try context.scratchFolder(), context: context)
        try Task.checkCancellation()
        _ = try PDFDocument.open(out)
        await cache.set(key, out)
        return out
    }

    private actor Cache {
        private var done: [String: URL] = [:]
        func get(_ key: String) -> URL? { done[key] }
        func set(_ key: String, _ url: URL) { done[key] = url }
    }
    private static let cache = Cache()

    /// Ids of the engines that only some kinds of files need, so they're asked for only when such a file is added.
    static func extraEngines(for files: [URL]) -> Set<String> {
        files.contains { EbookConverter.types.contains($0.ext) } ? ["calibre"] : []
    }

    /// Everything that can be turned into a PDF, plus PDF itself.
    static var inputExtensions: Set<String> {
        all.reduce(["pdf"]) { $0.union($1.fileExtensions) }
    }
}
