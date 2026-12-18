// mic-route: MicrophoneReaders (demand bound to the granted app) and MicrophoneRoute (the share's optional,
// temporary default-input route) against fake process facts and a fake Core Audio. Opens no audio device.
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}

// MARK: Readers

struct Proc { var alive = true; var parent: Int32?; var path: String?; var team: String? }
struct FakeFacts: MicrophoneProcessFacts {
    var procs: [Int32: Proc]
    func isAlive(_ pid: Int32) -> Bool { procs[pid]?.alive ?? false }
    func parent(_ pid: Int32) -> Int32? { procs[pid]?.parent }
    func executablePath(_ pid: Int32) -> String? { procs[pid]?.path }
    func teamID(_ pid: Int32) -> String? { procs[pid]?.team }
}

let bundle = "/Applications/Claude.app"
let app = MicrophoneReaders.App(pid: 500, bundleID: "com.anthropic.claudefordesktop", bundlePath: bundle)
let helperPath = bundle + "/Contents/Frameworks/Claude Helper.app/Contents/MacOS/Claude Helper"
var facts = FakeFacts(procs: [
    500: Proc(parent: 1, path: bundle + "/Contents/MacOS/Claude", team: "TEAM1"),
    501: Proc(parent: 500, path: helperPath, team: "TEAM1"),                          // audio helper, child
    502: Proc(parent: 503, path: helperPath, team: "TEAM1"),                          // grandchild via a zygote
    503: Proc(parent: 500, path: helperPath, team: "TEAM1"),
    600: Proc(parent: 1, path: "/Applications/Zoom.app/Contents/MacOS/zoom", team: "TEAM2"), // a local call
    601: Proc(parent: 500, path: "/tmp/evil", team: "TEAM1"),                          // outside the bundle
    602: Proc(parent: 500, path: helperPath, team: "TEAM9"),                          // another team
    603: Proc(parent: 500, path: helperPath, team: nil),                              // unsigned or ad hoc
    604: Proc(parent: 1, path: helperPath, team: "TEAM1"),                            // not a descendant
    605: Proc(parent: 500, path: "/Applications/Claude.app.evil/Contents/MacOS/x", team: "TEAM1"),
    606: Proc(parent: 500, path: "/Applications/Claude.app/../Evil.app/Contents/MacOS/x", team: "TEAM1"),
    607: Proc(parent: 607, path: helperPath, team: "TEAM1"),                          // a parent loop
])
let R = MicrophoneReaders.Reader.init
let bound = MicrophoneReaders.Binding.app(app)

check(MicrophoneReaders.authorized([R(500, "com.anthropic.claudefordesktop")], binding: .none, facts: facts) == [],
      "nothing bound: nobody hears, no demand")
check(MicrophoneReaders.authorized([R(600, ""), R(500, ""), R(600, ""), R(0, "")], binding: .anyReader, facts: facts) == [500, 600],
      "whole-host mode: every real reader, once, sorted")
check(MicrophoneReaders.authorized([R(500, "")], binding: bound, facts: facts) == [500], "the granted app itself")
check(MicrophoneReaders.authorized([R(501, "com.anthropic.claudefordesktop.helper")], binding: bound, facts: facts) == [501],
      "its audio helper: in the bundle, same team, a child")
check(MicrophoneReaders.authorized([R(502, "")], binding: bound, facts: facts) == [502], "a grandchild helper")
check(MicrophoneReaders.authorized([R(500, ""), R(600, "us.zoom.xos")], binding: bound, facts: facts) == [500],
      "concurrent readers: only the granted app's, never the other call")
check(MicrophoneReaders.authorized([R(600, "com.anthropic.claudefordesktop")], binding: bound, facts: facts) == [],
      "a bundle ID that merely matches proves nothing")
