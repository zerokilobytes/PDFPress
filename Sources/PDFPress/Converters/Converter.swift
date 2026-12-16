import Foundation

/// Turns one input file into a PDF (step ① Convert).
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
        LibreOfficeConverter(),
    ]

    static func converter(for url: URL) -> (any Converter)? {
        let ext = url.pathExtension.lowercased()
        return all.first { $0.fileExtensions.contains(ext) }
    }

    /// Everything that can be added to the list (PDFs need no converter).
    static var inputExtensions: Set<String> {
        all.reduce(["pdf"]) { $0.union($1.fileExtensions) }
    }
}
