import Foundation
import PDFKit

/// Works out the course order of files from their title slides and names.
enum LectureOrder {
    /// "Week 3", "Module 1:", "Lecture_12", "wk 4" → the number.
    /// With `atStart`, the keyword must begin the text (used for title lines).
    static func number(in s: String, atStart: Bool = false) -> Int? {
        let text = s.replacingOccurrences(of: "_", with: " ")
        let pattern = (atStart ? "^" : "")
            + #"(?i)\b(?:modules?|weeks?|lectures?|chapters?|units?|lessons?|wk|lec)\b\.?\s*[-:#]?\s*(\d{1,3})\b"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return Int(text[r])
    }

    /// The number on a title page: a short line near the top that starts with the keyword.
    static func number(inTitle lines: [String]) -> Int? {
        lines.prefix(8).filter { $0.count <= 40 }.lazy.compactMap { number(in: $0, atStart: true) }.first
    }

    /// Words that mark a companion file that belongs after its lecture.
    static let companionWords = ["cheat", "example", "rules", "reference", "worksheet", "exercise", "handout", "quiz", "solution"]

    /// Review guides first (optional), then by number, lectures before their companions, then by name.
    /// Files with no number go last.
    static func sorted(_ items: [FileEntry], reviewFirst: Bool) -> [FileEntry] {
        func key(_ it: FileEntry) -> (Int, Int, Int) {
            let hay = (it.name + " " + it.title).lowercased()
            let review = reviewFirst && hay.contains("review")
            let group = review ? 0 : (it.number == nil ? 2 : 1)
            let companion = companionWords.contains { hay.contains($0) } ? 1 : 0
            return (group, it.number ?? Int.max, companion)
        }
        return items.sorted { a, b in
            let ka = key(a), kb = key(b)
            if ka != kb { return ka < kb }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}

/// One file added to a tool.
struct FileEntry: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    var pages = 0
    /// First lines of the document, shown under the file name.
    var title = ""
    /// Week / Module / Lecture number used by Smart Sort.
    var number: Int?
    var locked = false
    /// Why the last run couldn't use it.
    var error: String?

    var name: String { url.lastPathComponent }
}

/// The first words of an Office file, read straight from its XML so files can be put
/// in order before anything is converted.
enum OfficeTitle {
    static func lines(_ url: URL) async -> [String] {
        let part: String, paragraph: String, run: String
        switch url.ext {
        case "pptx", "ppsx", "potx": (part, paragraph, run) = ("ppt/slides/slide1.xml", "a:p", "a:t")
        case "docx", "dotx": (part, paragraph, run) = ("word/document.xml", "w:p", "w:t")
        default: return []
        }
        let r = await runTool("/usr/bin/unzip", ["-p", url.path, part])
        guard r.ok else { return [] }
        let xml = String(r.output.prefix(60_000))
        return xml.components(separatedBy: "</\(paragraph)>").prefix(12).map { block in
            matches("<\(run)(?: [^>]*)?>([^<]*)<", in: block).joined()
                .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#x2019;", with: "’")
                .trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
    }

    private static func matches(_ pattern: String, in s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap {
            Range($0.range(at: 1), in: s).map { String(s[$0]) }
        }
    }
}

/// Page count, a short title and the lecture number of a PDF.
struct PDFSummary {
    let pages: Int
    let title: String
    let titleNumber: Int?

    init?(url: URL) {
        guard let doc = PDFDocument(url: url) else { return nil }
        var text = ""
        for p in 0..<min(2, doc.pageCount) { text += (doc.page(at: p)?.string ?? "") + "\n" }
        let lines = text.replacingOccurrences(of: "\u{FFFC}", with: "")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        pages = doc.pageCount
        title = String(lines.prefix(3).joined(separator: " · ").prefix(140))
        // Trust only short, title-style lines that start with Week/Module/Lecture…
        // ("Module 1:"), not body text like "chapter 12 of the book".
        titleNumber = LectureOrder.number(inTitle: lines)
    }
}
