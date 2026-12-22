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
    /// Only some files need it, so it isn't part of the first setup.
    var optional = false
    var status: Status = .missing
}

/// Tracks which tools are installed and runs the setup wizard's installs.
/// A tool stays locked until everything in its `requires` is installed.
@MainActor
final class SetupModel: ObservableObject {
    static let shared = SetupModel()

    /// Everything the tools run. Add new tools here.
    static let dependencies: [Dependency] = [
        Dependency(id: "libreoffice", name: "LibreOffice", purpose: "Converts between PDF and PowerPoint, Word and Excel",
                   downloadSize: "about 300 MB", tools: ["soffice"], brewArgs: ["install", "--cask", "libreoffice"]),
        Dependency(id: "poppler", name: "Poppler", purpose: "Extracts text and makes pictures of pages",
                   downloadSize: "about 30 MB", tools: ["pdftotext", "pdftoppm", "pdfimages"], brewArgs: ["install", "poppler"]),
        Dependency(id: "ghostscript", name: "Ghostscript", purpose: "Compresses and repairs PDFs, makes PDF/A",
                   downloadSize: "about 50 MB", tools: ["gs"], brewArgs: ["install", "ghostscript"]),
        Dependency(id: "qpdf", name: "qpdf", purpose: "Merges PDFs, keeps bookmarks and sets passwords",
                   downloadSize: "about 3 MB", tools: ["qpdf"], brewArgs: ["install", "qpdf"]),
        Dependency(id: "calibre", name: "calibre", purpose: "Converts e-books: EPUB, MOBI, Kindle and others",
                   downloadSize: "about 415 MB, optional", tools: ["ebook-convert"], brewArgs: ["install", "--cask", "calibre"], optional: true),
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
    var isReady: Bool { missing.isEmpty }
    /// What the first setup still has to install.
    var missing: [Dependency] { deps.filter { $0.status != .installed && !$0.optional } }

    /// What a tool still needs, counting engines only its files need.
    func missing(for tool: PDFTool, files: [URL] = []) -> [Dependency] {
        let needed = Converters.extraEngines(for: files).union(tool.requires)
        return deps.filter { $0.status != .installed && needed.contains($0.id) }
    }

    init() {
        refresh()
        showWizard = !isReady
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
    }

    /// Installs these with Homebrew, one after another.
    func install(_ wanted: [Dependency]) async {
        guard let brew = Tools.path("brew"), !isInstalling else { return }
        isInstalling = true
        defer { isInstalling = false; lastLine = "" }
        for dep in wanted {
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
