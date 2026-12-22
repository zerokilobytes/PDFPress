import Foundation
import PDFKit

/// A bookmark in a PDF's sidebar.
struct Bookmark: Sendable {
    var title: String
    /// Page index from 0.
    var page: Int
    var children: [Bookmark] = []

    /// The bookmarks of a document. `map` turns an old page index into the new one, or nil
    /// if the page is gone; children of a dropped bookmark move up.
    static func read(_ doc: PDFDocument, map: (Int) -> Int? = { $0 }) -> [Bookmark] {
        func walk(_ node: PDFOutline) -> [Bookmark] {
            (0..<node.numberOfChildren).compactMap { node.child(at: $0) }.flatMap { child -> [Bookmark] in
                let below = walk(child)
                let target = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                guard let p = target?.page, case let i = doc.index(for: p), i != NSNotFound, let page = map(i) else { return below }
                return [Bookmark(title: child.label ?? "Untitled", page: page, children: below)]
            }
        }
        return doc.outlineRoot.map(walk) ?? []
    }
}

/// qpdf changes the structure of a PDF without touching its contents, so nothing loses quality.
enum QPDF {
    /// Joins pages of several files. `pages` are qpdf page lists such as "1-3,5"; `turns` maps
    /// degrees to the pages of the result (from 1) to turn that far.
    static func assemble(_ parts: [(file: URL, pages: String)], turns: [Int: [Int]] = [:], to out: URL, context: JobContext) async throws {
        let rotate = turns.sorted { $0.key < $1.key }.map { "--rotate=+\($0.key):" + $0.value.map(String.init).joined(separator: ",") }
        let args = ["--empty"] + rotate + ["--pages"] + parts.flatMap { [$0.file.path, $0.pages] } + ["--", out.path]
        // Very long lists don't fit on a command line.
        if parts.count > 300 { try await runPrivately(args, context: context) } else { try await run(args, context: context) }
    }

    /// Replaces the file's bookmarks. macOS's PDF writer drops them, so they're put in here.
    static func setBookmarks(_ marks: [Bookmark], in url: URL, context: JobContext) async throws {
        guard !marks.isEmpty else { return }
        let info = try await json(["--json-key=qpdf", "--json-key=pages", "--json-object=trailer", url.path], context: context)
        guard let parts = info["qpdf"] as? [[String: Any]], parts.count == 2, var next = parts[0]["maxobjectid"] as? Int,
              let trailer = (parts[1]["trailer"] as? [String: Any])?["value"] as? [String: Any], let root = trailer["/Root"] as? String,
              let pages = (info["pages"] as? [[String: Any]])?.compactMap({ $0["object"] as? String }) else { throw ToolError("Couldn't add the bookmarks") }
        let more = try await json(["--json-key=qpdf", "--json-object=\(root.replacingOccurrences(of: " 0 R", with: ""))", url.path], context: context)
        guard let objects = (more["qpdf"] as? [[String: Any]])?.last,
              var catalog = (objects["obj:\(root)"] as? [String: Any])?["value"] as? [String: Any] else { throw ToolError("Couldn't add the bookmarks") }

        var made: [String: Any] = [:]
        func ref() -> String { next += 1; return "\(next) 0 R" }
        /// Writes one level and returns its first and last bookmark.
        func add(_ level: [Bookmark], parent: String) -> (String, String) {
            let refs = level.map { _ in ref() }
            for (i, m) in level.enumerated() {
                var v: [String: Any] = ["/Title": "u:\(m.title)", "/Parent": parent]
                if pages.indices.contains(m.page) { v["/Dest"] = [pages[m.page], "/XYZ", NSNull(), NSNull(), NSNull()] as [Any] }
                if i > 0 { v["/Prev"] = refs[i - 1] }
                if i + 1 < refs.count { v["/Next"] = refs[i + 1] }
                if !m.children.isEmpty {
                    let (first, last) = add(m.children, parent: refs[i])
                    v["/First"] = first; v["/Last"] = last
                    v["/Count"] = -m.children.count   // closed until clicked
                }
                made["obj:\(refs[i])"] = ["value": v]
            }
            return (refs[0], refs[refs.count - 1])
        }
        let outline = ref()
        let (first, last) = add(marks, parent: outline)
        made["obj:\(outline)"] = ["value": ["/Type": "/Outlines", "/First": first, "/Last": last, "/Count": marks.count] as [String: Any]]
        catalog["/Outlines"] = outline
        made["obj:\(root)"] = ["value": catalog]
        var header = parts[0]
        header["maxobjectid"] = next

        let update = context.scratch("json"), out = context.scratch("pdf")
        defer { try? FileManager.default.removeItem(at: update) }
        try JSONSerialization.data(withJSONObject: ["qpdf": [header, made]]).write(to: update)
        try await run(["--update-from-json=\(update.path)", url.path, out.path], context: context)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: out)
    }

    /// Bookmarks are worth keeping but not worth failing a finished job for.
    static func keepBookmarks(from doc: PDFDocument, in url: URL, context: JobContext, map: (Int) -> Int? = { $0 }) async throws {
        let marks = Bookmark.read(doc, map: map)
        guard context.onlyPage == nil, !marks.isEmpty else { return }
        do { try await setBookmarks(marks, in: url, context: context) } catch {
            try Task.checkCancellation()
            context.log("The bookmarks of \(url.lastPathComponent) weren't kept: \(error.localizedDescription)")
        }
    }

    /// Locks with AES-256.
    static func encrypt(_ file: URL, to out: URL, password: String, owner: String, print: Bool, copy: Bool, limits: Bool, context: JobContext) async throws {
        var args = ["--encrypt", "--user-password=\(password)", "--owner-password=\(owner)", "--bits=256"]
        if limits { args += ["--print=\(print ? "full" : "none")", "--extract=\(copy ? "y" : "n")", "--modify=none"] }
        try await runPrivately(args + ["--", file.path, out.path], context: context)
    }

    static func decrypt(_ file: URL, to out: URL, password: String, context: JobContext) async throws {
        try await runPrivately(["--password=\(password)", "--decrypt", file.path, out.path], context: context)
    }

    /// Passes the arguments in a file only this user can read. On the command line, any
    /// program on the Mac could see the password.
    private static func runPrivately(_ args: [String], context: JobContext) async throws {
        guard !args.contains(where: { $0.contains(where: \.isNewline) }) else { throw ToolError("Passwords and file names can't contain line breaks") }
        let file = context.scratch("args")
        guard FileManager.default.createFile(atPath: file.path, contents: Data(args.joined(separator: "\n").utf8), attributes: [.posixPermissions: 0o600]) else {
            throw ToolError("Couldn't write a temporary file")
        }
        defer { try? FileManager.default.removeItem(at: file) }
        try await run(["@\(file.path)"], context: context)
    }

    private static func json(_ args: [String], context: JobContext) async throws -> [String: Any] {
        let text = try await run(["--json=2"] + args, context: context)
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"),
              let o = try JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any] else { throw ToolError("Couldn't read the PDF's structure") }
        return o
    }

    @discardableResult
    private static func run(_ args: [String], context: JobContext) async throws -> String {
        guard let qpdf = Tools.path("qpdf") else { throw ToolError("qpdf isn't installed") }
        let r = await runTool(qpdf, ["--no-warn", "--warning-exit-0"] + args)
        try Task.checkCancellation()
        guard r.ok else {
            context.log(String(r.output.suffix(1500)))
            throw ToolError("qpdf couldn't process this PDF. The log has the details.")
        }
        return r.output
    }
}
