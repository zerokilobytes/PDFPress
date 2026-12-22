import SwiftUI

/// Shown on launch when something is missing. Walks through installing Homebrew and the
/// engines. Tools that need a missing engine stay locked if it's closed early.
struct SetupWizard: View {
    @EnvironmentObject var setup: SetupModel
    @State private var showDetails = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            StepCard(number: 1, title: "Homebrew", done: setup.hasHomebrew || setup.isReady) { homebrewStep }
            StepCard(number: 2, title: "Tools", done: setup.isReady) { toolsStep }
            DisclosureGroup("Details", isExpanded: $showDetails) {
                LogView(lines: setup.log)
                    .frame(height: 140)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            footer
        }
        .padding(24)
        .frame(width: 580)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 60, height: 60)
            VStack(alignment: .leading, spacing: 4) {
                Text(setup.isReady ? "You're all set" : "Set up PDF Press")
                    .font(.title2.bold())
                Text(setup.isReady
                     ? "Every tool PDF Press needs is installed."
                     : "PDF Press uses free tools that Homebrew installs. This is a one-time setup and takes a few minutes.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var homebrewStep: some View {
        if setup.hasHomebrew {
            Label("Homebrew is installed", systemImage: "checkmark").foregroundStyle(.secondary)
        } else if setup.isReady {
            Label("Not needed: the tools are already installed", systemImage: "checkmark").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("Homebrew is the free installer the tools come from. Installing it asks for your Mac password, so it runs in Terminal. When it's done, come back here.")
                    .fixedSize(horizontal: false, vertical: true)
                Text(SetupModel.homebrewInstallCommand)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                HStack {
                    Button("Open in Terminal") { setup.openHomebrewInstallerInTerminal() }
                        .buttonStyle(.borderedProminent)
                    Button(copied ? "Copied" : "Copy Command") {
                        setup.copyHomebrewCommand()
                        copied = true
                    }
                    Spacer()
                    Button("Check Again") { setup.refresh() }
                }
            }
        }
    }

    private var toolsStep: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(setup.deps) { dep in
                HStack(alignment: .top) {
                    DependencyRow(dep: dep, lastLine: dep.status == .installing ? setup.lastLine : "")
                    if dep.optional, dep.status != .installed, dep.status != .installing {
                        Spacer()
                        Button("Install") { Task { await setup.install([dep]) } }
                            .disabled(!setup.hasHomebrew || setup.isInstalling)
                    }
                }
            }
            if !setup.isReady {
                HStack {
                    Button {
                        Task { await setup.install(setup.missing) }
                    } label: {
                        Text(setup.isInstalling ? "Installing…" : "Install \(setup.missing.count) tool\(setup.missing.count == 1 ? "" : "s")")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!setup.hasHomebrew || setup.isInstalling)
                    if setup.isInstalling { ProgressView().controlSize(.small) }
                    Spacer()
                    if !setup.hasHomebrew {
                        Text("Install Homebrew first").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Quit PDF Press") { NSApp.terminate(nil) }
                .disabled(setup.isInstalling)
            Spacer()
            if !setup.isReady {
                Text("Tools that need these stay locked").font(.caption).foregroundStyle(.secondary)
            }
            Button(setup.isReady ? "Continue" : "Not Now") { setup.showWizard = false }
                .keyboardShortcut(setup.isReady ? .defaultAction : .cancelAction)
                .disabled(setup.isInstalling)
        }
    }
}

/// A numbered box with a check mark once the step is done.
private struct StepCard<Content: View>: View {
    let number: Int
    let title: String
    let done: Bool
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Color.green : Color.accentColor).frame(width: 26, height: 26)
                if done {
                    Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.callout.bold()).foregroundStyle(.white)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.headline)
                content
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct DependencyRow: View {
    let dep: Dependency
    let lastLine: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            statusIcon.frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(dep.name).bold()
                    Text(dep.downloadSize).font(.caption).foregroundStyle(.secondary)
                }
                Text(dep.purpose).font(.caption).foregroundStyle(.secondary)
                if case .failed(let msg) = dep.status {
                    Text(msg).font(.caption).foregroundStyle(.red)
                }
                if !lastLine.isEmpty {
                    Text(lastLine)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                }
            }
        }
    }

    @ViewBuilder private var statusIcon: some View {
        switch dep.status {
        case .installed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .installing: ProgressView().controlSize(.small)
        case .missing: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }
}
