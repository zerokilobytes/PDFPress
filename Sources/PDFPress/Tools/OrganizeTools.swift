import AppKit
import PDFKit

extension Toolbox {
    static let mergeAnything = PDFTool(
        id: "merge", title: "Merge Anything to PDF",
        blurb: "Drop in Word, PowerPoint, Excel, pictures, e-books, web pages and PDFs. Get one PDF back.",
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
            ToolOption(key: "plan", label: "", kind: .hidden),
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
                let pdf = try await Converters.pdf(for: file, context: converting.part(i, of: job.files.count))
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
        let plan = try PagePlan.parse(v["plan"], counts: parts.map(\.pages))
        var current = ctx.scratch("pdf")
        let (total, places) = try await assemble(parts, plan: plan, rightHand: v.bool("odd"), to: current, context: ctx)
        ctx.progress(2 / Double(steps))

        // 3. Page size and bookmarks.
        if let paper = ImageConverter.paperSize(v["paper"]) {
            ctx.status("Fitting pages to one size")
            let fitted = ctx.scratch("pdf")
            try await fit(try PDFDocument.open(current), to: fitted, paper: paper, context: ctx.part(2, of: steps))
            current = fitted
        }
        if v.bool("bookmarks"), parts.count > 1 {
            let marks = try bookmarks(parts, plan: plan, places: places)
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

    /// Writes the planned pages and returns the page count and where each planned page ended up.
    /// With `rightHand`, a blank page goes in wherever another file would start on a left-hand page.
    private static func assemble(_ parts: [(name: String, url: URL, pages: Int)], plan: [PagePlan], rightHand: Bool,
                                 to out: URL, context: JobContext) async throws -> (total: Int, places: [Int]) {
        var queue: [(file: URL, pages: String)] = [], turns: [Int: [Int]] = [:], places: [Int] = [], total = 0
        var run: [Int] = []
        for (i, p) in plan.enumerated() {
            let newFile = i == 0 || plan[i - 1].file != p.file
            if rightHand, newFile, total % 2 == 1 {
                let last = plan[i - 1]
                var size = try PDFDocument.open(parts[last.file].url).page(at: last.page)?.displaySize ?? CGSize(width: 612, height: 792)
                if last.turn % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
                queue.append((try blankPage(size, context), "1"))
                total += 1
            }
            run.append(p.page + 1)
            places.append(total)
            total += 1
            if p.turn != 0 { turns[p.turn, default: []].append(total) }
            if i + 1 == plan.count || plan[i + 1].file != p.file {
                queue.append((parts[p.file].url, run.map(String.init).joined(separator: ",")))
                run = []
            }
        }
        try await QPDF.assemble(queue, turns: turns, to: out, context: context)
        return (total, places)
    }

    /// A bookmark for each file at its first page, with the file's own bookmarks underneath.
    private static func bookmarks(_ parts: [(name: String, url: URL, pages: Int)], plan: [PagePlan], places: [Int]) throws -> [Bookmark] {
        try parts.enumerated().compactMap { i, part -> Bookmark? in
            var at: [Int: Int] = [:]
            for (p, place) in zip(plan, places) where p.file == i && at[p.page] == nil { at[p.page] = place }
            guard let first = at.values.min() else { return nil }
            return Bookmark(title: part.name, page: first, children: Bookmark.read(try PDFDocument.open(part.url)) { at[$0] })
        }.sorted { $0.page < $1.page }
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

    /// One page of the result: which file and page it comes from and how far it's turned.
    struct PagePlan: Equatable, Sendable {
        var file = 0
        var page: Int
        var turn = 0

        /// "3@90,2:1,3:*" → page 3 of the first file turned right, page 1 of the second, all of the third.
        /// Nothing means every page in order.
        static func parse(_ text: String, counts: [Int]) throws -> [PagePlan] {
            func all(_ f: Int) -> [PagePlan] { (0..<counts[f]).map { PagePlan(file: f, page: $0) } }
            if text.trimmingCharacters(in: .whitespaces).isEmpty { return counts.indices.flatMap(all) }
            return try text.split(separator: ",").flatMap { part -> [PagePlan] in
                var rest = part.trimmingCharacters(in: .whitespaces)[...], file = 1
                if let colon = rest.firstIndex(of: ":") {
                    file = Int(rest[..<colon]) ?? 0
                    rest = rest[rest.index(after: colon)...]
                }
                guard counts.indices.contains(file - 1) else { throw ToolError("“\(part)”: there is no such file") }
                if rest == "*" { return all(file - 1) }
                let bits = rest.split(separator: "@")
                guard let n = bits.first.flatMap({ Int($0) }), n >= 1, n <= counts[file - 1] else { throw ToolError("Page \(part) doesn't exist") }
                let turn = bits.count > 1 ? Int(bits[1]) ?? -1 : 0
                guard [0, 90, 180, 270].contains(turn) else { throw ToolError("“\(part)”: pages turn by 90, 180 or 270") }
                return [PagePlan(file: file - 1, page: n - 1, turn: turn)]
            }
        }

        static func text(_ plan: [PagePlan]) -> String {
            plan.map { ($0.file == 0 ? "" : "\($0.file + 1):") + "\($0.page + 1)" + ($0.turn == 0 ? "" : "@\($0.turn)") }.joined(separator: ",")
        }
    }

    static let organizePDF = PDFTool(
        id: "organize", title: "Organize Pages", blurb: "Reorder, rotate and delete pages, or mix pages of several PDFs.",
        icon: "rectangle.grid.2x2.fill", category: .organize, accepts: pdf, layout: .organizer, requires: ["qpdf"],
        folder: "Organized", action: "Save PDF",
        options: [ToolOption(key: "plan", label: "", kind: .hidden)]
    ) { job in
        guard let first = job.files.first else { throw ToolError("Add a PDF first") }
        let parts = try job.files.map { (name: $0.stem, url: $0, pages: try PDFDocument.open($0).pageCount) }
        let plan = try PagePlan.parse(job.values["plan"], counts: parts.map(\.pages))
        let out = try job.output("\(first.stem) - organized", "pdf")
        job.context.status("Arranging \(plural(plan.count, "page"))")
        let (total, places) = try await assemble(parts, plan: plan, rightHand: false, to: out, context: job.context)
        let marks = try bookmarks(parts, plan: plan, places: places)
        // One file keeps its own bookmarks; several get one each, like a merge.
        try await QPDF.setBookmarks(parts.count > 1 ? marks : marks.first?.children ?? [], in: out, context: job.context)
        return ToolReport(outputs: [ToolOutput(url: out, note: "\(plural(total, "page")) · \(out.sizeText)")])
    }
}
