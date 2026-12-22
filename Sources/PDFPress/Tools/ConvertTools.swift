import AppKit
import PDFKit

extension Toolbox {
    // MARK: To PDF

    private static func toPDF(_ id: String, _ title: String, _ blurb: String, _ icon: String, _ types: Set<String>) -> PDFTool {
        PDFTool(id: id, title: title, blurb: blurb, icon: icon, category: .toPDF, accepts: types, requires: ["libreoffice"],
                folder: "Individual PDFs", action: "Convert to PDF",
                footnote: "Fonts that aren't installed on this Mac are replaced with similar ones.") { job in
            try await eachFile(job) { file, ctx in
                let pdf = try await Converters.pdf(for: file, context: ctx)
                let out = try job.output(file.stem, "pdf")
                try FileManager.default.copyItem(at: pdf, to: out)
                return [ToolOutput(url: out, note: "\(plural(try PDFDocument.open(out).pageCount, "page")) · \(out.sizeText)")]
            }
        }
    }

    static let wordToPDF = toPDF("word-to-pdf", "Word to PDF", "DOC, DOCX, Pages, RTF and text files.", "doc.richtext.fill", word)
    static let powerPointToPDF = toPDF("ppt-to-pdf", "PowerPoint to PDF", "PPT, PPTX and Keynote slides.", "play.rectangle.fill", slides)
    static let excelToPDF = toPDF("excel-to-pdf", "Excel to PDF", "XLS, XLSX and CSV spreadsheets.", "tablecells.fill", sheets)

    static let imagesToPDF = PDFTool(
        id: "images-to-pdf", title: "Images to PDF", blurb: "Turn JPG, PNG, HEIC and other pictures into a PDF.",
        icon: "photo.stack.fill", category: .toPDF, accepts: ImageConverter.types, layout: .list(ordered: true),
        folder: "Individual PDFs", action: "Convert to PDF",
        options: [
            ToolOption(key: "join", label: "All pictures in one PDF", kind: .toggle, initial: "true"),
            ToolOption(key: "name", label: "File name", kind: .text(prompt: "Pictures"), showIf: { $0.bool("join") }),
            ToolOption(key: "paper", label: "Page size", kind: .menu([.init(id: "fit", title: "Same shape as the picture")] + paperChoices), initial: "fit"),
            ToolOption(key: "orientation", label: "Direction", kind: .menu([
                .init(id: "auto", title: "Match the picture"), .init(id: "portrait", title: "Portrait"), .init(id: "landscape", title: "Landscape"),
            ]), initial: "auto", showIf: { $0["paper"] != "fit" }),
            ToolOption(key: "margin", label: "Margin", kind: .slider(0...72, step: 6, unit: "pt"), initial: "0"),
        ]
    ) { job in
        let v = job.values
        func write(_ images: [URL], _ name: String, _ ctx: JobContext) throws -> ToolOutput {
            let out = try job.output(name, "pdf")
            try ImageConverter.write(images, to: out, paper: v["paper"], orientation: v["orientation"], margin: v.double("margin"), context: ctx)
            return ToolOutput(url: out, note: "\(plural(try PDFDocument.open(out).pageCount, "page")) · \(out.sizeText)")
        }
        if v.bool("join") {
            return ToolReport(outputs: [try write(job.files, v.trimmed("name").isEmpty ? "Pictures" : v.trimmed("name"), job.context)])
        }
        return try await eachFile(job) { file, ctx in [try write([file], file.stem, ctx)] }
    }

    /// calibre is asked for once a book is added; comics don't need it.
    static let ebookToPDF = PDFTool(
        id: "ebook-to-pdf", title: "E-book to PDF", blurb: "EPUB, MOBI, Kindle (AZW, AZW3), FB2 and other books, plus CBZ and CBR comics.",
        icon: "books.vertical.fill", category: .toPDF, accepts: EbookConverter.types.union(ComicConverter.types),
        folder: "Individual PDFs", action: "Convert to PDF",
        options: [
            ToolOption(key: "paper", label: "Page size", kind: .menu(paperChoices), initial: "letter"),
            ToolOption(key: "size", label: "Text size", kind: .slider(8...24, step: 1, unit: "pt"), initial: "12"),
            ToolOption(key: "numbers", label: "Page numbers", kind: .toggle, initial: "true"),
        ],
        footnote: "Books with copy protection (DRM), which includes most books bought from the Kindle store, can't be converted. Neither can Kindle's KFX files. Comics keep the size and look of their pictures."
    ) { job in
        try await eachFile(job) { file, ctx in
            let v = job.values, folder = try ctx.scratchFolder()
            let pdf = ComicConverter.types.contains(file.ext)
                ? try await ComicConverter().convert(file, into: folder, context: ctx)
                : try await EbookConverter.convert(file, into: folder, paper: v["paper"], fontSize: v.int("size", 12), pageNumbers: v.bool("numbers"), context: ctx)
            let out = try job.output(file.stem, "pdf")
            try FileManager.default.moveItem(at: pdf, to: out)
            return [ToolOutput(url: out, note: "\(plural(try PDFDocument.open(out).pageCount, "page")) · \(out.sizeText)")]
        }
    }

