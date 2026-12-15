import AppKit
import CoreGraphics
import Foundation

// Drives ScopedFocusSampler, the decision behind each ScopedFocusedKeyboard sample, with a fake clock,
// a fake window check and fake Accessibility answers. `run` stands in for the observer's refresh:
// a sample 100 ms after the tap or focus notification, and a retry 100 ms after each sample that asks for one.

var failures = 0
/// A failing case names what its Mac was sent.
func check(_ condition: Bool, _ label: String, _ mac: FakeMac? = nil) {
    if condition {
        print("ok \(label)")
    } else {
        failures += 1
        print("FAIL \(label)" + (mac.map { " (sent: \($0.sentLog))" } ?? ""))
    }
}

struct Budget { let deadline: TimeInterval }
typealias Sampler = ScopedFocusSampler<Int, Int, Int, Budget>

let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
let editorRect = CGRect(x: 200, y: 100, width: 200, height: 24)
let inEditor = CGPoint(x: 245, y: 110)
let onToolbar = CGPoint(x: 600, y: 20)
let editor = 7
let scope = UUID().uuidString.lowercased()

/// The Mac one observer watches: its clock, its window check and its Accessibility answers.
final class FakeMac {
    var clock: TimeInterval = 0
    /// How long each window check takes before it answers.
    var targetDelay: TimeInterval = 0
    /// Answers for the next window checks, in order; then `window`.
    var targetAnswers: [(Int, CGRect)?] = []
    var window: (Int, CGRect)? = (1, bounds)
    /// Runs as each window check finishes, before it answers.
    var duringTarget: () -> Void = {}
    /// How long each Accessibility read takes. A read the budget cannot cover times out at the budget's end.
    var readDelay: TimeInterval = 0
    var focus = Sampler.Focus(state: .text, editor: editor)
    var frames = [editor: editorRect]
    var admits: (ScopedFieldFocus.State) -> Bool = { _ in true }
    /// Runs after each Accessibility read that answered.
    var afterRead: (String) -> Void = { _ in }

    var trace: [String] = []
    var budgets: [TimeInterval] = []
    var sent: [(at: TimeInterval, hint: ScopedFieldFocus)] = []
    var samples = 0
    var targets = 0
    var readsAfterTarget = 0

    func note(_ event: String) { trace.append(String(format: "%.3f ", clock) + event) }

    private func read<T>(_ name: String, _ budget: Budget, _ answer: () -> T?) -> T? {
        readsAfterTarget += 1
        note(name)
        guard clock + readDelay < budget.deadline else {
            clock = max(clock, budget.deadline)
            return nil
        }
        clock += readDelay
        defer { afterRead(name) }
        return answer()
    }

    var io: Sampler.IO {
        Sampler.IO(
            now: { self.clock },
            target: {
                self.targets += 1
                self.readsAfterTarget = 0
                self.note("target")
                self.clock += self.targetDelay
                self.duringTarget()
                return self.targetAnswers.isEmpty ? self.window : self.targetAnswers.removeFirst()
            },
            budget: { deadline in
                self.budgets.append(deadline)
                return Budget(deadline: deadline)
            },
            readContext: { window, budget in
                guard let window else {
                    self.note("context without window")
                    return nil
                }
                return self.read("context", budget) { window }
            },
            readFocus: { _, budget in self.read("focus", budget) { self.focus } ?? Sampler.Focus() },
            frame: { element, budget in self.read("frame", budget) { self.frames[element] } },
            admits: { self.admits($0) })
    }

    /// The observer's `refresh(afterTapAt:)` (a tap) or `refresh()` (a focus notification) and the retries
    /// that follow, until none asks for another.
    func run(_ sampler: Sampler, tap point: CGPoint? = nil, fieldTap: String? = nil, identifiesEditor: Bool = true,
             element: Int? = nil) {
        if let point {
            sampler.tap(at: point, now: clock, fieldTap: fieldTap, identifiesEditor: identifiesEditor, element: element)
        }
        var due = true, retry = false
        while due, samples < 40 {
            samples += 1
            clock += 0.1
            let outcome = retry ? sampler.sample(io, retry: true) : sampler.sample(io)
            retry = true
            if let hint = outcome.publish {
                sent.append((clock, hint))
                note("send " + describe(hint))
            }
            due = outcome.resample
        }
    }

    var texts: [ScopedFieldFocus] { sent.map(\.hint).filter { $0.state == .text } }
    var sentLog: String {
        sent.isEmpty ? "nothing" : sent.map { describe($0.hint) + String(format: " at %.3f", $0.at) }.joined(separator: ", ")
    }
}

func describe(_ hint: ScopedFieldFocus) -> String {
    var text = "\(hint.state.rawValue) \(hint.seq)"
    if let f = hint.frame { text += String(format: " %.3f,%.3f,%.3f,%.3f", f.x, f.y, f.width, f.height) }
    return text
}

/// What goes on the wire: the kind 207 message `sendMirrorFieldFocus` and the window share build.
func wire(_ hint: ScopedFieldFocus) -> ScopedFieldFocus? {
    let bytes = StreamMessage(kind: .scopedFieldFocus, timestamp: 0, isKeyframe: false,
                              payload: Wire.encode(hint)).serialized()
    guard bytes.first == 207 else { return nil }
    return ScopedFieldFocus.decode(Data(bytes.dropFirst(StreamMessage.headerLength)))
}

let textFrame = "0.200,0.125,0.200,0.030"
func sample(at time: String, _ events: String...) -> [String] { events.map { "\(time) \($0)" } }

// 4. The ordinary fast path and a window share decide exactly as before: the same reads, the same hints
// at the same times, and no extra samples. These traces hold on the unchanged decision too, except that a
// retry that comes after its tap expired (0.800 below) no longer reads anything (5 below).

do {
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: true)
    mac.run(sampler, tap: inEditor)
    mac.run(sampler, tap: inEditor)
    mac.run(sampler)
    check(mac.trace == sample(at: "0.100", "target", "context", "focus", "frame", "frame", "send text 1 " + textFrame)
            + sample(at: "0.200", "target", "context", "focus", "frame", "frame", "send text 2 " + textFrame)
            + sample(at: "0.300", "target", "context", "focus"),
          "fast path: an editor tap sends text with its frame, a re-tap sends it again, a focus event alone sends nothing")
    check(mac.sent.allSatisfy { wire($0.hint) == $0.hint && $0.hint.scope == scope }, "fast path: each hint is a valid kind 207 for the scope")
}

do {
    let mac = FakeMac()
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: onToolbar)
    var expected: [String] = []
    for time in ["0.100", "0.200", "0.300", "0.400", "0.500", "0.600", "0.700"] {
        expected += sample(at: time, "target", "context", "focus", "frame")
    }
    check(mac.trace == expected && mac.samples == 8,
          "fast path: a toolbar tap beside the focused editor watches until the tap expires and sends nothing", mac)
}

do {
    let mac = FakeMac()
    mac.focus = .init()
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor)
    var expected = sample(at: "0.100", "target", "context", "focus", "send none 1")
    for time in ["0.200", "0.300", "0.400", "0.500", "0.600", "0.700"] {
        expected += sample(at: time, "target", "context", "focus")
    }
    check(mac.trace == expected && mac.samples == 8, "fast path: a tap on no editor sends none once", mac)
}

do {
    let mac = FakeMac()
    mac.focus = .init(state: .secure, editor: 9)
    mac.frames[9] = editorRect
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor)
    check(mac.trace == sample(at: "0.100", "target", "context", "focus", "frame", "send secure 1"),
          "fast path: a secure field sends secure without a frame")
}

do {
    let mac = FakeMac()
    mac.targetAnswers = [nil]
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor)
    check(mac.trace == sample(at: "0.100", "target", "context without window", "send none 1")
            + sample(at: "0.200", "target", "context", "focus", "frame", "frame", "send text 2 " + textFrame),
          "fast path: a window not yet verified sends none, then text once it is")
}

do {
    let mac = FakeMac()
    mac.admits = { _ in false }
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor)
    check(mac.sent.isEmpty, "fast path: nothing is sent once the share is no longer current")
}

