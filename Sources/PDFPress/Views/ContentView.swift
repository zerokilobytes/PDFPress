import SwiftUI

/// The main window: categories in the sidebar, the home grid or the open tool beside it.
struct ContentView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var setup: SetupModel

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            VStack(spacing: 0) {
                if let session = app.current {
                    ToolScreen(session: session).id(session.id)
                } else {
                    HomeView()
                }
                if app.showLog {
                    Divider()
                    LogView(lines: app.logLines).frame(height: 160)
                }
            }
        }
        .frame(minWidth: 960, minHeight: 640)
        .sheet(isPresented: $setup.showWizard) {
            SetupWizard().environmentObject(setup).interactiveDismissDisabled(setup.isInstalling)
        }
        // Pick up tools installed in Terminal while the app was in the background.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !setup.isInstalling { setup.refresh() }
        }
    }

    private var sidebar: some View {
        List(selection: Binding(get: { app.current == nil ? app.page : nil }, set: { page in
            guard let page else { return }
            app.page = page
            app.search = ""
            app.home()
        })) {
            Label("All Tools", systemImage: "square.grid.2x2").tag(AppModel.Page.all)
            Section("Categories") {
                ForEach(ToolCategory.allCases) { c in
                    Label { Text(c.rawValue) } icon: { Image(systemName: c.icon).foregroundStyle(c.tint) }
                        .tag(AppModel.Page.category(c))
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                if !setup.isReady {
                    Button { setup.showWizard = true } label: { Label("Finish setup", systemImage: "exclamationmark.circle.fill") }
                        .buttonStyle(.link)
                }
                Button(app.showLog ? "Hide Log" : "Show Log") { app.showLog.toggle() }.buttonStyle(.link)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
    }
}

struct LogView: View {
    let lines: [String]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                        Text(line)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                    }
                }
                .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: lines.count) { _, n in
                if n > 0 { proxy.scrollTo(n - 1, anchor: .bottom) }
            }
            .onAppear {
                if !lines.isEmpty { proxy.scrollTo(lines.count - 1, anchor: .bottom) }
            }
        }
    }
}
