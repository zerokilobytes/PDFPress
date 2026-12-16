import AppKit

/// Adding, removing and ordering files.
extension AppModel {
    func openPanel() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.prompt = "Add"
        if p.runModal() == .OK { add(p.urls) }
    }

    /// Adds files and folders. Nothing is converted until the user clicks ① Convert.
    func add(_ urls: [URL]) {
        guard !busy else { return }
        // Let a focused text field commit before the name changes under it.
        NSApp?.keyWindow?.makeFirstResponder(nil)
        let fm = FileManager.default
        let accepted = Converters.inputExtensions
        let skipDirs: Set<String> = [Self.individualFolderName, Self.mergedFolderName]
        var files: [URL] = []
        var roots: [URL] = []

        for u in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                var found: [URL] = []
                let en = fm.enumerator(at: u, includingPropertiesForKeys: nil,
                                       options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let f = en?.nextObject() as? URL {
                    // Don't pick up what an earlier run created.
                    if skipDirs.contains(f.lastPathComponent) { en?.skipDescendants(); continue }
                    if Self.folderTypes.contains(f.pathExtension.lowercased()) { found.append(f) }
                }
                files += found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                roots.append(u)
            } else if accepted.contains(u.pathExtension.lowercased()) {
                files.append(u)
                roots.append(u.deletingLastPathComponent())
            } else {
                log("Skipped \(u.lastPathComponent): file type not supported")
            }
        }

        let existing = Set(items.map { $0.source.standardizedFileURL.path })
        var newIDs: [UUID] = []
        for f in files where !existing.contains(f.standardizedFileURL.path) && !f.lastPathComponent.hasPrefix("~$") {
            let isPDF = f.pathExtension.lowercased() == "pdf"
            var item = DocItem(source: f, state: isPDF ? .ready : .needsConversion)
            if isPDF { item.pdf = f }
            items.append(item)
            newIDs.append(item.id)
        }
        guard !newIDs.isEmpty else { return }

        dropRoots += roots
        updateDefaultOutput()
        outputs = []
        progress = 0
        for id in newIDs { inspect(id) }
        if autoSort { smartSort() }
        log("Added \(newIDs.count) file\(newIDs.count == 1 ? "" : "s")")
        updateStatus()
    }

    /// Reads page count, title and lecture number. Before conversion only the file name is known.
    func inspect(_ id: UUID) {
        guard let i = index(id) else { return }
        let fromName = LectureOrder.number(in: items[i].source.deletingPathExtension().lastPathComponent)
        guard let pdf = items[i].pdf, let summary = PDFSummary(url: pdf) else {
            items[i].number = fromName
            return
        }
        items[i].pages = summary.pages
        items[i].title = summary.title
        items[i].number = summary.titleNumber ?? fromName
    }

    func smartSort() {
        items = LectureOrder.sorted(items, reviewFirst: reviewFirst)
    }

    func remove(_ ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        updateStatus()
    }

    func move(_ id: UUID, toTop: Bool) {
        guard let i = index(id) else { return }
        let it = items.remove(at: i)
        if toTop { items.insert(it, at: 0) } else { items.append(it) }
    }

    func clear() {
        items = []
        selection = []
        outputs = []
        dropRoots = []
        outputName = ""
        outputFolder = nil
        folderPinned = false
        namePinned = false
        progress = 0
        status = Self.idleStatus
    }
}