for (pid, why) in [(601, "outside the bundle"), (602, "another team"), (603, "unsigned"), (604, "not a descendant"),
                   (605, "a sibling path that shares the prefix"), (606, "a path that climbs out"), (607, "a parent loop"),
                   (999, "unknown")] as [(Int32, String)] {
    check(MicrophoneReaders.authorized([R(pid, "")], binding: bound, facts: facts) == [], "helper refused: \(why)")
}
facts.procs[500]?.alive = false
check(MicrophoneReaders.authorized([R(500, "")], binding: bound, facts: facts) == [], "the app's pid after it quit")
facts.procs[500]?.alive = true
facts.procs[500]?.team = nil
check(MicrophoneReaders.authorized([R(501, "")], binding: bound, facts: facts) == [], "an unsigned app vouches for no helper")
facts.procs[500]?.team = "TEAM1"
facts.procs[503]?.parent = 1
check(MicrophoneReaders.authorized([R(502, "")], binding: bound, facts: facts) == [], "a chain that leaves the app")
facts.procs[503]?.parent = 500
let noBundle = MicrophoneReaders.Binding.app(.init(pid: 500, bundleID: nil, bundlePath: "/"))
check(MicrophoneReaders.authorized([R(500, ""), R(501, "")], binding: noBundle, facts: facts) == [500],
      "an app with no bundle: itself only")

check(MicrophoneReaders.parse([["pid": 5, "bundle": "a"], ["pid": 0], ["bundle": "x"], "junk", ["pid": 7]] as [Any])
      == [R(5, "a"), R(7, "")], "the driver's list: malformed entries skipped")
check(MicrophoneReaders.parse("junk").isEmpty && MicrophoneReaders.parse(nil).isEmpty, "not a list: nobody")

// MARK: Route

// A Core Audio call that blocks: the check below proves it holds its queue, never the main actor.
final class BlockingAudio: MicrophoneRouteSystem {
    let appShareUID = appShare
    var current: String? = "USBMic"
    var blocks = true
    var finished = false
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    func defaultInputUID() -> String? {
        if blocks {
            blocks = false
            entered.signal()
            finished = release.wait(timeout: .now() + 2) == .success
        }
        return current
    }
    func setDefaultInput(_ uid: String) -> Bool { current = uid; return true }
    func deviceExists(_ uid: String) -> Bool { uid == appShare || uid == "USBMic" }
    func isRunningSomewhere(_ uid: String) -> Bool { false }
    func setRoutable(_ on: Bool) -> Bool { true }
    func fallbackInputUID() -> String? { "BuiltInMic" }
}

let appShare = "net.waypair.appshare.microphone"
final class FakeAudio: MicrophoneRouteSystem {
    let appShareUID = appShare
    var devices: Set<String> = [appShare, "BuiltInMic", "USBMic"]
    var builtIn: String? = "BuiltInMic"
    var current: String? = "USBMic"
    var running: Set<String> = []
    var routable = false
    var failSet = false
    var interruptReadAfterSwitch = false
    var inputReadable = true
    var events: [String] = []
    func defaultInputUID() -> String? { inputReadable ? current : nil }
    func setDefaultInput(_ uid: String) -> Bool {
        guard !failSet, devices.contains(uid), uid != appShare || routable else { return false }
        current = uid; events.append("default:\(uid)")
        if interruptReadAfterSwitch { inputReadable = false }
        return true
    }
    func deviceExists(_ uid: String) -> Bool { devices.contains(uid) }
    func isRunningSomewhere(_ uid: String) -> Bool { running.contains(uid) }
    func setRoutable(_ on: Bool) -> Bool {
        guard devices.contains(appShare) else { return !on }
        routable = on; events.append("routable:\(on)"); return true
    }
    func fallbackInputUID() -> String? { builtIn.flatMap { devices.contains($0) ? $0 : nil } }
}
final class FakeJournal: MicrophoneRouteJournal {
    var record: MicrophoneRoute.Record?
    var failSave = false
    weak var audio: FakeAudio?
    func load() -> MicrophoneRoute.Record? { record }
    func save(_ r: MicrophoneRoute.Record) -> Bool {
        guard !failSave else { return false }
        record = r; audio?.events.append("journal:\(r.previousUID)"); return true
    }
    func clear() { record = nil }
}
func fresh() -> (FakeAudio, FakeJournal, MicrophoneRoute) {
    let a = FakeAudio(), j = FakeJournal()
    j.audio = a
    return (a, j, MicrophoneRoute(system: a, journal: j, queue: .main, clock: { 1000 }))
}

