import Darwin
import Foundation

/// The kernel's own records of one process, through libproc's fixed read-only calls. Nothing here enumerates other
/// processes or keeps, prints or returns any socket it reads: each answer is a count or a yes/no, bounded in
/// descriptors and time.
public enum ProcessRecord {
    /// What makes a pid one process: it is reused only by a process that started later.
    public struct Identity: Equatable, Sendable {
        public var pid: Int32
        public var ppid: UInt32
        public var uid: UInt32
        public var startSeconds: UInt64
        public var startMicros: UInt64
    }

    public static func identity(_ pid: Int32) -> Identity? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, Int32(bitPattern: info.pbi_pid) == pid else { return nil }
        return Identity(pid: pid, ppid: info.pbi_ppid, uid: info.pbi_uid,
                        startSeconds: info.pbi_start_tvsec, startMicros: info.pbi_start_tvusec)
    }

    /// The process's executable path as the kernel records it, symlinks resolved.
    public static func path(_ pid: Int32) -> String? {
        guard pid > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buf)).resolvingSymlinksInPath().path
    }

    /// How many of `pid`'s descriptors are ESTABLISHED TCP over IPv4 from 127.0.0.1:`localPort` to
    /// 127.0.0.1:`remotePort`. Nil when the kernel will not say (no permission, the process gone), when the process
    /// holds more than `maxDescriptors`, or past `deadline`: never a guess.
    public static func loopbackSockets(pid: Int32, localPort: UInt16, remotePort: UInt16,
                                       maxDescriptors: Int = SignInVerifierContract.maxDescriptors,
                                       deadline: Date) -> Int? {
        guard pid > 0, localPort != 0, remotePort != 0, maxDescriptors > 0 else { return nil }
        let entry = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return nil }
        // Room for the list as it was plus some growth; a list that fills it entirely may have been cut short.
        let capacity = min(Int(needed) / entry + 32, maxDescriptors + 1)
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
        let got = fds.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard got > 0 else { return nil }
        let count = Int(got) / entry
        guard count < capacity, count <= maxDescriptors else { return nil }
        let loopback = in_addr_t(0x7f00_0001).bigEndian
        var matches = 0
        for fd in fds.prefix(count) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            guard Date() < deadline else { return nil }
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            // A descriptor closed since the list was read is simply not a match.
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size else { continue }
            let s = info.psi
            guard s.soi_family == AF_INET, s.soi_type == SOCK_STREAM, s.soi_protocol == IPPROTO_TCP,
                  s.soi_kind == Int32(SOCKINFO_TCP) else { continue }
            let tcp = s.soi_proto.pri_tcp
            let inet = tcp.tcpsi_ini
            guard inet.insi_vflag & UInt8(INI_IPV4) != 0,
                  UInt16(bigEndian: UInt16(truncatingIfNeeded: inet.insi_lport)) == localPort,
                  UInt16(bigEndian: UInt16(truncatingIfNeeded: inet.insi_fport)) == remotePort,
                  inet.insi_laddr.ina_46.i46a_addr4.s_addr == loopback,
                  inet.insi_faddr.ina_46.i46a_addr4.s_addr == loopback else { continue }
            guard tcp.tcpsi_state == Int32(TSI_S_ESTABLISHED) else { return nil }   // the tuple, but not live: never
            matches += 1
        }
        return Date() < deadline ? matches : nil
    }
}

/// A running process's code checked against a requirement, its signing information's main executable `path`.
public enum RunningCode {
    public static func valid(pid: Int32, requirement: String, path: String) -> Bool {
        var code: SecCode?, req: SecRequirement?
        let attrs = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard pid > 0, SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req,
              SecCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), req) == errSecSuccess else { return false }
        var staticCode: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let main = (info as? [String: Any])?[kSecCodeInfoMainExecutable as String],
              CFGetTypeID(main as CFTypeRef) == CFURLGetTypeID() else { return false }
        let url = (main as! CFURL) as URL
        return url.resolvingSymlinksInPath().path == URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}

/// launchd's job as `launchctl print system/<label>` states it: only the lines the proof needs.
public struct LaunchdJob: Equatable, Sendable {
    public var path: String?
    public var program: String?
    public var domain: String?
    public var running = false
    public var pid: Int32?

