import CoreGraphics
import Foundation

var count = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    guard condition() else {
        print("FAIL \(label)")
        exit(1)
    }
    count += 1
}

let app = CGRect(x: 400, y: 40, width: 700, height: 500)
let card = CGRect(x: 40, y: 80, width: 260, height: 200)
let prompt = "1Password is trying to unlock. Touch ID or enter your password to continue with 1Password."

func window(_ id: UInt32, _ pid: Int32, _ executable: String, _ frame: CGRect, chrome: Bool = false,
            alpha: Double = 1) -> RelatedUnlockDialog.Window {
    RelatedUnlockDialog.Window(id: id, pid: pid, executable: executable, frame: frame, alpha: alpha,
                               onScreen: true, systemChrome: chrome)
}

let dialog = window(7, 50, "coreautha", card)
let shared = window(3, 20, "1password", app)
let buttons: [RelatedUnlockDialog.Control] = [
    .prompt(text: "1Password is trying to unlock."),
    .prompt(text: "Touch ID or enter your password to continue with 1Password."),
    .button(title: "Use Mac Password..."),
    .button(title: "Cancel"),
    .passwordField(enabled: true),
]

func decide(_ windows: [RelatedUnlockDialog.Window], appName: String = "1Password",
            controls: [RelatedUnlockDialog.Control]? = buttons) -> RelatedUnlockDialog.Decision {
    RelatedUnlockDialog.decide(appName: appName, sharedPID: 20, sharedWindowID: 3, windowsFrontToBack: windows) { id in
        id == 7 ? controls : nil
    }
}

let open = decide([dialog, shared])
guard case .admit(let admitted) = open else {
    print("FAIL the unlock card is admitted")
    exit(1)
}
count += 1
check(admitted.windowID == 7 && admitted.pid == 50, "the card is the dialog, not the shared window")
check(admitted.useMacPassword == "Use Mac Password..." && admitted.cancel == "Cancel",
      "the phone can see Use Mac Password and Cancel")
check(admitted.passwordField, "the card's password field is the one already on it")
check(admitted.prompt.contains("trying to unlock") && admitted.prompt.contains("continue with 1Password"),
      "the prompt is the card's own text")
check(RelatedUnlockDialog.keepsCurrentShare(sharedWindowID: 3, open), "the current share stays the app window")
check(RelatedUnlockDialog.typingAllowed(admitted: admitted, secureInputEnabled: true, secureInputOwner: 50),
      "typing is allowed into that field while the card owns secure input")
check(!RelatedUnlockDialog.typingAllowed(admitted: admitted, secureInputEnabled: true, secureInputOwner: 20),
      "the shared app owning secure input is not this field")
check(!RelatedUnlockDialog.typingAllowed(admitted: admitted, secureInputEnabled: false, secureInputOwner: 50),
      "typing waits until the field is taking secure input")

let covered = window(9, 80, "safari", CGRect(x: 20, y: 60, width: 300, height: 240))
let coveredDecision = decide([covered, dialog, shared])
check({ if case .refuse = coveredDecision { return true }; return false }(), "a window covering the card is refused")
check(RelatedUnlockDialog.keepsCurrentShare(sharedWindowID: 3, coveredDecision), "a cover does not replace the share")

let behind = window(11, 81, "notes", CGRect(x: 20, y: 60, width: 300, height: 240))
let behindDecision = decide([dialog, behind, shared])
check({ if case .admit = behindDecision { return true }; return false }(), "a window behind the card is not a cover")

let dock = window(2, 4, "dock", CGRect(x: 0, y: 0, width: 1400, height: 900), chrome: true)
let dockDecision = decide([dock, dialog, shared])
check({ if case .admit = dockDecision { return true }; return false }(), "Dock chrome over the card is not a cover")

let appCover = decide([window(3, 20, "1password", CGRect(x: 30, y: 70, width: 400, height: 300)), dialog])
check({ if case .refuse = appCover { return true }; return false }(), "the shared window covering the card is refused")

let faded = decide([window(9, 80, "safari", covered.frame, alpha: 0), dialog, shared])
check({ if case .admit = faded { return true }; return false }(), "a fully transparent window is not a cover")

let mail = decide([dialog, shared], controls: [
    .prompt(text: "Mail is trying to unlock. Touch ID or enter your password to continue with Mail."),
    .button(title: "Use Mac Password…"),
    .button(title: "Cancel"),
    .passwordField(enabled: true),
])
check({ if case .refuse = mail { return true }; return false }(), "a card for another app is refused")

let helper = decide([dialog, shared], controls: [
    .prompt(text: "1Password Helper is trying to unlock."),
    .button(title: "Use Mac Password..."),
    .button(title: "Cancel"),
])
check({ if case .refuse = helper { return true }; return false }(), "a longer app name is not this app")