do { // The plain share: routed, then restored exactly.
    let (a, j, r) = fresh()
    check(r.begin() == .routed && a.current == appShare && a.routable && r.hasDefaultInput, "begin routes to AppShare Microphone")
    check(j.record == .init(previousUID: "USBMic", routedAt: 1000), "the previous input journalled")
    check(a.events.firstIndex(of: "journal:USBMic")! < a.events.firstIndex(of: "default:\(appShare)")!,
          "journal written before the switch")
    check(r.begin() == .kept && a.events.filter { $0.hasPrefix("default:") }.count == 1, "a handoff keeps it, no second switch")
    check(r.end() == .restored("USBMic") && a.current == "USBMic" && !a.routable && j.record == nil, "end restores")
    check(r.end() == .nothing, "a second end does nothing")
}
do { // Never over a live local call.
    let (a, j, r) = fresh()
    a.running = ["USBMic"]
    check(r.begin() == .busy && a.current == "USBMic" && !a.routable && j.record == nil, "busy: nothing changed")
    check(r.end() == .nothing && a.current == "USBMic", "and nothing to restore")
}
do { // No driver.
    let (a, j, r) = fresh()
    a.devices.remove(appShare)
    check(r.begin() == .unavailable && a.current == "USBMic" && j.record == nil, "no driver: unavailable")
}
do { // An input lookup can be temporarily unavailable while Core Audio restarts.
    let (a, j, r) = fresh()
    check(r.begin() == .routed, "route active before the lookup failure")
    a.current = nil
    r.observe()
    check(r.isRouted && j.record?.previousUID == "USBMic", "an unknown default is not a user choice")
    check(r.begin() == .pendingVerification && j.record?.previousUID == "USBMic", "an unknown handoff keeps recovery pending")
    check(r.end() == .failed && j.record?.previousUID == "USBMic", "an unknown default leaves recovery pending")
    a.current = appShare
    check(r.recover() == .restored("USBMic") && j.record == nil, "recovery restores once the default is readable")

    let (interrupted, record, route) = fresh()
    interrupted.interruptReadAfterSwitch = true
    check(route.begin() == .pendingVerification && route.isRouted && record.record?.previousUID == "USBMic",
          "an unreadable switch result keeps the previous input and ownership")
    interrupted.interruptReadAfterSwitch = false
    interrupted.inputReadable = true
    check(route.end() == .restored("USBMic"), "stop restores an input that switched before readback failed")
}
do { // Already on AppShare Microphone without a journal: never journal it as the previous input.
    let (a, j, r) = fresh()
    a.routable = true; a.current = appShare
    check(r.begin() == .failed && j.record == nil && !a.routable, "never records itself as the previous input")
}
do { // Failures leave nothing behind.
    let (a, j, r) = fresh()
    j.failSave = true
    check(r.begin() == .failed && a.current == "USBMic" && !a.routable, "no journal, no switch")
    j.failSave = false
    a.failSet = true
    check(r.begin() == .failed && a.current == "USBMic" && !a.routable && j.record == nil, "switch refused: cleaned up")
}
do { // The person picks another input during the share: it wins, now and at the end, and across a handoff.
    let (a, j, r) = fresh()
    _ = r.begin()
    a.current = "BuiltInMic"
    check(r.isRouted && !r.hasDefaultInput, "a changed default cannot be held for reconnect before the listener runs")
    r.observe()
    check(r.state == .idle && j.record == nil && !a.routable, "yielded to the person's choice")
    check(r.end() == .nothing && a.current == "BuiltInMic", "their choice survives the end")
    let (b, k, s) = fresh()
    _ = s.begin()
    b.current = "BuiltInMic"
    check(s.begin() == .userChose && b.current == "BuiltInMic" && k.record == nil, "a handoff never takes it back")
}
do { // The previous input left during the share: the built-in input, else keep the journal for later.
    let (a, j, r) = fresh()
    _ = r.begin()
    a.devices.remove("USBMic")
    check(r.end() == .restored("BuiltInMic") && a.current == "BuiltInMic" && j.record == nil, "fallback to built-in")
    let (b, k, s) = fresh()
    _ = s.begin()
    b.devices.remove("USBMic"); b.builtIn = nil
    check(s.end() == .noTarget && b.current == appShare && k.record != nil, "no target: journal kept")
    b.devices.insert("USBMic")
    let later = MicrophoneRoute(system: b, journal: k, queue: .main)
    check(later.recover() == .restored("USBMic") && b.current == "USBMic" && !b.routable && k.record == nil,
          "recovered once the input is back")
}
do { // A crash or kill during the share, then the next launch.
    let (a, j, r) = fresh()
    _ = r.begin()
    let relaunched = MicrophoneRoute(system: a, journal: j, queue: .main)
    check(relaunched.recover() == .restored("USBMic") && a.current == "USBMic" && !a.routable && j.record == nil,
          "launch restores the journalled input")
    check(relaunched.recover() == .nothing, "once")
    let (b, k, s) = fresh()
    _ = s.begin()
    b.current = "BuiltInMic" // changed in Sound settings while AppShare was not running
    check(MicrophoneRoute(system: b, journal: k, queue: .main).recover() == .keptUserChoice && b.current == "BuiltInMic" && !b.routable && k.record == nil,
          "launch keeps a choice made meanwhile")
    let (c, _, t) = fresh()
    c.routable = true
    check(t.recover() == .nothing && !c.routable, "a routable driver without a journal is made non-routable")
}
do { // The session mic button: on switches the Mac's default, off/end/disconnect/unpair restores it.
    let (a, j, r) = fresh()
    check(r.arm() == .armed && a.current == appShare && a.routable,
          "arm makes AppShare Microphone the default input")
    check(j.record == .init(previousUID: "USBMic", routedAt: 1000), "the session journals the input it replaced")
    check(a.events.last == "default:\(appShare)", "the switch is a plain default change; the device keeps running")
    check(r.arm() == .kept && a.events.filter { $0.hasPrefix("default:") }.count == 1, "a second arm keeps it")
    a.current = "BuiltInMic"
    r.observe()
    check(a.current == appShare, "while the button is on, a moved default is put back")
    check(r.disarm() == .restored("USBMic") && a.current == "USBMic" && !a.routable && j.record == nil,
          "disarm restores the previous input")
    check(r.disarm() == .nothing, "a second disarm does nothing")

    // The older single-window route first, then the button: the button wins, then the older rules resume.
    let (b, k, s) = fresh()
    _ = s.begin()
    check(b.current == appShare && k.record?.previousUID == "USBMic", "the older route holds the input")
    check(s.arm() == .kept && b.current == appShare, "the button joins the existing route")
    check(s.end() == .nothing && b.current == appShare && k.record != nil,
          "the older route's end leaves the input while the button is on")
    check(s.disarm() == .restored("USBMic") && b.current == "USBMic" && k.record == nil,
          "the button's off restores once the older route is gone")

    // The button first, then the older route: the older route's end must not take the input from it.
    let (c, m, t) = fresh()
    check(t.arm() == .armed, "the button alone routes")
    check(t.begin() == .kept && t.isRouted, "the older route joins without a second switch")
    check(t.end() == .nothing && c.current == appShare && m.record != nil,
          "the older route's end keeps the button's input")
    check(t.disarm() == .restored("USBMic") && c.current == "USBMic" && m.record == nil,
          "and the button restores at last")

    // Already the person's default: nothing is journalled, so nothing is taken back.
    let (e, o, v) = fresh()
    e.current = appShare
    check(v.arm() == .kept && o.record == nil, "already the default: no journal")
    check(v.disarm() == .nothing && e.current == appShare, "and disarm leaves that choice")

    // A crash while the button is on: the next launch restores the journalled input.
    let (d, n, u) = fresh()
    _ = u.arm()
    check(MicrophoneRoute(system: d, journal: n, queue: .main).recover() == .restored("USBMic")
          && d.current == "USBMic" && !d.routable && n.record == nil,
          "launch restores after a crash while the button was on")
}
do { // A failed restore keeps the journal, is retried in this launch, and a later arm adopts it.
    let (a, j, r) = fresh()
    _ = r.begin()
    a.failSet = true
    check(r.end() == .failed && a.current == appShare && j.record?.previousUID == "USBMic",
          "a refused restore keeps the journal")
    a.failSet = false
    check(r.recover() == .restored("USBMic") && a.current == "USBMic" && !a.routable && j.record == nil,
          "the retry restores without a relaunch")

    let (b, k, s) = fresh()
    _ = s.begin()
    b.failSet = true
    check(s.end() == .failed && k.record != nil, "the failed restore leaves the journal")
    check(s.arm() == .kept && b.current == appShare && k.record?.previousUID == "USBMic",
          "a later arm adopts the journal and keeps the input")
    b.failSet = false
    check(s.disarm() == .restored("USBMic") && b.current == "USBMic" && !b.routable && k.record == nil,
          "the button's off finishes the adopted restore")

    let (c, m, t) = fresh()
    _ = t.begin()
    c.failSet = true
    _ = t.end()
    check(t.arm() == .kept && m.record != nil, "arm adopts after another failed restore")
    check(t.disarm() == .failed && m.record?.previousUID == "USBMic", "a refused adopted restore keeps the journal")
    c.failSet = false
    check(t.recover() == .restored("USBMic") && c.current == "USBMic" && m.record == nil,
          "and the retry finishes it later")

    let (d, n, u) = fresh()
    _ = u.begin()
    d.current = "BuiltInMic" // chosen in Sound settings: the journal is no longer ours
    check(u.end() == .keptUserChoice && n.record == nil, "the person's choice clears the journal")
    check(u.arm() == .armed && d.current == appShare && n.record?.previousUID == "BuiltInMic",
          "a later arm starts a fresh record, not the old one")
    check(u.disarm() == .restored("BuiltInMic") && n.record == nil, "and restores that choice")
}
do { // A failed restore is finished by a second end or disarm, in this launch, once nobody holds the input.
    let (a, j, r) = fresh()
    _ = r.begin()
    a.failSet = true
    check(r.end() == .failed && a.current == appShare && j.record?.previousUID == "USBMic",
          "a refused restore keeps the journal")
    a.failSet = false
    check(r.end() == .restored("USBMic") && a.current == "USBMic" && !a.routable && j.record == nil,
          "a second end finishes the journalled restore")

    let (b, k, s) = fresh()
    _ = s.begin()
    b.failSet = true
    check(s.end() == .failed && k.record != nil, "the share's failed restore leaves the journal")
    b.failSet = false
    check(s.disarm() == .restored("USBMic") && b.current == "USBMic" && !b.routable && k.record == nil,
          "a second disarm finishes the journalled restore")

    let (c, m, t) = fresh()
    _ = t.arm()
    c.failSet = true
    check(t.disarm() == .failed && m.record != nil, "the button's failed restore keeps the journal")
    c.failSet = false
    check(t.disarm() == .restored("USBMic") && c.current == "USBMic" && !c.routable && m.record == nil,
          "a second disarm after the button's failure finishes it")

    // While an owner still holds the input, a second end leaves the journalled restore to it.
    let (d, n, u) = fresh()
    _ = u.begin()
    d.failSet = true
    _ = u.end()
    d.failSet = false
    check(u.arm() == .kept && n.record != nil, "arm adopts the failed restore's journal")
    check(u.end() == .nothing && d.current == appShare && n.record != nil,
          "an end while the button holds the input does not take it")
    check(u.disarm() == .restored("USBMic") && d.current == "USBMic" && n.record == nil,
          "the button's off finishes it")

    let (e, o, v) = fresh()
    _ = v.begin()
    check(v.disarm() == .nothing && e.current == appShare && o.record != nil,
          "disarm with no button leaves the older route's input")
}
do { // A Core Audio call that blocks holds its queue, never the main actor.
    let queue = DispatchQueue(label: "check.mic-route.off-main")
    let audio = BlockingAudio()
    let route = MicrophoneRoute(system: audio, journal: FakeJournal(), queue: queue)
    route.perform { _ = route.begin(); route.publish() }
    check(audio.entered.wait(timeout: .now() + 2) == .success, "the route's work runs on its queue")
    var mainRan = false
    DispatchQueue.main.async { mainRan = true }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
    check(mainRan && !audio.finished, "the main actor keeps running while a Core Audio call is blocked")
    check(!route.lastKnownRouted, "the main actor's copy is read without calling Core Audio")
    audio.release.signal()
    queue.sync {}
    check(route.lastKnownRouted && route.lastKnownHoldsInput && audio.finished,
          "the call finishes and hands its word to the main actor's copy")
}
do { // Quit: a stuck queue costs the drain's bound, not the quit.
    let queue = DispatchQueue(label: "check.mic-route.drain")
    let audio = BlockingAudio()
    let route = MicrophoneRoute(system: audio, journal: FakeJournal(), queue: queue)
    route.perform { _ = route.begin(); route.publish() }
    check(audio.entered.wait(timeout: .now() + 2) == .success, "a Core Audio call holds the queue")
    let started = Date()
    route.drain(within: 0.5)
    let spent = Date().timeIntervalSince(started)
    check(spent >= 0.4 && spent < 1.5, "a stuck queue costs the quit its bound (\(spent)s)")
    check(!audio.finished, "and the quit does not wait for Core Audio")
    audio.release.signal()
    queue.sync {}
    let free = Date()
    route.drain(within: 0.5)
    check(Date().timeIntervalSince(free) < 0.2 && audio.finished, "a free queue drains at once")
}
do { // A silent sound system is visible to the main actor, and clears when the queue answers.
    var now = 1000.0
    let queue = DispatchQueue(label: "check.mic-route.answering")
    let route = MicrophoneRoute(system: FakeAudio(), journal: FakeJournal(), queue: queue, clock: { now })
    check(route.answering(), "a just-made route is available")
    now += 4
    check(!route.answering(), "no sign for 3 s: not available")
    queue.sync { route.beat() }
    check(route.answering(), "it clears by itself when the queue answers again")
}

