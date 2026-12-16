import SwiftUI

/// The main window: files on the left, steps and options on the right, status at the bottom.
struct ContentView: View {
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var setup: SetupModel
    @State private var showLog = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                FileListView().frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                OptionsPane().frame(width: 340)
            }
            Divider()
            footer
            if showLog {
                Divider()
                LogView(lines: m.logLines).frame(height: 170)
            }
        }
        .frame(minWidth: 900, minHeight: 620)
        .sheet(isPresented: $setup.showWizard) {
            SetupWizard()
                .environmentObject(setup)
                .interactiveDismissDisabled(!setup.isReady)
        }
        // Pick up tools installed in Terminal while the app was in the background.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !setup.isInstalling { setup.refresh() }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if m.busy {
                ProgressView(value: m.progress).frame(width: 180)
            }
            Text(setup.isReady ? m.status : "Finish setup to convert and merge")
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            Button(showLog ? "Hide Log" : "Show Log") { showLog.toggle() }
                .buttonStyle(.link)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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
