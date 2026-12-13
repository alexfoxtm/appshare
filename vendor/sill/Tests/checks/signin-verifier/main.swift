// The sign-in verifier (Sources/SignInVerifierCore), unprivileged: real loopback TCP between this check and a child
// copy of itself standing in for the server on an ephemeral port (never 5900, never Screen Sharing, never launchd, no
// XPC, no SMAppService). Every step of the production proof runs; only the port, paths, requirements and the job's pid
// source are the fixture's.
import Darwin
import Foundation

// MARK: The fixture server (a child copy of this binary)

func loopbackAddress(_ port: UInt16) -> sockaddr_in {
    var a = sockaddr_in()
    a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    a.sin_family = sa_family_t(AF_INET)
    a.sin_port = port.bigEndian
    a.sin_addr.s_addr = in_addr_t(0x7f00_0001).bigEndian
    return a
}
func localPort(_ fd: Int32) -> UInt16 {
    var a = sockaddr_in(), len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
    return UInt16(bigEndian: a.sin_port)
}
func listenLoopback() -> Int32 {
    let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
    var a = loopbackAddress(0)
    precondition(withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0 && listen(fd, 4) == 0)
    return fd
}
func connectLoopback(_ port: UInt16) -> Int32 {
    let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
    var a = loopbackAddress(port)
    precondition(withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0)
    return fd
}

if CommandLine.arguments.dropFirst().first == "--fixture-server" {
    let l = listenLoopback()
    print(localPort(l)); fflush(stdout)
    let c = accept(l, nil, nil)
    print(c >= 0 ? "accepted" : "failed"); fflush(stdout)
    var b: UInt8 = 0
    while read(0, &b, 1) > 0 {}   // until the check closes our standard input
    exit(0)
}

// MARK: Harness

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL (line \(line)): \(what)") }
}

let me = getpid()
let myPath = ProcessRecord.path(me)!
/// swiftc's linker signature names the code after its output file (`check`, or a mutant's): read it from our own code.
let myRequirement: String = {
    var me: SecCode?, staticCode: SecStaticCode?, info: CFDictionary?
    precondition(SecCodeCopySelf([], &me) == errSecSuccess && SecCodeCopyStaticCode(me!, [], &staticCode) == errSecSuccess
                 && SecCodeCopySigningInformation(staticCode!, [], &info) == errSecSuccess)
    let id = (info as! [String: Any])[kSecCodeInfoIdentifier as String] as! String
    return "identifier \"\(id)\""
}()

/// A child fixture server and this check's connection to it.
struct Fixture {
    let process: Process, input: Pipe, port: UInt16, client: Int32, clientPort: UInt16
    var pid: Int32 { process.processIdentifier }
    static func start() -> Fixture {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: myPath)
        p.arguments = ["--fixture-server"]
        p.environment = [:]
        let out = Pipe(), input = Pipe()
        p.standardOutput = out
        p.standardInput = input
        try! p.run()
        func nextLine() -> String {
            var line = Data()
            while true {
                let b = out.fileHandleForReading.readData(ofLength: 1)
                if b.isEmpty || b == Data([10]) { return String(decoding: line, as: UTF8.self) }
                line.append(b)
            }
        }
        let port = UInt16(nextLine())!
        let client = connectLoopback(port)
        precondition(nextLine() == "accepted", "the fixture server accepted")
        return Fixture(process: p, input: input, port: port, client: client, clientPort: localPort(client))
    }
    func stop() { close(client); try? input.fileHandleForWriting.close(); process.waitUntilExit() }
}
let fixture = Fixture.start(), other = Fixture.start()
let serverPort = fixture.port, client = fixture.client, clientPort = fixture.clientPort, serverPID = fixture.pid

// A bystander: a live Apple process that holds none of these sockets.
let bystander = Process()
bystander.executableURL = URL(fileURLWithPath: "/bin/sleep")
bystander.arguments = ["30"]
bystander.environment = [:]
try! bystander.run()
let bystanderPID = bystander.processIdentifier

