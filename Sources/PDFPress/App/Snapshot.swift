import AppKit

/// Saves a picture of the window and quits. Used for the screenshots in docs/.
///
///     PDFPress --snapshot home.png
///     PDFPress --snapshot watermark.png --open watermark [--set angle=30]... [--run] [--dark] <file>...
///
/// `--grid` and `--pages` pick the view of the files. `--run` runs the tool first and shows its results. Saved settings aren't read or changed.
@MainActor
enum Snapshot {
    static func startIfAsked() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let i = args.firstIndex(of: "--snapshot"), args.count > i + 1 else { return }
        AppModel.shared.headless = true
        Task {
            await take(URL(fileURLWithPath: args[i + 1]), args)
            try? FileManager.default.removeItem(at: AppModel.shared.workDir)
            exit(0)
        }
    }

    private static func take(_ out: URL, _ args: [String]) async {
        NSApp.appearance = NSAppearance(named: args.contains("--dark") ? .darkAqua : .aqua)
        try? await Task.sleep(for: .seconds(1))
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else { return print("No window") }
        window.setContentSize(NSSize(width: 1180, height: 760))
        if let o = args.firstIndex(of: "--open"), args.count > o + 1, let tool = Toolbox.tool(args[o + 1]) {
            var files: [URL] = [], sets: [(String, String)] = []
            var i = o + 2
            while i < args.count {
                if args[i] == "--set", i + 1 < args.count {
                    let p = args[i + 1].split(separator: "=", maxSplits: 1).map(String.init)
                    sets.append((p[0], p.count > 1 ? p[1] : ""))
                    i += 1
                } else if !args[i].hasPrefix("--") { files.append(URL(fileURLWithPath: args[i])) }
                i += 1
            }
            AppModel.shared.open(tool, adding: files)
            let session = AppModel.shared.current!
            for (k, v) in sets { session.values[k] = v }
            if args.contains("--pages") { session.showsPages = true }
            UserDefaults.standard.setVolatileDomain(["filesAsGrid": args.contains("--grid")], forName: UserDefaults.argumentDomain)
            try? await Task.sleep(for: .seconds(2))
            while session.preparing != nil { try? await Task.sleep(for: .seconds(0.2)) }
            if args.contains("--run") { await session.run() }
        }
        try? await Task.sleep(for: .seconds(1.5))
        write(window.attachedSheet ?? window, to: out)
    }

    private static func write(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
