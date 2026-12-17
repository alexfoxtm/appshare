import Foundation
import IPadRefresh

// appshare-ipad-refresh: the iPad refresh's CLI, built from the repository and never bundled into
// AppShare.app (no URL scheme either). It shares the engine, the ios-developer folder's state files
// and the locks with AppShare.app's Settings › iOS Installation, so its evidence is the app's own path.
//
//   appshare-ipad-refresh status [--scan]                       read only: the page model as JSON
//   appshare-ipad-refresh configure [--device UDID] [--on|--off] [--auto on|off]
//   appshare-ipad-refresh refresh-now [--device UDID]           exactly one attempt; its result as JSON
//   appshare-ipad-refresh verify FILE.ipa                       the stored build's inventory (stage script)
//   appshare-ipad-refresh sign-copy DIR                         the stored build signed for the configured device
//                                                               into DIR as an install signs it; never installed
//   appshare-ipad-refresh stub-project DIR                      writes the provisioning stub project
//
// --state-dir DIR or APPSHARE_IPAD_STATE_DIR: another ios-developer folder (tests). --log-file FILE:
// where [ipad-refresh] lines also go; by default ~/Library/Logs/AppShare/AppShare.log with the real
// folder, and none with another.

let usage = """
usage: appshare-ipad-refresh [--state-dir DIR] [--log-file FILE] COMMAND
  status [--scan]
  configure [--device UDID] [--name NAME] [--type iPad|iPhone] [--on|--off] [--auto on|off]
  add --device UDID [--name NAME] [--type iPad|iPhone]
  remove --device UDID
  refresh-now [--device UDID | --all]
  verify FILE.ipa
  sign-copy [--device UDID] DIR
  stub-project [--share-extension] DIR
"""

func fail(_ text: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(code)
}

var args = Array(CommandLine.arguments.dropFirst())
var stateDir = ProcessInfo.processInfo.environment["APPSHARE_IPAD_STATE_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
var logFile: URL?
var logFileGiven = false
while let first = args.first, first.hasPrefix("--") {
    args.removeFirst()
    switch first {
    case "--state-dir":
        guard let v = args.first else { fail(usage) }
        stateDir = URL(fileURLWithPath: (v as NSString).expandingTildeInPath, isDirectory: true)
        args.removeFirst()
    case "--log-file":
        guard let v = args.first else { fail(usage) }
        logFile = v.isEmpty ? nil : URL(fileURLWithPath: (v as NSString).expandingTildeInPath)
        logFileGiven = true
        args.removeFirst()
    default: fail(usage)
    }
}
if !logFileGiven && stateDir == nil {
    logFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/AppShare/AppShare.log")
}
guard let command = args.first else { fail(usage) }
args.removeFirst()

let stamp: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS "
    return f
}()
func log(_ line: String) {
    let text = stamp.string(from: Date()) + "[cli] " + line + "\n"
    FileHandle.standardError.write(Data(text.utf8))
    guard let logFile, let handle = try? FileHandle(forWritingTo: logFile) else { return }
    defer { try? handle.close() }
    _ = try? handle.seekToEnd()
    try? handle.write(contentsOf: Data(text.utf8))
}

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

// A stop (Ctrl-C, kill) terminates the running command and unwinds through the restores.
let cancellation = Cancellation()
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM, SIGHUP] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
    source.setEventHandler { cancellation.cancel() }
    source.resume()
    signalSources.append(source)
}

let engine = RefreshEngine(.live(stateDir: stateDir, cancellation: cancellation, log: log))
let encoder: JSONEncoder = {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    e.dateEncodingStrategy = .custom { date, enc in
        var c = enc.singleValueContainer()
        try c.encode(IPadRefreshTime.iso(date))
    }
    return e
}()