do {
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: false)
    mac.run(sampler)
    mac.run(sampler)
    mac.run(sampler, tap: inEditor)
    mac.focus = .init()
    mac.run(sampler)
    mac.focus = .init(state: .secure, editor: 9)
    mac.run(sampler)
    check(mac.trace == sample(at: "0.100", "target", "context", "focus", "frame", "send text 1 " + textFrame)
            + sample(at: "0.200", "target", "context", "focus")
            + sample(at: "0.300", "target", "context", "focus", "frame", "frame", "send text 2 " + textFrame)
            + sample(at: "0.400", "target", "context", "focus", "send none 3")
            + sample(at: "0.500", "target", "context", "focus", "send secure 4"),
          "window share: focus sends text without a tap, a re-tap sends it again, none and secure follow")
    let starts = [0.1, 0.2, 0.3, 0.4, 0.5]
    check(mac.budgets.count == starts.count && zip(mac.budgets, starts).allSatisfy { abs($0 - $1 - 0.25) < 1e-9 },
          "window share: each sample reads the editor within 0.25 s")
    check(mac.samples == 5, "window share: no sample asks for another")
}

do {
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: false)
    mac.run(sampler, tap: inEditor)
    let opened = mac.sent.count
    mac.run(sampler, tap: inEditor, identifiesEditor: false)
    check(opened == 1 && mac.sent.count == opened && mac.texts.count == 1,
          "window share: a refused tap inside the focused editor does not publish another text hint", mac)
}

do {
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: true)
    mac.run(sampler, tap: inEditor)
    let opened = mac.sent.count
    mac.run(sampler, tap: inEditor, identifiesEditor: false)
    check(opened == 1 && mac.texts.count == 1,
          "mirror: a refused tap inside the focused editor does not publish another text hint", mac)
}

// Overlapping editors. A is focused. The tap names B. Until B actually takes focus, A is not republished.
do {
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: true)
    mac.run(sampler, tap: inEditor, element: editor)
    check(mac.texts.count == 1, "mirror: a tap naming the focused editor reopens its keyboard", mac)
    mac.frames[8] = editorRect
    sampler.tap(at: inEditor, now: mac.clock, element: 8)
    mac.clock += 0.1
    let missed = sampler.sample(mac.io)
    check(missed.publish == nil,
          "executes ScopedFocusSampler.tap and sample: a failed select of another editor does not republish the focused one", mac)
    mac.focus = .init(state: .text, editor: 8)
    mac.clock += 0.1
    let landed = sampler.sample(mac.io)
    check(landed.publish?.state == .text,
          "executes ScopedFocusSampler.sample: the named editor opens the keyboard once it takes focus", mac)
}

do {
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: false)
    mac.run(sampler, tap: inEditor, element: editor)
    sampler.tap(at: inEditor, now: mac.clock, element: editor)
    mac.clock += 0.1
    let again = sampler.sample(mac.io)
    sampler.tap(at: inEditor, now: mac.clock, element: 8)
    mac.clock += 0.1
    let missed = sampler.sample(mac.io)
    check(mac.texts.count == 1 && again.publish?.state == .text && missed.publish == nil,
          "executes ScopedFocusSampler.tap and sample: a window share republishes the named editor and not a different editor the point also covers", mac)
}

// Editor 7 replaces its focused child after the keyboard was dismissed. A failed tap names editor 8.
// The child change must not publish editor 7. Once editor 8 is the focused editor, it may.
do {
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: false)
    mac.focus = .init(state: .text, editor: 7, focused: 71)
    mac.frames[8] = editorRect
    mac.run(sampler)
    mac.focus = .init(state: .text, editor: 7, focused: 72)
    sampler.tap(at: inEditor, now: mac.clock, element: 8)
    mac.clock += 0.1
    let missed = sampler.sample(mac.io)
    check(mac.texts.count == 1 && missed.publish == nil && sampler.focus.editor == 7 && sampler.focus.focused == 72,
          "executes ScopedFocusSampler.tap and sample: a failed tap naming editor 8 does not publish editor 7 when its focused child changed from 71 to 72", mac)
    mac.focus = .init(state: .text, editor: 8, focused: 81)
    mac.clock += 0.1
    let landed = sampler.sample(mac.io)
    check(landed.publish?.state == .text && sampler.focus.editor == 8,
          "executes ScopedFocusSampler.sample: editor 8 opens the keyboard once it takes focus", mac)
}

// Sequence 1 was published for editor 8. Focus moves to editor 7. A failed tap names editor 8 and
// records 7/72 without publishing. The next ordinary sample sees that record and also stays quiet.
// Sequence 1 stays bound to editor 8, so it is not accepted for editor 7. No key event is posted.
do {
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: false)
    mac.focus = .init(state: .text, editor: 8, focused: 81)
    mac.frames[8] = editorRect
    mac.frames[7] = editorRect
    mac.run(sampler)
    let published = sampler.hint
    mac.focus = .init(state: .text, editor: 7, focused: 72)
    sampler.tap(at: inEditor, now: mac.clock, element: 8)
    mac.clock += 0.1
    let missed = sampler.sample(mac.io)
    mac.clock += 0.1
    let ordinary = sampler.sample(mac.io)
    let live = Sampler.Focus(state: .text, editor: 7, focused: 72)
    let payload = published?.encodeInput(.text("a"))
    let stamped = payload.flatMap { published?.matchesInput($0) } == true
    let accepted = published.map {
        ScopedKeyboardDelivery.allowsFocus(hint: $0.state, live: live.state, sameEditor: sampler.bindsInput(live))
    } == true
    let stillBound = sampler.bindsInput(.init(state: .text, editor: 8, focused: 81))
    check(mac.texts.count == 1 && published?.seq == 1 && published?.state == .text
            && missed.publish == nil && ordinary.publish == nil
            && sampler.focus.editor == 7 && sampler.focus.focused == 72
            && sampler.publishedFocus.editor == 8 && sampler.publishedFocus.focused == 81
            && stamped && stillBound && !sampler.bindsInput(live) && !accepted,
          "executes ScopedFocusSampler, the input stamp and allowsFocus: sequence 1 published for editor 8 is not accepted for editor 7 after a failed tap records 7/72", mac)
    mac.focus = .init(state: .text, editor: 8, focused: 81)
    mac.clock += 0.1
    let landed = sampler.sample(mac.io)
    check(landed.publish?.state == .text && landed.publish?.seq == 2 && sampler.focus.editor == 8,
          "executes ScopedFocusSampler.sample: a later focus on editor 8 may still publish", mac)
}

do {
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: false)
    mac.focus = .init(state: .text, editor: editor, focused: 71)
    mac.run(sampler)
    mac.focus = .init(state: .text, editor: editor, focused: 72)
    sampler.tap(at: inEditor, now: mac.clock, element: editor)
    mac.clock += 0.1
    let again = sampler.sample(mac.io)
    check(again.publish?.state == .text && sampler.focus.editor == editor && sampler.focus.focused == 72,
          "executes ScopedFocusSampler.sample: a re-tap of the same editor publishes when its focused child changed", mac)
}

