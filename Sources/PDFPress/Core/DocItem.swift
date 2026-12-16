import Foundation

enum ItemState: Equatable {
    case needsConversion, queued, converting, ready, failed(String)
}

/// One file in the list.
struct DocItem: Identifiable, Equatable {
    let id = UUID()
    /// The file the user added.
    let source: URL
    /// The PDF to merge: the source itself, or the converted copy in the work folder.
    var pdf: URL?
    /// Where Convert saved it in "Individual PDFs/".
    var savedCopy: URL?
    var pages = 0
    /// First lines of the title slide, shown under the file name.
    var title = ""
    /// Week / Module / Lecture number used for sorting.
    var number: Int?
    var state: ItemState

    var name: String { source.lastPathComponent }
    var isPDF: Bool { source.pathExtension.lowercased() == "pdf" }
    var isBusy: Bool { state == .queued || state == .converting }
    var isFailed: Bool { if case .failed = state { return true } else { return false } }
}

/// A file or folder a step created, listed under "Created".
struct OutputFile: Identifiable {
    let id = UUID()
    let url: URL
    let note: String
}