do { // A failed restore is finished without a relaunch: on an input change, and by the next share.
    let (a, j, r) = fresh()
    _ = r.begin()
    a.failSet = true
    check(r.end() == .failed, "a refused restore leaves the route idle")
    a.failSet = false
    r.observe()
    check(a.current == "USBMic" && !a.routable && j.record == nil,
          "an input change finishes the journalled restore")
    check(r.begin() == .routed && a.current == appShare, "the next share routes normally")

    let (b, k, s) = fresh()
    _ = s.begin()
    b.devices.remove("USBMic"); b.builtIn = nil
    check(s.end() == .noTarget, "no target keeps the journal")
    b.devices.insert("USBMic")
    s.observe()
    check(b.current == "USBMic" && k.record == nil, "the previous device's return finishes it")

    let (c, m, t) = fresh()
    _ = t.begin()
    c.failSet = true
    check(t.end() == .failed, "a refused restore")
    c.failSet = false
    let switches = c.events.filter { $0.hasPrefix("default:") }.count
    check(t.begin() == .routed && c.events.filter { $0.hasPrefix("default:") }.count == switches
          && m.record?.previousUID == "USBMic", "the next share adopts the journal without a second switch")
    check(t.end() == .restored("USBMic") && c.current == "USBMic", "and its end restores from the journal")

    let (d, n, u) = fresh()
    _ = u.begin()
    d.failSet = true
    _ = u.end()
    d.failSet = false
    d.current = "BuiltInMic"
    u.observe()
    check(d.current == "BuiltInMic" && n.record == nil && !d.routable,
          "a person's choice made meanwhile wins, never taken back")

    let (e, o, v) = fresh()
    _ = v.begin()
    e.failSet = true
    _ = v.end()
    check(v.arm() == .kept, "the button joins the failed restore")
    e.failSet = false
    v.observe()
    check(e.current == appShare && o.record != nil, "no restore runs under the button")
}