    static let webToPDF = PDFTool(
        id: "web-to-pdf", title: "Web Page to PDF", blurb: "Paste a web address and save the page as a PDF.",
        icon: "globe", category: .toPDF, accepts: WebPageConverter.types, layout: .address,
        folder: "Web Pages", action: "Save as PDF",
        options: [
            ToolOption(key: "url", label: "Web address", kind: .text(prompt: "https://example.com")),
            ToolOption(key: "paper", label: "Page size", kind: .menu(paperChoices), initial: "letter"),
            ToolOption(key: "landscape", label: "Landscape", kind: .toggle, initial: "false"),
            ToolOption(key: "background", label: "Print background colors", kind: .toggle, initial: "true"),
        ],
        footnote: "Pages that need you to sign in can't be saved this way."
    ) { job in
        let v = job.values
        var text = v.trimmed("url")
        guard !text.isEmpty else { throw ToolError("Enter a web address") }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host() else {
            throw ToolError("That isn't a web address")
        }
        job.context.status("Loading \(host)")
        let tmp = job.context.scratch("pdf")
        let title = try await WebPrinter.print(url, to: tmp, paper: v["paper"], landscape: v.bool("landscape"), background: v.bool("background"))
        let out = try job.output(title.isEmpty ? host : title, "pdf")
        try FileManager.default.moveItem(at: tmp, to: out)
        return ToolReport(outputs: [ToolOutput(url: out, note: "\(plural(try PDFDocument.open(out).pageCount, "page")) · \(out.sizeText)")])
    }

    // MARK: From PDF

    static let pdfToWord = PDFTool(
        id: "pdf-to-word", title: "PDF to Word", blurb: "A Word document with the text ready to edit.",
        icon: "doc.text.fill", category: .fromPDF, accepts: pdf, requires: ["poppler"], folder: "Word", action: "Convert to Word",
        options: [ToolOption(key: "mode", label: "Content", kind: .cards([
            .init(id: "both", title: "Page pictures and text", detail: "Keeps the look of each page, with its text below."),
            .init(id: "text", title: "Text only", detail: "A small file with just the text."),
        ]), initial: "both")],
        footnote: "The original layout isn't rebuilt as editable Word formatting."
    ) { job in
        try await eachFile(job) { file, ctx in
            let doc = try PDFDocument.open(file)
            if job.values["mode"] == "text" { try TextExtract.requireText(try await TextExtract.pages(file, context: ctx)) }
            let out = try job.output(file.stem, "docx")
            try await DocxWriter.write(file, to: out, pictures: job.values["mode"] != "text", context: ctx)
            return [ToolOutput(url: out, note: "\(plural(doc.pageCount, "page")) · \(out.sizeText)")]
        }
    }

    static let pdfToPowerPoint = PDFTool(
        id: "pdf-to-ppt", title: "PDF to PowerPoint", blurb: "One slide per page, with text you can edit.",
        icon: "rectangle.on.rectangle.angled.fill", category: .fromPDF, accepts: pdf, requires: ["libreoffice"],
        folder: "PowerPoint", action: "Convert to PowerPoint",
        footnote: "Works best on PDFs that started as slides. Each line of text becomes its own text box."
    ) { job in
        try await eachFile(job) { file, ctx in
            let pages = try PDFDocument.open(file).pageCount
            let made = try await LibreOfficeConverter.powerPoint(from: file, into: try ctx.scratchFolder(), context: ctx)
            let out = try job.output(file.stem, "pptx")
            try FileManager.default.moveItem(at: made, to: out)
            return [ToolOutput(url: out, note: "\(plural(pages, "slide")) · \(out.sizeText)")]
        }
    }

    static let pdfToExcel = PDFTool(
        id: "pdf-to-excel", title: "PDF to Excel", blurb: "Pull tables out of a PDF into a spreadsheet.",
        icon: "tablecells.badge.ellipsis", category: .fromPDF, accepts: pdf, requires: ["poppler"], folder: "Excel", action: "Convert to Excel",
        options: [ToolOption(key: "sheets", label: "Sheets", kind: .menu([
            .init(id: "pages", title: "One sheet per page"), .init(id: "one", title: "Everything on one sheet"),
        ]), initial: "pages")],
        footnote: "Columns are worked out from the gaps between words, so check tables with empty cells."
    ) { job in
        try await eachFile(job) { file, ctx in
            let pages = try await TextExtract.pages(file, context: ctx)
            try TextExtract.requireText(pages)
            var sheets = pages.enumerated().map { (name: "Page \($0 + 1)", rows: XlsxWriter.rows($1)) }
            if job.values["sheets"] == "one" { sheets = [(name: "All pages", rows: sheets.flatMap(\.rows))] }
            let out = try job.output(file.stem, "xlsx")
            try await XlsxWriter.write(sheets, to: out, context: ctx)
            return [ToolOutput(url: out, note: "\(plural(sheets.count, "sheet")) · \(plural(sheets.reduce(0) { $0 + $1.rows.count }, "row"))")]
        }
    }

