import Foundation

/// Finds and runs the command-line tools PDF Press relies on (installed with Homebrew).
enum Tools {
    static let searchDirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    /// Absolute path of a tool, or nil if it isn't installed.
    static func path(_ name: String) -> String? {
        let fm = FileManager.default
        for dir in searchDirs {
            let p = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: p) { return p }
        }
        if name == "soffice" {
            let p = "/Applications/LibreOffice.app/Contents/MacOS/soffice"
            if fm.isExecutableFile(atPath: p) { return p }
        }
        if name == "ebook-convert" {
            let p = "/Applications/calibre.app/Contents/MacOS/ebook-convert"
            if fm.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// Apps opened from Finder get a minimal PATH, so give child processes Homebrew's.
    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (searchDirs + [env["PATH"] ?? ""]).joined(separator: ":")
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        env["NONINTERACTIVE"] = "1"
        return env
    }
}

/// An error with a message meant for the user.
struct ToolError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct ProcResult {
    let status: Int32
    let output: String
    var ok: Bool { status == 0 }
}

/// What a tool can report back while it works.
struct JobContext: Sendable {
    /// Scratch folder for temporary files; deleted when the app quits.
    let workDir: URL
    let log: @Sendable (String) -> Void
    /// 0...1 within the current job.
    let progress: @Sendable (Double) -> Void
    /// What's happening now, shown under the progress bar.
    var status: @Sendable (String) -> Void = { _ in }
    /// Set for live previews: make only this page (from 0).
    var onlyPage: Int?

    /// The same context, with progress squeezed into one part of the whole job.
    func part(_ index: Int, of count: Int) -> JobContext {
        let outer = progress
        let n = Double(max(count, 1))
        return JobContext(workDir: workDir, log: log, progress: { outer((Double(index) + min(max($0, 0), 1)) / n) },
                          status: status, onlyPage: onlyPage)
    }

    func scratch(_ ext: String) -> URL {
        workDir.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }

    func scratchFolder() throws -> URL {
        let u = workDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}

/// Collects a process's output and splits it into lines as it arrives.
private final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var partial = ""

    func append(_ d: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        data.append(d)
        partial += String(decoding: d, as: UTF8.self)
        var parts = partial.components(separatedBy: CharacterSet.newlines)
        partial = parts.removeLast()
        return parts.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    func finish(_ d: Data) -> String {
        lock.lock(); defer { lock.unlock() }
        data.append(d)
        return String(decoding: data, as: UTF8.self)
    }
}

/// Lets a cancelled Swift task stop the process it is waiting for.
private final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    /// Starts the process unless the task was already cancelled.
    func start(_ p: Process) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { return false }
        try p.run()
        process = p
        return true
    }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        if let process, process.isRunning { process.terminate() }
    }
}

/// Runs a tool to completion, passing each output line to `onLine` as it is printed.
/// `cwd` sets the working folder (default: the app's). Cancelling the task stops the tool.
func runTool(_ exe: String, _ args: [String], cwd: URL? = nil,
             onLine: (@Sendable (String) -> Void)? = nil) async -> ProcResult {
    let box = ProcessBox()
    return await withTaskCancellationHandler {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            if let cwd { p.currentDirectoryURL = cwd }
            p.environment = Tools.environment
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            p.standardInput = FileHandle.nullDevice
            let buf = OutputBuffer()
            let reader = pipe.fileHandleForReading
            reader.readabilityHandler = { h in
                let d = h.availableData
                guard !d.isEmpty else { return }
                for line in buf.append(d) { onLine?(line) }
            }
            p.terminationHandler = { proc in
                reader.readabilityHandler = nil
                let rest = reader.readDataToEndOfFile()
                cont.resume(returning: ProcResult(status: proc.terminationStatus, output: buf.finish(rest)))
            }
            do {
                if try !box.start(p) {
                    reader.readabilityHandler = nil
                    cont.resume(returning: ProcResult(status: -2, output: "Cancelled"))
                }
            } catch {
                reader.readabilityHandler = nil
                cont.resume(returning: ProcResult(status: -1, output: error.localizedDescription))
            }
        }
    } onCancel: {
        box.cancel()
    }
}
