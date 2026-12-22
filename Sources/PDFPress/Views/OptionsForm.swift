import SwiftUI
import UniformTypeIdentifiers

/// Draws any tool's options from their descriptions.
struct OptionsForm: View {
    @ObservedObject var session: ToolSession

    private var sections: [(String, [ToolOption])] {
        var out: [(String, [ToolOption])] = []
        for o in session.tool.options where o.showIf(session.values) {
            if case .hidden = o.kind { continue }
            if let i = out.firstIndex(where: { $0.0 == o.section }) { out[i].1.append(o) } else { out.append((o.section, [o])) }
        }
        return out
    }

    var body: some View {
        Form {
            ForEach(sections, id: \.0) { title, options in
                Section(title.isEmpty ? "Options" : title) { ForEach(options) { row($0) } }
            }
            Section("Save to") {
                LabeledContent {
                    Button("Change…") { session.chooseFolder() }
                } label: {
                    Text(folderText).lineLimit(2).truncationMode(.middle).help(session.outputFolder?.path ?? "")
                }
            }
            if !session.tool.footnote.isEmpty {
                Section { Text(session.tool.footnote).font(.callout).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
    }

    private var folderText: String {
        guard let f = session.outputFolder else { return session.takesAddress ? "Downloads/\(session.tool.folder)" : "Next to your files" }
        return "\(f.lastPathComponent)/\(session.tool.folder)"
    }

    private func text(_ key: String) -> Binding<String> {
        Binding(get: { session.values[key] }, set: { if session.values[key] != $0 { session.values[key] = $0 } })
    }

    @ViewBuilder private func row(_ o: ToolOption) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            control(o)
            if !o.help.isEmpty { Text(o.help).font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private func control(_ o: ToolOption) -> some View {
        switch o.kind {
        case .cards(let choices):
            VStack(spacing: 6) { ForEach(choices) { ChoiceCard(choice: $0, picked: text(o.key), tint: session.tool.category.tint) } }
                .accessibilityElement(children: .contain).accessibilityLabel(o.label)
        case .menu(let choices):
            Picker(o.label, selection: text(o.key)) { ForEach(choices) { Text($0.title).tag($0.id) } }
        case .toggle:
            Toggle(o.label, isOn: Binding(get: { session.values.bool(o.key) }, set: { session.values[o.key] = $0 ? "true" : "false" }))
        case .text(let prompt):
            VStack(alignment: .leading, spacing: 4) {
                Text(o.label)
                TextField(o.label, text: text(o.key), prompt: Text(prompt)).labelsHidden().textFieldStyle(.roundedBorder)
            }
        case .secret(let prompt):
            VStack(alignment: .leading, spacing: 4) {
                Text(o.label)
                SecureField(o.label, text: text(o.key), prompt: Text(prompt)).labelsHidden().textFieldStyle(.roundedBorder)
            }
        case .slider(let range, let step, let unit):
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(o.label)
                    Spacer()
                    Text("\(session.values.int(o.key))\(unit.hasPrefix("%") || unit == "°" ? "" : " ")\(unit)").monospacedDigit().foregroundStyle(.secondary)
                }
                // Rounding here instead of `step:` avoids a crowded row of tick marks.
                Slider(value: Binding(get: { session.values.double(o.key) }, set: {
                    let v = "\(Int(((($0 - range.lowerBound) / step).rounded() * step + range.lowerBound).rounded()))"
                    if session.values[o.key] != v { session.values[o.key] = v }
                }), in: range).accessibilityLabel(o.label)
            }
        case .image:
            LabeledContent(o.label) {
                HStack {
                    if !session.values[o.key].isEmpty { Text(URL(fileURLWithPath: session.values[o.key]).lastPathComponent).lineLimit(1).truncationMode(.middle) }
                    Button("Choose…") {
                        let p = NSOpenPanel()
                        p.allowedContentTypes = [.image]
                        if p.runModal() == .OK, let u = p.url { session.values[o.key] = u.path }
                    }
                }
            }
        case .color:
            ColorPicker(o.label, selection: Binding(get: { Color(nsColor: hexColor(session.values[o.key])) }, set: { c in
                guard let n = NSColor(c).usingColorSpace(.sRGB) else { return }
                session.values[o.key] = String(format: "#%02X%02X%02X", Int((n.redComponent * 255).rounded()), Int((n.greenComponent * 255).rounded()), Int((n.blueComponent * 255).rounded()))
            }), supportsOpacity: false)
        case .hidden:
            EmptyView()
        }
    }
}

private struct ChoiceCard: View {
    let choice: ToolOption.Choice
    @Binding var picked: String
    let tint: Color

    var body: some View {
        let on = picked == choice.id
        Button { picked = choice.id } label: {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? tint : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(choice.title).fontWeight(.medium)
                    Text(choice.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(9)
            .background(on ? tint.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on ? tint : Color.primary.opacity(0.12)))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
