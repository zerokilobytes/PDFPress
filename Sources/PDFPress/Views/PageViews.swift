import PDFKit
import SwiftUI

/// Makes page thumbnails one at a time, away from the main thread.
actor ThumbnailMaker {
    private let url: URL
    private var doc: PDFDocument?
    private var done: [Int: CGImage] = [:]

    init(_ url: URL) { self.url = url }

    func image(_ page: Int) -> CGImage? {
        if let hit = done[page] { return hit }
        if doc == nil { doc = PDFDocument(url: url) }
        guard !Task.isCancelled, let p = doc?.page(at: page) else { return nil }
        let image = p.rendered(dpi: 300 / max(p.displaySize.width, p.displaySize.height) * 72)
        done[page] = image
        return image
    }
}

private struct Thumbnail: View {
    let maker: ThumbnailMaker
    let page: Int
    var turn = 0
    var label: String
    var detail = ""
    var selected = false
    var tint = Color.accentColor
    @State private var image: CGImage?

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                if let image {
                    Image(decorative: image, scale: 2).resizable().scaledToFit()
                        .rotationEffect(.degrees(Double(turn)))
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 124, height: 124)
            .padding(8)
            .background(selected ? tint.opacity(0.2) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? tint : .clear, lineWidth: 2))
            Text(label).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            if !detail.isEmpty { Text(detail).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle).frame(maxWidth: 140) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(detail.isEmpty ? label : "\(label), \(detail)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .task(id: page) { image = await maker.image(page) }
    }
}

let cardGrid = [GridItem(.adaptive(minimum: 144), spacing: 12, alignment: .top)]

/// Split: every page, clickable while picking pages to take out.
struct PagePicker: View {
    @ObservedObject var session: ToolSession
    @State private var maker: ThumbnailMaker?

    var body: some View {
        if let file = session.files.first {
            let picking = session.values["mode"] == "extract"
            let picked = Set((try? PageRange.groups(session.values["pages"], count: max(file.pages, 1)).flatMap { $0 }) ?? [])
            ScrollView {
                if file.locked { LockedNotice() }
                if let maker {
                    LazyVGrid(columns: cardGrid, spacing: 14) {
                        ForEach(0..<file.pages, id: \.self) { p in
                            Thumbnail(maker: maker, page: p, label: "\(p + 1)", selected: picking && picked.contains(p), tint: session.tool.category.tint)
                                .onTapGesture {
                                    guard picking, !session.running else { return }
                                    session.values["pages"] = PageRange.text(Array(picked.symmetricDifference([p])))
                                }
                        }
                    }
                    .padding(18)
                }
            }
            .task(id: file.id) { maker = ThumbnailMaker(file.url) }
        }
    }
}

/// Every page of every file: drag to reorder, rotate or delete the selected ones.
struct PageOrganizer: View {
    @ObservedObject var session: ToolSession
    @State private var makers: [UUID: ThumbnailMaker] = [:]
    @State private var picked = Set<UUID>()
    @State private var over: UUID?

    private var unusable: [FileEntry] { session.files.filter { $0.locked || $0.error != nil } }

