import Foundation

/// Reads page lists such as "1-3, 5, 8-".
enum PageRange {
    /// One array of page indexes (from 0) per comma-separated part.
    static func groups(_ text: String, count: Int) throws -> [[Int]] {
        let parts = text.split(whereSeparator: { ",;\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { throw ToolError("Enter the pages, for example 1-3, 5, 8-") }
        return try parts.map { part in
            let bounds = part.replacingOccurrences(of: "–", with: "-")
                .split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard bounds.count <= 2 else { throw ToolError("“\(part)” isn't a page range") }
            func number(_ s: String, _ fallback: Int?) throws -> Int {
                if s.isEmpty, let fallback { return fallback }
                guard let n = Int(s) else { throw ToolError("“\(part)” isn't a page range") }
                guard (1...count).contains(n) else { throw ToolError("Page \(n) doesn't exist: this PDF has \(plural(count, "page"))") }
                return n
            }
            if bounds.count == 1 { return [try number(bounds[0], nil) - 1] }
            guard !(bounds[0].isEmpty && bounds[1].isEmpty) else { throw ToolError("“\(part)” isn't a page range") }
            let a = try number(bounds[0], 1), b = try number(bounds[1], count)
            return a <= b ? Array((a - 1)...(b - 1)) : Array(((b - 1)...(a - 1)).reversed())
        }
    }

    /// Every page when the text is empty.
    static func pages(_ text: String, count: Int) throws -> [Int] {
        if text.trimmingCharacters(in: .whitespaces).isEmpty { return Array(0..<count) }
        var seen = Set<Int>()
        return try groups(text, count: count).flatMap { $0 }.filter { seen.insert($0).inserted }
    }

    /// [0,1,2,4] → "1-3, 5"
    static func text(_ pages: [Int]) -> String {
        var runs: [(Int, Int)] = []
        for p in pages.sorted() {
            if let last = runs.last, last.1 + 1 == p { runs[runs.count - 1].1 = p } else { runs.append((p, p)) }
        }
        return runs.map { $0.0 == $0.1 ? "\($0.0 + 1)" : "\($0.0 + 1)-\($0.1 + 1)" }.joined(separator: ", ")
    }
}
