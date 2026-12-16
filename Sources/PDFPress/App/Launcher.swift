import Foundation

/// Entry point. Normally starts the app; `--selftest` runs the whole pipeline without a window.
///
///     PDFPress --selftest <file-or-folder>...
///
/// adds the files, prints the order, then runs Convert and Merge into the default output folder.
@main
enum Launcher {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--selftest") {
            let inputs = args[(i + 1)...].map { URL(fileURLWithPath: $0) }
            Task { @MainActor in
                await selfTest(inputs)
                exit(0)
            }
            dispatchMain()
        }
        PDFPressApp.main()
    }

    @MainActor
    private static func selfTest(_ inputs: [URL]) async {
        let setup = SetupModel.shared
        guard setup.isReady else {
            print("MISSING TOOLS: \(setup.missing.map(\.name).joined(separator: ", "))")
            exit(1)
        }
        let m = AppModel.shared
        m.headless = true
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
