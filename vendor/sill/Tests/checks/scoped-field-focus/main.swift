import Foundation
import ApplicationServices

var count = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    guard condition() else {
        print("FAIL \(label)")
        exit(1)
    }
    count += 1
}

let generation = UUID()
let scope = generation.uuidString.lowercased()
let hint = ScopedFieldFocus(scope: scope, seq: 2, state: .text,
                            frame: .init(x: 0.2, y: 0.3, width: 0.2, height: 0.2))
let older = ScopedFieldFocus(scope: scope, seq: 1, state: .text)
let protected = ScopedFieldFocus(scope: scope, seq: 3, state: .secure)
var hello = Hello(appVersion: "1", build: "1", protocol: 1)
check(hello.scopedFieldFocus == nil, "legacy hello has no focus capability")
check(hello.mirrorFieldFocus == nil, "legacy field-focus support does not opt in to Mirror keyboard hints")
hello.scopedFieldFocus = ScopedFieldFocus.generation
hello.mirrorFieldFocus = 1
check(Wire.decode(Hello.self, from: Wire.encode(hello))?.scopedFieldFocus == 2, "hello opts in")
check(Wire.decode(Hello.self, from: Wire.encode(hello))?.mirrorFieldFocus == 1, "Mirror keyboard hints have a separate opt-in")
var list = WindowList(macName: "Mac", windows: [], active: .window(1))
list.scopedWindow = true
list.scopedWindowSwitch = scope
check(ScopedFieldFocus.offeredScope(in: list, paired: true) == nil, "legacy list has no offer")
list.scopedFieldFocus = 1
check(ScopedFieldFocus.offeredScope(in: list, paired: true) == nil, "generation one has no generation two offer")
list.scopedFieldFocus = ScopedFieldFocus.generation
check(ScopedFieldFocus.offeredScope(in: list, paired: true) == scope, "paired window scope")
check(ScopedFieldFocus.offeredScope(in: list, paired: false) == nil, "unpaired list refused")
list.locked = true
check(ScopedFieldFocus.offeredScope(in: list, paired: true) == nil, "locked list refused")

let serialized = StreamMessage(kind: .scopedFieldFocus, timestamp: 0, isKeyframe: false,
                               payload: Wire.encode(hint)).serialized()
check(serialized.first == 207, "focus kind")
check(ScopedFieldFocus.decode(Data(serialized.dropFirst(StreamMessage.headerLength))) == hint, "round trip")
check(hint.follows(older, scope: scope), "newer hint")
check(!hint.follows(hint, scope: scope) && !older.follows(hint, scope: scope), "duplicate and stale ignored")
check(!hint.follows(nil, scope: UUID().uuidString.lowercased()), "foreign scope ignored")
check(ScopedFieldFocus.decode(Wire.encode(.init(scope: scope, seq: 0, state: .none) as ScopedFieldFocus)) == nil,
      "nonpositive sequence refused")
check(ScopedFieldFocus.decode(Wire.encode(.init(scope: scope, seq: 1, state: .text,
                                               frame: .init(x: 0.9, y: 0, width: 0.2, height: 0.1)) as ScopedFieldFocus)) == nil,
      "frame outside picture refused")

let backspace = InputEvent.key(hidUsage: 0x2a, down: true, modifiers: 0)
let bytes = hint.encodeInput(backspace) ?? Data()
check(hint.matchesInput(bytes) && Wire.decode(InputEvent.self, from: bytes) == backspace, "bound editing key")
let text = InputEvent.text(String(UnicodeScalar(0x1f600)!))
let textBytes = hint.encodeInput(text) ?? Data()
check(hint.matchesInput(textBytes) && Wire.decode(InputEvent.self, from: textBytes) == text, "bound Unicode text")
check(!older.matchesInput(bytes) && !protected.matchesInput(bytes), "old or different editor refused")
let secureBytes = protected.encodeInput(backspace) ?? Data()
check(protected.matchesInput(secureBytes) && Wire.decode(InputEvent.self, from: secureBytes) == backspace,
      "secure editing key")
let manual = ScopedFieldFocus(scope: scope, seq: 4, state: .none)
let manualBytes = manual.encodeInput(backspace, manual: true) ?? Data()
check(manual.matchesInput(manualBytes) && Wire.decode(InputEvent.self, from: manualBytes) == backspace,
      "manual input round trip")
check(manual.encodeInput(backspace) == nil && !manual.matchesInput(bytes), "manual marker required")
check(hint.encodeInput(backspace, manual: true) == nil && protected.encodeInput(backspace, manual: true) == nil,
      "known editors require a field stamp")
