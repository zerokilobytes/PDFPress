import AppKit

/// Launch with `--snapshot-dir <folder>` to get Window ▸ Save Window Snapshot (⌥⌘S),
/// which writes the window (and the setup sheet, if open) as PNGs. Used for the
/// screenshots in docs/.
enum Snapshot {
    static let dir: URL? = {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--snapshot-dir"), a.count > i + 1 else { return nil }
        return URL(fileURLWithPath: a[i + 1], isDirectory: true)
    }()
    private static var count = 0

    @MainActor static func save() {
        guard let dir,
              let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "PDF Press" }) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        count += 1
        write(window, to: dir.appendingPathComponent("snapshot-\(count).png"))
        if let sheet = window.attachedSheet {
            write(sheet, to: dir.appendingPathComponent("snapshot-\(count)-sheet.png"))
        }
    }

    @MainActor private static func write(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
