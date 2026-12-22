import AppKit
import PDFKit

extension Toolbox {
    static let rotatePDF = PDFTool(
        id: "rotate", title: "Rotate PDF", blurb: "Turn all pages, or only the ones that are sideways.",
        icon: "rotate.right.fill", category: .edit, accepts: pdf, layout: .preview, folder: "Rotated", action: "Rotate",
        options: [
            ToolOption(key: "angle", label: "Turn", kind: .menu([
                .init(id: "90", title: "Right 90°"), .init(id: "270", title: "Left 90°"), .init(id: "180", title: "Upside down 180°"),
            ]), initial: "90"),
            pagesOption,
        ]
    ) { job in
        try await eachFile(job) { file, ctx in
            let doc = try PDFDocument.open(file)
            let pages = try PageRange.pages(job.values["pages"], count: doc.pageCount)
            for p in pages { if let page = doc.page(at: p) { page.rotation = (page.rotation + job.values.int("angle", 90)) % 360 } }
            let out = try job.output("\(file.stem) - rotated", "pdf")
            try doc.save(out, for: ctx)
            try await QPDF.keepBookmarks(from: doc, in: out, context: ctx)
            return [ToolOutput(url: out, note: "\(plural(pages.count, "page")) turned")]
        }
    }

    static let pageNumbers = PDFTool(
        id: "page-numbers", title: "Page Numbers", blurb: "Number the pages, in the place and style you like.",
        icon: "textformat.123", category: .edit, accepts: pdf, layout: .preview, folder: "Numbered", action: "Add Page Numbers",
        options: [
            ToolOption(key: "format", label: "Style", kind: .menu([
                .init(id: "n", title: "1"), .init(id: "page", title: "Page 1"), .init(id: "slash", title: "1 / 12"), .init(id: "of", title: "Page 1 of 12"),
            ]), initial: "n"),
            ToolOption(key: "position", label: "Position", kind: .menu(Anchor.edges), initial: "bc"),
            ToolOption(key: "start", label: "First number", kind: .text(prompt: "1"), initial: "1"),
            ToolOption(key: "size", label: "Text size", kind: .slider(6...36, step: 1, unit: "pt"), initial: "11"),
            ToolOption(key: "margin", label: "Distance from the edge", kind: .slider(6...72, step: 2, unit: "pt"), initial: "24"),
            ToolOption(key: "color", label: "Color", kind: .color, initial: "#333333"),
            pagesOption,
        ]
    ) { job in
        let v = job.values
        guard let start = Int(v.trimmed("start").isEmpty ? "1" : v.trimmed("start")) else { throw ToolError("The first number has to be a whole number") }
        return try await stamp(job, suffix: "numbered") { ctx, i, order, count, size in
            let n = start + order, last = start + count - 1
            let text: String
            switch v["format"] {
            case "page": text = "Page \(n)"
            case "slash": text = "\(n) / \(last)"
            case "of": text = "Page \(n) of \(last)"
            default: text = "\(n)"
            }
            let s = TextStamp(text, font: .systemFont(ofSize: v.double("size", 11)), color: hexColor(v["color"]))
            let at = Anchor.center(v["position"], size: s.size, page: size, margin: v.double("margin", 24))
            ctx.translateBy(x: at.x, y: at.y)
            s.drawCentered(in: ctx)
        }
    }

