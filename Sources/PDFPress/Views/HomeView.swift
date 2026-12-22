import SwiftUI

/// The home screen: Merge Anything on top, then every tool by category.
struct HomeView: View {
    @EnvironmentObject var app: AppModel

    private var groups: [(ToolCategory, [PDFTool])] {
        let words = app.search.lowercased().split(separator: " ")
        return ToolCategory.allCases.compactMap { c in
            if words.isEmpty, case .category(let only) = app.page, only != c { return nil }
            let tools = Toolbox.all.filter { t in
                t.category == c && words.allSatisfy { "\(t.title) \(t.blurb) \(c.rawValue)".lowercased().contains($0) }
            }
            return tools.isEmpty ? nil : (c, tools)
        }
    }
    private var showsHero: Bool { app.search.isEmpty && (app.page == .all || app.page == .category(.organize)) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if showsHero { HeroCard() }
                ForEach(groups, id: \.0) { category, tools in
                    let shown = showsHero ? tools.filter { $0.id != Toolbox.mergeAnything.id } : tools
                    VStack(alignment: .leading, spacing: 12) {
                        Text(category.rawValue).font(.title3.weight(.semibold))
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 215), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                            ForEach(shown) { ToolCard(tool: $0) }
                        }
                    }
                }
                if groups.isEmpty { ContentUnavailableView.search(text: app.search).padding(.top, 60) }
            }
            .padding(24)
        }
        .navigationTitle("PDF Press")
        .searchable(text: $app.search, placement: .toolbar, prompt: "Find a tool")
    }
}

/// The big card for the main job. Also a drop area.
private struct HeroCard: View {
    @EnvironmentObject var app: AppModel
    @State private var targeted = false
    private let tool = Toolbox.mergeAnything

    var body: some View {
        HStack(spacing: 20) {
            ToolIcon(tool: tool, size: 64)
            VStack(alignment: .leading, spacing: 5) {
                Text(tool.title).font(.title.weight(.bold))
                Text(tool.blurb).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            VStack(spacing: 6) {
                Button("Choose Files…") {
                    app.open(tool)
                    app.current?.openPanel()
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                Text("or drop them here").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(22)
        .background(tool.category.tint.opacity(targeted ? 0.22 : 0.1), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16)
            .strokeBorder(tool.category.tint.opacity(targeted ? 1 : 0.35), style: StrokeStyle(lineWidth: targeted ? 2.5 : 1.5, dash: [7, 5])))
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .onTapGesture { app.open(tool) }
        .dropDestination(for: URL.self) { urls, _ in app.open(tool, adding: urls); return true } isTargeted: { targeted = $0 }
    }
}

private struct ToolCard: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var setup: SetupModel
    let tool: PDFTool
    @State private var hover = false
    @State private var targeted = false

    var body: some View {
        Button { app.open(tool) } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .top) {
                    ToolIcon(tool: tool, size: 36)
                    Spacer()
                    if !setup.missing(for: tool).isEmpty {
                        Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary).help("Needs setup first")
                    }
                }
                Text(tool.title).font(.headline)
                Text(tool.blurb).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(3, reservesSpace: true).multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(targeted || hover ? tool.category.tint : Color.primary.opacity(0.1), lineWidth: targeted ? 2.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .dropDestination(for: URL.self) { urls, _ in app.open(tool, adding: urls); return true } isTargeted: { targeted = $0 }
    }
}

struct ToolIcon: View {
    let tool: PDFTool
    let size: CGFloat

    var body: some View {
        Image(systemName: tool.icon)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tool.category.tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.26))
            .accessibilityHidden(true)
    }
}