// MARK: Keeper

do { // The keeper waits for the exact host, then restores a left journal once.
    let host = MicrophoneKeeper.Host(pid: 400, start: 77)
    var restored = 0
    func look(_ start: UInt64?, hostRunning: Bool = false, journal: Bool = true,
              keeper: MicrophoneKeeper.Run = .init()) -> MicrophoneKeeper.Step {
        keeper.step(host: host, startTime: { _ in start }, otherHostRunning: { hostRunning },
                    journalPresent: { journal }, restore: { restored += 1 })
    }
    check(look(77) == .wait && restored == 0, "the keeper waits while its host runs")
    check(look(99) == .wait && restored == 0, "a reused pid is not the host's exit")
    check(look(77, hostRunning: true) == .wait, "another host does not end the wait")
    check(look(nil, hostRunning: true) == .leave && restored == 0, "host gone with another AppShare host: nothing")
    check(look(nil, journal: false) == .leave && restored == 0, "host gone with no journal: no Core Audio")
    let once = MicrophoneKeeper.Run()
    check(look(nil, keeper: once) == .restore && restored == 1, "host gone with a journal: restored")
    check(look(nil, keeper: once) == .leave && restored == 1, "restored once")
}
do { // A reused pid: the other process's exit is never the host's, so it never restores.
    let host = MicrophoneKeeper.Host(pid: 400, start: 77)
    let reused = MicrophoneKeeper.Run()
    var restored = 0
    func look(_ start: UInt64?) -> MicrophoneKeeper.Step {
        reused.step(host: host, startTime: { _ in start }, otherHostRunning: { false },
                    journalPresent: { true }, restore: { restored += 1 })
    }
    check(look(99) == .wait && restored == 0, "a reused pid waits")
    check(look(nil) == .leave && restored == 0, "and its exit never restores the journal")
}
do { // The keeper's restore is the route's: the person's own choice made meanwhile is kept.
    let (a, j, r) = fresh()
    _ = r.begin()
    a.current = "BuiltInMic"
    let keeper = MicrophoneKeeper.Run()
    let step = keeper.step(host: .init(pid: 400, start: 77), startTime: { _ in nil },
                           otherHostRunning: { false }, journalPresent: { j.record != nil },
                           restore: { _ = MicrophoneRoute(system: a, journal: j, queue: .main).recover() })
    check(step == .restore && a.current == "BuiltInMic" && j.record == nil && !a.routable,
          "the keeper keeps a choice made after the crash")
}

if failures == 0 { print("mic-route: demand binding, the default-input route and its keeper hold.") } else { exit(1) }
