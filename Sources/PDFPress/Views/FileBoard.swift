import QuickLookThumbnailing
import SwiftUI

/// What can be dropped on a card: another card, or files from Finder.
enum CardDrop: Transferable {
    case card(UUID)
    case file(URL)

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (url: URL) in CardDrop.file(url) })
        ProxyRepresentation(importing: { (text: String) in
            guard let id = UUID(uuidString: text) else { throw ToolError("Not a card") }
            return CardDrop.card(id)
        })
    }
}

extension View {
    /// Lets a card be dragged onto the others. Files from Finder dropped on it are added.
    func reorderable(_ id: UUID, session: ToolSession, over: Binding<UUID?>, move: @escaping (UUID) -> Void) -> some View {
        draggable(id.uuidString).dropTarget(id, session: session, over: over, move: move)
    }

    func dropTarget(_ id: UUID, session: ToolSession, over: Binding<UUID?>, move: @escaping (UUID) -> Void) -> some View {
        dropDestination(for: CardDrop.self) { drops, _ in
            guard !session.running else { return false }
            let urls = drops.compactMap { if case .file(let u) = $0 { return u } else { return nil } }
            if !urls.isEmpty { session.add(urls); return true }
            guard case .card(let dragged)? = drops.first, dragged != id else { return false }
            withAnimation { move(dragged) }
            return true
        } isTargeted: { on in
            if on { over.wrappedValue = id } else if over.wrappedValue == id { over.wrappedValue = nil }
        }
    }
}

/// The dashed "+" card at the end of every grid.
struct AddCard: View {
    @ObservedObject var session: ToolSession
    @Binding var over: UUID?
    /// Dropping a card here moves it to the end.
    let move: (UUID) -> Void
    @State private var hover = false
    private static let id = UUID()

    var body: some View {
        let tint = session.tool.category.tint
        let lit = hover || over == Self.id
        Button { session.openPanel() } label: {
            VStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 30, weight: .medium))
                Text("Add Files").font(.callout.weight(.medium))
            }
            .foregroundStyle(tint)
            .frame(width: 140, height: 140)
            .background(tint.opacity(lit ? 0.16 : 0.06), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(lit ? 1 : 0.55), style: StrokeStyle(lineWidth: 2, dash: [7, 5])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(session.running)
        .onHover { hover = $0 }
        .dropTarget(Self.id, session: session, over: $over, move: move)
        .help("Add more files, or drop them anywhere here")
    }
}

/// The files of a tool as a list or a grid and, when merging, every page of them.
struct FileBoard: View {
    @ObservedObject var session: ToolSession
    @AppStorage("filesAsGrid") private var grid = false

    private enum Mode: Hashable { case list, grid, pages }

    private var mode: Binding<Mode> {
        Binding {
            session.showsPages ? .pages : grid ? .grid : .list
        } set: { new in
            session.showsPages = new == .pages
            if new != .pages { grid = new == .grid }
        }
    }

    private var summary: String {
        var s = plural(session.files.count, "file")
        if session.pagesEdited { s += " · pages arranged by hand" }
        else if session.files.allSatisfy({ $0.pages > 0 }) { s += " · \(plural(session.totalPages, "page"))" }
        return s
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(summary).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                if !session.showsPages, !session.selection.isEmpty {
                    Button("Remove \(session.selection.count)", role: .destructive) { session.remove(session.selection) }
                }
                Button { session.openPanel() } label: { Label("Add Files", systemImage: "plus") }
                Picker("View", selection: mode) {
                    Label("List", systemImage: "list.bullet").tag(Mode.list)
                    Label("Grid", systemImage: "square.grid.2x2").tag(Mode.grid)
                    if session.arrangesPages { Label("Pages", systemImage: "doc.on.doc").tag(Mode.pages) }
                }
                .pickerStyle(.segmented).labelsHidden().labelStyle(.titleAndIcon).fixedSize()
                .help(session.arrangesPages ? "List or grid of files, or every page of them" : "List or grid")
            }
            .disabled(session.running)
            .padding(12)
            Divider()
            switch mode.wrappedValue {
            case .list: FileList(session: session)
            case .grid: FileGrid(session: session)
            case .pages: PageOrganizer(session: session)
            }
        }
    }
}

private struct FileMenu: View {
    @ObservedObject var session: ToolSession
    let file: FileEntry

    var body: some View {
        if session.isOrdered, let i = session.files.firstIndex(where: { $0.id == file.id }) {
            Button("Move to Top") { session.move(from: [i], to: 0) }
            Button("Move to Bottom") { session.move(from: [i], to: session.files.count) }
        }
        Button("Open") { NSWorkspace.shared.open(file.url) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
        Divider()
        Button("Remove") { session.remove(session.selection.contains(file.id) ? session.selection : [file.id]) }
    }
}

private struct FileList: View {
    @ObservedObject var session: ToolSession

