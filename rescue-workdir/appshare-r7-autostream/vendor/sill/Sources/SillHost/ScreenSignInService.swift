import Foundation
import os
import Security
import StreamProtocol
import SystemConfiguration

/// AppShare's screen sign-in: the raw lock fence. SessionLock's gate confirms an unlock only after its settle; this is
/// told at once of every raw witness (loginwindow's and NSWorkspace's notes, the notify(3) state and the console's user
/// at each look), so a token, a channel and every kind 206 the server sends die the moment any raw witness stops
/// saying "this user's screen is locked", before the gate would. Thread-safe.
final class ScreenSignInFence: @unchecked Sendable {
    package static let shared = ScreenSignInFence()

    /// What the raw witnesses say about an unlock, apart from the lock itself (the sign-in handoff,
    /// ScreenSignInPolicy.Handoff): `own` only from a look that read the screen unlocked with this very user on the
    /// console; `pending` after loginwindow's unlock note until a look decides; `no` otherwise. A look that cannot read
    /// the screen or the console, or reads anyone else, is `no` (read loss is never an unlock).
    enum Unlock: Equatable, Sendable { case no, pending, own }

    struct Snapshot: Equatable, Sendable {
        var epoch: UInt64
        /// The last raw look read this user's own screen locked on the console, and no note has said otherwise since.
        var rawLocked: Bool
        var unlock: Unlock = .no
    }

    /// One coordinator's publication. The fence captures it once and uses only that copy for the write,
    /// the record, and the delivery. The closure holds its own ledger lock around `write`.
    struct Registration: @unchecked Sendable {
        var publish: @Sendable (_ write: @escaping @Sendable () -> Snapshot?) -> Void
    }

    private let state = OSAllocatedUnfairLock(initialState: Snapshot(epoch: 0, rawLocked: false))
    private let registrations = NSLock()
    private var registration: Registration?
    private var fallback: (@Sendable (Snapshot) -> Void)?

    /// Called with the snapshot just written when no registration was installed for this publication.
    var onChange: (@Sendable (Snapshot) -> Void)? {
        get { registrations.withLock { fallback } }
        set { registrations.withLock { fallback = newValue } }
    }

    var snapshot: Snapshot { state.withLock { $0 } }

    /// Replaces the registration as one value. A publication that already captured the previous one keeps it.
    func install(_ next: Registration?) {
        registrations.lock()
        registration = next
        registrations.unlock()
    }

    private func capturedDelivery() -> (Registration?, (@Sendable (Snapshot) -> Void)?) {
        registrations.withLock { (registration, fallback) }
    }

    /// Writes the snapshot. A registration captured for this publication records and delivers it.
    /// The registration lock is not held across that call. The fence lock is taken inside the registration.
    private func publish(_ mutate: @escaping @Sendable (inout Snapshot) -> Snapshot?) {
        let (registration, fallback) = capturedDelivery()
        if let registration {
            registration.publish {
                self.state.withLock { s in mutate(&s) }
            }
            return
        }
        if let published = state.withLock({ s in mutate(&s) }) {
            fallback?(published)
        }
    }

    /// A note SessionLock heard: a lock starts a new epoch; an unlock or any console change ends the raw lock too. An
    /// unlock note is only `pending` (a look must verify it); once a look verified this user's unlock, loginwindow's
    /// own note of that same unlock changes nothing. Every other note ends a verified unlock.
    func note(_ n: LockPolicy.Note) {
        publish { s in
            if n == .screenUnlocked, s.unlock == .own, !s.rawLocked { return nil }
            s.epoch &+= 1
            if n != .screenLocked { s.rawLocked = false }
            s.unlock = n == .screenUnlocked ? .pending : .no
            return s
        }
    }

    /// One look at the witnesses (SessionLock.look): locked only with the screen's state locked and this user on the
    /// console. Falling from locked starts a new epoch; a fresh locked reading can make new offers eligible. `own`
    /// only with the screen's state unlocked and this user on the console; a locked look keeps a `pending` unlock
    /// pending (a look read just before the note; the handoff's own deadline bounds it), anything else ends it.
    func look(screen: LockPolicy.Screen, console: LockPolicy.Console) {
        let locked = screen == .locked && console == .thisUser
        let own = screen == .unlocked && console == .thisUser
        publish { s in
            let unlock: Unlock = own ? .own : (locked && s.unlock == .pending ? .pending : .no)
            guard s.rawLocked != locked || s.unlock != unlock else { return nil }
            if s.rawLocked, !locked { s.epoch &+= 1 }
            s.rawLocked = locked
            s.unlock = unlock
            return s
        }
    }

    /// TEST ONLY and the checks: set a state.
    func set(_ s: Snapshot) { state.withLock { $0 = s } }
}

