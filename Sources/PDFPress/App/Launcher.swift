import AppKit

/// Entry point. Normally starts the app; with `--tool` it runs one tool without a window.
///
///     PDFPress --list
///     PDFPress --tool compress [--set level=strong]... [--out <folder>] <file-or-folder>...
///
/// Setting names are the `key`s in each tool's options. Saved settings aren't read or changed.
@main
enum Launcher {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--list") {
            for t in Toolbox.all {
                print("\(t.id)  \(t.title)")
                for o in t.options { print("    \(o.key)=\(o.initial)\(choices(o))") }
            }
            exit(0)
        }
        if args.contains("--tool") {
            // Web pages need a running app, just not a visible one.
            NSApplication.shared.setActivationPolicy(.prohibited)
            Task { @MainActor in exit(await run(args)) }
            NSApplication.shared.run()
        }
        PDFPressApp.main()
    }

    private static func choices(_ o: ToolOption) -> String {
        switch o.kind {
        case .cards(let c), .menu(let c): return "  (\(c.map(\.id).joined(separator: ", ")))"
        case .slider(let r, _, let unit): return "  (\(Int(r.lowerBound))–\(Int(r.upperBound)) \(unit))"
        default: return ""
        }
    }

    @MainActor
    private static func run(_ args: [String]) async -> Int32 {
        AppModel.shared.headless = true
        defer { try? FileManager.default.removeItem(at: AppModel.shared.workDir) }
        var tool: PDFTool?, sets: [(String, String)] = [], out: URL?, inputs: [URL] = []
        var i = 0
        while i < args.count {
            let next = i + 1 < args.count ? args[i + 1] : ""
            switch args[i] {
            case "--tool": tool = Toolbox.tool(next); i += 1
            case "--out": out = URL(fileURLWithPath: next, isDirectory: true); i += 1
            case "--set":
                let p = next.split(separator: "=", maxSplits: 1).map(String.init)
                sets.append((p[0], p.count > 1 ? p[1] : "")); i += 1
            default: inputs.append(URL(fileURLWithPath: args[i]))
            }
            i += 1
        }
        guard let tool else { print("No such tool. Try --list"); return 2 }
        for f in inputs where !FileManager.default.fileExists(atPath: f.path) { print("No such file: \(f.path)"); return 2 }
        let missing = SetupModel.shared.missing(for: tool, files: inputs)
        guard missing.isEmpty else { print("MISSING: \(missing.map(\.name).joined(separator: ", "))"); return 2 }
        let s = ToolSession(tool)
        s.add(inputs)
        await s.inspectNew()
        for (k, v) in sets {
            guard tool.options.contains(where: { $0.key == k }) else { print("\(tool.id) has no setting “\(k)”"); return 2 }
            s.values[k] = v
        }
        if let out { s.setFolder(out) }
        if s.isOrdered { for (n, f) in s.files.enumerated() { print("\(n + 1). [#\(f.number.map(String.init) ?? "-")] \(f.name)") } }
        await s.run()
        for f in s.files { if let e = f.error { print("FAILED \(f.name): \(e)") } }
        if let p = s.problem { print("PROBLEM: \(p)") }
        if let h = s.report?.headline, !h.isEmpty { print(h) }
        await Task.yield()
        return s.problem == nil && (s.report?.failures.isEmpty ?? false) ? 0 : 1
    }
}