// Editor 0 stays focused. A tap that did not name it publishes nothing. A tap that named it
// publishes text sequence 2. This is the keyboard result for the wrapping-button decisions.
func republish(namesEditor: Bool) -> (opened: Int64, again: Int64?) {
    let mac = FakeMac()
    mac.focus = .init(state: .text, editor: 0, focused: 0)
    mac.frames[0] = editorRect
    let sampler = Sampler(scope: scope, requiresTapForFocus: false)
    mac.run(sampler, tap: inEditor, element: 0)
    let opened = mac.texts.last?.seq ?? -1
    mac.clock += 0.1
    sampler.tap(at: inEditor, now: mac.clock, identifiesEditor: namesEditor, element: namesEditor ? 0 : nil)
    mac.clock += 0.1
    let again = sampler.sample(mac.io)
    return (opened, again.publish?.seq)
}
// The boolean is the host callback, not a value supplied by this fixture. The sampler then
// publishes sequence 2 only when that callback named editor 0.
func hostNamed(point: CGPoint, press: ScopedPopupClick.ActionLookup,
               fieldPress: ScopedPopupClick.ActionLookup = .lacks,
               button: CGRect = CGRect(x: 60, y: 40, width: 16, height: 20)) -> Bool {
    let roles = ["AXTextArea", "AXButton", "AXWebArea"]
    let editor = CGRect(x: 20, y: 25, width: 60, height: 50)
    let answers: [ScopedPopupClick.ActionLookup] = [fieldPress, press, .lacks]
    let pointer: (Int) -> Bool = {
        ScopedPopupClick.authorizesPress(role: roles[$0], subrole: nil, popup: .absent)
    }
    let found = ScopedPopupClick.route(count: roles.count, press: true, lookup: { answers[$0] },
                                       pointerRole: pointer, popup: { _ in .absent })
    let target = ScopedPopupClick.verifiedWebClickTarget(
        roles: roles, routed: found.routed, hitIndex: 0, editorIndex: 0,
        pointerRole: pointer, popup: { _ in .absent },
        point: point, editorFrame: editor,
        elementFrame: { $0 == 1 ? button : ($0 == 0 ? editor : nil) })
    let naming = ScopedPopupClick.exactPointerClickNaming(
        roles: roles, press: answers, pointerRole: [false, false, false],
        routedIndex: target, verifiedHitIndex: 0, verifiedHitOnPath: true, editorIndex: 0,
        point: point, editorFrame: editor, buttonFrame: button)
    let changed = ScopedPopupClick.verifiedEditorRelationshipChanged(
        captured: naming.evidence, freshRoles: roles.map { $0 as String? },
        freshLeafIndex: 0, freshEditorIndex: 0, freshRoutedIndex: target)
    return ScopedPopupClick.finalHitNamesEditor(
        clickSucceeded: true, evidence: naming.evidence, relationshipChanged: changed)
}
let buttonPoint = CGPoint(x: 68, y: 50)
let fieldPoint = CGPoint(x: 38, y: 50)
let outsidePoint = CGPoint(x: 15, y: 50)
let paintedNow = hostNamed(point: buttonPoint, press: .lacks)
let paintedRetry = hostNamed(point: buttonPoint, press: .unread)
let surfaceNow = hostNamed(point: fieldPoint, press: .lacks)
let surfaceRetry = hostNamed(point: fieldPoint, press: .unread)
let outsideNow = hostNamed(point: outsidePoint, press: .lacks)
let listedNow = hostNamed(point: fieldPoint, press: .lists)
let listedRetry = hostNamed(point: fieldPoint, press: .lists)
let chromeNow = hostNamed(point: buttonPoint, press: .lists)
let selfNow = hostNamed(point: fieldPoint, press: .lists, fieldPress: .lists)
let wrappedFrame = CGRect(x: 10, y: 15, width: 80, height: 70)
func paintedApplication<T>(_ control: CGRect, _ body: () -> T) -> T {
    ScopedPopupClick.ApplicationHit.install()
    let client = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    let field = NSTextField(frame: NSRect(x: 20, y: 25, width: 60, height: 50))
    let button = NSButton(frame: control)
    client.addSubview(field)
    client.addSubview(button)
    let result = body()
    button.removeFromSuperview()
    field.removeFromSuperview()
    return result
}
let rightPaint = CGRect(x: 60, y: 40, width: 16, height: 20)
let leftPaint = CGRect(x: 30, y: 40, width: 16, height: 20)
let wrappedChrome = paintedApplication(rightPaint) {
    hostNamed(point: buttonPoint, press: .lacks, button: wrappedFrame)
        || hostNamed(point: buttonPoint, press: .unread, button: wrappedFrame)
        || hostNamed(point: buttonPoint, press: .lists, button: wrappedFrame)
}
let wrappedField = paintedApplication(rightPaint) {
    hostNamed(point: fieldPoint, press: .lacks, button: wrappedFrame)
        && hostNamed(point: fieldPoint, press: .unread, button: wrappedFrame)
        && hostNamed(point: fieldPoint, press: .lists, button: wrappedFrame)
}
let leftField = paintedApplication(leftPaint) {
    hostNamed(point: buttonPoint, press: .lacks, button: wrappedFrame)
        && hostNamed(point: buttonPoint, press: .unread, button: wrappedFrame)
        && hostNamed(point: buttonPoint, press: .lists, button: wrappedFrame)
}
let leftButton = paintedApplication(leftPaint) {
    hostNamed(point: fieldPoint, press: .lacks, button: wrappedFrame)
        || hostNamed(point: fieldPoint, press: .unread, button: wrappedFrame)
        || hostNamed(point: fieldPoint, press: .lists, button: wrappedFrame)
}
let buttonAffordance = republish(namesEditor: paintedNow)
let editableSurface = republish(namesEditor: surfaceNow && surfaceRetry)
let listedField = republish(namesEditor: listedNow && listedRetry)
let knownButton = republish(namesEditor: outsideNow || paintedRetry)
let freshButtonRole = republish(namesEditor: chromeNow)
let unchangedField = republish(namesEditor: selfNow)
let wrappedChromePublication = republish(namesEditor: wrappedChrome)
let wrappedFieldPublication = republish(namesEditor: wrappedField)
let leftFieldPublication = republish(namesEditor: leftField)
let leftButtonPublication = republish(namesEditor: leftButton)
check(buttonAffordance.opened == 1 && buttonAffordance.again == nil
      && editableSurface.opened == 1 && editableSurface.again == 2
      && listedField.opened == 1 && listedField.again == 2
      && knownButton.opened == 1 && knownButton.again == nil
      && freshButtonRole.opened == 1 && freshButtonRole.again == nil
      && unchangedField.opened == 1 && unchangedField.again == 2
      && wrappedChromePublication.opened == 1 && wrappedChromePublication.again == nil
      && wrappedFieldPublication.opened == 1 && wrappedFieldPublication.again == 2
      && leftFieldPublication.opened == 1 && leftFieldPublication.again == 2
      && leftButtonPublication.opened == 1 && leftButtonPublication.again == nil,
      "executes finalHitNamesEditor, ScopedFocusSampler.tap and sample: with editor 0 still focused, a painted button point publishes nothing for a missing or unreadable press, the editable surface publishes text sequence 2, a listed field re-tap publishes sequence 2, the outside point and listed button chrome publish nothing, a field that lists AXPress publishes sequence 2, a reported button publishes nothing, and a reported field publishes sequence 2")

// Static text 0, text area 1, ordinary button 2, popup group 3, web area 4. The group lists
// AXPress or lacks it. A replaced label is the same route: the label is not an input once the
// click stays on the popup. The sink records that click. The sampler sees the host callback.
func popupHost(groupPress: ScopedPopupClick.ActionLookup) -> (target: Int, named: Bool) {
    let roles = ["AXStaticText", "AXTextArea", "AXButton", "AXGroup", "AXWebArea"]
    let press: [ScopedPopupClick.ActionLookup] = [.lacks, .lacks, .lacks, groupPress, .lacks]
    var cache: [Int: Bool] = [:]
    func capability(_ index: Int) -> ScopedPopupClick.PopupCapability {
        index == 3 ? .present : .absent
    }
    func readPointer(_ index: Int) -> Bool {
        let takes = ScopedPopupClick.authorizesPress(role: roles[index], subrole: nil, popup: capability(index))
        cache[index] = takes
        return takes
    }
    let found = ScopedPopupClick.route(count: roles.count, press: true, lookup: { press[$0] },
                                       pointerRole: { readPointer($0) }, popup: { capability($0) })
    let target = ScopedPopupClick.verifiedWebClickTarget(
        roles: roles, routed: found.routed, hitIndex: 0, editorIndex: 1,
        pointerRole: { index in
            ScopedPopupClick.takesPressBeforeReplacement(cached: cache[index]) { readPointer(index) }
        },
        popup: { index in
            _ = ScopedPopupClick.takesPressBeforeReplacement(cached: cache[index]) { readPointer(index) }
            return capability(index)
        })
    let naming = ScopedPopupClick.exactPointerClickNaming(
        roles: roles, press: press,
        pointerRole: roles.indices.map {
            ScopedPopupClick.authorizesPress(role: roles[$0], subrole: nil, popup: capability($0))
        },
        routedIndex: target, verifiedHitIndex: 0, verifiedHitOnPath: false, editorIndex: 1)
    let changed = ScopedPopupClick.verifiedEditorRelationshipChanged(
        captured: naming.evidence, freshRoles: roles.map { $0 as String? },
        freshLeafIndex: target, freshEditorIndex: 1, freshRoutedIndex: target)
    return (target, ScopedPopupClick.finalHitNamesEditor(
        clickSucceeded: true, evidence: naming.evidence, relationshipChanged: changed))
}
var popupSink: [Int] = []
let popupListedHost = popupHost(groupPress: .lists)
let popupListedHostAgain = popupHost(groupPress: .lists)
let popupLacksHost = popupHost(groupPress: .lacks)
let popupLacksHostAgain = popupHost(groupPress: .lacks)
popupSink.append(popupListedHost.target)
popupSink.append(popupListedHostAgain.target)
popupSink.append(popupLacksHost.target)
popupSink.append(popupLacksHostAgain.target)
let popupPublication = republish(namesEditor: popupListedHost.named || popupListedHostAgain.named
                                 || popupLacksHost.named || popupLacksHostAgain.named)
