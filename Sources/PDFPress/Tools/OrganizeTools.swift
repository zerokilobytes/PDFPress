import AppKit
import PDFKit

extension Toolbox {
    static let mergeAnything = PDFTool(
        id: "merge", title: "Merge Anything to PDF",
        blurb: "Drop in Word, PowerPoint, Excel, pictures, web pages and PDFs. Get one PDF back.",
        icon: "square.stack.3d.down.right.fill", category: .organize, accepts: Converters.inputExtensions,
        layout: .list(ordered: true), requires: ["libreoffice", "poppler", "ghostscript", "qpdf"],
        folder: "Merged", action: "Convert & Merge", options: mergeOptions(anyFile: true), run: merge)

    static let mergePDF = PDFTool(
        id: "merge-pdf", title: "Merge PDF", blurb: "Join PDFs into one, in the order you want.",
        icon: "doc.on.doc.fill", category: .organize, accepts: pdf,
        layout: .list(ordered: true), requires: ["poppler", "ghostscript", "qpdf"],
        folder: "Merged", action: "Merge PDFs", options: mergeOptions(anyFile: false), run: merge)

    private static func mergeOptions(anyFile: Bool) -> [ToolOption] {
        var options = [
            ToolOption(key: "name", label: "File name", kind: .text(prompt: "Combined"), section: "Output"),
            ToolOption(key: "quality", label: "Quality", kind: .menu(
                [.init(id: "original", title: "Original (no compression)")] + CompressionLevel.choices.map { .init(id: $0.id, title: $0.title) }),
                initial: "original", help: "Anything but Original also shrinks the merged file.", section: "Output"),
        ] + CompressionLevel.customOptions(key: "quality").map { var o = $0; o.section = "Output"; return o }
        options += [
            ToolOption(key: "paper", label: "Page size", kind: .menu(
                [.init(id: "keep", title: "Keep each page's size")] + paperChoices.map { .init(id: $0.id, title: "Fit all to \($0.title)") }),
                initial: "keep", section: "Pages"),
            ToolOption(key: "bookmarks", label: "Bookmark for each file", kind: .toggle, initial: "true",
                       help: "Listed in the sidebar of Preview and other PDF readers.", section: "Pages"),
            ToolOption(key: "odd", label: "Start each file on a right-hand page", kind: .toggle, initial: "false",
                       help: "Adds a blank page where needed, for double-sided printing.", section: "Pages"),
        ]
        if anyFile {
            options.append(ToolOption(key: "individual", label: "Each file as its own PDF", kind: .toggle, initial: "false",
                                      help: "Saved in Individual PDFs/.", section: "Also save"))
        }
        options += [
            ToolOption(key: "text", label: "Text file (.txt)", kind: .toggle, initial: "false", section: "Also save"),
            ToolOption(key: "word", label: "Word document (.docx)", kind: .toggle, initial: "false", section: "Also save"),
        ]
        return options
    }

