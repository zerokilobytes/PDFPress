import AppKit
import PDFKit

extension PDFDocument {
    /// Opens a PDF for a tool, with a clear message when it can't be used.
    static func open(_ url: URL) throws -> PDFDocument {
        guard let doc = PDFDocument(url: url) else {
            throw ToolError("This file isn't a readable PDF. Try the Repair tool.")
        }
        if doc.isLocked { throw ToolError("This PDF is locked with a password. Use the Unlock tool first.") }
        guard doc.pageCount > 0 else { throw ToolError("This PDF has no pages") }
        return doc
    }

    func save(_ url: URL, options: [PDFDocumentWriteOption: Any] = [:]) throws {
        guard write(to: url, withOptions: options) else { throw ToolError("Couldn't write \(url.lastPathComponent)") }
    }

    /// Saves the document, or just the page a live preview asked for.
    func save(_ url: URL, for context: JobContext) throws {
        try (context.onlyPage.map { try subset([$0]) } ?? self).save(url)
    }

    /// A new document made of these pages (indexes from 0).
    func subset(_ pages: [Int]) throws -> PDFDocument {
        let out = PDFDocument()
        for p in pages {
            guard let page = page(at: p)?.copy() as? PDFPage else { throw ToolError("Couldn't copy page \(p + 1)") }
            out.insert(page, at: out.pageCount)
        }
        return out
    }
}

extension PDFPage {
    /// The visible size, with rotation applied.
    var displaySize: CGSize {
        let b = bounds(for: .cropBox)
        return rotation % 180 == 0 ? b.size : CGSize(width: b.height, height: b.width)
    }

    /// Draws the page as it's displayed, with its bottom-left corner at the origin.
    func drawUpright(in ctx: CGContext) {
        ctx.saveGState()
        ctx.clip(to: CGRect(origin: .zero, size: displaySize))
        draw(with: .cropBox, to: ctx)
        ctx.restoreGState()
    }

    func rendered(dpi: CGFloat) -> CGImage? {
        let scale = dpi / 72, size = displaySize
        guard let ctx = CGContext(data: nil, width: max(Int(size.width * scale), 1), height: max(Int(size.height * scale), 1),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        ctx.scaleBy(x: scale, y: scale)
        drawUpright(in: ctx)
        return ctx.makeImage()
    }
}

extension CGImage {
    /// The same picture as a JPEG, which is stored as it is in a PDF. Other pictures are stored uncompressed or nearly so.
    func asJPEG(quality: Double) -> CGImage? {
        let data = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, self, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(to), let from = CGDataProvider(data: data) else { return nil }
        return CGImage(jpegDataProviderSource: from, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Writes a copy of a PDF by redrawing each page. Text and vectors stay sharp.
/// `pageSize` can change the paper; `draw` paints the page and anything on top of it.
func redraw(_ doc: PDFDocument, to url: URL, context: JobContext,
            pageSize: (PDFPage) -> CGSize = { $0.displaySize },
            draw: (CGContext, PDFPage, Int, CGSize) throws -> Void) async throws {
    guard let ctx = CGContext(url as CFURL, mediaBox: nil, nil) else { throw ToolError("Couldn't write \(url.lastPathComponent)") }
    for i in context.onlyPage.map({ [$0] }) ?? Array(0..<doc.pageCount) {
        try Task.checkCancellation()
        guard let page = doc.page(at: i) else { continue }
        let size = pageSize(page)
        var box = CGRect(origin: .zero, size: size)
        ctx.beginPage(mediaBox: &box)
        try autoreleasepool { try draw(ctx, page, i, size) }
        ctx.endPage()
        context.progress(Double(i + 1) / Double(doc.pageCount))
    }
    ctx.closePDF()
    // Redrawing drops web links and bookmarks, so put them back.
    if context.onlyPage == nil {
        try restoreLinks(from: doc, in: url)
        try await QPDF.keepBookmarks(from: doc, in: url, context: context)
    }
}

private func restoreLinks(from source: PDFDocument, in url: URL) throws {
    guard let out = PDFDocument(url: url) else { throw ToolError("Couldn't read back \(url.lastPathComponent)") }
    var changed = false
    for i in 0..<min(source.pageCount, out.pageCount) {
        guard let from = source.page(at: i), let to = out.page(at: i), from.rotation == 0,
              from.displaySize == to.displaySize else { continue }
        let origin = from.bounds(for: .cropBox).origin
        for a in from.annotations where a.type == "Link" {
            guard let link = a.url else { continue }
            let copy = PDFAnnotation(bounds: a.bounds.offsetBy(dx: -origin.x, dy: -origin.y), forType: .link, withProperties: nil)
            copy.url = link
            to.addAnnotation(copy)
            changed = true
        }
    }
    if changed { try out.save(url) }
}

/// Nine spots on a page, used for watermarks, numbers and signatures.
enum Anchor {
    static let nine: [ToolOption.Choice] = [
        .init(id: "tl", title: "Top left"), .init(id: "tc", title: "Top center"), .init(id: "tr", title: "Top right"),
        .init(id: "ml", title: "Middle left"), .init(id: "mc", title: "Center"), .init(id: "mr", title: "Middle right"),
        .init(id: "bl", title: "Bottom left"), .init(id: "bc", title: "Bottom center"), .init(id: "br", title: "Bottom right"),
    ]
    static let edges = nine.filter { !$0.id.hasPrefix("m") }

    /// The center point for something of `size`.
    static func center(_ id: String, size: CGSize, page: CGSize, margin: CGFloat) -> CGPoint {
        let x: CGFloat = id.hasSuffix("l") ? margin + size.width / 2 : id.hasSuffix("r") ? page.width - margin - size.width / 2 : page.width / 2
        let y: CGFloat = id.hasPrefix("t") ? page.height - margin - size.height / 2 : id.hasPrefix("b") ? margin + size.height / 2 : page.height / 2
        return CGPoint(x: x, y: y)
    }
}

func hexColor(_ hex: String) -> NSColor {
    let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
    return NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
}

/// A line of text ready to be drawn into a PDF.
struct TextStamp {
    let line: CTLine
    let size: CGSize
    private let descent: CGFloat

    init(_ text: String, font: NSFont, color: NSColor) {
        line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        var a: CGFloat = 0, d: CGFloat = 0
        let w = CTLineGetTypographicBounds(line, &a, &d, nil)
        size = CGSize(width: w, height: a + d)
        descent = d
    }

    /// Draws centered on the origin.
    func drawCentered(in ctx: CGContext) {
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: -size.width / 2, y: -size.height / 2 + descent)
        CTLineDraw(line, ctx)
    }
}