check(popupListedHost.target == 3 && !popupListedHost.named
      && popupListedHostAgain.target == 3 && !popupListedHostAgain.named
      && popupLacksHost.target == 3 && !popupLacksHost.named
      && popupLacksHostAgain.target == 3 && !popupLacksHostAgain.named
      && popupSink == [3, 3, 3, 3]
      && popupPublication.opened == 1 && popupPublication.again == nil,
      "executes route, takesPressBeforeReplacement, verifiedWebClickTarget, finalHitNamesEditor, ScopedFocusSampler.tap and sample: a replaced label and an unchanged label each post once to popup 3, a group that lacks AXPress does the same, editor 1 is not named, and no new text sequence is published")

// The window share's window check takes real time too: it asks the window server for the window's live
// bounds even with the element cached. Its editor reads keep the budget from the sample's start, as before.
// With the review's timings (a 20 ms window check, a context read that takes 222 ms over several reads, a
// 12 ms focus read) the focus read runs out of budget and the share sends none, as e88e6aab did.

do {
    let mac = FakeMac()
    mac.targetDelay = 0.02
    let sampler = Sampler(scope: scope, requiresTapForFocus: false)
    mac.run(sampler)
    mac.run(sampler, tap: inEditor)
    check(mac.sentLog == "text 1 \(textFrame) at 0.120, text 2 \(textFrame) at 0.240" && mac.samples == 2,
          "window share with a 20 ms window check: the same hints", mac)
    check(mac.budgets.count == 2 && abs(mac.budgets[0] - 0.35) < 1e-9 && abs(mac.budgets[1] - 0.47) < 1e-9,
          "window share with a 20 ms window check: each sample's budget runs from its start, window check included", mac)
}

func reviewTimings(_ mac: FakeMac) {
    mac.targetDelay = 0.020
    mac.readDelay = 0.012
    mac.afterRead = { name in if name == "context" { mac.clock += 0.210 } }
}

do {
    let mac = FakeMac()
    reviewTimings(mac)
    mac.run(Sampler(scope: scope, requiresTapForFocus: false))
    check(mac.sentLog == "none 1 at 0.350" && mac.budgets.count == 1 && abs(mac.budgets[0] - 0.35) < 1e-9,
          "window share, window check 20 ms, context 222 ms, focus 12 ms: none, as e88e6aab sends", mac)
}

// A Mirror sample that a focus notification started, with no tap waiting, verifies its window before its budget
// starts too, as a tap's sample does (follow-up for build 294). It used to keep the window share's budget.

do {
    let mac = FakeMac()
    mac.targetDelay = 0.02
    mac.focus = .init()
    mac.run(Sampler(scope: scope, requiresTapForFocus: true))
    check(mac.sentLog == "none 1 at 0.120" && mac.samples == 1 && mac.budgets.count == 1
            && abs(mac.budgets[0] - 0.37) < 1e-9,
          "Mirror focus notification with a 20 ms window check: the budget runs from the window check's end", mac)
}

do {
    let mac = FakeMac()
    reviewTimings(mac)
    mac.run(Sampler(scope: scope, requiresTapForFocus: true))
    check(mac.sentLog == "nothing" && mac.samples == 1 && mac.budgets.count == 1 && abs(mac.budgets[0] - 0.37) < 1e-9,
          "Mirror focus notification, window check 20 ms, context 222 ms, focus 12 ms: the editor is read, "
            + "and an editor without a tap sends nothing (29f33c5d sent none)", mac)
}

// The person types into the editor a tap opened the keyboard for. A focus notification arrives meanwhile (an app
// activation, an editor that re-announces its focus) and the window check now takes 260 ms. The editor is still
// focused, so nothing goes out and the viewer's keyboard stays up. 29f33c5d started the budget before that check,
// read nothing in time, and sent none, which closes a keyboard a hint opened.
do {
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: true)
    mac.run(sampler, tap: inEditor)
    mac.clock = 1
    mac.targetDelay = 0.26
    mac.readDelay = 0.03
    mac.run(sampler)
    check(mac.sentLog == "text 1 \(textFrame) at 0.100" && mac.samples == 2,
          "typing after an editor tap, focus notification with a 260 ms window check: no none, the keyboard stays up",
          mac)
    mac.focus = .init(state: .secure, editor: 9)
    mac.clock = 2
    mac.run(sampler)
    check(mac.sentLog == "text 1 \(textFrame) at 0.100, secure 2 at 2.420",
          "then a password field takes focus with the same slow window check: secure goes out", mac)
}

// A window share keeps its budget from the sample's start, so the same notification there sends none, as before.
do {
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: false)
    mac.run(sampler)
    mac.clock = 1
    mac.targetDelay = 0.26
    mac.run(sampler)
    check(mac.sentLog == "text 1 \(textFrame) at 0.100, none 2 at 1.360" && abs(mac.budgets[1] - 1.35) < 1e-9,
          "window share, focus notification with a 260 ms window check: unchanged, none", mac)
}

// 1. A window check that is slow but succeeds (260 ms in the diagnosis's probe) leaves the editor reads
// their own budget: the tap sends one text hint before it expires. The unchanged decision sent none.

do {
    let mac = FakeMac()
    mac.targetDelay = 0.26
    mac.readDelay = 0.005
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor)
    check(mac.sent.map(\.hint.state) == [.text], "slow window check: the editor tap sends exactly one hint, text", mac)
    check(mac.sent.allSatisfy { $0.at < 0.75 }, "slow window check: the text hint goes out before the tap expires", mac)
    check(mac.texts.allSatisfy { $0.scope == scope && wire($0) == $0 && describe($0) == "text 1 " + textFrame },
          "slow window check: the hint is a valid kind 207 for the scope, with the editor's frame", mac)
    check(mac.samples == 1, "slow window check: no sample after the hint", mac)
}

do {
    let mac = FakeMac()
    mac.targetDelay = 0.26
    mac.readDelay = 0.005
    mac.targetAnswers = [nil]
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor)
    check(mac.sent.map(\.hint.state) == [.none, .text] && mac.sent.allSatisfy { $0.at < 0.75 },
          "slow window check verified on the second sample: text still goes out before the tap expires", mac)
}

// 2. The Mirror control scope ends during that slow window check: no text hint. The scope is the real
// ScopedPublication's Mirror input scope, which the observer's admits check compares.

final class Peer {}
let peer = Peer()
let recipient = ObjectIdentifier(peer)

func mirrorGrant() -> (publication: ScopedPublication, generation: UUID, epoch: UUID, scope: String) {
    let publication = ScopedPublication()
    let generation = UUID(), epoch = UUID()
    publication.prepare(.init(generation: generation, recipient: recipient, clipboard: false, microphone: false,
                              control: true, mirrorDisplay: 1))
    let live = publication.bindCapture(epoch, generation: generation)
        && publication.activateCapture(epoch, generation: generation)
        && publication.setMirrorInput(true, generation: generation, epoch: epoch)
    let scope = live ? publication.mirrorInputScope(for: recipient, generation: generation) : nil
    return (publication, generation, epoch, scope ?? "")
}

func mirrorRun(during change: @escaping (ScopedPublication, UUID, UUID) -> Void) -> FakeMac {
    let grant = mirrorGrant()
    let mac = FakeMac()
    mac.targetDelay = 0.26
    mac.readDelay = 0.005
    mac.duringTarget = { change(grant.publication, grant.generation, grant.epoch) }
    mac.admits = { _ in grant.publication.mirrorInputScope(for: recipient, generation: grant.generation) == grant.scope }
    mac.run(Sampler(scope: grant.scope, requiresTapForFocus: true), tap: inEditor)
    return mac
}

check(!mirrorGrant().scope.isEmpty, "Mirror grant: control on gives an input scope")
do {
    let mac = mirrorRun { _, _, _ in }
    check(mac.texts.count == 1, "Mirror control still on through the slow check: text", mac)
}
do {
    let mac = mirrorRun { _ = $0.setMirrorInput(false, generation: $1, epoch: $2) }
    check(mac.texts.isEmpty && mac.sent.isEmpty, "Mirror control turned off during the slow check: no hint", mac)
}
do {
    let mac = mirrorRun { publication, generation, epoch in
        _ = publication.setMirrorInput(false, generation: generation, epoch: epoch)
        _ = publication.setMirrorInput(true, generation: generation, epoch: epoch)
    }
    check(mac.texts.isEmpty && mac.sent.isEmpty,
          "Mirror control turned off and on during the slow check: no hint for the old scope", mac)
}
do {
    let mac = mirrorRun { publication, generation, _ in publication.revoke(generation) }
    check(mac.texts.isEmpty && mac.sent.isEmpty, "Mirror share revoked during the slow check: no hint", mac)
}

