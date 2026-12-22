import AppKit
import ImageIO

/// Pictures → PDF without losing quality, using macOS itself.
struct ImageConverter: Converter {
    let name = "macOS"
    let requiredTools: [String] = []
    static let types: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "gif", "bmp", "tif", "tiff", "webp", "avif", "jp2", "psd", "tga", "ico"]
    var fileExtensions: Set<String> { Self.types }

    func convert(_ source: URL, into folder: URL, context: JobContext) async throws -> URL {
        let out = folder.appendingPathComponent(source.stem).appendingPathExtension("pdf")
        try Self.write([source], to: out, paper: "fit", orientation: "auto", margin: 0, context: context)
        return out
    }

    static func paperSize(_ id: String) -> CGSize? {
        switch id {
        case "a4": return CGSize(width: 595.28, height: 841.89)
        case "letter": return CGSize(width: 612, height: 792)
        default: return nil
        }
    }

    /// One page per picture; multi-page TIFFs get a page each.
    static func write(_ images: [URL], to out: URL, paper: String, orientation: String, margin: CGFloat, context: JobContext) throws {
        guard let ctx = CGContext(out as CFURL, mediaBox: nil, nil) else { throw ToolError("Couldn't write \(out.lastPathComponent)") }
        for (n, url) in images.enumerated() {
            try Task.checkCancellation()
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0 else {
                throw ToolError("\(url.lastPathComponent) isn't a readable picture")
            }
            let frames = ["tif", "tiff"].contains(url.ext) ? CGImageSourceGetCount(src) : 1
            for i in 0..<frames {
                let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any] ?? [:]
                let turned = (props[kCGImagePropertyOrientation] as? Int ?? 1) != 1
                var image = CGImageSourceCreateImageAtIndex(src, i, nil)
                if turned, let full = image {
                    // Photos store their rotation separately; this bakes it in.
                    image = CGImageSourceCreateThumbnailAtIndex(src, i, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: max(full.width, full.height),
                    ] as CFDictionary)
                }
                guard let image else { throw ToolError("\(url.lastPathComponent) isn't a readable picture") }
                let pixels = CGSize(width: image.width, height: image.height)
                var page: CGSize
                if let fixed = paperSize(paper) {
                    let wide = orientation == "landscape" || (orientation == "auto" && pixels.width > pixels.height)
                    page = wide ? CGSize(width: fixed.height, height: fixed.width) : fixed
                } else {
                    // Fit: the page takes the picture's shape, about as wide as a sheet of paper.
                    let scale = 842 / max(pixels.width, pixels.height)
                    page = CGSize(width: pixels.width * scale + margin * 2, height: pixels.height * scale + margin * 2)
                }
                let area = CGRect(origin: .zero, size: page).insetBy(dx: margin, dy: margin)
                let scale = min(area.width / pixels.width, area.height / pixels.height)
                let size = CGSize(width: pixels.width * scale, height: pixels.height * scale)
                var box = CGRect(origin: .zero, size: page)
                ctx.beginPage(mediaBox: &box)
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height))
                ctx.endPage()
            }
            context.progress(Double(n + 1) / Double(images.count))
        }
        ctx.closePDF()
    }
}
