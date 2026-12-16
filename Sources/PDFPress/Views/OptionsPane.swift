import SwiftUI

/// The right side: where to save, the two steps, ordering options and what was created.
struct OptionsPane: View {
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var setup: SetupModel

    var body: some View {
        Form {
            if !setup.isReady { setupCallout }
            outputSection
            convertSection
            mergeSection
            Section("Order") {
                Toggle("Sort automatically", isOn: $m.autoSort)
                Toggle("Put review and study guides first", isOn: $m.reviewFirst)
            }
            if !m.outputs.isEmpty { createdSection }
        }
        .formStyle(.grouped)
    }

    private var setupCallout: some View {
        Section {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "wrench.and.screwdriver.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Setup isn't finished").bold()
                    Text("\(setup.missing.map(\.name).joined(separator: ", ")) still need\(setup.missing.count == 1 ? "s" : "") installing.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Open Setup…") { setup.showWizard = true }
                }
            }
        }
    }

    private var outputSection: some View {
        Section("Output") {
            TextField("Name", text: Binding(get: { m.outputName }, set: { m.setOutputName($0) }),
                      prompt: Text("Combined"))
            LabeledContent("Save to") {
                HStack {
                    Text(m.outputFolder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "Add files first")
                        .lineLimit(1).truncationMode(.head)
                        .foregroundStyle(.secondary)
                    Button("Change…") { m.chooseFolder() }.disabled(m.busy)
                }
            }
        }
    }

    private var convertSection: some View {
        Section {
            StepButton(title: m.toConvertCount > 0
                       ? "Convert \(m.toConvertCount) file\(m.toConvertCount == 1 ? "" : "s")"
                       : "Save individual PDFs",
                       systemImage: "doc.badge.arrow.up",
                       primary: m.nextStep == 1, enabled: m.canConvert) {
                Task { await m.convert() }
            }
            Text("Each file is saved as its own PDF in \(AppModel.individualFolderName)/.")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("① Convert")
        }
    }

    private var mergeSection: some View {
        Section {
            ForEach(Exporters.all, id: \.id) { exporter in
                Toggle(exporter.title, isOn: Binding(
                    get: { m.enabledExports.contains(exporter.id) },
                    set: { on in
                        if on { m.enabledExports.insert(exporter.id) } else { m.enabledExports.remove(exporter.id) }
                    }))
            }
            StepButton(title: "Merge in list order", systemImage: "square.stack.3d.down.right",
                       primary: m.nextStep == 2, enabled: m.canMerge) {
                Task { await m.merge() }
            }
            Text(m.nextStep == 1
                 ? "Convert first: every file needs to be a PDF."
                 : "PDFs go in \(AppModel.mergedFolderName)/. The .txt file goes next to that folder.")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("② Merge")
        }
    }

    private var createdSection: some View {
        Section("Created") {
            ForEach(m.outputs) { o in
                Button {
                    NSWorkspace.shared.open(o.url)
                } label: {
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: o.url.path))
                            .resizable().frame(width: 20, height: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(o.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Text(o.note).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help("Open")
            }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(m.outputs.map(\.url))
            }
        }
    }
}

/// A full-width step button; the next step to take is drawn prominent.
struct StepButton: View {
    let title: String
    let systemImage: String
    let primary: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        let label = Label(title, systemImage: systemImage).frame(maxWidth: .infinity)
        if primary {
            Button(action: action) { label }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(!enabled)
        } else {
            Button(action: action) { label }
                .buttonStyle(.bordered).controlSize(.large).disabled(!enabled)
        }
    }
}
