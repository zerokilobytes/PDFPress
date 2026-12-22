import Foundation

/// How small to make a PDF. Shared by Compress and Merge.
struct CompressionLevel: Sendable {
    /// Pictures sharper than this are scaled down to it.
    var dpi: Int
    /// JPEG quality, 1–100.
    var quality: Int
    var grayscale = false

    static let light = CompressionLevel(dpi: 220, quality: 85)
    static let recommended = CompressionLevel(dpi: 150, quality: 72)
    static let strong = CompressionLevel(dpi: 110, quality: 55)
    static let extreme = CompressionLevel(dpi: 72, quality: 35)

    static let choices: [ToolOption.Choice] = [
        .init(id: "light", title: "High quality", detail: "Sharp pictures, good for printing. Smallest savings."),
        .init(id: "recommended", title: "Balanced", detail: "Good on screen and on paper. Right for most files."),
        .init(id: "strong", title: "Small", detail: "Good for email. Pictures lose some detail."),
        .init(id: "extreme", title: "Smallest", detail: "Text stays sharp, pictures get visibly soft."),
        .init(id: "custom", title: "Custom", detail: "Choose the picture resolution and quality yourself."),
    ]

    /// The sliders that appear when Custom is picked.
    static func customOptions(key: String) -> [ToolOption] {
        [
            ToolOption(key: "dpi", label: "Picture resolution", kind: .slider(50...300, step: 10, unit: "dpi"), initial: "150",
                       showIf: { $0[key] == "custom" }),
            ToolOption(key: "jpeg", label: "Picture quality", kind: .slider(10...100, step: 5, unit: "%"), initial: "75",
                       showIf: { $0[key] == "custom" }),
        ]
    }

    init(dpi: Int, quality: Int, grayscale: Bool = false) {
        self.dpi = dpi
        self.quality = quality
        self.grayscale = grayscale
    }

    init(_ id: String, values: ToolValues) {
        switch id {
        case "light": self = .light
        case "strong": self = .strong
        case "extreme": self = .extreme
        case "custom": self.init(dpi: values.int("dpi", 150), quality: values.int("jpeg", 75))
        default: self = .recommended
        }
        grayscale = values.bool("gray")
    }
}

enum Ghostscript {
    private static let base = ["-dNOPAUSE", "-dBATCH", "-dSAFER", "-sDEVICE=pdfwrite"]

    static func compress(_ input: URL, to output: URL, level: CompressionLevel, pages: Int, context: JobContext) async throws {
        // Ghostscript scales the standard JPEG tables by this factor; the formula is the usual libjpeg one.
        let q = Double(min(max(level.quality, 1), 100))
        let factor = max(q < 50 ? 50 / q : 2 - q / 50, 0.05)
        let sampling = q >= 80 ? "[1 1 1 1]" : "[2 1 1 2]"
        let dict = "<< /QFactor \(String(format: "%.3f", factor)) /Blend 1 /HSamples \(sampling) /VSamples \(sampling) >>"
        var args = base + [
            "-dCompatibilityLevel=1.6", "-dPDFSETTINGS=/default", "-dDetectDuplicateImages=true",
            "-dCompressFonts=true", "-dSubsetFonts=true", "-dPassThroughJPEGImages=false",
        ]
        for kind in ["Color", "Gray"] {
            args += ["-dDownsample\(kind)Images=true", "-d\(kind)ImageDownsampleType=/Bicubic",
                     "-d\(kind)ImageResolution=\(level.dpi)", "-d\(kind)ImageDownsampleThreshold=1.1"]
        }
        // Scanned black-and-white text needs more dots to stay readable.
        args += ["-dDownsampleMonoImages=true", "-dMonoImageResolution=\(max(level.dpi * 2, 200))"]
        if level.grayscale { args += ["-sColorConversionStrategy=Gray", "-dProcessColorModel=/DeviceGray"] }
        args += ["-sOutputFile=\(escaped(output))",
                 "-c", "<< /ColorACSImageDict \(dict) /GrayACSImageDict \(dict) /ColorImageDict \(dict) /GrayImageDict \(dict) >> setdistillerparams",
                 "-f", input.path]
        try await run(args, output: output, pages: pages, context: context)
    }

    /// Rebuilds a PDF's structure without shrinking its pictures.
    static func rebuild(_ input: URL, to output: URL, context: JobContext) async throws {
        try await run(base + ["-dPDFSETTINGS=/default", "-dDownsampleColorImages=false", "-dDownsampleGrayImages=false",
                              "-dDownsampleMonoImages=false", "-sOutputFile=\(escaped(output))", "-f", input.path],
                      output: output, pages: 0, context: context)
    }

    static func archive(_ input: URL, to output: URL, part: Int, pages: Int, context: JobContext) async throws {
        let profile = "/System/Library/ColorSync/Profiles/sRGB Profile.icc"
        guard FileManager.default.fileExists(atPath: profile) else { throw ToolError("The sRGB color profile is missing from this Mac") }
        let def = context.scratch("ps")
        defer { try? FileManager.default.removeItem(at: def) }
        try """
            %!
            [/_objdef {icc_PDFA} /type /stream /OBJ pdfmark
            [{icc_PDFA} << /N 3 >> /PUT pdfmark
            [{icc_PDFA} (\(profile)) (r) file /PUT pdfmark
            [/_objdef {OutputIntent_PDFA} /type /dict /OBJ pdfmark
            [{OutputIntent_PDFA} << /Type /OutputIntent /S /GTS_PDFA1 /DestOutputProfile {icc_PDFA} /OutputConditionIdentifier (sRGB) >> /PUT pdfmark
            [{Catalog} << /OutputIntents [ {OutputIntent_PDFA} ] >> /PUT pdfmark
            """.write(to: def, atomically: true, encoding: .utf8)
        try await run(base + ["-dPDFA=\(part)", "-dPDFACompatibilityPolicy=1", "-sColorConversionStrategy=RGB",
                              "--permit-file-read=\(profile)", "-sOutputFile=\(escaped(output))", def.path, "-f", input.path],
                      output: output, pages: pages, context: context)
    }

    /// "%" in an output name means a page number to Ghostscript.
    private static func escaped(_ url: URL) -> String { url.path.replacingOccurrences(of: "%", with: "%%") }

    private static func run(_ args: [String], output: URL, pages: Int, context: JobContext) async throws {
        guard let gs = Tools.path("gs") else { throw ToolError("Ghostscript isn't installed") }
        let r = await runTool(gs, args) { line in
            // Ghostscript prints "Page N" as it goes.
            guard pages > 0, line.hasPrefix("Page "), let n = Int(line.dropFirst(5).trimmingCharacters(in: .whitespaces)) else { return }
            context.progress(Double(n) / Double(pages))
        }
        try Task.checkCancellation()
        guard r.ok, output.byteCount > 0 else {
            context.log(String(r.output.suffix(2000)))
            throw ToolError("Ghostscript couldn't process this PDF. The log has the details.")
        }
    }
}
