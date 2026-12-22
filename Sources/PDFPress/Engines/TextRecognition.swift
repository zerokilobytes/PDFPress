import AppKit
import PDFKit
import Vision

/// Reads scanned pages with the text recognition built into macOS. Nothing leaves the Mac.
enum TextRecognition {
    static let languages: [ToolOption.Choice] = [
        .init(id: "auto", title: "Detect automatically"),
        .init(id: "en-US", title: "English"), .init(id: "fr-FR", title: "French"), .init(id: "de-DE", title: "German"),
        .init(id: "es-ES", title: "Spanish"), .init(id: "it-IT", title: "Italian"), .init(id: "pt-BR", title: "Portuguese"),
        .init(id: "ru-RU", title: "Russian"), .init(id: "uk-UA", title: "Ukrainian"), .init(id: "ar-SA", title: "Arabic"),
        .init(id: "zh-Hans", title: "Chinese (Simplified)"), .init(id: "zh-Hant", title: "Chinese (Traditional)"),
        .init(id: "ja-JP", title: "Japanese"), .init(id: "ko-KR", title: "Korean"),
    ]

    private final class ResultBox: @unchecked Sendable { var result: Result<Void, Error>? }

    struct Word { let text: String; let box: CGRect }

    /// Lines of text with their position on the page, from 0 to 1.
    static func read(_ image: CGImage, language: String) throws -> [Word] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if language == "auto" || language.isEmpty { request.automaticallyDetectsLanguage = true } else { request.recognitionLanguages = [language] }
        // The first run after installing can wait minutes inside Vision while macOS prepares its
        // model, so this waits on the side and lets Stop work right away.
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox()
        DispatchQueue.global(qos: .userInitiated).async {
            box.result = Result { try VNImageRequestHandler(cgImage: image).perform([request]) }
            done.signal()
        }
        while done.wait(timeout: .now() + 0.1) == .timedOut {
            if Task.isCancelled { request.cancel(); throw CancellationError() }
        }
        try box.result?.get()
        return (request.results ?? []).compactMap { o in o.topCandidates(1).first.map { Word(text: $0.string, box: o.boundingBox) } }
    }

    /// Lays invisible text over the picture of the text so it can be searched and copied.
    static func drawInvisible(_ words: [Word], in ctx: CGContext, page: CGSize) {
        ctx.saveGState()
        ctx.setTextDrawingMode(.invisible)
        for w in words {
            let box = CGRect(x: w.box.minX * page.width, y: w.box.minY * page.height, width: w.box.width * page.width, height: w.box.height * page.height)
            guard box.width > 0, box.height > 0 else { continue }
            let stamp = TextStamp(w.text, font: .systemFont(ofSize: box.height * 0.8), color: .black)
            guard stamp.size.width > 0 else { continue }
            ctx.saveGState()
            ctx.translateBy(x: box.midX, y: box.midY)
            ctx.scaleBy(x: box.width / stamp.size.width, y: 1)
            stamp.drawCentered(in: ctx)
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }
}
