import AppKit

/// Step ② Merge.
extension AppModel {
    /// Merges the list, in its current order, into "<output>/Merged/<name>.pdf",
    /// then runs every enabled exporter on the result.
    func merge() async {
        guard canMerge, let outDir = outputFolder else { return }
        let docs = items
        busy = true
        defer { busy = false }
        outputs = []

        let exporters = Exporters.all.filter { enabledExports.contains($0.id) }
        let steps = Double(1 + exporters.count)
        progress = 0

        let folder = outDir.appendingPathComponent(Self.mergedFolderName, isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch {
            return fail("Couldn't create \(folder.path): \(error.localizedDescription)")
        }

        status = "Merging \(docs.count) files…"
        let merged = replacing(folder.appendingPathComponent(baseName).appendingPathExtension("pdf"))
        let pdfs = docs.compactMap(\.pdf)
        if pdfs.count == 1 {
            do { try FileManager.default.copyItem(at: pdfs[0], to: merged) } catch {
                return fail("Couldn't save \(merged.lastPathComponent): \(error.localizedDescription)")
            }
        } else {
            guard let pdfunite = Tools.path("pdfunite") else { return fail("pdfunite isn't installed") }
            let r = await runTool(pdfunite, pdfs.map(\.path) + [merged.path])
            guard FileManager.default.fileExists(atPath: merged.path) else { return fail("Merging failed:\n\(r.output)") }
        }
        let pages = docs.reduce(0) { $0 + $1.pages }
        record(merged, "\(fileSize(merged)) · \(pages) pages")
        progress = 1 / steps

        let input = ExportInput(merged: merged, pages: pages, baseName: merged.deletingPathExtension().lastPathComponent,
                                outputFolder: outDir, mergedFolder: folder)
        for (n, exporter) in exporters.enumerated() {
            status = "\(exporter.progressTitle)…"
            let done = Double(n + 1)
            var dest = exporter.destination(for: input)
            if FileManager.default.fileExists(atPath: dest.path) {
                dest = exporter.mayReplace(dest) ? replacing(dest) : unique(dest)
            }
            do {
                try await exporter.export(input, to: dest, context: jobContext { [weak self] f in
                    self?.progress = min(1, (done + f) / steps)
                })
                record(dest, "\(fileSize(dest)) · \(exporter.resultNote)")
            } catch {
                log("✗ \(exporter.title): \(error.localizedDescription)")
            }
            progress = (done + 1) / steps
        }

        progress = 1
        status = "Done: saved to \(Self.mergedFolderName)/" + (enabledExports.contains("makeText") ? " and the .txt next to it" : "")
        if !headless {
            NSWorkspace.shared.activateFileViewerSelecting(outputs.map(\.url))
        }
    }
}
