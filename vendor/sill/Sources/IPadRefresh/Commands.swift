import Foundation

/// One external command's answer.
public struct CommandResult: Sendable {
    public var status: Int32
    public var stdout: Data
    public var stderr: Data

    public init(status: Int32, stdout: Data = Data(), stderr: Data = Data()) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }

    public var out: String { String(decoding: stdout, as: UTF8.self) }
    public var err: String { String(decoding: stderr, as: UTF8.self) }
    public var text: String { out + "\n" + err }
}

public enum CommandError: Error, Equatable, CustomStringConvertible {
    case launch(String)
    case timedOut(String)
    case cancelled

    public var description: String {
        switch self {
        case .launch(let what): "could not run \(what)"
        case .timedOut(let what): "\(what) timed out"
        case .cancelled: "stopped"
        }
    }
}

/// Every external command the refresh runs (security, plutil-free plist reads, xcodebuild, devicectl,
/// codesign, ditto, xcode-select) goes through one of these, so the checks give their own answers and
/// never provision, install or move a real profile.
public protocol CommandRunner: Sendable {
    func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> CommandResult
}

/// A stop asked for from outside (SIGINT or SIGTERM in the CLI, Quit in the app): the running command
/// is terminated and the run unwinds through its restores.
public final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    public init() {}
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    public func cancel() { lock.lock(); flag = true; lock.unlock() }
    public func check() throws { if isCancelled { throw CommandError.cancelled } }
}

/// The real runner: Process, both pipes drained, a deadline and the stop.
public struct ProcessRunner: CommandRunner {
    public let cancellation: Cancellation?
    public init(cancellation: Cancellation? = nil) { self.cancellation = cancellation }

    public func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) throws -> CommandResult {
        try cancellation?.check()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { throw CommandError.launch(executable) }
        final class Box: @unchecked Sendable { var data = Data() }
        let outBox = Box(), errBox = Box()
        let group = DispatchGroup()
        for (pipe, box) in [(out, outBox), (err, errBox)] {
            group.enter()
            DispatchQueue.global().async {
                box.data = pipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
        }
        let deadline = Date().addingTimeInterval(timeout)
        var stopped: CommandError?
        while process.isRunning {
            if cancellation?.isCancelled == true { stopped = .cancelled }
            else if Date() >= deadline { stopped = .timedOut(URL(fileURLWithPath: executable).lastPathComponent) }
            if stopped != nil {
                process.terminate()
                break
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        process.waitUntilExit()
        group.wait()
        if let stopped { throw stopped }
        return CommandResult(status: process.terminationStatus, stdout: outBox.data, stderr: errBox.data)
    }
}

/// A lock shared by every process on this Mac (the app and the CLI): a directory holding the owner's
/// pid. One whose pid is gone is taken over; a live one is never broken.
public struct PidLock {
    public let url: URL
    public init(_ url: URL) { self.url = url }

    public enum Failure: Error, Equatable { case busy(pid: Int32) }

    @discardableResult
    public func acquire(pid: Int32 = getpid()) throws -> PidLock {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        for _ in 0..<2 {
            if mkdir(url.path, 0o700) == 0 {
                try Data("\(pid)\n".utf8).write(to: url.appendingPathComponent("pid"))
                return self
            }
            guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let owner = Int32((try? String(contentsOf: url.appendingPathComponent("pid"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
            if owner > 0, owner != pid, Self.alive(owner) { throw Failure.busy(pid: owner) }
            if owner == pid { throw Failure.busy(pid: owner) }
            // No pid yet: a lock made in the last 5 s may be between its owner's mkdir and its pid
            // write, so it is not taken over.
            if owner <= 0, let made = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
               Date().timeIntervalSince(made) < 5 {
                throw Failure.busy(pid: 0)
            }
            // The owner is gone (or never wrote its pid): taken over.
            try? fm.removeItem(at: url)
        }
        throw Failure.busy(pid: 0)
    }

    public func release() { try? FileManager.default.removeItem(at: url) }

    /// The pid that holds it, when that process is still there.
    public func holder() -> Int32? {
        guard let text = try? String(contentsOf: url.appendingPathComponent("pid"), encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0, Self.alive(pid) else { return nil }
        return pid
    }

    static func alive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }
}

enum Files {
    /// Stage on the target volume, then rename over the target in one step.
    static func writeAtomically(_ data: Data, to url: URL, stagingIn directory: URL? = nil) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = (directory ?? url.deletingLastPathComponent()).appendingPathComponent(".\(url.lastPathComponent).\(getpid()).\(UUID().uuidString.prefix(8))")
        try data.write(to: temp, options: .withoutOverwriting)
        if rename(temp.path, url.path) != 0 {
            let code = errno
            try? fm.removeItem(at: temp)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// A rename that never replaces an existing file (RENAME_EXCL): EEXIST instead.
    static func renameExclusive(_ from: URL, _ to: URL) throws {
        if renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func makeTempDirectory(in parent: URL, prefix: String) throws -> URL {
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        var template = Array(parent.appendingPathComponent("\(prefix)XXXXXX").path.utf8CString)
        guard let made = template.withUnsafeMutableBufferPointer({ mkdtemp($0.baseAddress!) }) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return URL(fileURLWithPath: String(cString: made), isDirectory: true)
    }

    /// Regular files only (no links followed), sorted by name.
    static func regularFiles(in dir: URL, suffix: String) -> [URL] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        return names.sorted().filter { $0.hasSuffix(suffix) }.map { dir.appendingPathComponent($0) }.filter { url in
            var st = stat()
            return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
        }
    }
}