func policy(serverPort port: UInt16 = serverPort, callerPath: String = myPath, callerRequirement: String = myRequirement,
            serverPath: String = myPath, serverRequirement: String = myRequirement, rootDaemon: Bool = false,
            serverPID pid: Int32? = serverPID) -> LoopbackVerifier.Policy {
    .init(serverPort: port, callerPath: callerPath, callerRequirement: callerRequirement, serverPath: serverPath,
          serverRequirement: serverRequirement, serverIsRootDaemon: rootDaemon, serverPID: { _ in pid })
}
func verify(_ p: LoopbackVerifier.Policy = policy(), caller: Int32 = me, port: UInt16 = clientPort, budget: Double = 2) -> Bool {
    LoopbackVerifier(policy: p).verify(callerPID: caller, localPort: port, budget: budget)
}

// MARK: The kernel's records

let soon = Date().addingTimeInterval(2)
check(ProcessRecord.loopbackSockets(pid: me, localPort: clientPort, remotePort: serverPort, deadline: soon) == 1, "caller's end seen")
check(ProcessRecord.loopbackSockets(pid: serverPID, localPort: serverPort, remotePort: clientPort, deadline: soon) == 1, "server's end seen")
check(ProcessRecord.loopbackSockets(pid: me, localPort: serverPort, remotePort: clientPort, deadline: soon) == 0, "caller does not hold the server's end")
check(ProcessRecord.loopbackSockets(pid: me, localPort: clientPort, remotePort: serverPort &+ 1, deadline: soon) == 0, "wrong remote port")
check(ProcessRecord.loopbackSockets(pid: serverPID, localPort: serverPort &+ 1, remotePort: clientPort, deadline: soon) == 0, "wrong local port")
check(ProcessRecord.loopbackSockets(pid: serverPID, localPort: other.port, remotePort: other.clientPort, deadline: soon) == 0,
      "one server does not hold another's end")
check(ProcessRecord.loopbackSockets(pid: bystanderPID, localPort: clientPort, remotePort: serverPort, deadline: soon) == 0, "bystander holds nothing")
check(ProcessRecord.loopbackSockets(pid: me, localPort: clientPort, remotePort: serverPort, deadline: Date()) == nil, "past the deadline: no answer")
check(ProcessRecord.loopbackSockets(pid: me, localPort: clientPort, remotePort: serverPort, maxDescriptors: 2, deadline: soon) == nil,
      "more descriptors than the cap: no answer")
check(ProcessRecord.loopbackSockets(pid: 1, localPort: clientPort, remotePort: serverPort, deadline: soon) == nil, "launchd's records refused unprivileged")
check(ProcessRecord.loopbackSockets(pid: me, localPort: 0, remotePort: serverPort, deadline: soon) == nil, "port 0")
check(ProcessRecord.identity(me) != ProcessRecord.identity(serverPID) && ProcessRecord.identity(me) == ProcessRecord.identity(me), "identities")
check(ProcessRecord.identity(serverPID)?.ppid == UInt32(me), "the server is our child")
check(RunningCode.valid(pid: serverPID, requirement: myRequirement, path: myPath), "running code by pid")
check(!RunningCode.valid(pid: serverPID, requirement: "identifier \"dev.appshare.mac\"", path: myPath), "wrong requirement")
check(!RunningCode.valid(pid: serverPID, requirement: myRequirement, path: "/bin/sleep"), "wrong main executable")
check(RunningCode.valid(pid: bystanderPID, requirement: "identifier \"com.apple.sleep\" and anchor apple", path: "/bin/sleep"), "Apple's sleep")

// MARK: The decision

check(verify(), "the exact reciprocal tuple proves")
check(!verify(port: clientPort &+ 1), "wrong source port")
check(!verify(port: serverPort), "the server's port as the source")
check(!verify(port: 0), "port 0")
check(!verify(policy(serverPort: serverPort &+ 1)), "wrong server port")
check(!verify(caller: serverPID), "the server as the caller")
check(!verify(caller: bystanderPID), "a caller that is not the host's executable")
check(!verify(policy(callerPath: "/bin/sleep", callerRequirement: "identifier \"com.apple.sleep\" and anchor apple"), caller: bystanderPID),
      "a genuine signed caller that does not own the source socket")
