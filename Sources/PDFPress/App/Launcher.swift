import Foundation

/// Entry point. Normally starts the app; `--selftest` runs the whole pipeline without a window.
///
///     PDFPress --selftest <file-or-folder>... [--enable makeDocx,makeSmallest]
///
/// adds the files, prints the order, then runs Convert and Merge into the default output folder.
/// `--enable` turns on extra outputs for this run only (ids from `Exporters.all`).
@main
enum Launcher {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--selftest") {
            var rest = Array(args[(i + 1)...])
            var enable: [String] = []
            if let e = rest.firstIndex(of: "--enable"), rest.count > e + 1 {
                enable = rest[e + 1].split(separator: ",").map(String.init)
                rest.removeSubrange(e...(e + 1))
            }
            let inputs = rest.map { URL(fileURLWithPath: $0) }
            let extra = enable
            Task { @MainActor in
                await selfTest(inputs, enable: extra)
                exit(0)
            }
            dispatchMain()
        }
        PDFPressApp.main()
    }

    @MainActor
    private static func selfTest(_ inputs: [URL], enable: [String]) async {
        let setup = SetupModel.shared
        guard setup.isReady else {
            print("MISSING TOOLS: \(setup.missing.map(\.name).joined(separator: ", "))")
            exit(1)
        }
        let m = AppModel.shared
        m.headless = true
        m.enabledExports.formUnion(enable)
        m.add(inputs)
        print("OUTPUT FOLDER: \(m.outputFolder?.path ?? "-")  NAME: \(m.outputName)")
        print("BEFORE CONVERT: canMerge=\(m.canMerge) toConvert=\(m.toConvertCount)")
        await m.convert()
        print("ORDER:")
        for (n, it) in m.items.enumerated() {
            print(String(format: "%2d. [#%@] %3dp  %@", n + 1, it.number.map(String.init) ?? "-", it.pages, it.name))
        }
        print("EXPORTS: \(Exporters.all.filter { m.enabledExports.contains($0.id) }.map(\.id))")
        await m.merge()
        print("STATUS: \(m.status)")
        try? FileManager.default.removeItem(at: m.workDir)
    }
}