    static let pdfToImages = PDFTool(
        id: "pdf-to-images", title: "PDF to Images", blurb: "Save pages as JPG or PNG, or pull out the pictures inside.",
        icon: "photo.fill", category: .fromPDF, accepts: pdf, requires: ["poppler"], folder: "Images", action: "Save Images",
        options: [
            ToolOption(key: "mode", label: "What to save", kind: .cards([
                .init(id: "pages", title: "Whole pages", detail: "One picture of each page."),
                .init(id: "embedded", title: "Pictures inside", detail: "The photos and graphics placed in the PDF."),
            ]), initial: "pages"),
            ToolOption(key: "format", label: "Format", kind: .menu([.init(id: "jpg", title: "JPG"), .init(id: "png", title: "PNG")]), initial: "jpg",
                       showIf: { $0["mode"] == "pages" }),
            ToolOption(key: "dpi", label: "Resolution", kind: .slider(72...600, step: 6, unit: "dpi"), initial: "150",
                       showIf: { $0["mode"] == "pages" }),
            { var o = pagesOption; o.showIf = { $0["mode"] == "pages" }; return o }(),
        ]
    ) { job in
        try await eachFile(job) { file, ctx in
            let doc = try PDFDocument.open(file)
            let v = job.values, fm = FileManager.default
            let folder = try ctx.scratchFolder()
            defer { try? fm.removeItem(at: folder) }
            if v["mode"] == "embedded" {
                guard let tool = Tools.path("pdfimages") else { throw ToolError("Poppler (pdfimages) isn't installed") }
                let r = await runTool(tool, ["-all", file.path, folder.appendingPathComponent("picture").path])
                try Task.checkCancellation()
                guard r.ok else { ctx.log(r.output); throw ToolError("Couldn't read the pictures in this PDF") }
            } else {
                guard let tool = Tools.path("pdftoppm") else { throw ToolError("Poppler (pdftoppm) isn't installed") }
                let png = v["format"] == "png"
                let pages = try PageRange.pages(v["pages"], count: doc.pageCount)
                for (i, p) in pages.enumerated() {
                    let r = await runTool(tool, (png ? ["-png"] : ["-jpeg", "-jpegopt", "quality=90"]) + [
                        "-r", "\(v.int("dpi", 150))", "-f", "\(p + 1)", "-l", "\(p + 1)", file.path, folder.appendingPathComponent("page").path])
                    try Task.checkCancellation()
                    guard r.ok else { ctx.log(r.output); throw ToolError("Couldn't make a picture of page \(p + 1)") }
                    ctx.progress(Double(i + 1) / Double(pages.count))
                }
            }
            let made = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            guard !made.isEmpty else { throw ToolError("There are no pictures inside this PDF") }
            return try made.map { image in
                let out = try job.output("\(file.stem) - \(image.stem)", image.ext, folder: made.count > 1 ? file.stem : nil)
                try fm.moveItem(at: image, to: out)
                return ToolOutput(url: out, note: out.sizeText)
            }
        }
    }

    static let pdfToText = PDFTool(
        id: "pdf-to-text", title: "PDF to Text", blurb: "The plain text of every page.",
        icon: "text.alignleft", category: .fromPDF, accepts: pdf, requires: ["poppler"], folder: "Text", action: "Extract Text",
        options: [ToolOption(key: "markers", label: "Mark where each page starts", kind: .toggle, initial: "true")]
    ) { job in
        try await eachFile(job) { file, ctx in
            _ = try PDFDocument.open(file)
            let out = try job.output(file.stem, "txt")
            try await TextExtract.writeText(file, to: out, markers: job.values.bool("markers"), context: ctx)
            return [ToolOutput(url: out, note: out.sizeText)]
        }
    }

    static let pdfToMarkdown = PDFTool(
        id: "pdf-to-markdown", title: "PDF to Markdown", blurb: "Text with headings and lists, ready for notes or an AI chat.",
        icon: "number", category: .fromPDF, accepts: pdf, folder: "Markdown", action: "Convert to Markdown",
        options: [ToolOption(key: "breaks", label: "Line between pages", kind: .toggle, initial: "false")],
        footnote: "Headings are worked out from text size. Tables come out as plain text."
    ) { job in
        try await eachFile(job) { file, _ in
            let text = try TextExtract.markdown(try PDFDocument.open(file), pageBreaks: job.values.bool("breaks"))
            let out = try job.output(file.stem, "md")
            try text.write(to: out, atomically: true, encoding: .utf8)
            return [ToolOutput(url: out, note: out.sizeText)]
        }
    }
}
