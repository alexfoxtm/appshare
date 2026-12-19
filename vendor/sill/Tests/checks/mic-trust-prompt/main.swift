// mic-trust-prompt: MicrophoneTrustPrompt against a fake save. One question per pairing: Allow
// saves the grant once, a second Allow does not ask again, and Don't Allow saves nothing and
// leaves the pairing as it was.
import AppKit
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}

// Allow runs the injected save once, and only then is the answer taken.
var saves = 0
let allowed = MicrophoneTrustPrompt(phone: "iPad", fingerprint: "pairing-a") {
    saves += 1
    return nil
}
check(!allowed.isAnswered, "a new question is open")
check(allowed.allow() == nil && saves == 1, "Allow runs the injected save once")
check(allowed.isAnswered && allowed.answer == .allow, "and settles the question")
check(allowed.allow() == nil && saves == 1, "a second Allow does not ask again")
allowed.refuse()
check(allowed.answer == .allow, "a late Don’t Allow does not undo an Allow")

// Don't Allow saves nothing and leaves the pairing alone.
var refusedSaves = 0
let refused = MicrophoneTrustPrompt(phone: "iPhone", fingerprint: "pairing-b") {
    refusedSaves += 1
    return nil
}
refused.refuse()
check(refused.answer == .refuse && refusedSaves == 0, "Don’t Allow saves nothing")
check(refused.phone == "iPhone" && refused.fingerprint == "pairing-b",
      "and leaves the pairing as it was")
refused.allow()
check(refusedSaves == 0 && refused.answer == .refuse, "an Allow after a refusal changes nothing")

// A failed save grants nothing and keeps the question open for another try.
var tries = 0
let failing = MicrophoneTrustPrompt(phone: "iPad", fingerprint: "pairing-c") {
    tries += 1
    return tries == 1 ? "AppShare couldn’t save this permission." : nil
}
check(failing.allow() != nil && !failing.isAnswered, "a failed save takes no answer")
check(failing.allow() == nil && failing.isAnswered && tries == 2, "the next Allow saves it")

// MARK: The question as the Mac shows it

// main.swift runs on the main thread: read the alert there, without presenting it.
let alert = MainActor.assumeIsolated {
    MicrophoneTrustPrompt(phone: "iPad", fingerprint: "pairing-d") { nil }.alert
}
check(alert.messageText == "Allow this Mac to use iPad’s microphone?",
      "the message asks to use that phone’s microphone")
check(alert.informativeText == "iPad sends what its microphone hears to this Mac while it is connected. AppShare asks once for this phone.",
      "the informative text says the phone sends what its microphone hears while connected, and that AppShare asks once")
check(alert.buttons.map(\.title) == ["Allow", "Don’t Allow"],
      "Allow is the first button and Don’t Allow the second")
check(alert.buttons[0].keyEquivalent == "",
      "Return never allows the microphone")
check(alert.buttons[1].keyEquivalent == "\r",
      "Return is Don’t Allow")

// MARK: The live wiring, read as text

func tight(_ text: String) -> String {
    text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}
/// One function's text, from its declaration to its closing brace at the type's indent.
func body(_ source: String, _ marker: String) -> String {
    guard let start = source.range(of: marker) else { return "" }
    let rest = source[start.lowerBound...]
    guard let end = rest.range(of: "\n    }") else { return tight(String(rest)) }
    return tight(String(rest[..<end.lowerBound]))
}

let app = try String(contentsOfFile: "Sources/SillMenuBar/AppModel.swift", encoding: .utf8)
let appText = tight(app)
check(appText.contains("case \"microphone.needs-trust\":")
      && appText.contains("self.askPhoneMicrophone(c, session: session)"),
      "a needs-trust asks the existing phone microphone question")

// The arm arrives from the phone while AppShare is in the background: the question must come to
// the front, and only the ignoring form activates an app nobody has touched.
let prompt = tight(try String(contentsOfFile: "Sources/SillMenuBar/MicrophoneTrustPrompt.swift", encoding: .utf8))
check(prompt.contains("NSApp.activate(ignoringOtherApps: true)"),
      "the question activates AppShare (plain activate() is refused with no user interaction)")
