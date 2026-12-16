import Foundation
import PDFKit

/// A Word document of the merged PDF, saved in "Merged/" as "<name>.docx".
///
/// Each page becomes a "Page N" heading (so Word's navigation pane lists the pages),
/// a picture of the page, and the page's text as editable paragraphs.
///
/// LibreOffice's own PDF → Word import turns slides into scrambled text, so this
/// writes the .docx itself: pdftoppm renders the pages, pdftotext gets the text,
/// and the Office Open XML parts are zipped with macOS's built-in zip.
struct DocxExporter: Exporter {
    let id = "makeDocx"
    let title = "Word document (.docx)"
    let progressTitle = "Making the Word document"
    let resultNote = "Word"
    let defaultEnabled = false
    let requiredTools = ["pdftoppm", "pdftotext"]

    /// Longest side of each page picture, in pixels.
    static let imagePixels = 1400
    /// Usable width and height on a US Letter page with 1" margins, in EMU (914400 per inch).
    static let maxWidthEMU = 6_400_000
    static let maxHeightEMU = 7_800_000

    func destination(for input: ExportInput) -> URL {
        input.mergedFolder.appendingPathComponent(input.baseName).appendingPathExtension("docx")
    }

    func export(_ input: ExportInput, to destination: URL, context: JobContext) async throws {
        guard let pdftoppm = Tools.path("pdftoppm"), let pdftotext = Tools.path("pdftotext") else {
            throw ToolError("Poppler (pdftoppm, pdftotext) isn't installed")
        }
        guard let doc = PDFDocument(url: input.merged), doc.pageCount > 0 else {
            throw ToolError("Couldn't read the merged PDF")
        }
        let pageCount = doc.pageCount
        let fm = FileManager.default
        let root = context.workDir.appendingPathComponent("docx-\(UUID().uuidString)", isDirectory: true)
        let media = root.appendingPathComponent("word/media", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: media, withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("_rels"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("word/_rels"), withIntermediateDirectories: true)

        // 1. Page pictures (80% of the progress bar). pdftoppm -progress prints "page total file".
        context.log("Rendering \(pageCount) pages for the Word document")
        let render = await runTool(pdftoppm, [
            "-progress", "-jpeg", "-jpegopt", "quality=80", "-scale-to", "\(Self.imagePixels)",
            input.merged.path, media.appendingPathComponent("page").path,
        ]) { line in
            let parts = line.split(separator: " ")
            if parts.count >= 2, let n = Double(parts[0]), let total = Double(parts[1]), total > 0 {
                context.progress(0.8 * n / total)
            }
        }
        // pdftoppm pads the page number to the width of the page count: page-01.jpg, page-001.jpg…
        let images = try fm.contentsOfDirectory(atPath: media.path)
            .filter { $0.hasSuffix(".jpg") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard render.ok, images.count == pageCount else {
            context.log(String(render.output.suffix(1500)))
            throw ToolError("Couldn't render the pages (got \(images.count) of \(pageCount))")
        }

        // 2. Page text. pdftotext ends every page with a form feed.
        let textFile = root.appendingPathComponent("text.txt")
        _ = await runTool(pdftotext, ["-layout", input.merged.path, textFile.path])
        let pageTexts = ((try? String(contentsOf: textFile, encoding: .utf8)) ?? "").components(separatedBy: "\u{0C}")
        try? fm.removeItem(at: textFile)

        // 3. document.xml: heading, picture and text for each page.
        var body = ""
        var rels = ""
        for (i, image) in images.enumerated() {
            let n = i + 1
            let rid = "rIdImg\(n)"
            rels += #"<Relationship Id="\#(rid)" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/\#(image)"/>"#
            let size = Self.pictureSize(doc.page(at: i)?.bounds(for: .mediaBox).size ?? CGSize(width: 4, height: 3))
            body += Self.heading("Page \(n)", pageBreakBefore: n > 1)
            body += Self.picture(rid: rid, id: n, width: size.width, height: size.height)
            let text = i < pageTexts.count ? pageTexts[i] : ""
            for paragraph in Self.paragraphs(text) {
                body += #"<w:p><w:r><w:t xml:space="preserve">\#(Self.xmlEscape(paragraph))</w:t></w:r></w:p>"#
            }
        }
        context.progress(0.9)

        try Self.contentTypes.write(to: root.appendingPathComponent("[Content_Types].xml"), atomically: true, encoding: .utf8)
        try Self.packageRels.write(to: root.appendingPathComponent("_rels/.rels"), atomically: true, encoding: .utf8)
        try Self.styles.write(to: root.appendingPathComponent("word/styles.xml"), atomically: true, encoding: .utf8)
        try Self.documentRels(rels).write(to: root.appendingPathComponent("word/_rels/document.xml.rels"), atomically: true, encoding: .utf8)
        try Self.document(body).write(to: root.appendingPathComponent("word/document.xml"), atomically: true, encoding: .utf8)

        // 4. Zip it. [Content_Types].xml goes first, as Office expects.
        let zip = await runTool("/usr/bin/zip", ["-q", "-X", "-r", destination.path,
                                                 "[Content_Types].xml", "_rels", "word"], cwd: root)
        guard zip.ok, fm.fileExists(atPath: destination.path) else {
            context.log(zip.output)
            throw ToolError("Couldn't write the .docx file")
        }
        context.progress(1)
    }

    // MARK: - Pieces

    /// Fits the page into the text area, keeping its shape.
    static func pictureSize(_ page: CGSize) -> (width: Int, height: Int) {
        let aspect = page.height / max(page.width, 1)
        var w = Double(maxWidthEMU)
        var h = w * aspect
        if h > Double(maxHeightEMU) {
            h = Double(maxHeightEMU)
            w = h / aspect
        }
        return (Int(w), Int(h))
    }

    /// Bullet characters that start a new paragraph. Slide decks often use symbol-font
    /// bullets that land in Unicode's private-use area; those become "•" too.
    static let bulletCharacters: Set<Character> = ["•", "◦", "▪", "▫", "■", "□", "●", "○", "►", "▶", "➢", "➤", "✓", "–"]

    /// Paragraphs from pdftotext output: blank lines separate blocks, and each bullet
    /// line starts its own paragraph. Spacing inside a paragraph is collapsed.
    static func paragraphs(_ text: String) -> [String] {
        var result: [String] = []
        for block in text.components(separatedBy: "\n\n") {
            var current = ""
            for rawLine in block.split(separator: "\n") {
                var line = rawLine.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                if let first = line.unicodeScalars.first, (0xE000...0xF8FF).contains(first.value) {
                    line = "•" + String(line.unicodeScalars.dropFirst())
                }
                if let first = line.first, bulletCharacters.contains(first) {
                    if !current.isEmpty { result.append(current) }
                    let rest = line.dropFirst().trimmingCharacters(in: .whitespaces)
                    current = "• " + rest
                } else {
                    current += current.isEmpty ? line : " " + line
                }
            }
            if !current.isEmpty { result.append(current) }
        }
        return result.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    }

    /// Escapes XML's special characters and drops control characters XML doesn't allow.
    static func xmlEscape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for scalar in s.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\t", "\n", "\r": out += " "
            default:
                if scalar.value < 0x20 || (0xFFFE...0xFFFF).contains(scalar.value) { continue }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    static func heading(_ text: String, pageBreakBefore: Bool) -> String {
        let pPr = pageBreakBefore ? #"<w:pPr><w:pStyle w:val="Heading1"/><w:pageBreakBefore/></w:pPr>"#
                                  : #"<w:pPr><w:pStyle w:val="Heading1"/></w:pPr>"#
        return "<w:p>\(pPr)<w:r><w:t>\(xmlEscape(text))</w:t></w:r></w:p>"
    }

    static func picture(rid: String, id: Int, width: Int, height: Int) -> String {
        """
        <w:p><w:pPr><w:jc w:val="center"/></w:pPr><w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0">\
        <wp:extent cx="\(width)" cy="\(height)"/><wp:docPr id="\(id)" name="Page \(id)"/>\
        <wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr>\
        <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">\
        <pic:pic><pic:nvPicPr><pic:cNvPr id="\(id)" name="Page \(id)"/><pic:cNvPicPr/></pic:nvPicPr>\
        <pic:blipFill><a:blip r:embed="\(rid)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>\
        <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(width)" cy="\(height)"/></a:xfrm>\
        <a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic>\
        </a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>
        """
    }

    static func document(_ body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
        xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
        xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
        xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">\
        <w:body>\(body)<w:sectPr><w:pgSz w:w="12240" w:h="15840"/>\
        <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/>\
        </w:sectPr></w:body></w:document>
        """
    }

    static func documentRels(_ imageRels: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rIdStyles" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>\
        \(imageRels)</Relationships>
        """
    }

    static let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
        <Default Extension="xml" ContentType="application/xml"/>\
        <Default Extension="jpg" ContentType="image/jpeg"/>\
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>\
        <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>\
        </Types>
        """

    static let packageRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>\
        </Relationships>
        """

    /// Normal text and a Heading 1 that Word lists in its navigation pane.
    static let styles = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">\
        <w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:cs="Calibri"/>\
        <w:sz w:val="22"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="120"/></w:pPr></w:pPrDefault></w:docDefaults>\
        <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>\
        <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/>\
        <w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before="0" w:after="160"/><w:outlineLvl w:val="0"/></w:pPr>\
        <w:rPr><w:b/><w:color w:val="1F3864"/><w:sz w:val="32"/></w:rPr></w:style>\
        </w:styles>
        """
}