    var body: some View {
        List(selection: $session.selection) {
            ForEach(Array(session.files.enumerated()), id: \.element.id) { i, file in
                FileRow(number: session.isOrdered ? i + 1 : nil, file: file, showsWeek: session.canSmartSort)
                    .tag(file.id)
                    .contextMenu { FileMenu(session: session, file: file) }
            }
            .onMove(perform: session.isOrdered ? { session.move(from: $0, to: $1) } : nil)
            Button { session.openPanel() } label: {
                Label("Add Files", systemImage: "plus").font(.body.weight(.medium))
                    .foregroundStyle(session.tool.category.tint)
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(session.tool.category.tint.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(session.tool.category.tint.opacity(0.55), style: StrokeStyle(lineWidth: 2, dash: [7, 5])))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowSeparator(.hidden)
            .padding(.vertical, 6)
        }
        .disabled(session.running)
        .onDeleteCommand { session.remove(session.selection) }
    }
}

private struct FileGrid: View {
    @ObservedObject var session: ToolSession
    @State private var over: UUID?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: cardGrid, alignment: .leading, spacing: 16) {
                ForEach(Array(session.files.enumerated()), id: \.element.id) { i, file in
                    let card = FileCard(session: session, file: file, number: session.isOrdered ? i + 1 : nil, lit: over == file.id)
                    if session.isOrdered {
                        card.reorderable(file.id, session: session, over: $over) { session.place($0, on: file.id) }
                    } else {
                        card
                    }
                }
                AddCard(session: session, over: $over) { session.place($0, on: nil) }
            }
            .padding(18)
        }
        .disabled(session.running)
    }
}

private struct FileCard: View {
    @ObservedObject var session: ToolSession
    let file: FileEntry
    let number: Int?
    let lit: Bool
    @State private var image: NSImage?

    var body: some View {
        let tint = session.tool.category.tint
        let selected = session.selection.contains(file.id)
        VStack(spacing: 6) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().scaledToFit().shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path)).resizable().scaledToFit().padding(22)
                }
            }
            .frame(width: 124, height: 124)
            .padding(8)
            .background(selected || lit ? tint.opacity(0.2) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selected || lit ? tint : .clear, lineWidth: 2))
            .overlay(alignment: .topLeading) {
                if let number {
                    Text("\(number)").font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(tint, in: Capsule()).padding(5)
                }
            }
            .overlay(alignment: .topTrailing) {
                Button { session.remove([file.id]) } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.55))
                }
                .buttonStyle(.plain).padding(5).help("Remove").accessibilityLabel("Remove \(file.name)")
            }
            Text(file.name).font(.callout).lineLimit(2).truncationMode(.middle).multilineTextAlignment(.center)
            if let error = file.error {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(3).multilineTextAlignment(.center)
            } else {
                HStack(spacing: 4) {
                    if file.locked { Image(systemName: "lock.fill").foregroundStyle(.orange).help("Locked with a password") }
                    Text(file.pages > 0 ? plural(file.pages, "page") : file.url.sizeText)
                }
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .frame(width: 140)
        .contentShape(Rectangle())
        .onTapGesture { if session.selection.remove(file.id) == nil { session.selection.insert(file.id) } }
        .contextMenu { FileMenu(session: session, file: file) }
        .help(file.title.isEmpty ? file.name : file.title)
        .task(id: file.url) {
            let ask = QLThumbnailGenerator.Request(fileAt: file.url, size: CGSize(width: 124, height: 124), scale: 2, representationTypes: .thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: ask).nsImage
        }
    }
}

private struct FileRow: View {
    let number: Int?
    let file: FileEntry
    let showsWeek: Bool

    var body: some View {
        HStack(spacing: 10) {
            if let number {
                Text("\(number)").monospacedDigit().foregroundStyle(.secondary).frame(width: 24, alignment: .trailing)
            }
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path)).resizable().frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.name).lineLimit(1).truncationMode(.middle)
                if let error = file.error {
                    Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
                } else if !file.title.isEmpty {
                    Text(file.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if file.locked { Image(systemName: "lock.fill").foregroundStyle(.orange).help("Locked with a password") }
            if showsWeek, let n = file.number {
                Text("#\(n)").font(.caption.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                    .help("Week, Module or Lecture number, used by Smart Sort")
            }
            Text(file.pages > 0 ? plural(file.pages, "page") : file.url.sizeText)
                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}