    @Sendable private static func merge(_ job: ToolJob) async throws -> ToolReport {
        let v = job.values, ctx = job.context
        guard !job.files.isEmpty else { throw ToolError("Add some files first") }
        let extras = (v["quality"] == "original" || v["quality"].isEmpty ? 0 : 1) + (v.bool("text") ? 1 : 0) + (v.bool("word") ? 1 : 0)
        let steps = 3 + extras
        var report = ToolReport()

        // 1. Everything becomes a PDF. A merge with a file missing would be misleading, so any failure stops it.
        var parts: [(name: String, url: URL, pages: Int)] = []
        let converting = ctx.part(0, of: steps)
        for (i, file) in job.files.enumerated() {
            try Task.checkCancellation()
            ctx.status("\(file.ext == "pdf" ? "Reading" : "Converting") \(file.lastPathComponent)")
            do {
                let pdf = try await Converters.pdf(for: file, context: ctx)
                parts.append((file.stem, pdf, try PDFDocument.open(pdf).pageCount))
            } catch {
                try Task.checkCancellation()
                report.failures.append((file, error.localizedDescription))
            }
            converting.progress(Double(i + 1) / Double(job.files.count))
        }
        if !report.failures.isEmpty {
            report.headline = "Nothing was merged: \(plural(report.failures.count, "file")) couldn't be read. Remove or fix \(report.failures.count == 1 ? "it" : "them") and try again."
            return report
        }

        // 2. Join them.
        ctx.status("Merging \(plural(parts.count, "file"))")
        var queue: [URL] = [], starts: [Int] = [], total = 0
        for p in parts {
            if v.bool("odd"), total % 2 == 1, let last = try PDFDocument.open(queue.last!).lastPage {
                queue.append(try blankPage(last.displaySize, ctx))
                total += 1
            }
            starts.append(total)
            queue.append(p.url)
            total += p.pages
        }
        var current = ctx.scratch("pdf")
        if queue.count == 1 {
            try FileManager.default.copyItem(at: queue[0], to: current)
        } else {
            try await QPDF.merge(queue, to: current, context: ctx)
        }
        ctx.progress(2 / Double(steps))

        // 3. Page size and bookmarks.
        if let paper = ImageConverter.paperSize(v["paper"]) {
            ctx.status("Fitting pages to one size")
            let fitted = ctx.scratch("pdf")
            try await fit(try PDFDocument.open(current), to: fitted, paper: paper, context: ctx.part(2, of: steps))
            current = fitted
        }
        if v.bool("bookmarks"), parts.count > 1 {
            // Each file's own bookmarks go underneath.
            let marks = try parts.enumerated().map { i, p in
                Bookmark(title: p.name, page: starts[i], children: Bookmark.read(try PDFDocument.open(p.url)) { $0 + starts[i] })
            }
            try await QPDF.setBookmarks(marks, in: current, context: ctx)
        }
        ctx.progress(3 / Double(steps))

        // 4. Quality.
        var step = 3
        var note = plural(total, "page")
        if !["original", ""].contains(v["quality"]) {
            ctx.status("Compressing")
            let before = current
            let small = ctx.scratch("pdf")
            try await Ghostscript.compress(current, to: small, level: CompressionLevel(v["quality"], values: v), pages: total, context: ctx.part(step, of: steps))
            if small.byteCount < before.byteCount {
                note += " · \(before.sizeText) → \(small.sizeText)"
                current = small
            } else {
                note += " · \(before.sizeText), already as small as it gets"
            }
            step += 1
        } else {
            note += " · \(current.sizeText)"
        }
        let name = v.trimmed("name").isEmpty ? "Combined" : v.trimmed("name")
        let merged = try job.output(name, "pdf")
        try FileManager.default.moveItem(at: current, to: merged)
        report.outputs.append(ToolOutput(url: merged, note: note))

        if v.bool("text") {
            ctx.status("Extracting the text")
            let out = try job.output(name, "txt")
            do {
                try await TextExtract.writeText(merged, to: out, markers: true, context: ctx)
                report.outputs.append(ToolOutput(url: out, note: "Text of every page", place: .beside))
            } catch {
                try Task.checkCancellation()
                report.failures.append((out, error.localizedDescription))
            }
            step += 1
            ctx.progress(Double(step) / Double(steps))
        }
        if v.bool("word") {
            ctx.status("Making the Word document")
            let out = try job.output(name, "docx")
            try await DocxWriter.write(merged, to: out, pictures: true, context: ctx.part(step, of: steps))
            report.outputs.append(ToolOutput(url: out, note: "Page pictures and text"))
        }
        if v.bool("individual") {
            let folder = "Individual PDFs"
            for p in parts {
                let out = try job.output(p.name, "pdf", folder: folder)
                try FileManager.default.copyItem(at: p.url, to: out)
                report.outputs.append(ToolOutput(url: out, note: plural(p.pages, "page"), place: .beside))
            }
        }
        report.headline = "\(plural(parts.count, "file")) merged into one PDF"
        return report
    }

