import Foundation
import PDFKit

/// Step ① Convert.
extension AppModel {
    /// Converts everything that isn't a PDF yet and saves every file, in list order,
    /// into "<output>/Individual PDFs/".
    func convert() async {
        guard canConvert, let outDir = outputFolder else { return }
        busy = true
        defer { busy = false; updateStatus() }
        outputs = []
        progress = 0

        let folder = outDir.appendingPathComponent(Self.individualFolderName, isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            return fail("Couldn't create \(folder.path): \(error.localizedDescription)")
        }
        for i in items.indices where items[i].state == .needsConversion || items[i].isFailed {
            items[i].state = .queued
        }

        let ids = items.map(\.id)
        var saved = 0
        for (n, id) in ids.enumerated() {
            progress = Double(n) / Double(ids.count)
            guard let i = index(id) else { continue }
            if items[i].state == .queued { await convertOne(id) }
            guard let j = index(id), items[j].state == .ready, let pdf = items[j].pdf else { continue }
            if let copy = items[j].savedCopy, FileManager.default.fileExists(atPath: copy.path) {
                saved += 1
                continue
            }
            status = "Saving \(items[j].name)…"
            let dest = replacing(folder.appendingPathComponent(items[j].source.deletingPathExtension().lastPathComponent)
                .appendingPathExtension("pdf"))
            do {
                try FileManager.default.copyItem(at: pdf, to: dest)
                items[j].savedCopy = dest
                saved += 1
            } catch {
                log("✗ Couldn't save \(dest.lastPathComponent): \(error.localizedDescription)")
            }
        }
        progress = 1
        if autoSort { smartSort() }
        record(folder, "\(saved) PDF\(saved == 1 ? "" : "s")")
    }

    private func convertOne(_ id: UUID) async {
        guard let i = index(id) else { return }
        items[i].state = .converting
        let item = items[i]
        status = "Converting \(item.name)…"
        guard let converter = Converters.converter(for: item.source) else {
            items[i].state = .failed("No converter for .\(item.source.pathExtension) files")
            return
        }
        let folder = workDir.appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            let pdf = try await converter.convert(item.source, into: folder, context: jobContext())
            guard PDFDocument(url: pdf) != nil else { throw ToolError("The converted file isn't a readable PDF") }
            guard let j = index(id) else { return }
            items[j].pdf = pdf
            items[j].state = .ready
            inspect(id)
        } catch {
            if let j = index(id) { items[j].state = .failed(error.localizedDescription) }
            log("✗ \(item.name): \(error.localizedDescription)")
        }
    }
}