check(!ScopedFieldFocus(scope: scope, seq: manual.seq, state: .text).matchesInput(manualBytes),
      "field rejects manual marker at identical sequence")
check(hint.encodeInput(.key(hidUsage: 0x50, down: true, modifiers: 1 << 17)) != nil, "Shift navigation")
for modifier in [UInt64(1 << 18), 1 << 19, 1 << 20] {
    check(hint.encodeInput(.key(hidUsage: 0x2a, down: true, modifiers: modifier)) != nil, "shortcut accepted")
}
let command: UInt64 = 1 << 20
let option: UInt64 = 1 << 19
let control: UInt64 = 1 << 18
let shift: UInt64 = 1 << 17
check(hint.encodeInput(.key(hidUsage: 0x14, down: true, modifiers: command)) != nil, "Command-Q accepted")
var refused: [(UInt16, UInt64)] = [
    (0x2C, command), (0x2C, command | option), // Spotlight
    (0x2B, command), (0x2B, command | shift), // app switcher
    (0x29, command | option), // Force Quit
    (0x14, command | control), // Lock
    (0x14, command | shift), (0x14, command | option | shift), // Log Out
    (0x52, control), // Mission Control
    (0x51, control), // application windows
    (0x50, control), (0x4F, control), // Spaces
]
for usage in UInt16(0x1E)...UInt16(0x26) { refused.append((usage, control)) } // Spaces, Desktop 1–9
for (usage, modifiers) in refused {
    check(hint.encodeInput(.key(hidUsage: usage, down: true, modifiers: modifiers)) == nil, "system chord refused")
}
check(!ScopedFieldFocus.accepts(.text(String(UnicodeScalar(10)))), "embedded control refused")
check(ScopedPopupClick.roleIsProtected("AXTextField", subrole: "AXSecureTextField", protectedContent: nil),
      "secure text subrole")
check(ScopedPopupClick.roleIsProtected("AXTextField", subrole: nil, protectedContent: true), "protected content")
check(!ScopedPopupClick.roleIsProtected("AXTextArea", subrole: nil, protectedContent: nil), "ordinary editor")

check(ScopedKeyboardDelivery.allowsFocus(hint: .secure, live: .secure, sameEditor: true), "exact secure editor")
check(!ScopedKeyboardDelivery.allowsFocus(hint: .secure, live: .secure, sameEditor: false), "different secure editor")
check(ScopedKeyboardDelivery.allowsFocus(hint: .none, live: .text, sameEditor: false), "manual inside shared window")
check(!ScopedKeyboardDelivery.allowsFocus(hint: .none, live: nil, sameEditor: false), "manual outside shared window")

let app: pid_t = 110
let focused: pid_t = 120
let foreign: pid_t = 130
func allowsOwner(_ owner: pid_t?, elementPID: pid_t = app, eligible: Bool = true) -> Bool {
    ScopedKeyboardDelivery.allowsSecureInput(enabled: true, owner: owner, app: app, focused: elementPID,
                                            eligibleOwner: { _ in eligible })
}
check(allowsOwner(app), "in-process focus and owner")
check(!allowsOwner(focused, elementPID: focused) && !allowsOwner(app, elementPID: focused),
      "out-of-process focus refused under secure input")
check(!allowsOwner(foreign) && !allowsOwner(nil), "foreign or unknown secure input owner")
check(!allowsOwner(app, eligible: false), "ineligible secure input owner")
check(ScopedKeyboardDelivery.eligibleExecutable("passwords"), "Passwords remains eligible")
check(["securityagent", "loginwindow", "coreautha", "authorizationhost", "coreservicesuiagent", "authenticationservicesagent"]
    .allSatisfy { !ScopedKeyboardDelivery.eligibleExecutable($0) }, "authentication agents refused")
check(ScopedKeyboardDelivery.allowsFocus(hint: .text, live: .text, sameEditor: true) && !allowsOwner(foreign),
      "a live text hint cannot override foreign secure input")

let appElement = AXUIElementCreateApplication(app)
let focusElement = AXUIElementCreateApplication(focused)
let foreignElement = AXUIElementCreateApplication(foreign)
func allowsSystemFocus(_ active: AXUIElement?, _ element: AXUIElement?, menuCount: Int? = 0) -> Bool {
    ScopedKeyboardDelivery.allowsSystemFocus(app: app, focusedPID: focused, focused: focusElement,
        read: { _, attribute in attribute == kAXFocusedApplicationAttribute ? active : element }, menuCount: { menuCount })
}
check(allowsSystemFocus(appElement, AXUIElementCreateApplication(focused)) && allowsSystemFocus(focusElement, focusElement),
      "system focus agrees with app-level focus")