/// AppShare's screen sign-in: proof that 127.0.0.1:5900 is Apple's own Screen Sharing, made before connecting and
/// again after Screen Sharing answered. Never turns anything on or changes a setting: it reads launchd's job, the
/// code signature and whether the port is held. Anything it cannot prove is `unavailable`.
///
/// - Before connecting (`before`): launchd's system job `com.apple.screensharing` from the system volume's plist, its
///   program Apple's screensharingd, its `vnc-server` Listener holding sockets (launchd, as root, holds *:5900, and XNU
///   refuses a bind of that port to any other non-root user); the program's signature on disk satisfies `requirement`;
///   and a bind of 127.0.0.1:5900 from here is refused (someone holds the port).
/// - After Screen Sharing's version arrived (`after`): the same job now running with a pid; the kernel's own table
///   (`/usr/sbin/netstat -anv -p tcp`, no environment, bounded in size and time, never logged) shows exactly one
///   ESTABLISHED tcp4 socket 127.0.0.1.5900 ↔ 127.0.0.1.<this connection's own port>, owned by `screensharingd:<that
///   pid>`, and every listener on port 5900 is `launchd:1` or that same `screensharingd:<pid>` (it inherits launchd's
///   sockets); and that running process's code (SecCode by pid) is valid against `requirement`, its signing
///   information's main executable the program's path. Anything else, or a table it cannot read, is `unavailable`.
enum ScreenSignInService {
    static let label = "com.apple.screensharing"
    static let plist = "/System/Library/LaunchDaemons/com.apple.screensharing.plist"
    static let program = "/System/Library/CoreServices/RemoteManagement/screensharingd.bundle/Contents/MacOS/screensharingd"
    static let requirement = "identifier \"com.apple.screensharing.daemon\" and anchor apple"
    static let host = "127.0.0.1"
    static let port: UInt16 = 5900

    struct Job: Equatable {
        var path: String?
        var program: String?
        var domain: String?
        var running = false
        var pid: Int32?
        /// The Listener socket set names `vnc-server` and lists at least one descriptor launchd holds.
        var listenerHeld = false
    }

