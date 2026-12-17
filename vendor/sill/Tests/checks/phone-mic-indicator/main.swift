import Foundation

var failures = 0, checks = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    checks += 1
    if !ok { failures += 1; print("FAIL: \(what())") }
}
func tight(_ text: String) -> String {
    text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}
func occurrences(of needle: String, in haystack: String) -> Int {
    haystack.components(separatedBy: needle).count - 1
}
/// One function's text, from its declaration to its closing brace at the type's indent.
func body(_ source: String, _ marker: String) -> String {
    guard let start = source.range(of: marker) else { return "" }
    let rest = source[start.lowerBound...]
    guard let end = rest.range(of: "\n    }") else { return tight(String(rest)) }
    return tight(String(rest[..<end.lowerBound]))
}

// MARK: The mirror audio notice

let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]
var replaced = MirrorAudioState(scope: "scope")
replaced.mic = .off
replaced.micNotice = .replaced
let replacedData = try! encoder.encode(replaced)
let replacedText = String(decoding: replacedData, as: UTF8.self)
let replacedBack = try! JSONDecoder().decode(MirrorAudioState.self, from: replacedData)
check(replacedBack.mic == .off && replacedBack.micNotice == .replaced,
      "mic off with the replaced notice round-trips")
check(replacedText.contains("\"micNotice\":\"replaced\""), "the only notice is replaced: \(replacedText)")
check(replacedBack.version == 1, "the version stays 1")
let plainData = try! encoder.encode(MirrorAudioState(scope: "scope"))
let plainText = String(decoding: plainData, as: UTF8.self)
check(!plainText.contains("micNotice"), "a nil notice omits the key: \(plainText)")
check(try! JSONDecoder().decode(MirrorAudioState.self, from: plainData).micNotice == nil,
      "and comes back nil")

// MARK: The arbiter

var arbiter = PhoneMicrophoneArbiter()
let galaxy = PhoneMicrophoneSource(session: 7, name: "Galaxy S24")
let ipad = PhoneMicrophoneSource(session: 9, name: "iPad")
check(!arbiter.isArmed, "no phone feeds the microphone at first")
check(arbiter.arm(galaxy) == [PhoneMicrophoneCommand(control: .armed, session: 7)],
      "an arm names the phone once")
check(arbiter.isArmed && arbiter.takesSound(from: 7) && !arbiter.takesSound(from: 9),
      "one source, and only its sound")
check(arbiter.arm(ipad) == [PhoneMicrophoneCommand(control: .replaced, session: 7),
                           PhoneMicrophoneCommand(control: .armed, session: 9)],
      "a second phone replaces the first and is armed")
check(!arbiter.takesSound(from: 7) && arbiter.takesSound(from: 9),
      "the replaced phone's sound is never mixed in")
check(arbiter.disarm(session: 9).isEmpty && !arbiter.isArmed,
      "a disarm clears the source with nothing sent back")
check(arbiter.arm(galaxy) == [PhoneMicrophoneCommand(control: .armed, session: 7)],
      "the phone can arm again")
check(arbiter.stop() == [PhoneMicrophoneCommand(control: .stopped, session: 7)] && !arbiter.isArmed,
      "Stop names the source once and clears it")
check(arbiter.stop().isEmpty, "a second Stop says nothing")

// MARK: The coordinator's text

let coordinator = try String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift", encoding: .utf8)

let name = body(coordinator, "package func phoneMicrophoneName(for session: ObjectIdentifier) -> String")
check(name.contains("remote?.pairedDevice(for: fingerprint)"), "the name is looked up on the session fingerprint")
check(name.contains("return device.displayName"), "the name is PairedDevice.displayName")
check(name.contains("return \"a device\""), "an unreadable pairing says a device")
check(!name.contains("cableDevice") && !name.contains("serial") && !name.contains("@"),
      "never a cable id, serial or account as the name")

let arm = body(coordinator, "package func phoneMicrophoneArm(")
check(arm.contains("case .armed, .kept, .pendingVerification: self.phoneMicrophoneControl?(\"microphone.armed\", session) self.mirrorAudio?.mic = .on self.publishPhoneMicrophoneSource()"),
      "a successful arm shows the item")
check(arm.contains("phoneMicrophoneControl?(\"microphone.armed\", session) publishPhoneMicrophoneSource()"),
      "an arm with no route shows it too")
check(arm.contains("case .unavailable, .failed: self.phoneMicrophoneSession = nil"),
      "a failed route clears the session")
check(arm.contains("self.phoneMicrophoneControl?(\"microphone.denied\", session) self.publishPhoneMicrophoneSource()"),
      "and hides the item")