switch command {
case "status":
    var listed: [PairedDevice]?
    if args.contains("--scan") {
        listed = try? DeviceControl(runner: ProcessRunner(), scratch: FileManager.default.temporaryDirectory, log: log).list()
    }
    var inventory: [String: RefreshEngine.Inventory] = [:]
    let managed = engine.env.store.settings()
    for device in listed ?? [] {
        if let member = managed.member(device.udid) { inventory[device.udid] = engine.probe(device, member: member) }
    }
    print(engine.page(devices: listed, inventory: inventory, scannedAt: listed.map { _ in Date() }).json())

case "configure", "add":
    if command == "add" && option("--device") == nil { fail(usage) }
    var on: Bool?
    if args.contains("--on") { on = true }
    if args.contains("--off") { on = false }
    if args.contains("--on") && args.contains("--off") { fail(usage) }
    var auto: Bool?
    if let v = option("--auto") {
        guard v == "on" || v == "off" else { fail(usage) }
        auto = v == "on"
    }
    // The page writes the name and type its scan showed; without --name, one read-only list does the same.
    var name = option("--name"), type = option("--type")
    if let udid = option("--device")?.uppercased(), name == nil || type == nil,
       let found = (try? DeviceControl(runner: ProcessRunner(), scratch: FileManager.default.temporaryDirectory, log: log).list())?.first(where: { $0.udid == udid }) {
        name = name ?? found.name
        type = type ?? found.type
    }
    do {
        try engine.configure(device: option("--device"), name: name, type: type, on: on, auto: auto)
    } catch {
        fail("\(error)", code: 1)
    }
    if engine.env.store.settings().auto, let armed = engine.arming().arming { log(RefreshScheduler.armedLine(armed)) }
    print(engine.page().json())

case "remove":
    guard args.count == 2, let udid = option("--device"), DeviceList.isUDID(udid) else { fail(usage) }
    guard let member = engine.env.store.settings().removalTarget(udid) else { fail("Device is not managed.", code: 1) }
    do { try engine.remove(member) } catch { fail("\(error)", code: 1) }
    print(engine.page().json())

case "refresh-now":
    if args == ["--all"] {
        let batch = engine.refreshAll()
        print(String(decoding: (try? encoder.encode(batch)) ?? Data(), as: UTF8.self))
        exit(batch.ok ? 0 : 1)
    }
    guard args.isEmpty || (args.count == 2 && args[0] == "--device" && DeviceList.isUDID(args[1])) else { fail(usage) }
    if args.isEmpty && engine.env.store.settings().devices.count > 1 { fail("Specify --device UDID or --all") }
    let result = engine.refreshNow(device: option("--device"))
    print(String(decoding: (try? encoder.encode(result)) ?? Data(), as: UTF8.self))
    exit(result.ok ? 0 : 1)

case "verify":
    guard args.count == 1, let file = args.first else { fail(usage) }
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("appshare-ipad-verify-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: work) }
    do {
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let r = try ProcessRunner().run("/usr/bin/ditto", ["-x", "-k", file, work.path], timeout: 120)
        guard r.status == 0 else { fail("verify: could not unpack \(file)", code: 1) }
        let found = try IPAInventory.check(work, pins: .appShare)
        let sha = try IPAInventory.sha256(of: URL(fileURLWithPath: file))
        let facts: [String: Any] = ["bundleId": IPadRefreshPins.appShare.bundleID, "version": found.version,
                                    "build": found.build, "sha256": sha, "shareExtension": found.shareExtension != nil]
        print(String(decoding: try JSONSerialization.data(withJSONObject: facts, options: .sortedKeys), as: UTF8.self))
    } catch {
        fail("verify: \(error)", code: 1)
    }

case "sign-copy":
    let device = option("--device")
    if let i = args.firstIndex(of: "--device") {
        guard let device, DeviceList.isUDID(device) else { fail(usage) }
        args.removeSubrange(i...i + 1)
    }
    guard args.count == 1, let dir = args.first else { fail(usage) }
    do {
        let signed = try engine.signCopy(device: device, into: URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true))
        let limiting = signed.profiles.limiting
        var facts: [String: Any] = ["app": signed.app.path, "profileUUID": limiting.uuid,
                                    "profileExpiry": IPadRefreshTime.iso(limiting.expiration)]
        if let components = signed.profiles.receiptComponents(pins: .appShare) {
            facts["componentProfiles"] = components.mapValues { ["uuid": $0.uuid, "expiry": IPadRefreshTime.iso($0.expiry)] }
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: facts, options: .sortedKeys), as: UTF8.self))
    } catch {
        fail("sign-copy: \(error)", code: 1)
    }

case "stub-project":
    let includesShare = args.first == "--share-extension"
    if includesShare { args.removeFirst() }
    guard args.count == 1, let dir = args.first else { fail(usage) }
    do {
        print(try StubProject.write(to: URL(fileURLWithPath: dir, isDirectory: true), pins: .appShare, includesShare: includesShare).path)
    } catch { fail("\(error)", code: 1) }

default:
    fail(usage)
}