let agent = decide([window(7, 50, "securityagent", card), shared])
check({ if case .refuse = agent { return true }; return false }(), "SecurityAgent is not this card")
let second = decide([dialog, window(8, 51, "coreautha", CGRect(x: 20, y: 300, width: 200, height: 160)), shared])
check({ if case .refuse = second { return true }; return false }(), "two unlock cards are refused")
check({ if case .refuse = decide([shared]) { return true }; return false }(), "the share alone has no card")
check({ if case .refuse = decide([dialog, shared], controls: nil) { return true }; return false }(),
      "an unreadable card is refused")
check({ if case .refuse = decide([dialog, shared], appName: " ") { return true }; return false }(),
      "an unnamed share is refused")

let passwordStep = decide([dialog, shared], controls: [
    .prompt(text: "Enter your password to continue with 1Password."),
    .button(title: "Cancel"),
    .passwordField(enabled: true),
])
guard case .admit(let field) = passwordStep else {
    print("FAIL the password step of the same card is admitted")
    exit(1)
}
count += 1
check(field.useMacPassword == nil && field.cancel == "Cancel" && field.passwordField,
      "the password step keeps Cancel and the field")
check(RelatedUnlockDialog.keepsCurrentShare(sharedWindowID: 3, passwordStep), "the password step leaves the share")

let helperContinue = decide([dialog, shared], controls: [
    .prompt(text: "Enter your password to continue with 1Password Helper."),
    .button(title: "Cancel"),
    .passwordField(enabled: true),
])
check({ if case .refuse = helperContinue { return true }; return false }(),
      "continue with a longer name is refused")

let waiting = decide([dialog, shared], controls: [
    .prompt(text: prompt),
    .button(title: "Use Mac Password…"),
    .button(title: "Cancel"),
    .passwordField(enabled: false),
])
guard case .admit(let buttonsOnly) = waiting else {
    print("FAIL the card is shown before its field is ready")
    exit(1)
}
count += 1
check(buttonsOnly.useMacPassword == "Use Mac Password…" && buttonsOnly.cancel == "Cancel" && !buttonsOnly.passwordField,
      "Use Mac Password and Cancel show while the field is not ready")
check(!RelatedUnlockDialog.typingAllowed(admitted: buttonsOnly, secureInputEnabled: true, secureInputOwner: 50),
      "typing is refused until the card's field is enabled")

let scope = UUID().uuidString.lowercased()
let target = UUID().uuidString.lowercased()
let show = UnlockDialog.show(scope: scope, target: target, prompt: admitted.prompt,
                            useMacPassword: admitted.useMacPassword, cancel: admitted.cancel, passwordField: true)
check(show.isValid && UnlockDialog.decode(show.encoded) == show, "show round trip")
check(!String(decoding: show.encoded, as: UTF8.self).contains("q"), "the shown card does not carry typed text")
guard let typed = show.encodeInput(.text("q")),
      Wire.decode(InputEvent.self, from: typed) == .text("q"),
      ScopedWindowSwitch.matches(typed, scope: scope),
      UnlockDialog.matches(typed, scope: scope, target: target), UnlockDialog.tagged(typed) else {
    print("FAIL keystrokes are stamped for the card's field")
    exit(1)
}
count += 1
check(!UnlockDialog.tagged(show.encoded), "the card itself is not a keystroke")
check(UnlockDialog.tagged(Data("{\"unlockDialog\":1}".utf8)) && !UnlockDialog.matches(Data("{\"unlockDialog\":1}".utf8), scope: scope, target: target),
      "a bad stamp is not this card")
let hide = UnlockDialog.hide(scope: scope)
check(hide.isValid && UnlockDialog.decode(hide.encoded) == hide, "hide round trip")
let press = UnlockDialog.press(scope: scope, target: target, button: .useMacPassword)
check(press.isValid && UnlockDialog.decode(press.encoded) == press, "press round trip")
check(UnlockDialog.decode(UnlockDialog(op: .press, scope: scope, target: target, prompt: "secret", button: .cancel).encoded) == nil,
      "a press cannot carry text")
var hello = Hello(appVersion: "1", build: "1", protocol: 1)
check(hello.unlockDialog == nil, "an older hello does not opt in")
hello.unlockDialog = UnlockDialog.generation
check(Wire.decode(Hello.self, from: Wire.encode(hello))?.unlockDialog == 2, "hello opts in to the card")
check(StreamMessageKind(rawValue: 221) == .unlockDialog, "kind 221 is the card")

print("unlock dialog: \(count) checks")