check(!allowsSystemFocus(foreignElement, focusElement) && !allowsSystemFocus(appElement, foreignElement),
      "foreign system application or editor refused")
check(!allowsSystemFocus(nil, focusElement) && !allowsSystemFocus(appElement, nil), "system AX read failure refuses")
check(!allowsSystemFocus(appElement, focusElement, menuCount: 1) && !allowsSystemFocus(appElement, focusElement, menuCount: nil),
      "open menu or unavailable window list refuses")

let shiftTab = InputEvent.key(hidUsage: 0x2b, down: true, modifiers: CGEventFlags.maskShift.rawValue)
var ready = true
var reads = 0
var events: [(ScopedKeyboardDelivery.Route, CGEvent)] = []
func attemptPress() -> Int {
    ScopedKeyboardDelivery.post(shiftTab, to: app, layoutOnly: true, canPost: { true }, modifiersClear: { true },
        emit: { route, event in
            events.append((route, event))
            ready = false
        }, ready: {
            reads += 1
            return ready
        }).posted
}
check(attemptPress() == 1 && reads == 1 && events.count == 2, "press releases when readiness changes after keyDown")
check(events[0].0 == .hid && events[1].0 == events[0].0 && events[0].1.type == .keyDown && events[1].1.type == .keyUp
    && events[0].1.getIntegerValueField(.keyboardEventKeycode) == events[1].1.getIntegerValueField(.keyboardEventKeycode)
    && events[0].1.flags == .maskShift && events[1].1.flags.isEmpty, "paired release clears Shift on the same route")
events.removeAll()
check(attemptPress() == 0 && events.isEmpty, "refused press emits neither edge")

func checkPosted(_ input: InputEvent, _ flags: CGEventFlags, _ label: String) {
    events.removeAll()
    ready = true
    let posted = ScopedKeyboardDelivery.post(input, to: app, layoutOnly: true, canPost: { true }, modifiersClear: { true },
        emit: { route, event in
            events.append((route, event))
            ready = false
        }, ready: { ready }).posted
    check(posted == 1 && events.count == 2 && events[0].0 == .hid && events[1].0 == .hid
        && events[0].1.type == .keyDown && events[1].1.type == .keyUp
        && events[0].1.flags == flags && events[1].1.flags.isEmpty, label)
}
checkPosted(.key(hidUsage: 0x2a, down: true, modifiers: CGEventFlags.maskControl.rawValue), .maskControl, "Control Backspace posts as Control")
checkPosted(.key(hidUsage: 0x2a, down: true, modifiers: CGEventFlags.maskAlternate.rawValue), .maskAlternate, "Option Backspace posts as Option")
checkPosted(.key(hidUsage: 0x2a, down: true, modifiers: CGEventFlags.maskCommand.rawValue), .maskCommand, "Command Backspace posts as Command")
checkPosted(.key(hidUsage: 0x06, down: true, modifiers: CGEventFlags.maskCommand.rawValue | CGEventFlags.maskShift.rawValue),
            [.maskCommand, .maskShift], "Command-Shift-C posts both modifiers")
checkPosted(.key(hidUsage: 0x06, down: true, modifiers: command | UInt64(1 << 16)),
            [.maskCommand, .maskAlphaShift], "Command with Caps Lock does not become Shift")
checkPosted(.key(hidUsage: 0x06, down: true, modifiers: command | UInt64(1 << 21)),
            .maskCommand, "Command with the numeric pad does not become Shift")

let publication = ScopedPublication()
let recipient = ObjectIdentifier(publication)
let other = ObjectIdentifier(NSObject())
publication.prepare(.init(generation: generation, recipient: recipient, clipboard: false, microphone: false, control: true))
check(!publication.allows(.scopedFieldFocus, to: recipient, generation: generation), "pending share refused")
check(publication.activate(generation), "share activation")
check(publication.allows(.scopedFieldFocus, to: recipient, generation: generation), "live control recipient")
check(!publication.allows(.scopedFieldFocus, to: other, generation: generation), "other recipient refused")
check(!publication.allows(.scopedFieldFocus, to: recipient, generation: UUID()), "other generation refused")
publication.prepare(.init(generation: generation, recipient: recipient, clipboard: false, microphone: false))
check(publication.activate(generation) && !publication.allows(.scopedFieldFocus, to: recipient, generation: generation),
      "view-only share refused")
print("\(count) checks, 0 failed")
