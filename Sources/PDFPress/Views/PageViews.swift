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
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .task(id: page) { image = await maker.image(page) }
    }
}

private let grid = [GridItem(.adaptive(minimum: 144), spacing: 12)]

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
                    LazyVGrid(columns: grid, spacing: 14) {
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

/// Organize: drag to reorder, rotate or delete the selected pages.
struct PageOrganizer: View {
    @ObservedObject var session: ToolSession
    @State private var maker: ThumbnailMaker?
    @State private var items: [Item] = []
    @State private var picked = Set<UUID>()
    @State private var over: UUID?

    struct Item: Identifiable, Equatable { let id = UUID(); var plan: Toolbox.PagePlan }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { turn(-90) } label: { Label("Rotate Left", systemImage: "rotate.left") }.disabled(picked.isEmpty)
                Button { turn(90) } label: { Label("Rotate Right", systemImage: "rotate.right") }.disabled(picked.isEmpty)
                Button(role: .destructive) { delete() } label: { Label("Delete", systemImage: "trash") }.disabled(picked.isEmpty || picked.count == items.count)
                Spacer()
                Text(picked.isEmpty ? "Click pages to select, drag to reorder" : "\(picked.count) selected").font(.callout).foregroundStyle(.secondary)
                Button("Reset") { reset() }
            }
            .disabled(session.running)
            .padding(12)
            Divider()
            ScrollView {
                if session.files.first?.locked == true { LockedNotice() }
                if let maker {
                    LazyVGrid(columns: grid, spacing: 14) {
                        ForEach(items) { item in
                            Thumbnail(maker: maker, page: item.plan.page, turn: item.plan.turn, label: "Page \(item.plan.page + 1)",
                                      selected: picked.contains(item.id) || over == item.id, tint: session.tool.category.tint)
                                .onTapGesture { if picked.remove(item.id) == nil { picked.insert(item.id) } }
                                .draggable(item.id.uuidString)
                                .dropDestination(for: String.self) { ids, _ in drop(ids.first, on: item) } isTargeted: { over = $0 ? item.id : (over == item.id ? nil : over) }
                        }
                    }
                    .padding(18)
                }
            }
        }
        .onDeleteCommand(perform: delete)
        .task(id: "\(session.files.first?.id.uuidString ?? "")\(session.files.first?.pages ?? 0)") {
            guard let f = session.files.first else { return }
            maker = ThumbnailMaker(f.url)
            // Coming back to this tool keeps the changes made earlier.
            if let saved = try? Toolbox.PagePlan.parse(session.values["plan"], count: max(f.pages, 1)), !saved.isEmpty {
                items = saved.map { Item(plan: $0) }
            } else {
                reset()
            }
        }
        .onChange(of: items) { _, new in session.values["plan"] = Toolbox.PagePlan.text(new.map(\.plan)) }
    }

    private func reset() {
        picked = []
        items = (0..<(session.files.first?.pages ?? 0)).map { Item(plan: .init(page: $0, turn: 0)) }
    }

    private func turn(_ by: Int) {
        for i in items.indices where picked.contains(items[i].id) { items[i].plan.turn = (items[i].plan.turn + by + 360) % 360 }
    }

    private func delete() {
        guard picked.count < items.count else { return }
        items.removeAll { picked.contains($0.id) }
        picked = []
    }

    /// Dropping on a page puts the dragged page (or the whole selection) in its place.
    private func drop(_ id: String?, on target: Item) -> Bool {
        guard let id = id.flatMap(UUID.init(uuidString:)), id != target.id, let from = items.firstIndex(where: { $0.id == id }),
              let to = items.firstIndex(of: target) else { return false }
        let moving = picked.contains(id) ? items.filter { picked.contains($0.id) } : [items[from]]
        guard !moving.contains(target) else { return false }
        withAnimation {
            items.removeAll { moving.contains($0) }
            let at = items.firstIndex(of: target)! + (from < to ? 1 : 0)
            items.insert(contentsOf: moving, at: at)
        }
        return true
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
