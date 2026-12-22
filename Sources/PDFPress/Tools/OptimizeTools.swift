import AppKit
import PDFKit

extension Toolbox {
    static let compressPDF = PDFTool(
        id: "compress", title: "Compress PDF", blurb: "Make PDFs smaller at the quality you choose, or fit them under a size limit.",
        icon: "arrow.down.right.and.arrow.up.left", category: .optimize, accepts: pdf, requires: ["ghostscript"],
        folder: "Compressed", action: "Compress",
        options: [
            ToolOption(key: "level", label: "Quality", kind: .cards(CompressionLevel.choices + [
                .init(id: "target", title: "Fit a size limit", detail: "Uses the best quality that stays under your limit."),
            ]), initial: "recommended"),
        ] + CompressionLevel.customOptions(key: "level") + [
            ToolOption(key: "limit", label: "Size limit", kind: .slider(1...50, step: 1, unit: "MB"), initial: "10",
                       showIf: { $0["level"] == "target" }),
            ToolOption(key: "gray", label: "Convert to black and white", kind: .toggle, initial: "false"),
        ]
    ) { job in
        var before: Int64 = 0, after: Int64 = 0
        var report = try await eachFile(job) { file, ctx in
            let pages = try PDFDocument.open(file).pageCount
            let v = job.values
            var best: URL?
            var extra = ""
            if v["level"] == "target" {
                let limit = Int64(v.double("limit", 10) * 1_000_000)
                if file.byteCount <= limit, !v.bool("gray") {
                    best = file
                    extra = " · already under the limit"
                } else {
                    let ladder: [CompressionLevel] = [.light, .recommended, .strong, .extreme, .init(dpi: 50, quality: 20)]
                    for (i, var level) in ladder.enumerated() {
                        level.grayscale = v.bool("gray")
                        let out = ctx.scratch("pdf")
                        try await Ghostscript.compress(file, to: out, level: level, pages: pages, context: ctx.part(i, of: ladder.count))
                        if best == nil || out.byteCount < best!.byteCount { best = out }
                        if out.byteCount <= limit { break }
                    }
                    if best!.byteCount > limit { extra = " · couldn't get under \(v.int("limit", 10)) MB" }
                }
            } else {
                let out = ctx.scratch("pdf")
                try await Ghostscript.compress(file, to: out, level: CompressionLevel(v["level"], values: v), pages: pages, context: ctx)
                best = out
            }
            // Never hand back something bigger than what came in.
            if best!.byteCount >= file.byteCount, !v.bool("gray") {
                best = file
                if extra.isEmpty { extra = " · already as small as it gets, copied unchanged" }
            }
            let out = try job.output("\(file.stem) - compressed", "pdf")
            try FileManager.default.copyItem(at: best!, to: out)
            before += file.byteCount
            after += out.byteCount
            let saved = file.byteCount > 0 ? Int((1 - Double(out.byteCount) / Double(file.byteCount)) * 100) : 0
            return [ToolOutput(url: out, note: "\(file.sizeText) → \(out.sizeText)" + (saved > 0 ? " · \(saved)% smaller" : "") + extra)]
        }
        if before > after, before > 0 {
            report.headline = "\(Int((1 - Double(after) / Double(before)) * 100))% smaller: saved \(ByteCountFormatter.string(fromByteCount: before - after, countStyle: .file))"
        }
        return report
    }

    static let repairPDF = PDFTool(
        id: "repair", title: "Repair PDF", blurb: "Rebuild a damaged PDF and recover the pages that can be read.",
        icon: "wrench.and.screwdriver.fill", category: .optimize, accepts: pdf, requires: ["ghostscript"],
        folder: "Repaired", action: "Repair"
    ) { job in
        try await eachFile(job) { file, ctx in
            let tmp = ctx.scratch("pdf")
            try await Ghostscript.rebuild(file, to: tmp, context: ctx)
            guard let doc = PDFDocument(url: tmp), doc.pageCount > 0 else { throw ToolError("No readable pages were found in this file") }
            let out = try job.output("\(file.stem) - repaired", "pdf")
            try FileManager.default.moveItem(at: tmp, to: out)
            return [ToolOutput(url: out, note: "\(plural(doc.pageCount, "page")) recovered · \(out.sizeText)")]
        }
    }

    static let ocrPDF = PDFTool(
        id: "ocr", title: "Recognize Text (OCR)", blurb: "Make scans searchable, so you can select and copy their text.",
        icon: "text.viewfinder", category: .optimize, accepts: pdf.union(ImageConverter.types),
        folder: "Searchable", action: "Recognize Text",
        options: [
            ToolOption(key: "language", label: "Language", kind: .menu(TextRecognition.languages), initial: "auto"),
            ToolOption(key: "skip", label: "Skip pages that already have text", kind: .toggle, initial: "true"),
        ],
        footnote: "Runs entirely on this Mac. The first time can take a few minutes while macOS gets ready. Check important numbers and names against the scan."
    ) { job in
        try await eachFile(job) { file, ctx in
            let doc = try PDFDocument.open(try await Converters.pdf(for: file, context: ctx))
            var read = 0, skipped = 0
            let out = try job.output("\(file.stem) - searchable", "pdf")
            try await redraw(doc, to: out, context: ctx) { cg, page, i, size in
                page.drawUpright(in: cg)
                if job.values.bool("skip"), (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count > 20 { skipped += 1; return }
                ctx.status("\(file.lastPathComponent), page \(i + 1) of \(doc.pageCount)")
                // About 200 dpi, less for very large pages.
                let dpi = min(200, 5000 / max(size.width, size.height) * 72)
                guard let image = page.rendered(dpi: dpi) else { return }
                if !UserDefaults.standard.bool(forKey: "ocrReady") { ctx.status("macOS is preparing text recognition. The first time can take a few minutes.") }
                let words = try TextRecognition.read(image, language: job.values["language"])
                UserDefaults.standard.set(true, forKey: "ocrReady")
                TextRecognition.drawInvisible(words, in: cg, page: size)
                if !words.isEmpty { read += 1 }
            }
            let note = "Text found on \(plural(read, "page"))" + (skipped > 0 ? ", \(skipped) already had text" : "")
            return [ToolOutput(url: out, note: note)]
        }
    }

    static let archivePDF = PDFTool(
        id: "pdfa", title: "PDF to PDF/A", blurb: "The archive format for documents that must open the same way years from now.",
        icon: "archivebox.fill", category: .optimize, accepts: pdf, requires: ["ghostscript"],
        folder: "PDF-A", action: "Convert to PDF/A",
        options: [ToolOption(key: "part", label: "Version", kind: .menu([
            .init(id: "2", title: "PDF/A-2b (recommended)"), .init(id: "1", title: "PDF/A-1b (oldest, most strict)"), .init(id: "3", title: "PDF/A-3b"),
        ]), initial: "2")],
        footnote: "If an office or court requires PDF/A, check the result with their validator."
    ) { job in
        try await eachFile(job) { file, ctx in
            let pages = try PDFDocument.open(file).pageCount
            let out = try job.output("\(file.stem) - PDFA", "pdf")
            let part = job.values.int("part", 2)
            try await Ghostscript.archive(file, to: out, part: part, pages: pages, context: ctx)
            return [ToolOutput(url: out, note: "PDF/A-\(part)b · \(out.sizeText)")]
        }
    }
}