    private static func blankPage(_ size: CGSize, _ context: JobContext) throws -> URL {
        let url = context.scratch("pdf")
        var box = CGRect(origin: .zero, size: size)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw ToolError("Couldn't make a blank page") }
        ctx.beginPDFPage(nil); ctx.endPDFPage(); ctx.closePDF()
        return url
    }

    /// Scales every page to the paper, turned to match the page.
    private static func fit(_ doc: PDFDocument, to url: URL, paper: CGSize, context: JobContext) async throws {
        try await redraw(doc, to: url, context: context, pageSize: { p in
            p.displaySize.width > p.displaySize.height ? CGSize(width: paper.height, height: paper.width) : paper
        }, draw: { ctx, page, _, size in
            let from = page.displaySize
            let scale = min(size.width / from.width, size.height / from.height)
            ctx.translateBy(x: (size.width - from.width * scale) / 2, y: (size.height - from.height * scale) / 2)
            ctx.scaleBy(x: scale, y: scale)
            page.drawUpright(in: ctx)
        })
    }

    // MARK: Split

    static let splitPDF = PDFTool(
        id: "split", title: "Split PDF", blurb: "Cut a PDF into parts, or take out just the pages you need.",
        icon: "scissors", category: .organize, accepts: pdf, layout: .pages, folder: "Split", action: "Split PDF",
        options: [
            ToolOption(key: "mode", label: "How to split", kind: .cards([
                .init(id: "extract", title: "Take out pages", detail: "The pages you pick become one new PDF."),
                .init(id: "ranges", title: "By ranges", detail: "Each range becomes its own PDF."),
                .init(id: "every", title: "Every few pages", detail: "Equal parts with the same number of pages."),
                .init(id: "bookmarks", title: "By bookmarks", detail: "One PDF for each top-level bookmark."),
            ]), initial: "extract"),
            ToolOption(key: "pages", label: "Pages", kind: .text(prompt: "1-3, 5"), help: "Click pages to pick them, or type them here.",
                       showIf: { $0["mode"] == "extract" }),
            ToolOption(key: "ranges", label: "Ranges", kind: .text(prompt: "1-3, 4-6, 7-"), help: "Separate the parts with commas.",
                       showIf: { $0["mode"] == "ranges" }),
            ToolOption(key: "every", label: "Pages in each part", kind: .slider(1...50, step: 1, unit: ""), initial: "1",
                       showIf: { $0["mode"] == "every" }),
        ]
    ) { job in
        try await eachFile(job) { file, ctx in
            let doc = try PDFDocument.open(file)
            let v = job.values, count = doc.pageCount
            var parts: [(name: String, pages: [Int])] = []
            switch v["mode"] {
            case "ranges":
                parts = try PageRange.groups(v["ranges"], count: count).map { ("pages \(PageRange.text($0))", $0) }
            case "every":
                let n = max(v.int("every", 1), 1)
                let width = String(count).count
                parts = stride(from: 0, to: count, by: n).map { s in
                    let e = min(s + n, count)
                    let a = String(format: "%0\(width)d", s + 1), b = String(format: "%0\(width)d", e)
                    return (e - s == 1 ? "page \(a)" : "pages \(a)-\(b)", Array(s..<e))
                }
            case "bookmarks":
                let marks = Bookmark.read(doc).sorted { $0.page < $1.page }
                guard !marks.isEmpty else { throw ToolError("This PDF has no bookmarks") }
                for (i, m) in marks.enumerated() {
                    let end = i + 1 < marks.count ? marks[i + 1].page : count
                    let start = i == 0 ? 0 : m.page   // pages before the first bookmark go with it
                    if start < end { parts.append((String(format: "%02d ", i + 1) + m.title, Array(start..<end))) }
                }
            default:
                let pages = try PageRange.groups(v["pages"], count: count).flatMap { $0 }
                parts = [("pages \(PageRange.text(pages))", pages)]
            }
            let folder = parts.count > 1 ? file.stem : nil
            return try parts.enumerated().map { i, part in
                try Task.checkCancellation()
                let out = try job.output("\(file.stem) - \(part.name)", "pdf", folder: folder)
                try doc.subset(part.pages).save(out)
                ctx.progress(Double(i + 1) / Double(parts.count))
                return ToolOutput(url: out, note: "\(plural(part.pages.count, "page")) · \(out.sizeText)")
            }
        }
    }

    // MARK: Organize

    /// One page in the organizer: where it came from and how far it was turned.
    struct PagePlan: Equatable, Sendable {
        var page: Int
        var turn: Int
        /// "3@90,1" → page 3 turned right, then page 1.
        static func parse(_ text: String, count: Int) throws -> [PagePlan] {
            try text.split(separator: ",").map { part in
                let bits = part.split(separator: "@")
                guard let n = bits.first.flatMap({ Int($0) }), (1...count).contains(n) else { throw ToolError("Page \(part) doesn't exist") }
                return PagePlan(page: n - 1, turn: bits.count > 1 ? Int(bits[1]) ?? 0 : 0)
            }
        }
        static func text(_ plan: [PagePlan]) -> String {
            plan.map { $0.turn == 0 ? "\($0.page + 1)" : "\($0.page + 1)@\($0.turn)" }.joined(separator: ",")
        }
    }

    static let organizePDF = PDFTool(
        id: "organize", title: "Organize Pages", blurb: "Reorder, rotate and delete pages by hand.",
        icon: "rectangle.grid.2x2.fill", category: .organize, accepts: pdf, layout: .organizer, folder: "Organized", action: "Save PDF",
        options: [ToolOption(key: "plan", label: "", kind: .hidden)]
    ) { job in
        try await eachFile(job) { file, ctx in
            let doc = try PDFDocument.open(file)
            let plan = try PagePlan.parse(job.values["plan"], count: doc.pageCount)
            guard !plan.isEmpty else { throw ToolError("Every page was deleted. Keep at least one.") }
            let result = try doc.subset(plan.map(\.page))
            for (i, p) in plan.enumerated() where p.turn != 0 {
                if let page = result.page(at: i) { page.rotation = (page.rotation + p.turn + 360) % 360 }
            }
            let out = try job.output("\(file.stem) - organized", "pdf")
            try result.save(out)
            try await QPDF.keepBookmarks(from: doc, in: out, context: ctx) { old in plan.firstIndex { $0.page == old } }
            return [ToolOutput(url: out, note: "\(plural(plan.count, "page")) · \(out.sizeText)")]
        }
    }
}

private extension PDFDocument {
    var lastPage: PDFPage? { page(at: pageCount - 1) }
}