// 3. A window check that hangs past the tap's deadline: nothing is sent late, no Accessibility read
// follows it, and no further sample is scheduled, so the observer gives the main thread back.

do {
    let mac = FakeMac()
    mac.targetDelay = 0.9
    mac.readDelay = 0.005
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor)
    check(mac.sent.isEmpty, "window check past the tap deadline: no hint is sent late", mac)
    check(mac.readsAfterTarget == 0, "window check past the tap deadline: no Accessibility read after it", mac)
    check(mac.samples == 1 && mac.targets == 1, "window check past the tap deadline: no further sample", mac)
}

do {
    let mac = FakeMac()
    mac.targetDelay = 0.9
    mac.targetAnswers = [nil]
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor)
    check(mac.sent.isEmpty && mac.samples == 1, "window check past the tap deadline without a window: no late none", mac)
}

do {
    let mac = FakeMac()
    mac.targetDelay = 0.6
    mac.readDelay = 0.02
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor)
    check(mac.budgets.count == 1 && abs(mac.budgets[0] - 0.75) < 1e-9,
          "window check ending near the deadline: the editor reads end with the tap", mac)
    check(mac.sent.isEmpty && mac.samples == 1,
          "window check ending near the deadline: a tap check cut at the deadline sends nothing", mac)
}

do {
    let mac = FakeMac()
    mac.targetDelay = 0.3
    var frameReads = 0
    mac.afterRead = { name in
        if name == "frame" { frameReads += 1 }
        if frameReads == 2 { mac.clock = 0.76 }
    }
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor)
    check(mac.sent.isEmpty && mac.samples == 1, "an answer that arrives after the tap deadline is dropped", mac)
}

// 5. A tap's hint never goes out after the tap's deadline, wherever the time goes: in the admission check,
// on the way to the network queue's send point, or in a retry that runs after the tap expired.

do {
    // The review's case: the window is verified at 0.749 and the admission check takes 2 ms.
    let mac = FakeMac()
    mac.targetDelay = 0.649
    mac.admits = { _ in mac.clock += 0.002; return true }
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor)
    check(mac.sent.isEmpty && mac.samples == 1, "admission check that ends past the tap deadline (749 ms + 2 ms): no text", mac)
}

do {
    let mac = FakeMac()
    mac.targetDelay = 0.647
    mac.admits = { _ in mac.clock += 0.002; return true }
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor)
    check(mac.sentLog == "text 1 \(textFrame) at 0.749", "admission check that ends before the tap deadline (747 ms + 2 ms): text", mac)
}

do {
    // The sampler hands a tap's hint out with the tap's deadline; the network queue's send point
    // (StreamServer.sendScoped) checks it with ScopedTapDeadline when it gets to the hint.
    let mac = FakeMac()
    mac.targetDelay = 0.64
    let sampler = Sampler(scope: scope, requiresTapForFocus: true)
    sampler.tap(at: inEditor, now: 0)
    mac.clock = 0.1
    let queued = sampler.sample(mac.io)
    check(queued.publish?.state == .text && abs(mac.clock - 0.74) < 1e-9 && queued.deadline == 0.75,
          "send point: a tap's text hint queued at 0.740 carries the tap's 0.750 deadline", mac)
    check(ScopedTapDeadline.allows(queued.deadline, at: 0.749),
          "send point: the hint is sent when the queue reaches it before the deadline")
    check(!ScopedTapDeadline.allows(queued.deadline, at: 0.751),
          "send point: the hint is not sent when the queue reaches it after the deadline")

    let share = Sampler(scope: scope, requiresTapForFocus: false)
    mac.targetDelay = 0
    let shared = share.sample(mac.io)
    mac.focus = .init()
    let noticed = Sampler(scope: scope, requiresTapForFocus: true).sample(mac.io)
    check(shared.publish?.state == .text && shared.deadline == nil && noticed.publish?.state == ScopedFieldFocus.State.none
            && noticed.deadline == nil && ScopedTapDeadline.allows(nil, at: 1e9),
          "send point: a window share's hint and a Mirror focus notification's carry no deadline and always go out", mac)
}

do {
    // The review's case: a toolbar miss at 0.700 asks for a retry; at 0.800 a secure field is focused, and
    // no tap or focus notification came since. The tap has expired, so the retry sends nothing.
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: true)
    sampler.tap(at: onToolbar, now: 0)
    mac.clock = 0.7
    let miss = sampler.sample(mac.io)
    check(miss.publish == nil && miss.resample, "expired tap retry: the toolbar miss at 0.700 asks for a retry", mac)
    mac.focus = .init(state: .secure, editor: 9)
    mac.frames[9] = editorRect
    mac.clock = 0.8
    let reads = mac.trace.count
    let retry = sampler.sample(mac.io, retry: true)
    check(retry.publish == nil && !retry.resample && mac.trace.count == reads,
          "expired tap retry: at 0.800 with a secure field focused it reads nothing and sends no secure", mac)
    mac.run(sampler)
    check(mac.sentLog == "secure 1 at 0.900", "expired tap retry: a focus notification afterwards still sends secure", mac)
}

do {
    // A focus notification before the retry fires replaces it, and its sample publishes as before.
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: true)
    sampler.tap(at: onToolbar, now: 0)
    mac.clock = 0.7
    _ = sampler.sample(mac.io)
    mac.focus = .init(state: .secure, editor: 9)
    mac.run(sampler)
    check(mac.sentLog == "secure 1 at 0.800", "a focus notification in place of an expired retry still sends secure", mac)
}

// 6. Every tap hint carries its tap's deadline to the network queue's send point, and a hint the send point drops
// counts as never sent. `HintPath` stands for one observer, the send point and a viewer: the send point's decision
// is ScopedTapDeadline.admits, its drop report is the observer's (ScopedFocusedKeyboard), and the viewer keeps the
// last hint that follows its previous one (ScopedFieldFocus.follows). The report runs on the main actor after the
// drop (`land`), as the observer's Task does: a withdrawal goes to the observer's real plan
// (ScopedSampleSchedule.reconcile), which here has no sample waiting, so it schedules one 100 ms later, and
// `runDue` runs it. The samples a test steps itself stand for focus notifications.

do {
    // A tap released over no admitted window gets `none` at once (StreamCoordinator.refreshMirrorFieldFocus), bound
    // to the deadline of a tap the host handles at that moment, the same one the sampler gives a tap.
    let released: TimeInterval = 2
    let deadline: TimeInterval? = ScopedTapDeadline.forTap(at: released)
    let sampler = Sampler(scope: scope, requiresTapForFocus: true)
    sampler.tap(at: inEditor, now: released)
    check(deadline == 2.75 && deadline == sampler.tapDeadline,
          "release over no admitted window: the none carries the tap's deadline, 0.75 s after the release")
    check(ScopedTapDeadline.admits(deadline, at: 2.749, dropped: nil),
          "release over no admitted window: the none goes out when the queue reaches it before the deadline")
    check(!ScopedTapDeadline.admits(deadline, at: 2.8, dropped: nil),
          "release over no admitted window: the none is not sent when the queue reaches it at 0.800 s")
}

do {
    var drops = 0
    let sent = ScopedTapDeadline.admits(0.75, at: 0.749, dropped: { drops += 1 })
    let late = ScopedTapDeadline.admits(0.75, at: 0.751, dropped: { drops += 1 })
    let untimed = ScopedTapDeadline.admits(nil, at: 1e9, dropped: { drops += 1 })
    check(sent && !late && untimed && drops == 1, "send point: only a hint it drops after its tap expired is reported")
}

func near(_ time: TimeInterval?, _ expected: TimeInterval) -> Bool { time.map { abs($0 - expected) < 1e-9 } == true }

