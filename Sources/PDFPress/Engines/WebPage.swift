import AppKit
import WebKit

/// Saved web pages (.html) → PDF, printed by WebKit so they look as they do in Safari.
struct WebPageConverter: Converter {
    let name = "WebKit"
    let requiredTools: [String] = []
    static let types: Set<String> = ["html", "htm"]
    var fileExtensions: Set<String> { Self.types }

    func convert(_ source: URL, into folder: URL, context: JobContext) async throws -> URL {
        let out = folder.appendingPathComponent(source.stem).appendingPathExtension("pdf")
        _ = try await WebPrinter.print(source, to: out, paper: "letter", landscape: false, background: true)
        return out
    }
}

/// Loads a page in an off-screen web view and prints it to a PDF with normal page breaks.
@MainActor
final class WebPrinter: NSObject, WKNavigationDelegate {
    private var loaded: CheckedContinuation<Void, Error>?
    private var printed: CheckedContinuation<Bool, Never>?

    /// Returns the page's title.
    static func print(_ url: URL, to out: URL, paper: String, landscape: Bool, background: Bool) async throws -> String {
        try await WebPrinter().run(url, out, paper, landscape, background)
    }

    private func run(_ url: URL, _ out: URL, _ paper: String, _ landscape: Bool, _ background: Bool) async throws -> String {
        let info = NSPrintInfo()
        let size = ImageConverter.paperSize(paper) ?? CGSize(width: 612, height: 792)
        info.paperSize = landscape ? CGSize(width: size.height, height: size.width) : size
        (info.topMargin, info.bottomMargin, info.leftMargin, info.rightMargin) = (36, 36, 36, 36)
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = out

        // Shorter than a sheet of paper, so full-height pages don't spill onto a blank second page.
        let frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.shouldPrintBackgrounds = background
        let web = WKWebView(frame: frame, configuration: config)
        web.navigationDelegate = self
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web

        let timeout = Task { [weak self] in
            try await Task.sleep(for: .seconds(45))
            self?.finishLoading(.failure(ToolError("The page took too long to load")))
        }
        defer { timeout.cancel(); web.stopLoading() }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            loaded = c
            if url.isFileURL { web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) } else { web.load(URLRequest(url: url)) }
        }
        // Give late pictures and fonts a moment.
        try await Task.sleep(for: .seconds(url.isFileURL ? 0.2 : 1.5))

        let op = web.printOperation(with: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.view?.frame = NSRect(origin: .zero, size: info.paperSize)
        let ok = await withCheckedContinuation { c in
            printed = c
            op.runModal(for: window, delegate: self, didRun: #selector(didPrint(_:success:context:)), contextInfo: nil)
        }
        guard ok, out.byteCount > 0 else { throw ToolError("macOS couldn't print this page to a PDF") }
        return web.title ?? ""
    }

    private func finishLoading(_ result: Result<Void, Error>) {
        loaded?.resume(with: result)
        loaded = nil
    }

    @objc private func didPrint(_ op: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        printed?.resume(returning: success)
        printed = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finishLoading(.success(())) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finishLoading(.failure(error)) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finishLoading(.failure(error)) }
}