    public static func parse(_ text: String, label: String) -> LaunchdJob? {
        guard text.hasPrefix("system/\(label) = {") else { return nil }
        var job = LaunchdJob()
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            guard raw.prefix(while: { $0 == "\t" }).count == 1 else { continue }
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("path = ") { job.path = String(line.dropFirst(7)) }
            else if line.hasPrefix("program = ") { job.program = String(line.dropFirst(10)) }
            else if line.hasPrefix("domain = ") { job.domain = String(line.dropFirst(9)) }
            else if line.hasPrefix("state = ") { job.running = line == "state = running" }
            else if line.hasPrefix("pid = ") { job.pid = Int32(line.dropFirst(6)) }
        }
        return job
    }

    /// Apple's system job from the system volume's plist, running Apple's program, with a live pid.
    public var trustedScreenSharingPID: Int32? {
        guard domain == "system", path == SignInVerifierContract.screenSharingPlist,
              program == SignInVerifierContract.screenSharingProgram, running, let pid, pid > 1 else { return nil }
        return pid
    }

    /// `/bin/launchctl print system/com.apple.screensharing`: a fixed tool and fixed arguments, an empty environment,
    /// at most 256 KiB in at most `seconds`. Nil past either, on a failure or a non-zero exit. Never logged.
    public static func readScreenSharing(seconds: Double) -> LaunchdJob? {
        guard seconds > 0 else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["print", "system/\(SignInVerifierContract.screenSharingLabel)"]
        p.environment = [:]
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: killer)
        var data = Data()
        let handle = out.fileHandleForReading
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
            if data.count > 256 << 10 { p.terminate(); break }
        }
        p.waitUntilExit()
        killer.cancel()
        guard data.count <= 256 << 10, p.terminationReason == .exit, p.terminationStatus == 0 else { return nil }
        return parse(String(decoding: data, as: UTF8.self), label: SignInVerifierContract.screenSharingLabel)
    }
}

/// The decision. Production uses `Policy.production`; the checks swap in a fixture port, paths, requirements and a
/// job source, never weaker steps: every step below runs in both.
public struct LoopbackVerifier: Sendable {
    public struct Policy: Sendable {
        public var serverPort: UInt16
        public var callerPath: String
        public var callerRequirement: String
        public var serverPath: String
        public var serverRequirement: String
        /// The server must be launchd's child running as root (production); the fixture's own process is neither.
        public var serverIsRootDaemon: Bool
        /// The server's pid, from launchd's job only (never from the caller), within `seconds`.
        public var serverPID: @Sendable (_ seconds: Double) -> Int32?

        public init(serverPort: UInt16, callerPath: String, callerRequirement: String, serverPath: String,
                    serverRequirement: String, serverIsRootDaemon: Bool, serverPID: @escaping @Sendable (Double) -> Int32?) {
            self.serverPort = serverPort; self.callerPath = callerPath; self.callerRequirement = callerRequirement
            self.serverPath = serverPath; self.serverRequirement = serverRequirement
            self.serverIsRootDaemon = serverIsRootDaemon; self.serverPID = serverPID
        }

        /// Apple's Screen Sharing and the genuine AppShare host signed by `callerRequirement` (SignInSigning).
        public static func production(callerRequirement: String) -> Policy {
            Policy(serverPort: SignInVerifierContract.screenSharingPort,
                   callerPath: SignInVerifierContract.hostExecutable, callerRequirement: callerRequirement,
                   serverPath: SignInVerifierContract.screenSharingProgram,
                   serverRequirement: SignInVerifierContract.screenSharingRequirement,
                   serverIsRootDaemon: true,
                   serverPID: { LaunchdJob.readScreenSharing(seconds: $0)?.trustedScreenSharingPID })
        }
    }

    public var policy: Policy
    public init(policy: Policy) { self.policy = policy }

    /// True only when, within `budget`: the caller (`callerPID`, read by the daemon from the live connection) is the
    /// genuine host by path and running signature; the server is launchd's live job, Apple's program by path and
    /// running signature; the caller holds exactly one ESTABLISHED tcp4 127.0.0.1:`localPort` → 127.0.0.1:server
    /// port; the server holds exactly its reverse; and neither pid changed process while this ran.
    public func verify(callerPID: Int32, localPort: UInt16, budget: TimeInterval = SignInVerifierContract.requestBudget) -> Bool {
        let deadline = Date().addingTimeInterval(budget)
        func left() -> Double { deadline.timeIntervalSinceNow }
        let p = policy
        guard budget > 0, localPort != 0, localPort != p.serverPort, callerPID > 1 else { return false }

        // The caller: this exact process, the genuine host's executable, its live code signed as required.
        guard let caller = ProcessRecord.identity(callerPID), ProcessRecord.path(callerPID) == canonical(p.callerPath),
              RunningCode.valid(pid: callerPID, requirement: p.callerRequirement, path: p.callerPath), left() > 0 else { return false }

        // The server: launchd's own job, Apple's program, its live code Apple's.
        guard let serverPID = p.serverPID(min(left(), 1.0)), serverPID > 1, serverPID != callerPID,
              let server = ProcessRecord.identity(serverPID), ProcessRecord.path(serverPID) == canonical(p.serverPath),
              !p.serverIsRootDaemon || (server.ppid == 1 && server.uid == 0),
              RunningCode.valid(pid: serverPID, requirement: p.serverRequirement, path: p.serverPath), left() > 0 else { return false }

        // The reciprocal tuple, from each side's own descriptors. A TCP 4-tuple names one connection in the kernel:
        // the caller's socket and the server's are the two ends of the same one.
        guard ProcessRecord.loopbackSockets(pid: callerPID, localPort: localPort, remotePort: p.serverPort, deadline: deadline) == 1,
              ProcessRecord.loopbackSockets(pid: serverPID, localPort: p.serverPort, remotePort: localPort, deadline: deadline) == 1
        else { return false }

        // Neither pid was reused while the descriptors were read.
        guard ProcessRecord.identity(callerPID) == caller, ProcessRecord.identity(serverPID) == server else { return false }
        return left() > 0
    }

    private func canonical(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
}