check(occurrences(of: "\"microphone.replaced\"", in: arm) == 1, "the replaced phone is named once")
let replacedOff = arm.range(of: "mirrorAudio?.mic = .off")
let replacedNotice = arm.range(of: "mirrorAudio?.micNotice = .replaced")
let replacedPublished = arm.range(of: "publishPicker(previous)")
let newOn = arm.range(of: "mirrorAudio?.mic = .on")
let noticeCleared = arm.range(of: "mirrorAudio?.micNotice = nil")
check(replacedOff != nil && replacedNotice != nil && replacedPublished != nil,
      "the previous phone's audio is set off with the notice and published")
if let replacedOff, let replacedNotice, let replacedPublished, let newOn {
    check(replacedOff.lowerBound < replacedNotice.lowerBound
          && replacedNotice.lowerBound < replacedPublished.lowerBound
          && replacedPublished.lowerBound < newOn.lowerBound,
          "the previous phone is published before the new arm goes on")
}
check(noticeCleared != nil && newOn.map({ noticeCleared!.lowerBound < $0.lowerBound }) == true,
      "the new session does not carry the notice")

let disarm = body(coordinator, "package func phoneMicrophoneDisarm(")
check(disarm.contains("phoneMicrophoneSession = nil") && disarm.contains("publishPhoneMicrophoneSource()"),
      "a disarm hides the item")

let left = body(coordinator, "private func phoneMicrophoneLeft(")
check(left.contains("publishPhoneMicrophoneSource()"), "a leaving session hides it")

let systemStop = body(coordinator, "private func phoneMicrophoneStopped(")
check(systemStop.contains("phoneMicrophoneControl?(\"microphone.stopped\", session)"),
      "a system stop tells the phone")
check(occurrences(of: "\"microphone.stopped\"", in: systemStop) == 1, "once")
check(systemStop.contains("publishPhoneMicrophoneSource()"), "and hides the item")

let macStop = body(coordinator, "package func phoneMicrophoneStop(")
check(macStop.contains("endSessionMicrophoneRoute()") && macStop.contains("microphone?.fence()"),
      "Stop ends the route and fences the feed")
check(occurrences(of: "\"microphone.stopped\"", in: macStop) == 1,
      "the phone hears microphone.stopped once")
check(macStop.contains("publishPhoneMicrophoneSource()"), "Stop hides the item")

let allRoutes = body(coordinator, "private func endAllMicrophoneRoutes(")
check(allRoutes.contains("phoneMicrophoneSession = nil") && allRoutes.contains("publishPhoneMicrophoneSource()"),
      "lock, revoke and quit hide it")

// MARK: The menu bar's text

let app = tight(try String(contentsOfFile: "Sources/SillMenuBar/AppModel.swift", encoding: .utf8))
check(app.contains("indicator.stopFeed = { [weak c] in c?.phoneMicrophoneStop() }"),
      "the menu Stop runs the host's existing stop")
check(occurrences(of: "phoneMicrophoneStop()", in: app) == 1, "Stop is wired once")
check(app.contains("c.onPhoneMicrophoneControl ="), "the Mac's controls reach the menu bar")
check(app.contains("c.onPhoneMicrophoneSourceChange ="), "the item follows the source")
check(app.contains("self.showPhoneMicrophone(session, name: c.phoneMicrophoneName(for: session))"),
      "an arm names the phone and shows it")
check(app.contains("guard let session else { return self.hidePhoneMicrophone() }"),
      "a cleared source hides it")
check(!app.contains("indicator.send"), "the indicator never sends a second control")
check(app.contains("self.askPhoneMicrophone(c, session: session)"),
      "needs-trust asks the microphone trust prompt (mic-trust-prompt checks it)")

let indicator = try String(contentsOfFile: "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift", encoding: .utf8)
let menuStop = body(indicator, "package func stop()")
check(menuStop.contains("stopFeed?()"), "the menu Stop runs the Mac half")
if let feed = menuStop.range(of: "stopFeed?()"), let send = menuStop.range(of: "send?(") {
    check(feed.lowerBound < send.lowerBound, "the feed stops before any control is sent")
} else {
    check(false, "the menu Stop has both halves")
}
check(!menuStop.contains("send?(PhoneMicrophoneCommand(control: .stopped"),
      "the indicator does not announce stopped itself")
let hide = body(indicator, "package func hide()")
check(hide.contains("arbiter.disarm(session:") && !hide.contains("stopFeed"),
      "a hide never stops the feed again")

print(failures == 0 ? "phone-mic-indicator: all \(checks) checks passed"
      : "phone-mic-indicator: \(failures) of \(checks) checks FAILED")
exit(failures == 0 ? 0 : 1)
