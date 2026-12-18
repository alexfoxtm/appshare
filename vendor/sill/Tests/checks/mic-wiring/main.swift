// mic-wiring: the host wiring's pure rules (design v2.1): the feed writer is never an allowed
// reader, the two owners of one binding and route, and the physical input the pass-through may
// capture (never AppShare Microphone itself). Opens no audio device.
import Foundation

var failures = 0, checks = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("FAIL (line \(line)): \(what())") }
}

struct Proc { var alive = true }
struct FakeFacts: MicrophoneProcessFacts {
    var procs: [Int32: Proc] = [:]
    func isAlive(_ pid: Int32) -> Bool { procs[pid]?.alive ?? false }
    func parent(_ pid: Int32) -> Int32? { nil }
    func executablePath(_ pid: Int32) -> String? { nil }
    func teamID(_ pid: Int32) -> String? { nil }
}

let R = MicrophoneReaders.Reader.init
let facts = FakeFacts(procs: [500: Proc()])

// MARK: The feed writer

check(MicrophoneReaders.authorized([R(10, ""), R(20, ""), R(0, "")], binding: .anyReader, facts: facts, writer: 20) == [10],
      "the process writing the feed never hears it back")
check(MicrophoneReaders.authorized([R(10, ""), R(20, "")], binding: .anyReader, facts: facts) == [10, 20],
      "with no writer named (the old call), every real reader counts")
let app = MicrophoneReaders.App(pid: 500, bundleID: nil, bundlePath: "/")
check(MicrophoneReaders.authorized([R(500, "")], binding: .app(app), facts: facts) == [500],
      "the granted app itself")
check(MicrophoneReaders.authorized([R(500, ""), R(10, "")], binding: .app(app), facts: facts) == [500],
      "another process is not the granted app")
check(MicrophoneReaders.authorized([R(500, "")], binding: .app(app), facts: facts, writer: 500) == [],
      "but not when it is the feed writer")
check(MicrophoneReaders.authorized([R(500, ""), R(10, "")], binding: .none, facts: facts, writer: 500) == [],
      "nothing bound: nobody, writer or not")

// MARK: The trust gate

check(PhoneMicrophoneTrust.decide(paired: true, grant: true) == .arm, "a saved grant is the only arm")
check(PhoneMicrophoneTrust.decide(paired: true, grant: nil) == .needsTrust, "no grant asks once")
check(PhoneMicrophoneTrust.decide(paired: true, grant: false) == .needsTrust, "a refused grant asks again")
check(PhoneMicrophoneTrust.decide(paired: false, grant: true) == .notPaired, "an unpaired key trusts nothing")

// MARK: Two owners of one binding and route

var hold = MicrophoneOwnership()
check(hold.binding == .none && !hold.routeHeld, "starts with no owner, no binding")
check(hold.beginShareRoute(), "the share arriving begins the route")
check(!hold.beginShareRoute(), "a share already holding does not begin it twice")
check(!hold.armSession(), "arming while the share holds does not begin it again")
check(hold.binding == .anyReader, "the armed button's binding wins")
check(hold.routeHeld, "two owners, one route")
check(!hold.endShareRoute(), "the share leaving does not end the route under the button")
check(hold.disarmSession(), "the button leaving last ends it")
check(!hold.routeHeld && hold.binding == .none, "and the binding ends at .none")

let granted = MicrophoneReaders.Binding.app(app)
var armed = MicrophoneOwnership()
armed.bindShare(granted)
check(armed.armSession(), "arming with no share begins the route")
check(armed.binding == .anyReader, "armed: any reader")
armed.bindShare(.none)
check(armed.binding == .anyReader, "a share change while armed never overrides the button")
check(armed.disarmSession(), "the button is the last owner")
check(armed.binding == .none, "and the binding ends at .none")

var back = MicrophoneOwnership()
back.bindShare(granted)
_ = back.beginShareRoute()
_ = back.armSession()
check(!back.disarmSession(), "a share route owner still holds")
check(back.binding == granted, "disarming ends at the share's own binding, not a remembered one")
back.bindShare(.none)
check(back.endShareRoute(), "the last owner ends it")
check(back.binding == .none, "then .none")

var cancel = MicrophoneOwnership()
_ = cancel.armSession()
cancel.cancelSession()
check(!cancel.routeHeld, "a begin that failed leaves no owner")

var cancelShare = MicrophoneOwnership()
_ = cancelShare.beginShareRoute()
cancelShare.cancelShareRoute()
check(!cancelShare.routeHeld, "a share begin that failed leaves no owner")

var cancelMixed = MicrophoneOwnership()
_ = cancelMixed.beginShareRoute()
_ = cancelMixed.armSession()
cancelMixed.cancelShareRoute()
check(cancelMixed.routeHeld && cancelMixed.binding == .anyReader,
      "a failed share begin leaves the button's hold")

var cancelSessionKeep = MicrophoneOwnership()
cancelSessionKeep.bindShare(granted)
_ = cancelSessionKeep.beginShareRoute()
_ = cancelSessionKeep.armSession()
cancelSessionKeep.cancelSession()
check(cancelSessionKeep.routeHeld && cancelSessionKeep.binding == granted,
      "a failed session begin leaves the share's route and binding")

// MARK: The pass-through's source

check(HALMicrophoneOutput.macSource("BuiltInMic") == "BuiltInMic", "a real input is captured")
check(HALMicrophoneOutput.macSource(HALMicrophoneOutput.deviceUID) == nil, "never this device itself")
check(HALMicrophoneOutput.macSource(nil) == nil && HALMicrophoneOutput.macSource("") == nil, "nothing named, nothing captured")

print(failures == 0 ? "mic-wiring: all \(checks) checks passed" : "mic-wiring: \(failures) of \(checks) checks FAILED")
exit(failures == 0 ? 0 : 1)