    static let watermark = PDFTool(
        id: "watermark", title: "Watermark", blurb: "Stamp text or a logo over every page.",
        icon: "drop.fill", category: .edit, accepts: pdf, layout: .preview, folder: "Watermarked", action: "Add Watermark",
        options: [
            ToolOption(key: "kind", label: "Watermark", kind: .menu([.init(id: "text", title: "Text"), .init(id: "image", title: "Picture")]), initial: "text"),
            ToolOption(key: "text", label: "Text", kind: .text(prompt: "DRAFT"), initial: "DRAFT", showIf: { $0["kind"] != "image" }),
            ToolOption(key: "image", label: "Picture", kind: .image, showIf: { $0["kind"] == "image" }),
            ToolOption(key: "place", label: "Position", kind: .menu(Anchor.nine + [.init(id: "tile", title: "Repeat across the page")]), initial: "mc"),
            ToolOption(key: "scale", label: "Size", kind: .slider(5...100, step: 5, unit: "% of page"), initial: "60"),
            ToolOption(key: "angle", label: "Angle", kind: .slider(-90...90, step: 5, unit: "°"), initial: "45"),
            ToolOption(key: "opacity", label: "Opacity", kind: .slider(5...100, step: 5, unit: "%"), initial: "20"),
            ToolOption(key: "color", label: "Color", kind: .color, initial: "#D0021B", showIf: { $0["kind"] != "image" }),
            pagesOption,
        ]
    ) { job in
        let v = job.values
        let art = try Art(v, text: v.trimmed("text"), fontName: nil)
        return try await stamp(job, suffix: "watermarked") { ctx, _, _, _, size in
            let width = min(size.width, size.height) * v.double("scale", 60) / 100
            let art = art.sized(width: width)
            let angle = v.double("angle", 45) * .pi / 180
            // The space it takes once it's turned.
            let turned = CGSize(width: abs(art.size.width * cos(angle)) + abs(art.size.height * sin(angle)),
                                height: abs(art.size.width * sin(angle)) + abs(art.size.height * cos(angle)))
            ctx.setAlpha(v.double("opacity", 20) / 100)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            var spots = [Anchor.center(v["place"], size: turned, page: size, margin: 24)]
            if v["place"] == "tile" {
                let dx = turned.width + 30, dy = turned.height + 30
                spots = stride(from: turned.width / 2, to: size.width + turned.width / 2, by: dx).flatMap { x in
                    stride(from: turned.height / 2, to: size.height + turned.height / 2, by: dy).map { CGPoint(x: x, y: $0) }
                }
            }
            for spot in spots {
                ctx.saveGState()
                ctx.translateBy(x: spot.x, y: spot.y)
                ctx.rotate(by: angle)
                art.draw(ctx)
                ctx.restoreGState()
            }
            ctx.endTransparencyLayer()
        }
    }

    static let signPDF = PDFTool(
        id: "sign", title: "Sign PDF", blurb: "Place your signature, typed or from a picture.",
        icon: "signature", category: .edit, accepts: pdf, layout: .preview, folder: "Signed", action: "Sign",
        options: [
            ToolOption(key: "kind", label: "Signature", kind: .menu([.init(id: "text", title: "Type it"), .init(id: "image", title: "Use a picture")]), initial: "text"),
            ToolOption(key: "text", label: "Your name", kind: .text(prompt: "Your name"), showIf: { $0["kind"] != "image" }),
            ToolOption(key: "font", label: "Handwriting", kind: .menu([
                .init(id: "SnellRoundhand", title: "Classic"), .init(id: "BradleyHandITCTT-Bold", title: "Casual"), .init(id: "SavoyeLetPlain", title: "Elegant"),
            ]), initial: "SnellRoundhand", showIf: { $0["kind"] != "image" }),
            ToolOption(key: "image", label: "Picture", kind: .image, help: "A PNG with a clear background looks best.", showIf: { $0["kind"] == "image" }),
            ToolOption(key: "color", label: "Ink", kind: .color, initial: "#12307A", showIf: { $0["kind"] != "image" }),
            ToolOption(key: "scale", label: "Size", kind: .slider(5...80, step: 1, unit: "% of page"), initial: "30"),
            ToolOption(key: "x", label: "Across", kind: .slider(0...100, step: 1, unit: "%"), initial: "75"),
            ToolOption(key: "y", label: "Down", kind: .slider(0...100, step: 1, unit: "%"), initial: "85"),
            ToolOption(key: "date", label: "Add today's date below", kind: .toggle, initial: "false"),
            ToolOption(key: "where", label: "Sign on", kind: .menu([
                .init(id: "last", title: "Last page"), .init(id: "first", title: "First page"), .init(id: "all", title: "Every page"), .init(id: "some", title: "Chosen pages"),
            ]), initial: "last"),
            { var o = pagesOption; o.showIf = { $0["where"] == "some" }; return o }(),
        ],
        footnote: "This is a picture of your signature, not a certificate-based digital signature."
    ) { job in
        let v = job.values
        let art = try Art(v, text: v.trimmed("text"), fontName: v["font"])
        let day = v.bool("date") ? Date().formatted(date: .long, time: .omitted) : ""
        return try await stamp(job, suffix: "signed", pages: { count in
            switch v["where"] {
            case "first": return [0]
            case "all": return Array(0..<count)
            case "some": return try PageRange.pages(v["pages"], count: count)
            default: return [count - 1]
            }
        }) { ctx, _, _, _, size in
            let art = art.sized(width: size.width * v.double("scale", 30) / 100)
            // Stay on the page wherever the sliders are.
            let x = min(max(size.width * v.double("x", 75) / 100, art.size.width / 2), max(size.width - art.size.width / 2, art.size.width / 2))
            let y = min(max(size.height * (1 - v.double("y", 85) / 100), art.size.height / 2 + 14), size.height - art.size.height / 2)
            ctx.translateBy(x: x, y: y)
            art.draw(ctx)
            if !day.isEmpty {
                ctx.translateBy(x: 0, y: -art.size.height / 2 - 6)
                TextStamp(day, font: .systemFont(ofSize: 9), color: .darkGray).drawCentered(in: ctx)
            }
        }
    }