check(!verify(caller: 1) && !verify(caller: 0) && !verify(caller: -1), "pid 1, 0, -1")
check(!verify(policy(callerRequirement: "identifier \"dev.appshare.mac\"")), "a caller signed otherwise")
check(!verify(policy(callerPath: "/Applications/AppShare.app/Contents/MacOS/AppShare")), "a caller at another path")
check(!verify(policy(serverRequirement: SignInVerifierContract.screenSharingRequirement)), "a server not signed by Apple")
check(!verify(policy(serverPath: SignInVerifierContract.screenSharingProgram)), "a server at another path")
check(!verify(policy(rootDaemon: true)), "a server that is not launchd's root child")
check(!verify(policy(serverPID: nil)), "no live job")
check(!verify(policy(serverPID: bystanderPID)), "the job's pid another process")
check(!verify(policy(serverPID: me)), "the job's pid the caller")
check(!verify(budget: 0) && !verify(budget: -1), "no time")
// The caller really holds a connection to the server port, but the job's process is not its far end.
check(verify(policy(serverPort: other.port, serverPID: other.pid), port: other.clientPort), "the other fixture proves on its own")
check(!verify(policy(serverPort: other.port, serverPID: serverPID), port: other.clientPort), "the job's process is not the far end")
// One process holding both ends is never caller and server at once.
let selfListener = listenLoopback()
let selfClient = connectLoopback(localPort(selfListener))
let selfServer = accept(selfListener, nil, nil)
check(ProcessRecord.loopbackSockets(pid: me, localPort: localPort(selfListener), remotePort: localPort(selfClient), deadline: soon) == 1
      && ProcessRecord.loopbackSockets(pid: me, localPort: localPort(selfClient), remotePort: localPort(selfListener), deadline: soon) == 1,
      "this process holds both ends")
check(!verify(policy(serverPort: localPort(selfListener), serverPID: me), port: localPort(selfClient)), "the caller as its own server")
close(selfServer); close(selfClient); close(selfListener)

// Exactly one: a second descriptor on the same socket is not one connection's end.
let duplicate = dup(client)
check(!verify(), "a duplicated source socket")
close(duplicate)
check(verify(), "proves again once the duplicate is closed")

// MARK: launchd's job

let jobText = """
system/com.apple.screensharing = {
\tactive count = 2
\tpath = /System/Library/LaunchDaemons/com.apple.screensharing.plist
\ttype = LaunchDaemon
\tstate = running

\tprogram = /System/Library/CoreServices/RemoteManagement/screensharingd.bundle/Contents/MacOS/screensharingd
\tdomain = system
\tpid = 4242
\tsockets = {
\t\t"Listener" = {
\t\t\tpid = 9
\t\t}
\t}
}
"""
check(LaunchdJob.parse(jobText, label: "com.apple.screensharing")?.trustedScreenSharingPID == 4242, "the trusted job's pid")
check(LaunchdJob.parse(jobText, label: "com.apple.other") == nil, "another label")
check(LaunchdJob.parse(jobText.replacingOccurrences(of: "domain = system", with: "domain = gui/501"),
                       label: "com.apple.screensharing")?.trustedScreenSharingPID == nil, "not the system domain")
check(LaunchdJob.parse(jobText.replacingOccurrences(of: "state = running", with: "state = not running"),
                       label: "com.apple.screensharing")?.trustedScreenSharingPID == nil, "not running")
check(LaunchdJob.parse(jobText.replacingOccurrences(of: "/System/Library/LaunchDaemons/", with: "/Library/LaunchDaemons/"),
                       label: "com.apple.screensharing")?.trustedScreenSharingPID == nil, "a plist off the system volume")
check(LaunchdJob.parse(jobText.replacingOccurrences(of: "MacOS/screensharingd", with: "MacOS/other"),
                       label: "com.apple.screensharing")?.trustedScreenSharingPID == nil, "another program")
check(LaunchdJob.parse(jobText.replacingOccurrences(of: "\tpid = 4242", with: "\tpid = 1"),
                       label: "com.apple.screensharing")?.trustedScreenSharingPID == nil, "pid 1")
check(LaunchdJob.parse(jobText.replacingOccurrences(of: "\tpid = 4242\n", with: ""),
                       label: "com.apple.screensharing")?.trustedScreenSharingPID == nil, "no pid; a nested pid is not the job's")

// MARK: Signing requirements and the contract