final class HintPath {
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: true)
    var viewer: ScopedFieldFocus?

    /// One sample at `time`, its hint held before the send point.
    func sample(at time: TimeInterval, retry: Bool = false) -> Sampler.Outcome {
        mac.clock = time
        let outcome = sampler.sample(mac.io, retry: retry)
        if let hint = outcome.publish { mac.sent.append((mac.clock, hint)) }
        return outcome
    }

    /// Drop reports the send point has posted to the main actor and the main actor has not run yet.
    var reports: [Int64] = []
    /// The observer's plan for its next sample, and when the sample it waits for is due, if one is.
    var plan = ScopedSampleSchedule()
    var due: TimeInterval?

    /// The send point gets to the outcome's hint at `time`. A drop posts its report; `land` runs it.
    func queue(_ outcome: Sampler.Outcome, at time: TimeInterval) {
        guard let hint = outcome.publish else { return }
        if ScopedTapDeadline.admits(outcome.deadline, at: time, dropped: { self.reports.append(hint.seq) }),
           let received = wire(hint), received.follows(viewer, scope: scope) {
            viewer = received
        }
    }

    /// The main actor runs the posted drop reports at `time`, as the observer's `reconcile` does.
    func land(at time: TimeInterval) {
        for seq in reports {
            if sampler.withdraw(seq), plan.reconcile() { due = time + 0.1 }
        }
        reports = []
    }

    /// The sample a drop report scheduled, if any, its hint reaching the send point at once.
    @discardableResult
    func runDue() -> Sampler.Outcome? {
        guard let time = due else { return nil }
        due = nil
        return step(at: time, retry: plan.fire())
    }

    /// One sample at `time`, its hint reaching the send point at `queued` (at once by default). A report from that
    /// drop lands on the main actor right away, before any later sample.
    @discardableResult
    func step(at time: TimeInterval, queued: TimeInterval? = nil, retry: Bool = false) -> Sampler.Outcome {
        let outcome = sample(at: time, retry: retry)
        queue(outcome, at: queued ?? time)
        land(at: queued ?? time)
        return outcome
    }

    /// A viewer that holds text from an editor tap at 0, and a tap at 1.000 that waits until 1.750.
    static func afterText(thenTapAt point: CGPoint) -> HintPath {
        let path = HintPath()
        path.sampler.tap(at: inEditor, now: 0)
        path.step(at: 0.1)
        path.sampler.tap(at: point, now: 1)
        return path
    }
}

do {
    // Re-check 1's case: the viewer holds text. A tap on a secure field in the same window at 1.000 is answered at
    // 1.740, and the queue reaches that secure at 1.751, after the tap's deadline, and drops it. A focus
    // notification at 1.850 finds the same secure field and sends it, so the viewer ends at secure.
    let path = HintPath.afterText(thenTapAt: inEditor)
    check(path.viewer?.state == .text, "dropped secure: the viewer starts at text", path.mac)
    path.mac.focus = .init(state: .secure, editor: 9)
    path.mac.frames[9] = editorRect
    let late = path.step(at: 1.74, queued: 1.751)
    check(late.publish?.state == .secure && late.deadline == 1.75 && path.viewer?.state == .text,
          "dropped secure: the tap's secure, queued past its 1.750 deadline, is dropped", path.mac)
    check(near(path.due, 1.851), "dropped secure: the drop report asks the observer for a sample", path.mac)
    let notified = path.step(at: 1.85)
    check(notified.publish?.state == .secure && notified.deadline == nil && path.viewer?.state == .secure,
          "dropped secure: a focus notification afterwards sends secure, and the viewer ends at secure", path.mac)
    check(path.step(at: 1.95).publish == nil,
          "dropped secure: once sent, the same secure field is not sent again", path.mac)
}

do {
    // The same with text to none: a tap at 1.000 where nothing editable has focus is answered at 1.740 with none,
    // which the queue drops at 1.751. The tap's retry at 1.840 comes after its deadline and sends nothing; a focus
    // notification at 1.850 sends none.
    let path = HintPath.afterText(thenTapAt: onToolbar)
    path.mac.focus = .init()
    let late = path.step(at: 1.74, queued: 1.751)
    check(late.publish?.state == ScopedFieldFocus.State.none && late.deadline == 1.75 && late.resample
            && path.viewer?.state == .text,
          "dropped none: the tap's none, queued past its 1.750 deadline, is dropped", path.mac)
    check(path.step(at: 1.84, retry: true).publish == nil, "dropped none: the expired retry sends nothing", path.mac)
    let notified = path.step(at: 1.85)
    check(notified.publish?.state == ScopedFieldFocus.State.none && path.viewer?.state == ScopedFieldFocus.State.none,
          "dropped none: a focus notification afterwards sends none, and the viewer ends at none", path.mac)
}

do {
    // Controls. A secure that reaches the queue in time is sent once: the focus notification sends nothing more.
    let path = HintPath.afterText(thenTapAt: inEditor)
    path.mac.focus = .init(state: .secure, editor: 9)
    path.step(at: 1.74, queued: 1.745)
    check(path.step(at: 1.85).publish == nil && path.viewer?.state == .secure && path.mac.sent.count == 2
            && path.due == nil,
          "secure delivered in time: no drop report, and a focus notification afterwards sends nothing more", path.mac)
}

do {
    // A drop reported after a later hint went out changes nothing: a none from a focus notification at 1.745
    // replaced the secure before the queue got to the secure at 1.751 and dropped it.
    let path = HintPath.afterText(thenTapAt: inEditor)
    path.mac.focus = .init(state: .secure, editor: 9)
    let late = path.sample(at: 1.74)
    path.mac.focus = .init()
    path.step(at: 1.745)
    path.queue(late, at: 1.751)
    path.land(at: 1.752)
    check(late.publish?.state == .secure && path.viewer?.state == ScopedFieldFocus.State.none && path.due == nil
            && path.step(at: 1.85).publish == nil,
          "a drop reported after a later hint went out: no sample is asked for, and nothing is sent again", path.mac)
}

// The report reaches the main actor only after the drop, so the order of a drop and a sample is not fixed. Follow-up
// for build 294: a focus notification's sample is in its window check at 1.850-1.860 when the queue drops the tap's
// hint at 1.855. The notification finds the state the sampler last recorded and skips it as sent; the report lands
// at 1.860, after it. The sample the report asks for then sends the Mac's state, so the viewer's automatic keyboard
// closes (a password field must not keep a normal keyboard with suggestions open).
for state: ScopedFieldFocus.State in [.secure, .none] {
    let path = HintPath.afterText(thenTapAt: state == .secure ? inEditor : onToolbar)
    path.mac.focus = state == .secure ? .init(state: .secure, editor: 9) : .init()
    let late = path.sample(at: 1.74)
    path.mac.targetDelay = 0.01
    path.mac.duringTarget = { path.queue(late, at: 1.855) }
    let notified = path.sample(at: 1.85)
    path.mac.duringTarget = {}
    path.mac.targetDelay = 0
    check(late.publish?.state == state && late.deadline == 1.75 && notified.publish == nil
            && path.reports == [late.publish!.seq] && path.viewer?.state == .text,
          "drop during a notification's sample (\(state.rawValue)): the notification skips the state, the viewer holds text",
          path.mac)
    path.land(at: 1.86)
    let reconciled = path.runDue()
    check(reconciled?.publish?.state == state && reconciled?.deadline == nil && path.viewer?.state == state
            && near(path.mac.sent.last?.at, 1.96),
          "drop during a notification's sample (\(state.rawValue)): the report's sample at 1.960 sends it untimed, "
            + "and the viewer ends at \(state.rawValue)", path.mac)
    check(path.step(at: 2.1).publish == nil && path.due == nil,
          "drop during a notification's sample (\(state.rawValue)): once sent, nothing more", path.mac)
}

do {
    // A still field: no focus notification follows the drop at all. The report alone brings the viewer to secure.
    let path = HintPath.afterText(thenTapAt: inEditor)
    path.mac.focus = .init(state: .secure, editor: 9)
    let late = path.sample(at: 1.74)
    path.queue(late, at: 1.751)
    path.land(at: 1.752)
    let reconciled = path.runDue()
    check(reconciled?.publish?.state == .secure && reconciled?.deadline == nil && path.viewer?.state == .secure,
          "dropped secure with no notification after it: the report's sample sends secure", path.mac)
}

do {
    // The sample a report asks for never opens a keyboard late: `text` still needs a tap that has not expired. The
    // viewer holds none; a tap on the editor at 1.000 is answered at 1.740 with text, which the queue drops at 1.751.
    let path = HintPath()
    path.sampler.tap(at: inEditor, now: 0)
    path.step(at: 0.1)
    path.mac.focus = .init()
    path.step(at: 0.5)
    path.mac.focus = .init(state: .text, editor: editor)
    path.sampler.tap(at: inEditor, now: 1)
    let late = path.step(at: 1.74, queued: 1.751)
    let after = path.runDue()
    check(path.mac.sentLog == "text 1 \(textFrame) at 0.100, none 2 at 0.500, text 3 \(textFrame) at 1.740"
            && late.deadline == 1.75 && after?.publish == nil
            && path.viewer?.state == ScopedFieldFocus.State.none,
          "dropped text: the report's sample sends nothing, and the viewer stays at none", path.mac)
    path.sampler.tap(at: inEditor, now: 2)
    check(path.step(at: 2.1).publish?.state == .text && path.viewer?.state == .text,
          "dropped text: a new tap on the editor sends text", path.mac)
}