    var body: some View {
        let items = session.pageItems
        let names = Dictionary(uniqueKeysWithValues: session.files.map { ($0.id, $0.url.stem) })
        VStack(spacing: 0) {
            HStack {
                Button { turn(-90) } label: { Label("Rotate Left", systemImage: "rotate.left") }.disabled(picked.isEmpty)
                Button { turn(90) } label: { Label("Rotate Right", systemImage: "rotate.right") }.disabled(picked.isEmpty)
                Button(role: .destructive) { delete() } label: { Label("Delete", systemImage: "trash") }.disabled(picked.isEmpty || picked.count == items.count)
                Spacer()
                Text(picked.isEmpty ? "Click to select, drag to reorder" : "\(picked.count) selected")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Button("Reset") { picked = []; session.resetPages() }.disabled(!session.pagesEdited)
            }
            .padding(12)
            Divider()
            ScrollView {
                ForEach(unusable) { f in
                    Label(f.locked ? "\(f.name) is locked. Remove its password with Unlock PDF first." : "\(f.name): \(f.error ?? "")",
                          systemImage: f.locked ? "lock.fill" : "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18).padding(.top, 12)
                }
                LazyVGrid(columns: cardGrid, alignment: .leading, spacing: 14) {
                    ForEach(items) { item in
                        if let maker = makers[item.file] {
                            Thumbnail(maker: maker, page: item.page, turn: item.turn, label: "Page \(item.page + 1)",
                                      detail: session.files.count > 1 ? names[item.file] ?? "" : "",
                                      selected: picked.contains(item.id) || over == item.id, tint: session.tool.category.tint)
                                .onTapGesture { if picked.remove(item.id) == nil { picked.insert(item.id) } }
                                .reorderable(item.id, session: session, over: $over) { move($0, on: item.id) }
                        }
                    }
                    AddCard(session: session, over: $over) { move($0, on: nil) }
                }
                .padding(18)
            }
        }
        .disabled(session.running)
        .onDeleteCommand(perform: delete)
        .onChange(of: Set(session.files.map(\.id)), initial: true) { session.preparePages() }
        .onChange(of: session.pdfs, initial: true) { _, pdfs in
            for (id, url) in pdfs where makers[id] == nil { makers[id] = ThumbnailMaker(url) }
        }
        .onDisappear { session.stopPreparing() }
    }

    private func turn(_ by: Int) {
        session.editPages { items in
            for i in items.indices where picked.contains(items[i].id) { items[i].turn = (items[i].turn + by + 360) % 360 }
        }
    }

    private func delete() {
        guard !picked.isEmpty, picked.count < session.pageItems.count else { return }
        session.editPages { $0.removeAll { picked.contains($0.id) } }
        picked = []
    }

    private func move(_ id: UUID, on target: UUID?) {
        session.editPages { $0.place(id, with: picked, on: target) }
    }
}

/// Shows one page as it will come out, updating as the options change.
struct PreviewPane: View {
    @ObservedObject var session: ToolSession
    @State private var fileID: UUID?
    @State private var page = 0
    @State private var image: CGImage?
    @State private var message: String?

    private var file: FileEntry? { session.files.first { $0.id == fileID } ?? session.files.first }

    private struct Key: Equatable { let file: UUID?; let pages: Int; let page: Int; let values: ToolValues }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.primary.opacity(0.04)
                if file?.locked == true {
                    LockedNotice()
                } else if let image {
                    Image(decorative: image, scale: 2).resizable().scaledToFit()
                        .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
                        .padding(26)
                        .opacity(message == nil ? 1 : 0.35)
                } else if message == nil {
                    ProgressView()
                }
                if let message, file?.locked != true {
                    Text(message).padding(.horizontal, 14).padding(.vertical, 9).background(.regularMaterial, in: Capsule())
                }
            }
            Divider()
            HStack(spacing: 12) {
                if session.files.count > 1 {
                    Picker("File", selection: Binding(get: { file?.id }, set: { fileID = $0; page = 0 })) {
                        ForEach(session.files) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .labelsHidden().frame(maxWidth: 260)
                } else {
                    Text(file?.name ?? "").lineLimit(1).truncationMode(.middle)
                }
                Button { session.openPanel() } label: { Label("Add Files", systemImage: "plus") }.disabled(session.running)
                Spacer()
                if let n = file?.pages, n > 1 {
                    Button { page -= 1 } label: { Image(systemName: "chevron.left") }.disabled(page == 0).accessibilityLabel("Previous page")
                    Text("Page \(page + 1) of \(n)").monospacedDigit()
                    Button { page += 1 } label: { Image(systemName: "chevron.right") }.disabled(page >= n - 1).accessibilityLabel("Next page")
                }
            }
            .padding(12)
        }
        .onChange(of: file?.pages) { _, n in
            // Signatures usually go on the last page, so start there.
            if let n, n > 0 { page = session.tool.id == "sign" && session.values["where"] == "last" ? n - 1 : min(page, n - 1) }
        }
        .task(id: Key(file: file?.id, pages: file?.pages ?? 0, page: page, values: session.values)) {
            guard let file, file.pages > 0, page < file.pages else { return }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            do {
                let made = try await ToolSession.preview(session.tool, file: file.url, values: session.values, page: page)
                guard !Task.isCancelled else { return }
                image = made
                message = nil
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
                if image == nil { image = await ThumbnailMaker(file.url).image(page) }
            }
        }
    }
}

private struct LockedNotice: View {
    var body: some View {
        ContentUnavailableView("This PDF is locked", systemImage: "lock.fill", description: Text("Remove its password with Unlock PDF first."))
            .padding(.top, 40)
    }
}
