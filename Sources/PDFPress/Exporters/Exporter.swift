import Foundation

/// What an exporter gets after step ② has merged the PDFs.
struct ExportInput {
    /// The merged PDF in "Merged/".
    let merged: URL
    let pages: Int
    /// The merged file's name without extension, e.g. "Intro to Networking".
    let baseName: String
    /// The folder the user saves to.
    let outputFolder: URL
    /// "<outputFolder>/Merged".
    let mergedFolder: URL
}

/// Makes an extra output from the merged PDF (step ② Merge), shown as a toggle.
///
/// To add an output, such as a Word file, add a type that conforms to `Exporter`
/// and list it in `Exporters.all`. Its toggle appears automatically and is remembered.
protocol Exporter: Sendable {
    /// Key used to remember the toggle between runs.
    var id: String { get }
    /// Toggle label.
    var title: String { get }
    /// Shown in the status bar while it runs.
    var progressTitle: String { get }
    /// Shown under the file in "Created".
    var resultNote: String { get }
    var defaultEnabled: Bool { get }
    var requiredTools: [String] { get }
    /// Where the output goes.
    func destination(for input: ExportInput) -> URL
    /// Whether an existing file at the destination may be replaced. If not, a numbered name is used.
    func mayReplace(_ existing: URL) -> Bool
    func export(_ input: ExportInput, to destination: URL, context: JobContext) async throws
}

extension Exporter {
    func mayReplace(_ existing: URL) -> Bool { true }
}

enum Exporters {
    /// In the order they run and appear.
    static let all: [any Exporter] = [
        CompressedPDFExporter(id: "makeSmall", title: "Smaller copy (good quality)", suffix: "small",
                              preset: "ebook", resultNote: "good quality", defaultEnabled: true),
        CompressedPDFExporter(id: "makeSmallest", title: "Smallest copy (lower-quality images)", suffix: "smallest",
                              preset: "screen", resultNote: "lower-quality images", defaultEnabled: false),
        TextExporter(),
        DocxExporter(),
    ]
}
