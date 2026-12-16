import SwiftUI

/// The left side: toolbar, drop area and the ordered file list.
struct FileListView: View {
    @EnvironmentObject var m: AppModel
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            ZStack {
                if m.items.isEmpty {
                    DropPlaceholder(targeted: dropTargeted)
                } else {
                    list
                }
                if dropTargeted && !m.items.isEmpty {
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.accentColor, lineWidth: 3)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard !m.busy else { return false }
                m.add(urls)
                return true
            } isTargeted: { dropTargeted = $0 }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text("Files").font(.headline)
            if !m.items.isEmpty {
                Text("\(m.items.count)\(m.totalPages > 0 ? " · \(m.totalPages) pages" : "")").foregroundStyle(.secondary)
            }
            Spacer()
            Button { m.openPanel() } label: { Label("Add…", systemImage: "plus") }
                .disabled(m.busy)
            Button { m.smartSort() } label: { Label("Smart Sort", systemImage: "arrow.up.arrow.down") }
                .disabled(m.items.count < 2 || m.busy)
                .help("Order by the Week / Module / Lecture number on each title slide, falling back to the file name")
            Button(role: .destructive) { m.clear() } label: { Label("Clear", systemImage: "trash") }
                .disabled(m.items.isEmpty || m.busy)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var list: some View {
        List(selection: $m.selection) {
            ForEach(Array(m.items.enumerated()), id: \.element.id) { idx, item in
                ItemRow(index: idx, item: item)
                    .tag(item.id)
                    .contextMenu {
                        Button("Move to Top") { m.move(item.id, toTop: true) }
                        Button("Move to Bottom") { m.move(item.id, toTop: false) }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.source]) }
                        Divider()
                        Button("Remove") { m.remove(m.selection.contains(item.id) ? m.selection : [item.id]) }
                    }
            }
            .onMove { m.items.move(fromOffsets: $0, toOffset: $1) }
        }
        .disabled(m.busy)
        .onDeleteCommand { m.remove(m.selection) }
        .overlay(alignment: .bottom) {
            Text("Drag rows to reorder · Press Delete to remove")
                .font(.caption).foregroundStyle(.secondary)
                .padding(6).background(.bar, in: Capsule()).padding(8)
        }
    }
}

struct DropPlaceholder: View {
    let targeted: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.and.arrow.down.on.square")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(targeted ? Color.accentColor : .secondary)
            Text("Drop files or a folder here").font(.title2.weight(.semibold))
            Text("PowerPoint, Word, Excel, images and PDFs.\nNothing happens until you choose a step on the right.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Choose Files…") { AppModel.shared.openPanel() }
                .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.4))
                .background(RoundedRectangle(cornerRadius: 16).fill(targeted ? Color.accentColor.opacity(0.08) : .clear))
                .padding(20)
        )
    }
}

struct ItemRow: View {
    let index: Int
    let item: DocItem

    var body: some View {
        HStack(spacing: 10) {
            Text("\(index + 1)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.source.path))
                .resizable()
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Text(item.title.isEmpty ? subtitle : item.title)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let n = item.number {
                Text("#\(n)")
                    .font(.caption.weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                    .help("Detected Week / Module / Lecture number")
            }
            stateView.frame(width: 70, alignment: .trailing)
        }
        .padding(.vertical, 3)
    }

    private var subtitle: String {
        switch item.state {
        case .needsConversion: return "Needs converting"
        case .queued: return "Waiting…"
        case .converting: return "Converting…"
        case .ready: return ""
        case .failed(let msg): return msg
        }
    }

    @ViewBuilder private var stateView: some View {
        switch item.state {
        case .needsConversion:
            Text("to convert").font(.caption).foregroundStyle(.secondary)
        case .queued:
            Image(systemName: "clock").foregroundStyle(.secondary)
        case .converting:
            ProgressView().controlSize(.small)
        case .ready:
            HStack(spacing: 4) {
                Text("\(item.pages) p").monospacedDigit().foregroundStyle(.secondary)
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        case .failed(let msg):
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).help(msg)
        }
    }
}
