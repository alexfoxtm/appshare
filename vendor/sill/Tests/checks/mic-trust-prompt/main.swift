// mic-trust-prompt: MicrophoneTrustPrompt against a fake save. One question per pairing: Allow
// saves the grant once, a second Allow does not ask again, and Don't Allow saves nothing and
// leaves the pairing as it was.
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

if failures == 0 {
    print("mic-trust-prompt: one question per pairing; Allow saved once; Don’t Allow saved nothing.")
} else {
    exit(1)
}