    static let cropPDF = PDFTool(
        id: "crop", title: "Crop PDF", blurb: "Trim the margins of every page.",
        icon: "crop", category: .edit, accepts: pdf, layout: .preview, folder: "Cropped", action: "Crop",
        options: ["top", "bottom", "left", "right"].map {
            ToolOption(key: $0, label: $0.capitalized, kind: .slider(0...45, step: 1, unit: "%"), initial: "5")
        } + [pagesOption],
        footnote: "Cropping hides the edges, it doesn't erase them. To remove private details, use Redact."
    ) { job in
        try await eachFile(job) { file, ctx in
            let doc = try PDFDocument.open(file)
            let v = job.values
            let pages = try PageRange.pages(v["pages"], count: doc.pageCount)
            for p in pages {
                guard let page = doc.page(at: p) else { continue }
                // Edges as seen on screen, starting from the top and going clockwise.
                let seen = ["top", "right", "bottom", "left"].map { v.double($0) / 100 }
                // Rotation is clockwise, so the visible top is the page's own left edge at 90°.
                let shift = (page.rotation / 90 + 4) % 4
                let own = (0..<4).map { seen[($0 + shift) % 4] }
                let b = page.bounds(for: .cropBox)
                page.setBounds(CGRect(x: b.minX + b.width * own[3], y: b.minY + b.height * own[2],
                                      width: b.width * (1 - own[1] - own[3]), height: b.height * (1 - own[0] - own[2])), for: .cropBox)
            }
            let out = try job.output("\(file.stem) - cropped", "pdf")
            try doc.save(out, for: ctx)
            try await QPDF.keepBookmarks(from: doc, in: out, context: ctx)
            return [ToolOutput(url: out, note: "\(plural(pages.count, "page")) cropped")]
        }
    }

    /// Draws something on top of the chosen pages.
    private static func stamp(_ job: ToolJob, suffix: String, pages: ((Int) throws -> [Int])? = nil,
                              draw: (_ ctx: CGContext, _ page: Int, _ order: Int, _ count: Int, _ size: CGSize) throws -> Void) async throws -> ToolReport {
        try await eachFile(job) { file, ctx in
            let doc = try PDFDocument.open(file)
            let chosen = try pages?(doc.pageCount) ?? PageRange.pages(job.values["pages"], count: doc.pageCount)
            let order = Dictionary(uniqueKeysWithValues: chosen.sorted().enumerated().map { ($1, $0) })
            let out = try job.output("\(file.stem) - \(suffix)", "pdf")
            try await redraw(doc, to: out, context: ctx) { cg, page, i, size in
                page.drawUpright(in: cg)
                guard let n = order[i] else { return }
                cg.saveGState()
                try draw(cg, i, n, chosen.count, size)
                cg.restoreGState()
            }
            return [ToolOutput(url: out, note: "\(plural(chosen.count, "page")) · \(out.sizeText)")]
        }
    }

    /// The text or picture of a watermark or signature.
    private struct Art {
        var size: CGSize
        var draw: (CGContext) -> Void
        private let build: (CGFloat) -> (CGSize, (CGContext) -> Void)

        init(_ v: ToolValues, text: String, fontName: String?) throws {
            if v["kind"] == "image" {
                guard !v["image"].isEmpty else { throw ToolError("Choose a picture first") }
                guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: v["image"]) as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw ToolError("That picture can't be read") }
                self.init { width in
                    let size = CGSize(width: width, height: width * CGFloat(image.height) / CGFloat(image.width))
                    return (size, { $0.draw(image, in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)) })
                }
            } else {
                guard !text.isEmpty else { throw ToolError(fontName == nil ? "Enter the watermark text" : "Type your name first") }
                let color = hexColor(v["color"])
                self.init { width in
                    func font(_ s: CGFloat) -> NSFont { fontName.flatMap { NSFont(name: $0, size: s) } ?? .boldSystemFont(ofSize: s) }
                    let probe = TextStamp(text, font: font(100), color: color)
                    let stamp = TextStamp(text, font: font(100 * width / max(probe.size.width, 1)), color: color)
                    return (stamp.size, stamp.drawCentered)
                }
            }
        }

        private init(_ build: @escaping (CGFloat) -> (CGSize, (CGContext) -> Void)) {
            let first = build(100)
            size = first.0
            draw = first.1
            self.build = build
        }

        func sized(width: CGFloat) -> Art {
            var copy = self
            (copy.size, copy.draw) = build(width)
            return copy
        }
    }
}
