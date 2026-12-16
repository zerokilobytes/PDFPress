import AppKit
import SwiftUI

/// A tool PDF Press needs, and how Homebrew installs it.
struct Dependency: Identifiable, Equatable {
    enum Status: Equatable { case missing, installing, installed, failed(String) }

    let id: String
    let name: String
    let purpose: String
    let downloadSize: String
    /// Executables that must all exist for it to count as installed.
    let tools: [String]
    let brewArgs: [String]
    var status: Status = .missing
}

/// Tracks which tools are installed and runs the setup wizard's installs.
/// Convert and Merge stay locked until `isReady`.
@MainActor
final class SetupModel: ObservableObject {
    static let shared = SetupModel()

    /// Everything the converters and exporters run. Add new tools here.
    static let dependencies: [Dependency] = [
        Dependency(id: "libreoffice", name: "LibreOffice", purpose: "Converts PowerPoint, Word, Excel and images to PDF",
                   downloadSize: "about 300 MB", tools: ["soffice"], brewArgs: ["install", "--cask", "libreoffice"]),
        Dependency(id: "poppler", name: "Poppler", purpose: "Merges PDFs, extracts their text and renders pages for Word",
                   downloadSize: "about 30 MB", tools: ["pdfunite", "pdftotext", "pdftoppm"], brewArgs: ["install", "poppler"]),
        Dependency(id: "ghostscript", name: "Ghostscript", purpose: "Makes the smaller copies",
                   downloadSize: "about 50 MB", tools: ["gs"], brewArgs: ["install", "ghostscript"]),
    ]

    static let homebrewInstallCommand =
        #"/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)""#

    @Published private(set) var deps: [Dependency] = SetupModel.dependencies
    @Published private(set) var hasHomebrew = false
    @Published private(set) var isInstalling = false
    @Published private(set) var log: [String] = []
    /// The latest line Homebrew printed, shown under the tool being installed.
    @Published private(set) var lastLine = ""
    @Published var showWizard = false

    /// For README screenshots: `--simulate-missing brew,libreoffice` pretends those aren't installed.
    private var simulatedMissing: Set<String> = {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--simulate-missing"), a.count > i + 1 else { return [] }
        return Set(a[i + 1].split(separator: ",").map(String.init))
    }()

    /// Homebrew itself is only needed to install; tools installed another way count too.
    var isReady: Bool { deps.allSatisfy { $0.status == .installed } }
    var missing: [Dependency] { deps.filter { $0.status != .installed } }

    init() {
        refresh()
    }

    /// Re-checks what's installed. Called at launch, when the app becomes active and after installs.
    func refresh() {
        hasHomebrew = Tools.path("brew") != nil && !simulatedMissing.contains("brew")
        for i in deps.indices where deps[i].status != .installing {
            let found = deps[i].tools.allSatisfy { Tools.path($0) != nil } && !simulatedMissing.contains(deps[i].id)
            if found {
                deps[i].status = .installed
            } else if deps[i].status == .installed {
                deps[i].status = .missing
            }
        }
        if !isReady { showWizard = true }
    }

    /// Installs every missing tool with Homebrew, one after another.
    func installMissing() async {
        guard let brew = Tools.path("brew"), !isInstalling else { return }
        isInstalling = true
        defer { isInstalling = false; lastLine = "" }
        for dep in missing {
            guard let i = deps.firstIndex(where: { $0.id == dep.id }) else { continue }
            deps[i].status = .installing
            append("$ brew \(dep.brewArgs.joined(separator: " "))")
            let r = await runTool(brew, dep.brewArgs) { [weak self] line in
                Task { @MainActor in self?.append(line) }
            }
            let found = dep.tools.allSatisfy { Tools.path($0) != nil }
            if found { simulatedMissing.remove(dep.id) }
            deps[i].status = found ? .installed : .failed(r.ok ? "Installed, but its tools weren't found" : "Homebrew exited with code \(r.status)")
            append(found ? "✓ \(dep.name) installed" : "✗ \(dep.name) failed")
        }
        refresh()
    }

    /// Homebrew's installer asks for the Mac password, so it runs in Terminal where the user can type it.
    func openHomebrewInstallerInTerminal() {
        let command = Self.homebrewInstallCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Terminal"
            activate
            do script "\(command)"
        end tell
        """
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
        if let error {
            append("Couldn't open Terminal: \(error[NSAppleScript.errorMessage] ?? error)")
            copyHomebrewCommand()
        }
    }

    func copyHomebrewCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.homebrewInstallCommand, forType: .string)
    }

    private func append(_ line: String) {
        log.append(line)
        if log.count > 2000 { log.removeFirst(500) }
        lastLine = line
        AppModel.shared.log(line)
    }
}