    /// `launchctl print system/com.apple.screensharing`'s words, read leniently: only the lines this needs.
    static func parse(_ text: String) -> Job? {
        guard text.hasPrefix("system/\(label) = {") else { return nil }
        var job = Job()
        var inSockets = false, inListener = false, inFds = false, vnc = false, fds = 0
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let depth = raw.prefix(while: { $0 == "\t" }).count
            if depth == 1 {
                if line.hasPrefix("path = ") { job.path = String(line.dropFirst(7)) }
                else if line.hasPrefix("program = ") { job.program = String(line.dropFirst(10)) }
                else if line.hasPrefix("domain = ") { job.domain = String(line.dropFirst(9)) }
                else if line.hasPrefix("state = ") { job.running = line == "state = running" }
                else if line.hasPrefix("pid = ") { job.pid = Int32(line.dropFirst(6)) }
                inSockets = line == "sockets = {"
                inListener = false; inFds = false
                continue
            }
            guard inSockets else { continue }
            if depth == 2 { inListener = line == "\"Listener\" = {"; inFds = false; continue }
            guard inListener else { continue }
            if depth == 3 {
                if line == "service name = vnc-server" { vnc = true }
                inFds = line == "sockets = {"
                continue
            }
            if depth == 4, inFds, let first = line.split(separator: " ").first, Int(first) != nil { fds += 1 }
        }
        job.listenerHeld = vnc && fds > 0
        return job
    }

    /// The job may serve a sign-in: system domain, the system volume's plist, Apple's program, the listener held.
    static func trusted(_ job: Job) -> Bool {
        job.domain == "system" && job.path == plist && job.program == program && job.listenerHeld
    }

    static func runningTrusted(_ job: Job) -> Bool { trusted(job) && job.running && (job.pid ?? 0) > 1 }

    // MARK: IO

    // MARK: The kernel's socket table

    /// The owner of the one ESTABLISHED tcp4 socket 127.0.0.1.5900 whose peer is 127.0.0.1.`localPort` (this
    /// connection, seen from Screen Sharing's side), as `netstat -anv -p tcp` prints it, and only if every listener on
    /// port 5900 is launchd (pid 1) or the job's own process (`jobPid`, which inherits launchd's listeners). The columns are found by the header (`process:pid` after the two two-word
    /// address headings); a row that does not split into them is not a match.
    struct Owner: Equatable { var name: String; var pid: Int32 }
    static func peer(_ table: String, localPort: UInt16, jobPid: Int32) -> Owner? {
        let lines = table.split(separator: "\n")
        guard let headerAt = lines.firstIndex(where: { $0.hasPrefix("Proto ") }) else { return nil }
        let header = lines[headerAt].split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard header.count > 7, Array(header[0..<8]) == ["Proto", "Recv-Q", "Send-Q", "Local", "Address", "Foreign", "Address", "(state)"],
              let processHeading = header.firstIndex(of: "process:pid") else { return nil }
        let column = processHeading - 2          // "Local Address" and "Foreign Address" are one column each in a row
        let ours = "127.0.0.1.\(localPort)"
        var found: [Owner] = []
        for line in lines[(headerAt + 1)...] {
            let f = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard f.count > column, f[0].hasPrefix("tcp") else { continue }
            let local = f[3], foreign = f[4], state = f[5]
            let onPort = local.hasSuffix(".5900")
            if onPort, state == "LISTEN" {
                // Another listener on the port: never.
                guard f[column] == "launchd:1" || (jobPid > 1 && f[column] == "screensharingd:\(jobPid)") else { return nil }
                continue
            }
            guard f[0] == "tcp4", local == "127.0.0.1.5900", foreign == ours else { continue }
            guard state == "ESTABLISHED" else { return nil }
            let owner = f[column].split(separator: ":")
            guard owner.count == 2, let pid = Int32(owner[1]), pid > 1 else { return nil }
            found.append(Owner(name: String(owner[0]), pid: pid))
        }
        return found.count == 1 ? found[0] : nil
    }

    // MARK: IO

    /// The short account name for this process's own console UID. Account lookup may block.
    static func consoleAccountName() -> String? {
        let uid = getuid()
        guard uid != 0, ownsConsole(uid) else { return nil }
        var entry = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16_384)
        let name = buffer.withUnsafeMutableBufferPointer { bytes -> String? in
            guard getpwuid_r(uid, &entry, bytes.baseAddress, bytes.count, &result) == 0,
                  result != nil, entry.pw_uid == uid, let shortName = entry.pw_name else { return nil }
            return String(validatingCString: shortName)
        }
        guard let name, !name.isEmpty, ownsConsole(uid) else { return nil }
        return name
    }

    private static func ownsConsole(_ uid: uid_t) -> Bool {
        var consoleUID: uid_t = 0
        let name = SCDynamicStoreCopyConsoleUser(nil, &consoleUID, nil) as String?
        return LockPolicy.console(name: name, uid: consoleUID, ownUID: uid, readable: true) == .thisUser
    }

    /// A system tool's output: no environment, standard input and error closed, at most `cap` bytes, `deadline`
    /// seconds; nil past either, on a failure or a non-zero exit. Blocking; call off the main actor. Never logged.
    static func output(of path: String, _ arguments: [String], cap: Int = 4 << 20, deadline: Double = 3) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.environment = [:]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + deadline, execute: killer)
        var data = Data()
        let handle = out.fileHandleForReading
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
            if data.count > cap { p.terminate(); killer.cancel(); return nil }
        }
        p.waitUntilExit()
        killer.cancel()
        guard p.terminationReason == .exit, p.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// launchd's job now. Blocking; call off the main actor.
    static func readJob() -> Job? {
        output(of: "/bin/launchctl", ["print", "system/\(label)"], cap: 256 << 10).flatMap(parse)
    }

    static func staticSignatureValid(_ path: String) -> Bool {
        var code: SecStaticCode?, req: SecRequirement?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), req) == errSecSuccess
    }

    static func runningSignatureValid(pid: Int32, path: String) -> Bool {
        var code: SecCode?, req: SecRequirement?, url: CFURL?
        let attrs = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req,
              SecCodeCheckValidity(code, [], req) == errSecSuccess else { return false }
        // SecCodeCopyPath names the bundle; the signing information names the main executable the job runs.
        var staticCode: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let main = (info as? [String: Any])?[kSecCodeInfoMainExecutable as String] else { return false }
        guard CFGetTypeID(main as CFTypeRef) == CFURLGetTypeID() else { return false }
        url = (main as! CFURL)
        guard let url else { return false }
        return (url as URL).resolvingSymlinksInPath().path == URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    /// Someone holds 127.0.0.1:5900: a bind from here is refused with EADDRINUSE. A bind that succeeds is closed at
    /// once (never listened on) and means nobody serves the port.
    static func portHeld() -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr(host)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return r != 0 && errno == EADDRINUSE
    }

    /// Before connecting. Blocking; call off the main actor.
    static func before() -> Bool {
        guard let job = readJob(), trusted(job), staticSignatureValid(program) else {
            print("Screen sign-in: Apple's Screen Sharing service or its signing identity is unavailable.")
            return false
        }
        return portHeld()
    }

    /// After Screen Sharing's version arrived on the connection from 127.0.0.1:`localPort`. Blocking; call off the
    /// main actor.
    static func after(localPort: UInt16) -> Bool {
        guard localPort != 0, let job = readJob(), runningTrusted(job), let pid = job.pid else {
            print("Screen sign-in: the running Screen Sharing service could not be identified.")
            return false
        }
        guard let table = output(of: "/usr/sbin/netstat", ["-anv", "-p", "tcp"]), !table.isEmpty else {
            print("Screen sign-in: macOS did not provide socket ownership information.")
            return false
        }
        guard let owner = peer(table, localPort: localPort, jobPid: pid),
              owner.name == "screensharingd", owner.pid == pid else {
            print("Screen sign-in: the connection could not be matched to Apple's Screen Sharing process.")
            return false
        }
        return runningSignatureValid(pid: pid, path: program)
    }
}