// 7. When the observer samples (`ScopedSampleSchedule`). `Observer` runs one observer on a fake main actor with the
// real plan: a tap's message runs as a main-actor job (its click lands, then `refresh(afterTapAt:)`), each sample
// runs 100 ms after the plan starts its wait, the network queue's send point gets to each hint `queueDelay` later,
// and a drop report reaches the main actor as a job of its own. The main actor runs one thing at a time, so a job
// posted while a sample reads runs after that sample.
final class Observer {
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: true)
    var plan = ScopedSampleSchedule()
    /// When the sample the plan waits for is due.
    var due: TimeInterval?
    var viewer: ScopedFieldFocus?
    /// When each sample started.
    var starts: [TimeInterval] = []
    /// How long after its sample each hint reaches the send point.
    var queueDelay: (ScopedFieldFocus) -> TimeInterval = { _ in 0 }
    private var jobs: [(at: TimeInterval, run: () -> Void)] = []

    func post(at time: TimeInterval, _ job: @escaping () -> Void) { jobs.append((time, job)) }

    /// `refresh(afterTapAt:)`, or `refresh()` with no point (a focus notification).
    func refresh(afterTapAt point: CGPoint? = nil) {
        if let point { sampler.tap(at: point, now: mac.clock) }
        if let delay = plan.notify(pendingTapDeadline: point == nil ? sampler.tapDeadline : nil, now: mac.clock) {
            due = mac.clock + delay
        }
    }

    /// The observer's `publishCurrent`, at the time its wait ends.
    private func fire(at time: TimeInterval) {
        mac.clock = max(mac.clock, time)
        due = nil
        let started = mac.clock
        let deadline = sampler.tapDeadline
        let retry = plan.fire()
        starts.append(mac.clock)
        let outcome = sampler.sample(mac.io, retry: retry)
        if let hint = outcome.publish {
            mac.sent.append((mac.clock, hint))
            let at = mac.clock + queueDelay(hint)
            if ScopedTapDeadline.admits(outcome.deadline, at: at, dropped: {
                self.post(at: at) {
                    if self.sampler.withdraw(hint.seq), self.plan.reconcile() { self.due = self.mac.clock + 0.1 }
                }
            }), let received = wire(hint), received.follows(viewer, scope: scope) {
                viewer = received
            }
        }
        if let delay = plan.nextDelay(started: started, finished: mac.clock, tapDeadline: deadline,
                                      needsRetry: outcome.resample) {
            due = mac.clock + delay
        }
    }

    /// Runs the main actor's jobs and due samples in time order, each once the main actor is free, up to `end`.
    func run(until end: TimeInterval) {
        while true {
            let job = jobs.indices.min { jobs[$0].at < jobs[$1].at }
            let jobAt = job.map { jobs[$0].at } ?? .infinity
            let next = min(jobAt, due ?? .infinity)
            guard next <= end else { return }
            if let job, jobAt <= (due ?? .infinity) {
                let run = jobs.remove(at: job).run
                mac.clock = max(mac.clock, jobAt)
                run()
            } else {
                fire(at: next)
            }
        }
    }
}

let password = CGPoint(x: 245, y: 210)
let passwordRect = CGRect(x: 200, y: 200, width: 200, height: 24)

/// The review's replay of 29f33c5d: a tap on a password field at 0 whose lookup ends at 0.684, and a newer tap on
/// the editor whose message reaches the main actor during that lookup, so it runs at 0.684. The password field's
/// secure reaches the send point at 0.769, past its 0.750 deadline, and is dropped; its report lands at 0.769,
/// before the newer tap's sample, which is due at 0.784. That lookup takes 390 ms of window check and 200 ms of
/// editor reads, so it must start on time to answer before its own deadline at 1.434.
func newerTap(slow: Bool) -> Observer {
    let o = Observer()
    o.mac.focus = .init(state: .secure, editor: 9)
    o.mac.frames[9] = passwordRect
    o.mac.targetDelay = 0.575
    o.mac.readDelay = 0.003
    o.queueDelay = { $0.state == .secure ? 0.085 : 0 }
    o.post(at: 0) { o.refresh(afterTapAt: password) }
    o.post(at: 0.6) {
        o.mac.focus = .init(state: .text, editor: editor)
        o.mac.targetDelay = slow ? 0.39 : 0
        o.mac.afterRead = { name in if slow, name == "context" { o.mac.clock += 0.195 } }
        o.refresh(afterTapAt: inEditor)
    }
    o.run(until: 3)
    return o
}

for slow in [true, false] {
    let o = newerTap(slow: slow)
    let kind = slow ? "slow" : "fast"
    check(o.mac.sent.first?.hint.state == .secure && near(o.mac.sent.first?.at, 0.684),
          "newer \(kind) tap: the password field's secure is answered at 0.684", o.mac)
    check(o.starts.count == 2 && near(o.starts.last, 0.784),
          "newer \(kind) tap: the older drop report leaves the newer tap's sample at 0.784, 100 ms after its tap "
            + "(29f33c5d moved it to 0.869)", o.mac)
    check(o.mac.sent.map(\.hint.state) == [.secure, .text] && o.mac.sent.last.map { $0.at < 1.434 } == true
            && o.viewer?.state == .text && o.viewer?.seq == 2,
          "newer \(kind) tap: text reaches the viewer before 1.434, so its keyboard opens", o.mac)
}

do {
    // The review's control: with no newer tap, the dropped secure still reaches the viewer through the report.
    let o = Observer()
    o.mac.focus = .init(state: .secure, editor: 9)
    o.mac.targetDelay = 0.575
    o.mac.readDelay = 0.003
    o.queueDelay = { _ in 0.085 }
    o.post(at: 0) { o.refresh(afterTapAt: password) }
    o.run(until: 3)
    check(o.mac.sent.map(\.hint.state) == [.secure, .secure] && near(o.starts.last, 0.869)
            && o.viewer?.state == .secure && o.mac.sent.last.map { $0.hint.seq == 2 } == true,
          "a dropped secure with no sample waiting: the report's sample at 0.869 sends it again, untimed", o.mac)
}

do {
    // A drop report that lands while the tap's own retry waits: the retry keeps its time and samples as an ordinary
    // sample, so the none the send point dropped reaches the viewer with no focus notification at all.
    let o = Observer()
    o.post(at: 0) { o.refresh(afterTapAt: inEditor) }
    o.post(at: 1) {
        o.mac.focus = .init()
        o.mac.targetDelay = 0.64
        o.mac.readDelay = 0.003
        o.refresh(afterTapAt: onToolbar)
    }
    o.queueDelay = { $0.seq == 2 ? 0.01 : 0 }
    o.run(until: 2.5)
    check(o.mac.sent.map(\.hint.state) == [.text, .none, .none] && o.viewer?.state == ScopedFieldFocus.State.none
            && o.starts.count == 3 && near(o.starts.last, 1.846),
          "a drop report while the tap's retry waits: that sample keeps 1.846 and sends none, untimed", o.mac)
}

do {
    let o = Observer()
    o.mac.focus = .init()
    o.post(at: 0) { o.refresh(afterTapAt: inEditor) }
    o.post(at: 0.690) {
        o.mac.focus = .init(state: .text, editor: editor)
        o.refresh()
    }
    o.run(until: 1)
    check(o.viewer?.state == .text && near(o.mac.sent.last?.at, 0.700),
          "an editor focus notification keeps the read due before the tap expires", o.mac)
}

do {
    let o = Observer()
    o.mac.focus = .init()
    o.post(at: 0) { o.refresh(afterTapAt: inEditor) }
    o.post(at: 0.530) {
        o.mac.focus = .init(state: .text, editor: editor)
        o.mac.frames.removeValue(forKey: editor)
        o.refresh()
    }
    o.post(at: 0.615) { o.mac.frames[editor] = editorRect }
    o.run(until: 1)
    check(o.viewer?.state == .text && near(o.mac.sent.last?.at, 0.630),
          "a frame that settles after the retry is available at the notification's original read", o.mac)
}

