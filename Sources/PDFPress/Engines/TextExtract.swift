import AppKit
import PDFKit

/// Gets text out of PDFs in different shapes.
enum TextExtract {
    static let firstMarker = "===== Page 1 ====="

    /// The text of each page with its layout kept, from pdftotext.
    static func pages(_ pdf: URL, context: JobContext) async throws -> [String] {
        guard let pdftotext = Tools.path("pdftotext") else { throw ToolError("Poppler (pdftotext) isn't installed") }
        let tmp = context.scratch("txt")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let r = await runTool(pdftotext, ["-layout", pdf.path, tmp.path])
        try Task.checkCancellation()
        guard r.ok, let raw = try? String(contentsOf: tmp, encoding: .utf8) else {
            context.log(r.output)
            throw ToolError("Couldn't read the text of this PDF")
        }
        // pdftotext ends every page with a form feed.
        var pages = raw.components(separatedBy: "\u{0C}")
        if pages.count > 1, pages.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { pages.removeLast() }
        return pages
    }

    static func requireText(_ pages: [String]) throws {
        if pages.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            throw ToolError("This PDF has no text, so it's probably a scan. Run Recognize Text (OCR) on it first.")
        }
    }

    static func writeText(_ pdf: URL, to out: URL, markers: Bool, context: JobContext) async throws {
        let pages = try await pages(pdf, context: context)
        try requireText(pages)
        let text = pages.enumerated().map { i, p in
            (markers ? "===== Page \(i + 1) =====\n\n" : "") + p.trimmingCharacters(in: .newlines) + "\n\n"
        }.joined()
        try text.write(to: out, atomically: true, encoding: .utf8)
    }

    /// Markdown, with headings worked out from the font sizes.
    static func markdown(_ doc: PDFDocument, pageBreaks: Bool) throws -> String {
        struct Line { var text: String; var size: CGFloat; var bold: Bool }
        var pages: [[Line]] = []
        var weight: [Int: Int] = [:]
        for i in 0..<doc.pageCount {
            try Task.checkCancellation()
            guard let s = doc.page(at: i)?.attributedString else { pages.append([]); continue }
            var lines: [Line] = []
            let text = s.string as NSString
            text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byLines) { sub, range, _, _ in
                let t = (sub ?? "").trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty, range.length > 0 else { return }
                let font = s.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
                let size = font?.pointSize ?? 11
                lines.append(Line(text: t, size: size, bold: font?.fontDescriptor.symbolicTraits.contains(.bold) ?? false))
                weight[Int(size.rounded()), default: 0] += t.count
            }
            pages.append(lines)
        }
        guard !weight.isEmpty else { throw ToolError("This PDF has no text, so it's probably a scan. Run Recognize Text (OCR) on it first.") }
        let body = CGFloat(weight.max { $0.value < $1.value }!.key)
        let bullets = DocxWriter.bulletCharacters
        var out = ""
        for (n, lines) in pages.enumerated() {
            if n > 0, pageBreaks { out += "\n---\n\n" }
            var paragraph = ""
            func flush() {
                if !paragraph.isEmpty { out += paragraph + "\n\n" }
                paragraph = ""
            }
            for line in lines {
                let first = line.text.first!
                let level = line.size >= body * 1.6 ? 1 : line.size >= body * 1.25 ? 2 : (line.size >= body * 1.08 && line.bold) ? 3 : 0
                let isPrivate = line.text.unicodeScalars.first.map { (0xE000...0xF8FF).contains($0.value) } ?? false
                if bullets.contains(first) || isPrivate {
                    flush()
                    out += "- " + line.text.dropFirst().trimmingCharacters(in: .whitespaces) + "\n"
                } else if level > 0, line.text.count < 140 {
                    flush()
                    out += "\n" + String(repeating: "#", count: level) + " " + line.text + "\n\n"
                } else {
                    paragraph += paragraph.isEmpty ? line.text : " " + line.text
                    if ".:!?".contains(line.text.last!) { flush() }
                }
            }
            flush()
        }
        return out.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .newlines) + "\n"
    }
}

/// Writes simple .xlsx workbooks, one sheet per page of a PDF.
enum XlsxWriter {
    /// Columns are where two or more spaces separate the text.
    static func rows(_ page: String) -> [[String]] {
        page.components(separatedBy: .newlines).compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty else { return nil }
            return t.replacingOccurrences(of: " {2,}|\t", with: "\u{1}", options: .regularExpression).components(separatedBy: "\u{1}")
        }
    }

    static func write(_ sheets: [(name: String, rows: [[String]])], to out: URL, context: JobContext) async throws {
        let root = try context.scratchFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        try ["_rels", "xl/_rels", "xl/worksheets"].forEach { try fm.createDirectory(at: root.appendingPathComponent($0), withIntermediateDirectories: true) }
        func put(_ path: String, _ xml: String) throws {
            try (#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n" + xml).write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        let pkg = "http://schemas.openxmlformats.org/package/2006", doc = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main", app = "application/vnd.openxmlformats"
        let n = 1...sheets.count
        try put("[Content_Types].xml", #"<Types xmlns="\#(pkg)/content-types"><Default Extension="rels" ContentType="\#(app)-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="\#(app)-officedocument.spreadsheetml.sheet.main+xml"/>"#
            + n.map { #"<Override PartName="/xl/worksheets/sheet\#($0).xml" ContentType="\#(app)-officedocument.spreadsheetml.worksheet+xml"/>"# }.joined() + "</Types>")
        try put("_rels/.rels", #"<Relationships xmlns="\#(pkg)/relationships"><Relationship Id="rId1" Type="\#(doc)/officeDocument" Target="xl/workbook.xml"/></Relationships>"#)
        try put("xl/workbook.xml", #"<workbook xmlns="\#(main)" xmlns:r="\#(doc)"><sheets>"#
            + n.map { #"<sheet name="\#(DocxWriter.xmlEscape(sheets[$0 - 1].name))" sheetId="\#($0)" r:id="rId\#($0)"/>"# }.joined() + "</sheets></workbook>")
        try put("xl/_rels/workbook.xml.rels", #"<Relationships xmlns="\#(pkg)/relationships">"#
            + n.map { #"<Relationship Id="rId\#($0)" Type="\#(doc)/worksheet" Target="worksheets/sheet\#($0).xml"/>"# }.joined() + "</Relationships>")
        for (i, sheet) in sheets.enumerated() {
            let rows = sheet.rows.map { row in "<row>" + row.map(cell).joined() + "</row>" }.joined()
            try put("xl/worksheets/sheet\(i + 1).xml", #"<worksheet xmlns="\#(main)"><sheetData>\#(rows)</sheetData></worksheet>"#)
        }
        let zip = await runTool("/usr/bin/zip", ["-q", "-X", "-r", out.path, "[Content_Types].xml", "_rels", "xl"], cwd: root)
        guard zip.ok else { context.log(zip.output); throw ToolError("Couldn't write the .xlsx file") }
    }

    private static func cell(_ text: String) -> String {
        // Plain numbers become numbers. Codes such as 007 stay text.
        let plain = text.replacingOccurrences(of: ",", with: "")
        let number = plain.range(of: #"^-?(0|[1-9]\d{0,14})(\.\d+)?$"#, options: .regularExpression) != nil
            && (!text.contains(",") || text.range(of: #"^-?\d{1,3}(,\d{3})+(\.\d+)?$"#, options: .regularExpression) != nil)
        return number ? "<c><v>\(plain)</v></c>"
            : #"<c t="inlineStr"><is><t xml:space="preserve">\#(DocxWriter.xmlEscape(text))</t></is></c>"#
    }
}