if let activate = prompt.range(of: "NSApp.activate(ignoringOtherApps: true)"),
   let modal = prompt.range(of: "question.runModal()") {
    check(activate.lowerBound < modal.lowerBound, "and does it before the modal loop")
} else {
    check(false, "the question activates before running the modal loop")
}

let ask = body(app, "private func askPhoneMicrophone(")
check(ask.contains("c.phoneMicrophonePairingFingerprint(for: session)"),
      "the question is for that pairing")
check(ask.contains("microphoneQuestions.insert(fingerprint).inserted"),
      "one question per pairing while it is open")
check(ask.contains("scheduleMicrophoneQuestion(session: session, fingerprint: fingerprint)"),
      "a needs-trust hands it to the run-loop scheduler")

let question = body(app, "private func scheduleMicrophoneQuestion(")
check(question.contains("c.phoneMicrophoneName(for: session)"),
      "the prompt names the phone as the menu names it")
check(question.contains("MicrophoneTrustPrompt(phone: c.phoneMicrophoneName(for: session), fingerprint: fingerprint)"),
      "it is the existing prompt, for the pairing pin it stores")
check(question.contains("c.remote?.allowMicrophone(fingerprint: fingerprint)"),
      "Allow saves through the grant-allow path")
check(question.contains("Timer(") && question.contains("RunLoop.main.add(timer, forMode: .common)"),
      "the question is scheduled from a run-loop Timer, not the host callback's stack")
check(question.contains(".present()"), "the Timer presents it")
check(!question.contains("Task") && !question.contains("DispatchQueue.main"),
      "present is never started from a Task or a DispatchQueue.main block")
check(!question.contains("phoneMicrophoneArm"),
      "Allow does not arm the phone again; its next arm reads the saved grant")
check(question.contains("c.phoneMicrophonePairingFingerprint(for: session) != nil"),
      "a session gone before the question appears is not asked")
check(question.contains("microphoneQuestionShowing") && question.contains("microphoneQuestionsWaiting"),
      "one alert at a time: another pairing waits for it")
check(question.contains("self.microphoneQuestions.remove(fingerprint) self.scheduleNextMicrophoneQuestion() return"),
      "a skipped question keeps the queue moving")

let next = body(app, "private func scheduleNextMicrophoneQuestion(")
check(next.contains("guard !microphoneQuestionShowing else { return }"),
      "the next waiter starts nothing while an alert is showing")
check(next.contains("scheduleMicrophoneQuestion(session: next.session, fingerprint: next.fingerprint)"),
      "and starts it once none is")

let remote = try String(contentsOfFile: "Sources/SillHost/RemoteAccess.swift", encoding: .utf8)
let allow = body(remote, "package func allowMicrophone(")
check(allow.contains("guard let saved = try? store.readPaired(), saved == paired"),
      "the stored pairing list must still match this Mac's")
check(allow.contains("MicrophoneGrant.allow(fingerprint, devices: &next, store: store)"),
      "the save is MicrophoneGrant.allow, on the whole list")
check(allow.contains("paired = next") && allow.contains("publish()"),
      "the in-memory list changes only after the save, and the pane follows")

let coordinator = try String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift", encoding: .utf8)
let pairing = body(coordinator, "package func phoneMicrophonePairingFingerprint(")
check(pairing.contains("routes[session]?.fingerprint") && pairing.contains("remote?.pairedDevice(for: fingerprint)"),
      "the pairing is the session's paired device")
check(pairing.contains("return device.fingerprint"),
      "and the prompt's pin is PairedDevice.fingerprint")
let pairingWords = pairing.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
check(!pairing.contains("cableDevice") && !pairing.contains("serial") && !pairing.contains("@")
      && !pairingWords.contains("print"),
      "never a cable id, serial, account or email, and the pin is not printed")

if failures == 0 {
    print("mic-trust-prompt: one question per pairing; Allow saved once; Don’t Allow saved nothing; "
          + "the alert names the phone and Return is Don’t Allow; the live needs-trust schedules it on the run loop, "
          + "brought to the front with the ignoring activation.")
} else {
    exit(1)
}
