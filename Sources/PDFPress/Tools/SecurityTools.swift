import AppKit
import PDFKit

extension Toolbox {
    static let protectPDF = PDFTool(
        id: "protect", title: "Protect PDF", blurb: "Lock a PDF with a password, using AES-256 encryption.",
        icon: "lock.fill", category: .security, accepts: pdf, requires: ["qpdf"], folder: "Protected", action: "Protect",
        options: [
            ToolOption(key: "password", label: "Password", kind: .secret(prompt: "Needed to open the PDF")),
            ToolOption(key: "confirm", label: "Repeat password", kind: .secret(prompt: "Same password again")),
            ToolOption(key: "restrict", label: "Limit what readers can do", kind: .toggle, initial: "false"),
            ToolOption(key: "owner", label: "Owner password", kind: .secret(prompt: "Different from the first"),
                       help: "Lifts the limits below. Keep it to yourself.", showIf: { $0.bool("restrict") }),
            ToolOption(key: "print", label: "Allow printing", kind: .toggle, initial: "true", showIf: { $0.bool("restrict") }),
            ToolOption(key: "copy", label: "Allow copying text", kind: .toggle, initial: "false", showIf: { $0.bool("restrict") }),
        ],
        footnote: "There is no way to recover a forgotten password. The original file stays unlocked where it is."
    ) { job in
        let v = job.values
        let password = v["password"]
        guard !password.isEmpty else { throw ToolError("Enter a password") }
        guard password == v["confirm"] else { throw ToolError("The two passwords don't match") }
        let limits = v.bool("restrict")
        if limits, v["owner"].isEmpty || v["owner"] == password { throw ToolError("Enter an owner password that's different from the first password") }
        return try await eachFile(job) { file, ctx in
            _ = try PDFDocument.open(file)
            let out = try job.output("\(file.stem) - protected", "pdf")
            try await QPDF.encrypt(file, to: out, password: password, owner: limits ? v["owner"] : password,
                                   print: v.bool("print"), copy: v.bool("copy"), limits: limits, context: ctx)
            // Make sure it really is locked before saying so.
            guard let check = PDFDocument(url: out), check.isLocked, check.unlock(withPassword: password) else {
                throw ToolError("The password couldn't be applied")
            }
            return [ToolOutput(url: out, note: "Locked with a password")]
        }
    }

    static let unlockPDF = PDFTool(
        id: "unlock", title: "Unlock PDF", blurb: "Remove the password from a PDF you can open.",
        icon: "lock.open.fill", category: .security, accepts: pdf, requires: ["qpdf"], folder: "Unlocked", action: "Unlock",
        options: [ToolOption(key: "password", label: "Password", kind: .secret(prompt: "The PDF's current password"))],
        footnote: "You need to know the password. PDF Press doesn't guess or break passwords."
    ) { job in
        let password = job.values["password"]
        return try await eachFile(job) { file, ctx in
            guard let doc = PDFDocument(url: file) else { throw ToolError("This file isn't a readable PDF") }
            guard doc.isEncrypted else { throw ToolError("This PDF has no password") }
            guard !password.isEmpty else { throw ToolError("Enter the PDF's password") }
            guard doc.unlock(withPassword: password) else { throw ToolError("That password doesn't open this PDF") }
            let limited = !doc.allowsCopying || !doc.allowsPrinting || !doc.allowsDocumentChanges || !doc.allowsDocumentAssembly
            guard doc.permissionsStatus == .owner || !limited else {
                throw ToolError("This PDF has limits set by its owner. Enter the owner password to remove them.")
            }
            let out = try job.output("\(file.stem) - unlocked", "pdf")
            try await QPDF.decrypt(file, to: out, password: password, context: ctx)
            guard let check = PDFDocument(url: out), !check.isEncrypted else { throw ToolError("The password couldn't be removed") }
            return [ToolOutput(url: out, note: "No password needed")]
        }
    }

    static let redactPDF = PDFTool(
        id: "redact", title: "Redact PDF", blurb: "Find words and black them out for good, not just cover them.",
        icon: "rectangle.fill.badge.xmark", category: .security, accepts: pdf, folder: "Redacted", action: "Redact",
        options: [
            ToolOption(key: "terms", label: "Words to remove", kind: .text(prompt: "Name, phone number"),
                       help: "Separate them with commas. Capital letters don't matter."),
        ],
        footnote: "Pages with a match become pictures, so nothing stays hidden underneath. Words inside photos and scans aren't found: run OCR first, and always read the result before you share it."
    ) { job in
        let terms = job.values["terms"].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !terms.isEmpty else { throw ToolError("Enter the words to remove") }
        return try await eachFile(job) { file, ctx in
            let doc = try PDFDocument.open(file)
            var boxes: [Int: [CGRect]] = [:]
            var hits = 0
            for term in terms {
                for found in doc.findString(term, withOptions: [.caseInsensitive, .diacriticInsensitive]) {
                    hits += 1
                    for line in found.selectionsByLine() {
                        for page in line.pages { boxes[doc.index(for: page), default: []].append(line.bounds(for: page).insetBy(dx: -1.5, dy: -1.5)) }
                    }
                }
            }
            guard hits > 0 else { throw ToolError("None of those words were found. If this is a scan, run Recognize Text (OCR) first.") }
            let out = try job.output("\(file.stem) - redacted", "pdf")
            guard let cg = CGContext(out as CFURL, mediaBox: nil, nil) else { throw ToolError("Couldn't write the PDF") }
            // Every page is redrawn into a new file, which leaves behind notes, attachments, bookmarks and hidden data.
            for i in 0..<doc.pageCount {
                try Task.checkCancellation()
                guard let page = doc.page(at: i) else { throw ToolError("Couldn't read page \(i + 1)") }
                let size = page.displaySize
                var box = CGRect(origin: .zero, size: size)
                cg.beginPage(mediaBox: &box)
                if let areas = boxes[i] {
                    let toScreen = page.transform(for: .cropBox)
                    guard let image = page.rendered(dpi: 200), let flat = blackOut(image, areas.map { $0.applying(toScreen) }, page: size) else {
                        throw ToolError("Couldn't redact page \(i + 1)")
                    }
                    cg.draw(flat, in: box)
                } else {
                    page.drawUpright(in: cg)
                }
                cg.endPage()
                ctx.progress(Double(i + 1) / Double(doc.pageCount))
            }
            cg.closePDF()
            // Read the result back: a redaction that leaves the words in is worse than none.
            let check = try PDFDocument.open(out)
            for term in terms where !check.findString(term, withOptions: [.caseInsensitive, .diacriticInsensitive]).isEmpty {
                try? FileManager.default.removeItem(at: out)
                throw ToolError("“\(term)” could still be found afterwards, so nothing was saved")
            }
            return [ToolOutput(url: out, note: "\(plural(hits, "match")) removed on \(plural(boxes.count, "page"))".replacingOccurrences(of: "matchs", with: "matches"))]
        }
    }

    private static func blackOut(_ image: CGImage, _ areas: [CGRect], page: CGSize) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.scaleBy(x: CGFloat(image.width) / page.width, y: CGFloat(image.height) / page.height)
        ctx.setFillColor(.black)
        areas.forEach { ctx.fill($0) }
        return ctx.makeImage()
    }
}
