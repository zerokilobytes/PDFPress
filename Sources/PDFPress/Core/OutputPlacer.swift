import Foundation

/// Moves finished files from the staging folder to where the user wants them.
///
/// Folders PDF Press creates carry a hidden mark. Re-running a tool replaces its earlier
/// result inside a marked folder; anywhere else an existing file is never touched.
enum OutputPlacer {
    private static let mark = "local.pdfpress.output"

    static func isOurs(_ folder: URL) -> Bool { getxattr(folder.path, mark, nil, 0, 0, 0) >= 0 }

    /// The folder to save in: the one the files share. If they came out of another tool's
    /// folder, its parent, so "Compressed" and "Protected" end up side by side.
    static func defaultFolder(for files: [URL], roots: [URL]) -> URL? {
        guard let first = roots.first else { return nil }
        var common = first.standardizedFileURL.pathComponents
        for root in roots.dropFirst() {
            common = Array(zip(common, root.standardizedFileURL.pathComponents).prefix { $0 == $1 }.map(\.0))
        }
        guard !common.isEmpty else { return nil }
        var folder = URL(fileURLWithPath: NSString.path(withComponents: common), isDirectory: true)
        while isOurs(folder) { folder.deleteLastPathComponent() }
        return folder
    }

    static func place(_ outputs: [ToolOutput], tool: PDFTool, in folder: URL, staging: URL, inputs: [URL]) throws -> [ToolOutput] {
        let fm = FileManager.default
        let protected = Set(inputs.map { $0.standardizedFileURL.path })
        var made: Set<String> = []
        return try outputs.map { out in
            var dir = folder
            switch out.place {
            case .beside: break
            case .toolFolder: dir.appendPathComponent(tool.folder, isDirectory: true)
            case .folder(let name): dir.appendPathComponent(name, isDirectory: true)
            }
            var ours = false
            if case .beside = out.place {} else { ours = try prepare(dir) }
            // Keep a subfolder the tool made inside staging, such as one folder of images per PDF.
            let parent = out.url.deletingLastPathComponent().standardizedFileURL
            if parent.path != staging.standardizedFileURL.path {
                dir.appendPathComponent(parent.lastPathComponent, isDirectory: true)
                ours = try prepare(dir)
            }
            var dest = dir.appendingPathComponent(out.url.lastPathComponent)
            if fm.fileExists(atPath: dest.path) {
                let path = dest.standardizedFileURL.path
                if ours, !protected.contains(path), !made.contains(path) {
                    try fm.removeItem(at: dest)
                } else {
                    dest = fm.freeURL(dest)
                }
            }
            try fm.moveItem(at: out.url, to: dest)
            made.insert(dest.standardizedFileURL.path)
            return ToolOutput(url: dest, note: out.note, place: out.place)
        }
    }

    /// Creates and marks the folder if it's new. Returns whether it is one of ours.
    private static func prepare(_ dir: URL) throws -> Bool {
        if FileManager.default.fileExists(atPath: dir.path) { return isOurs(dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        setxattr(dir.path, mark, "1", 1, 0, 0)
        return true
    }
}