let signer = SignInSigning.Signer(team: "5H4D7574Z4", leafSHA1: "80F731EE19E02914C4634D57E8F7B1ADDDD63FD2")
check(SignInSigning.requirement(identifier: "dev.appshare.mac", signer: signer) ==
      "anchor apple generic and identifier \"dev.appshare.mac\" and certificate 1[field.1.2.840.113635.100.6.2.1] exists"
      + " and certificate leaf[subject.OU] = \"5H4D7574Z4\" and certificate leaf = H\"80F731EE19E02914C4634D57E8F7B1ADDDD63FD2\"",
      "the host requirement")
var req: SecRequirement?
check(SecRequirementCreateWithString(SignInSigning.requirement(identifier: "dev.appshare.mac.signin-verifier", signer: signer)! as CFString,
                                     [], &req) == errSecSuccess, "the requirement compiles")
check(SignInSigning.requirement(identifier: "dev.appshare.mac\" or anchor apple", signer: signer) == nil, "an identifier that injects")
check(SignInSigning.requirement(identifier: "", signer: signer) == nil, "empty identifier")
check(SignInSigning.requirement(identifier: "x", signer: .init(team: "5h4d7574z4", leafSHA1: signer.leafSHA1)) == nil, "lower-case team")
check(SignInSigning.requirement(identifier: "x", signer: .init(team: "\" or 1", leafSHA1: signer.leafSHA1)) == nil, "a team that injects")
check(SignInSigning.requirement(identifier: "x", signer: .init(team: signer.team, leafSHA1: "80F7")) == nil, "short pin")
check(SignInSigning.requirement(identifier: "x", signer: .init(team: signer.team, leafSHA1: String(repeating: "g", count: 40))) == nil, "non-hex pin")
check(SignInSigning.ownSigner() == nil, "ad-hoc code has no signer: fails closed")
check(SignInSigning.fingerprint(Data("abc".utf8)) == "A9993E364706816ABA3E25717850C26C9CD0D89D", "fingerprint: upper-case SHA-1 hex")

check(SignInVerifierContract.machService == "dev.appshare.mac.signin-verifier"
      && SignInVerifierContract.plistName == "dev.appshare.mac.signin-verifier.plist"
      && SignInVerifierContract.bundleProgram == "Contents/Library/HelperTools/dev.appshare.mac.signin-verifier"
      && SignInVerifierContract.hostIdentifier == "dev.appshare.mac"
      && SignInVerifierContract.hostExecutable == "/Applications/AppShare.app/Contents/MacOS/AppShare"
      && SignInVerifierContract.helperExecutable == "/Applications/AppShare.app/Contents/Library/HelperTools/dev.appshare.mac.signin-verifier"
      && SignInVerifierContract.screenSharingPort == 5900, "the contract's names are frozen")
check(NSStringFromSelector(#selector(SignInVerifying.verifyLoopback(localPort:reply:))) == "verifyLoopbackWithLocalPort:reply:", "the XPC selector")

// The launchd plist the app embeds: exactly these keys, on demand, nothing inherited.
let plistURL = URL(fileURLWithPath: "Packaging/dev.appshare.mac.signin-verifier.plist")
if let data = try? Data(contentsOf: plistURL),
   let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
    check(Set(plist.keys) == ["Label", "BundleProgram", "AssociatedBundleIdentifiers", "MachServices", "ProcessType"], "plist keys")
    check(plist["Label"] as? String == SignInVerifierContract.machService, "plist label")
    check(plist["BundleProgram"] as? String == SignInVerifierContract.bundleProgram, "plist BundleProgram")
    check(plist["AssociatedBundleIdentifiers"] as? [String] == [SignInVerifierContract.hostIdentifier], "plist associated bundle")
    check((plist["MachServices"] as? [String: Bool]) == [SignInVerifierContract.machService: true], "plist Mach service")
} else {
    check(false, "the launchd plist reads")
}

// MARK: Done

fixture.stop()
other.stop()
bystander.terminate()
bystander.waitUntilExit()
check(ProcessRecord.loopbackSockets(pid: me, localPort: clientPort, remotePort: serverPort, deadline: Date().addingTimeInterval(1)) == 0,
      "closed: nothing left")
if failures == 0 { print("signin-verifier: all checks passed") } else { print("signin-verifier: \(failures) failed"); exit(1) }