for settled in [ScopedFieldFocus.State.secure, .none] {
    let o = Observer()
    o.post(at: 0) { o.refresh(afterTapAt: inEditor) }
    o.post(at: 1) { o.refresh(afterTapAt: onToolbar) }
    o.post(at: 1.690) {
        o.mac.focus = .init(state: settled, editor: settled == .secure ? 9 : nil)
        o.mac.targetDelay = 0.060
        o.refresh()
    }
    o.run(until: 2.5)
    check(o.mac.sent.map(\.hint.state) == [.text, settled] && o.viewer?.state == settled,
          "a window check crossing expiry still reconciles the previous text hint with current focus", o.mac)
}

do {
    // A late password focus notification is handled before the tap expires.
    let o = Observer()
    o.post(at: 0) { o.refresh(afterTapAt: inEditor) }
    o.post(at: 1) { o.refresh(afterTapAt: onToolbar) }
    o.post(at: 1.72) {
        o.mac.focus = .init(state: .secure, editor: 9)
        o.refresh()
    }
    o.run(until: 2.5)
    check(o.mac.sent.map(\.hint.state) == [.text, .secure] && o.mac.sent.last.map { (1.72..<1.75).contains($0.at) } == true
            && o.viewer?.state == .secure,
          "secure focus at 1.720 is sampled before the pending tap expires at 1.750", o.mac)
}

// A window notification at 0.360 must not move the tap's 0.700 retry when an editor settles later.
for (readyAt, notifyEditor, expectedRead) in [(0.690, false, 0.700), (0.690, true, 0.700), (0.718, false, 0.725)] {
    let o = Observer()
    o.mac.focus = .init()
    o.post(at: 0) { o.refresh(afterTapAt: inEditor) }
    o.post(at: 0.360) {
        o.mac.focus = .init(state: .text, editor: editor)
        o.mac.frames.removeValue(forKey: editor)
        o.refresh()
    }
    o.post(at: readyAt) {
        o.mac.frames[editor] = editorRect
        if notifyEditor { o.refresh() }
    }
    o.run(until: 1)
    check(o.viewer?.state == .text && near(o.mac.sent.last?.at, expectedRead),
          "window focus settles between retries; the tap reads the frame at \(expectedRead) (second notice: \(notifyEditor))", o.mac)
}

do {
    // +640 schedules +740. +730 reads immediately before the frame exists at +737. The +740 read
    // still finds the editor, and the newer notice keeps a settled check after it.
    let o = Observer()
    o.mac.focus = .init()
    o.post(at: 0) { o.refresh(afterTapAt: inEditor) }
    o.post(at: 0.640) { o.refresh() }
    o.post(at: 0.730) {
        o.mac.focus = .init(state: .text, editor: editor)
        o.mac.frames.removeValue(forKey: editor)
        o.refresh()
    }
    o.post(at: 0.737) { o.mac.frames[editor] = editorRect }
    o.run(until: 1.2)
    let text = o.mac.sent.filter { $0.hint.state == .text }
    check(text.count == 1 && near(text.first?.at, 0.740) && o.viewer?.state == .text
            && o.starts.contains { near($0, 0.700) } && o.starts.contains { near($0, 0.725) }
            && o.starts.contains { near($0, 0.730) } && o.starts.contains { near($0, 0.740) }
            && o.starts.contains { near($0, 0.830) },
          "a +730 notice keeps the +740 read that finds the frame at +737", o.mac)
}

do {
    // The first notice's settled read is already past expiry. The +730 read cannot extend the tap.
    let o = Observer()
    o.mac.focus = .init()
    o.post(at: 0) { o.refresh(afterTapAt: inEditor) }
    o.post(at: 0.655) { o.refresh() }
    o.post(at: 0.730) {
        o.mac.focus = .init(state: .text, editor: editor)
        o.mac.frames.removeValue(forKey: editor)
        o.refresh()
    }
    o.post(at: 0.737) { o.mac.frames[editor] = editorRect }
    o.run(until: 1.2)
    check(o.mac.sent.allSatisfy { $0.hint.state != .text } && o.viewer?.state != .text,
          "a settled read due after expiry is not kept as a late text sample", o.mac)
}

do {
    // The plan itself.
    var plan = ScopedSampleSchedule()
    check(plan.notify() == ScopedSampleSchedule.delay && plan.waiting && !plan.fire() && !plan.waiting, "plan: a notification's sample is ordinary")
    check(plan.resample() && plan.retry && plan.fire() && !plan.waiting && !plan.retry,
          "plan: a retry after a sample starts a wait of its own, and samples as a retry")
    _ = plan.resample()
    check(plan.notify() == ScopedSampleSchedule.delay && !plan.retry && !plan.fire(), "plan: a notification restarts a waiting retry as ordinary")
    _ = plan.notify()
    check(!plan.resample() && !plan.retry && !plan.fire(), "plan: a retry never replaces a waiting sample")
    check(plan.reconcile() && plan.waiting && !plan.fire(), "plan: a drop report with nothing waiting starts a wait")
    _ = plan.notify()
    check(!plan.reconcile() && plan.waiting && !plan.fire(), "plan: a drop report keeps a waiting sample's time")
    _ = plan.resample()
    check(!plan.reconcile() && !plan.retry && plan.waiting && !plan.fire(),
          "plan: a drop report keeps a waiting retry's time and makes it ordinary")
    check(ScopedSampleSchedule.delay == 0.1, "plan: each sample waits 100 ms")
}

// 8. The Mirror window element (`ScopedProvedWindow`): validated once per sample, proved again only when the kept
// element no longer validates, and a proof that does not validate is not kept.
do {
    var window = ScopedProvedWindow<Int>()
    var proofs = 0, validations = 0
    var valid: Set<Int> = [4]
    var proof: Int? = 4
    func proveOnce() -> Int? {
        window.current(prove: { proofs += 1; return proof }, valid: { validations += 1; return valid.contains($0) })
    }
    check(proveOnce() == 4 && proofs == 1 && validations == 1, "window element: the first sample proves and validates it")
    check(proveOnce() == 4 && proofs == 1 && validations == 2,
          "window element: a later sample validates the kept element once (29f33c5d validated it twice)")
    valid = [5]
    proof = 5
    check(proveOnce() == 5 && proofs == 2 && validations == 4 && window.element == 5,
          "window element: one that no longer validates is proved again")
    valid = []
    check(proveOnce() == nil && window.element == nil && proofs == 3,
          "window element: a proof that does not validate answers nil and is not kept")
    proof = nil
    check(proveOnce() == nil && proofs == 4 && validations == 6, "window element: no proof answers nil")
}

// 9. Tagged Mirror releases (`ScopedFieldTap.mirrorGeneration`): the text hint a release finds in an editor echoes
// that release's token, and only that one, so a viewer can tell which tap an answer belongs to.
let tapA = UUID().uuidString.lowercased(), tapB = UUID().uuidString.lowercased(), tapC = UUID().uuidString.lowercased()
do {
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: true)
    mac.run(sampler, tap: inEditor, fieldTap: tapA)
    mac.run(sampler, tap: inEditor, fieldTap: tapB)
    mac.run(sampler, tap: inEditor)
    check(mac.texts.map(\.fieldTap) == [tapA, tapB, nil] && mac.sent.allSatisfy { wire($0.hint) == $0.hint },
          "tagged releases: each editor tap's text echoes its own token on the wire, an untagged tap's echoes none", mac)
}
do {
    // An editor release, then a toolbar release before the editor's sample: the toolbar tap's sample sends nothing,
    // and the next editor tap's text echoes that tap, never an earlier one. Kind 207 carries a token only on text.
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: true)
    sampler.tap(at: inEditor, now: mac.clock, fieldTap: tapA)
    sampler.tap(at: onToolbar, now: mac.clock, fieldTap: tapB)
    mac.clock += 0.1
    let toolbar = sampler.sample(mac.io)
    mac.run(sampler, tap: inEditor, fieldTap: tapC)
    mac.focus = .init()
    mac.run(sampler, tap: onToolbar, fieldTap: tapA)
    let none = ScopedFieldFocus(scope: scope, seq: 9, state: .none, fieldTap: tapA)
    let upper = ScopedFieldFocus(scope: scope, seq: 9, state: .text, fieldTap: tapA.uppercased())
    check(toolbar.publish == nil && mac.texts.map(\.fieldTap) == [tapC]
            && mac.sent.filter { $0.hint.state != .text }.allSatisfy { $0.hint.fieldTap == nil }
            && ScopedFieldFocus.decode(Wire.encode(none)) == nil && ScopedFieldFocus.decode(Wire.encode(upper)) == nil,
          "tagged releases: an earlier tap's token never answers a later tap, and none carries no token", mac)
}

if failures > 0 {
    print("\(failures) failed")
    exit(1)
}
print("all passed")
