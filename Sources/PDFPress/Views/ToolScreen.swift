import SwiftUI

/// One tool: files or preview on the left, options and the action button on the right.
struct ToolScreen: View {
    @ObservedObject var session: ToolSession
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var setup: SetupModel
    @State private var targeted = false

    private var tool: PDFTool { session.tool }

    var body: some View {
        HStack(spacing: 0) {
            main
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if targeted {
                        RoundedRectangle(cornerRadius: 10).stroke(tool.category.tint, lineWidth: 3).padding(4).allowsHitTesting(false)
                    }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    guard !session.running, !session.takesAddress else { return false }
                    session.add(urls)
                    return true
                } isTargeted: { targeted = $0 && !session.running && !session.takesAddress }
            Divider()
            VStack(spacing: 0) {
                OptionsForm(session: session).disabled(session.running)
                Divider()
                actionBar
            }
            .frame(width: 330)
        }
        .navigationTitle(tool.title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { app.home() } label: { Label("All Tools", systemImage: "chevron.left") }.help("Back to all tools (⌘0)")
            }
            if !session.takesAddress {
                ToolbarItemGroup {
                    if session.canSmartSort {
                        Menu {
                            Button("Sort Now") { session.smartSort() }
                            Divider()
                            Toggle("Sort when files are added", isOn: session.$autoSort)
                            Toggle("Put review and study guides first", isOn: session.$reviewFirst)
                        } label: { Label("Smart Sort", systemImage: "arrow.up.arrow.down") }
                            .help("Orders files by the Week, Module or Lecture number on their first page or in their name")
                            .disabled(session.running)
                    }
                    Button { session.openPanel() } label: { Label(tool.singleFile ? "Choose File" : "Add Files", systemImage: "plus") }
                        .disabled(session.running)
                    Button { session.clear() } label: { Label("Clear", systemImage: "trash") }
                        .disabled(session.files.isEmpty || session.running)
                }
            }
        }
    }

    @ViewBuilder private var main: some View {
        if let report = session.report {
            ResultsView(session: session, report: report)
        } else if session.takesAddress {
            ContentUnavailableView {
                Label("Save a web page", systemImage: "globe")
            } description: {
                Text("Enter its address on the right. The PDF is saved in your Downloads folder unless you choose another one.")
            }
        } else if session.files.isEmpty {
            DropPlaceholder(session: session, targeted: targeted)
        } else {
            switch tool.layout {
            case .pages: PagePicker(session: session)
            case .organizer: PageOrganizer(session: session)
            case .preview: PreviewPane(session: session)
            default: FileList(session: session)
            }
        }
    }

    private var actionBar: some View {
        let missing = setup.missing(for: tool)
        return VStack(alignment: .leading, spacing: 10) {
            if let problem = session.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if session.running {
                ProgressView(value: session.progress)
                HStack {
                    Text(session.status).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Stop") { session.cancel() }
                }
            } else if !missing.isEmpty {
                Text("\(missing.map(\.name).joined(separator: " and ")) \(missing.count == 1 ? "needs" : "need") to be installed first.")
                    .font(.callout).foregroundStyle(.secondary)
                Button { setup.showWizard = true } label: { Text("Finish Setup…").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                Button { session.start() } label: { Text(tool.action).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!session.canRun)
                    .help("⌘Return")
            }
        }
        .padding(14)
    }
}

struct DropPlaceholder: View {
    @ObservedObject var session: ToolSession
    let targeted: Bool

    private var types: String {
        let t = session.tool
        if t.accepts == Toolbox.pdf { return t.singleFile ? "One PDF at a time" : "PDFs, or a folder of them" }
        if t.accepts == Converters.inputExtensions { return "Word, PowerPoint, Excel, pictures, web pages and PDFs" }
        return t.blurb
    }

    var body: some View {
        VStack(spacing: 14) {
            ToolIcon(tool: session.tool, size: 64)
            Text(session.tool.singleFile ? "Drop a PDF here" : "Drop files or a folder here").font(.title2.weight(.semibold))
            Text(types).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button(session.tool.singleFile ? "Choose File…" : "Choose Files…") { session.openPanel() }.controlSize(.large)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .foregroundStyle(targeted ? session.tool.category.tint : Color.secondary.opacity(0.35))
                .padding(20)
        }
    }
}

struct FileList: View {
    @ObservedObject var session: ToolSession

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $session.selection) {
                ForEach(Array(session.files.enumerated()), id: \.element.id) { i, file in
                    FileRow(number: session.isOrdered ? i + 1 : nil, file: file, showsWeek: session.canSmartSort)
                        .tag(file.id)
                        .contextMenu {
                            if session.isOrdered {
                                Button("Move to Top") { session.move(from: [i], to: 0) }
                                Button("Move to Bottom") { session.move(from: [i], to: session.files.count) }
                            }
                            Button("Open") { NSWorkspace.shared.open(file.url) }
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
                            Divider()
                            Button("Remove") { session.remove(session.selection.contains(file.id) ? session.selection : [file.id]) }
                        }
                }
                .onMove(perform: session.isOrdered ? { session.move(from: $0, to: $1) } : nil)
            }
            .disabled(session.running)
            .onDeleteCommand { session.remove(session.selection) }
            Divider()
            HStack {
                Text(plural(session.files.count, "file") + (session.files.allSatisfy { $0.pages > 0 } ? " · \(plural(session.totalPages, "page"))" : ""))
                Spacer()
                Text(session.isOrdered ? "Drag to reorder. Delete removes." : "Delete removes the selected files.")
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 8)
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

/// What the tool made, and what to do with it next.
struct ResultsView: View {
    @ObservedObject var session: ToolSession
    @EnvironmentObject var app: AppModel
    let report: ToolReport

    private var headline: String {
        report.headline.isEmpty ? "\(plural(report.outputs.count, "file")) ready" : report.headline
    }
    private var nextTools: [PDFTool] {
        let kinds = Set(report.outputs.map(\.url.ext))
        guard kinds.count == 1, let kind = kinds.first else { return kinds.contains("pdf") ? Toolbox.all.filter { $0.accepts == Toolbox.pdf } : [] }
        return Toolbox.all.filter { $0.id != session.tool.id && $0.accepts.contains(kind) && !($0.singleFile && report.outputs.count > 1) }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                Image(systemName: report.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 44)).foregroundStyle(report.failures.isEmpty ? .green : .orange)
                Text(headline).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(report.outputs.map(\.url)) }
                        .buttonStyle(.borderedProminent)
                    if !nextTools.isEmpty {
                        Menu("Continue With") {
                            ForEach(nextTools) { t in
                                Button { app.open(t, adding: report.outputs.map(\.url)) } label: { Label(t.title, systemImage: t.icon) }
                            }
                        }
                        .fixedSize()
                    }
                    Button("Change Settings") { session.report = nil }
                    Button("Start Over") { session.clear() }
                }
                .controlSize(.large)
            }
            .padding(24)
            Divider()
            List {
                ForEach(report.outputs, id: \.url) { o in
                    HStack(spacing: 10) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: o.url.path)).resizable().frame(width: 30, height: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(o.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Text(o.note).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Open") { NSWorkspace.shared.open(o.url) }
                    }
                    .padding(.vertical, 3)
                    .draggable(o.url)
                }
                if !report.failures.isEmpty {
                    Section("Not done") {
                        ForEach(report.failures, id: \.file) { f in
                            Label {
                                VStack(alignment: .leading) {
                                    Text(f.file.lastPathComponent)
                                    Text(f.message).font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                        }
                    }
                }
            }
        }
    }
}
