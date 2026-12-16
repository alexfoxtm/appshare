import AppKit
import CoreGraphics
import Foundation

// End to end, synthetically: the metadata a Mirror viewer and the Mac negotiate
// (Hello tags, WindowList's viewerModes), the viewer's tagged left-button release,
// the host's verification of it, the focused-field sample over a blank
// NSTextField's Accessibility answers, the kind 207 hint on the wire, the
// viewer's rule for opening its keyboard, and the stamped input that comes back.
// No device, no window server, no Accessibility, no network: every AX answer is
// a value, and the only AppKit is the editor classification's own pure rules.

var failures = 0
var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    checks += 1
    guard condition() else {
        failures += 1
        print("FAIL \(label)")
        return
    }
    print("ok \(label)")
}

// MARK: - Synthetic identities

let generation = UUID().uuidString.lowercased()
let controlScope = UUID().uuidString.lowercased()
let pictureScope = UUID().uuidString.lowercased()
let display = UUID().uuidString.lowercased()
let tapA = UUID().uuidString.lowercased()
let tapB = UUID().uuidString.lowercased()
let foreignScope = UUID().uuidString.lowercased()

// MARK: - 1. Hello: the viewer says which hints it can read

do {
    var legacy = Hello(appVersion: "333", build: "357", protocol: 1)
    check(legacy.scopedFieldFocus == nil && legacy.mirrorFieldFocus == nil && legacy.mirrorFieldTap == nil,
          "hello: an older viewer advertises no field focus, Mirror focus or tap echo")

    var hello = Hello(appVersion: "333", build: "357", protocol: 1)
    hello.scopedFieldFocus = ScopedFieldFocus.generation
    hello.mirrorFieldFocus = 1
    hello.mirrorFieldTap = ScopedFieldTap.mirrorGeneration
    hello.viewerModes = ViewerModeState.version
    hello.scopedWindowSwitch = ScopedWindowSwitch.generation
    let read = Wire.decode(Hello.self, from: Wire.encode(hello))
    check(read?.scopedFieldFocus == 2 && read?.mirrorFieldFocus == 1 && read?.mirrorFieldTap == 1,
          "hello: generation 2 field focus, Mirror focus and the tap echo survive the wire")
}

// MARK: - 2. WindowList: the Mirror grant carries the tag beside the control scope

let mirrorGrant = ViewerMirrorState(
    displays: [.init(id: display, name: "Fixture")], display: display, canControl: true,
    controlScope: controlScope, pictureScope: pictureScope, fieldTap: ScopedFieldTap.mirrorGeneration)
let modeState = ViewerModeState(generation: generation, offered: [.mirror], active: .mirror, mirror: mirrorGrant)
var mirrorList = WindowList(macName: "Mac", windows: [], active: .desktop)
mirrorList.scopedWindow = true
mirrorList.scopedWindowSwitch = controlScope
mirrorList.scopedFieldFocus = ScopedFieldFocus.generation
mirrorList.viewerModes = modeState
let readList = Wire.decode(WindowList.self, from: Wire.encode(mirrorList))
let readMirror = readList?.viewerModes?.mirror
check(readMirror?.fieldTap == 1 && readMirror?.controlScope == controlScope && readMirror?.pictureScope == pictureScope,
      "window list: viewerModes.mirror keeps fieldTap 1, the control scope and the picture scope")
check(readList?.viewerModes?.mirrorInputPicture?.control == controlScope
        && readList?.viewerModes?.mirrorInputPicture?.picture == pictureScope,
      "window list: the input picture names the control and picture scopes")

// A tag without the live control scope grants nothing: the viewer has no scope to
// stamp a release with, and the host only lists the tag beside one.
let orphan = ViewerMirrorState(displays: [.init(id: display, name: "Fixture")], display: display,
                               canControl: false, pictureScope: pictureScope, fieldTap: 1)
let orphanModes = ViewerModeState(generation: generation, offered: [.mirror], active: .mirror, mirror: orphan)
check(orphan.valid && orphan.fieldTap == 1 && orphanModes.mirrorInputPicture == nil,
      "window list: fieldTap 1 alone is no echo, because the control scope is what a release is tagged for")

// The app's reader before the tag was added to it (MirrorTransport's MirrorMirrorGrant).
// JSONDecoder ignores keys a type does not name, so the tag is silently lost.
struct LegacyMirrorGrant: Decodable {
    struct Display: Decodable { let id: String; let name: String }
    let displays: [Display]
    let display: String
    let canControl: Bool
    let controlScope: String?
    let pictureScope: String?
}
func echoesTaps(fieldTap: Int?, controlScope: String?) -> Bool {
    fieldTap == ScopedFieldTap.mirrorGeneration && controlScope != nil
}
do {
    let json = try! JSONEncoder().encode(mirrorGrant)
    let legacy = try! JSONDecoder().decode(LegacyMirrorGrant.self, from: json)
    check(legacy.controlScope == controlScope && !echoesTaps(fieldTap: nil, controlScope: legacy.controlScope),
          "reader: an older Mirror grant reader keeps the control scope and drops the fieldTap tag")
    check(echoesTaps(fieldTap: readMirror?.fieldTap, controlScope: readMirror?.controlScope),
          "reader: the current grant reader keeps both, so the echo path can engage")
}

// App Windows' offer is the same metadata through ScopedWindowSwitch.
do {
    var list = WindowList(macName: "Mac", windows: [.init(id: 1, title: "Field", appName: "Fixture",
                                                         bundleID: "test.fixture", width: 400, height: 300)],
                          active: .window(1))
    list.scopedWindow = true
    list.scopedWindowSwitch = controlScope
    check(ScopedFieldFocus.offeredScope(in: list, paired: true) == nil,
          "offer: generation 2 needs scopedFieldFocus in the list")
    list.scopedFieldFocus = ScopedFieldFocus.generation
    check(ScopedFieldFocus.offeredScope(in: list, paired: true) == controlScope,
          "offer: a paired, unlocked list offers the control scope")
    check(ScopedFieldFocus.offeredScope(in: list, paired: false) == nil, "offer: an unpaired list offers nothing")
    list.locked = true
    check(ScopedFieldFocus.offeredScope(in: list, paired: true) == nil, "offer: a locked list offers nothing")
}

// MARK: - 3. The viewer's tagged release and the host's verification

let release = InputEvent.pointer(.leftUp, x: 0.25, y: 0.4)
let down = InputEvent.pointer(.leftDown, x: 0.25, y: 0.4)
func tagged(_ event: InputEvent = release, _ token: String = tapA, _ scope: String = controlScope) -> Data? {
    ScopedFieldTap.taggedMirrorRelease(event, fieldTap: token, scope: scope)
        .map { ScopedWindowSwitch.encode($0, scope: scope) }
}
do {
    let payload = tagged()!
    check(ScopedWindowSwitch.matches(payload, scope: controlScope)
            && ScopedFieldTap.decision(in: payload, expectedScope: controlScope) == .accepted(tapA),
          "release: a tagged left-up under the control scope is accepted with its token")
    check(ScopedFieldTap.decision(in: payload, expectedScope: foreignScope) == .reject,
          "release: another scope's tag is refused")
    check(ScopedFieldTap.taggedMirrorRelease(down, fieldTap: tapA, scope: controlScope) == nil,
          "release: a press is never tagged, only the release is")
    check(ScopedFieldTap.decision(in: Wire.encode(release), expectedScope: controlScope) == .untagged,
          "release: an untagged release is untagged, not refused")
    check(tagged(release, tapA.uppercased()) == nil, "release: an upper-case token is not made")
    var object = try! JSONSerialization.jsonObject(with: payload) as! [String: Any]
    var pointer = object["pointer"] as! [String: Any]
    pointer["fieldTapScope"] = foreignScope
    object["pointer"] = pointer
    let wrongScope = try! JSONSerialization.data(withJSONObject: object)
    check(ScopedFieldTap.decision(in: wrongScope, expectedScope: controlScope) == .reject,
          "release: a token under another fieldTapScope is refused")
}

// MARK: - 4. The focused-field sample over a blank NSTextField

struct Budget { let deadline: TimeInterval }
typealias Sampler = ScopedFocusSampler<Int, Int, Int, Budget>

let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
// What AppKit exposes for a focused NSTextField: the shared field editor is
// the focused element, inset inside the field's bezel (measured on this Mac:
// a 280x26 field has a 272x18 editor at +4,+4).
let fieldRect = CGRect(x: 200, y: 100, width: 280, height: 26)
let editorRect = CGRect(x: 204, y: 104, width: 272, height: 18)
let inEditor = CGPoint(x: 250, y: 110)
let onFieldPadding = CGPoint(x: 250, y: 101)
let editor = 7
let scope = controlScope

final class FakeMac {
    var clock: TimeInterval = 0
    var window: (Int, CGRect)? = (1, bounds)
    var focus = Sampler.Focus(state: .text, editor: editor)
    var frames = [editor: editorRect]
    var admits: (ScopedFieldFocus.State) -> Bool = { _ in true }
    var sent: [(at: TimeInterval, hint: ScopedFieldFocus)] = []
    var samples = 0

    var io: Sampler.IO {
        Sampler.IO(
            now: { self.clock },
            target: { self.window },
            budget: { Budget(deadline: $0) },
            readContext: { window, _ in window },
            readFocus: { _, _ in self.focus },
            frame: { element, _ in self.frames[element] },
            admits: { self.admits($0) })
    }

    var texts: [ScopedFieldFocus] { sent.map(\.hint).filter { $0.state == .text } }
    var sentLog: String {
        sent.isEmpty ? "nothing" : sent.map { "\($0.hint.state.rawValue) \($0.hint.seq)" }.joined(separator: ", ")
    }

    func run(_ sampler: Sampler, tap point: CGPoint? = nil, fieldTap: String? = nil,
             identifiesEditor: Bool = true) {
        if let point {
            sampler.tap(at: point, now: clock, fieldTap: fieldTap, identifiesEditor: identifiesEditor)
        }
        var retry = false
        while samples < 40 {
            samples += 1
            clock += 0.1
            let outcome = retry ? sampler.sample(io, retry: true) : sampler.sample(io)
            retry = true
            if let hint = outcome.publish { sent.append((clock, hint)) }
            guard outcome.resample else { break }
        }
    }
}

func wire(_ hint: ScopedFieldFocus) -> ScopedFieldFocus? {
    let message = StreamMessage(kind: .scopedFieldFocus, timestamp: 0, isKeyframe: false, payload: Wire.encode(hint))
    let serialized = message.serialized()
    guard serialized.first == 207 else { return nil }
    return ScopedFieldFocus.decode(Data(serialized.dropFirst(StreamMessage.headerLength)))
}

do {
    let mac = FakeMac()
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor, fieldTap: tapA)
    let text = mac.texts.first
    check(mac.texts.count == 1 && text?.fieldTap == tapA && text?.state == .text
            && text?.frame != nil && wire(text!) == text,
          "blank field, tap in the editor: one text hint echoing the release's token, frame kept on the wire")
    let backspace = InputEvent.key(hidUsage: 0x2a, down: true, modifiers: 0)
    check(text?.matchesInput(text!.encodeInput(backspace) ?? Data()) == true,
          "blank field: the hint stamps the editing key that comes back")
    var stamped = try! JSONSerialization.jsonObject(with: text!.encodeInput(backspace)!) as! [String: Any]
    stamped["scopedFieldFocusSeq"] = text!.seq + 1
    check(!text!.matchesInput(try! JSONSerialization.data(withJSONObject: stamped)),
          "blank field: an input stamped with another hint's sequence is refused")
}

do {
    // The field editor's frame is the text area, not the control: a tap on the
    // bezel or padding still focuses the NSTextField (the click is injected
    // either way) but is not the tap that opened the editor.
    let mac = FakeMac()
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: onFieldPadding, fieldTap: tapA)
    check(mac.sent.isEmpty && mac.samples > 1,
          "blank field, tap on the field's padding: the click lands, the sample watches until the tap expires and sends nothing")
}

do {
    // A blank field that only exposes range and focus as settable is an AppKit
    // text view by its markers, so the reader refuses it as a typing editor: the
    // hint is none, which closes the keyboard, while the click still lands.
    let appKitMarkers = ScopedPopupClick.appKitMarkersBlockTyping(selectedTextRanges: true,
                                                                  sharedTextUIElements: true)
    let takesText = ScopedPopupClick.acceptsTyping(
        role: "AXTextField", subrole: nil, enabled: true, settableText: false, settableValue: false,
        settableRange: true, settableFocus: true, enabledOmitted: true, appKitTextView: appKitMarkers)
    check(!takesText && ScopedPopupClick.focusHint(protected: false, recognizedEditor: true,
                                                   takesText: takesText) == .none,
          "blank field, range-and-focus only with AppKit markers: no text hint (the keyboard stays down)")
    check(ScopedPopupClick.acceptsTyping(
            role: "AXTextField", subrole: nil, enabled: true, settableText: true, settableValue: true,
            settableRange: true, settableFocus: true, enabledOmitted: true, appKitTextView: appKitMarkers),
          "blank field, selected text settable: a typing editor even with AXEnabled omitted")
    check(ScopedPopupClick.acceptsTyping(
            role: "AXTextField", subrole: nil, enabled: true, settableText: false, settableValue: false,
            settableRange: true, settableFocus: true, enabledOmitted: true, appKitTextView: false),
          "web editor, range and focus settable without AppKit markers: a typing editor")
}

do {
    // A secure field's hint carries no token (kind 207 refuses one on secure),
    // and the strict viewer treats secure as not editable: no keyboard.
    let mac = FakeMac()
    mac.focus = .init(state: .secure, editor: editor)
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor, fieldTap: tapA)
    let hint = mac.sent.last?.hint
    check(hint?.state == .secure && hint?.fieldTap == nil && hint.map(wire) == hint,
          "blank secure field: a secure hint, no token, and the wire keeps it")
    check(ScopedFieldFocus.decode(Wire.encode(ScopedFieldFocus(scope: scope, seq: 9, state: .secure,
                                                               fieldTap: tapA))) == nil,
          "wire: a secure hint never carries a token")
}

do {
    // A re-tap of the same editor sends a fresh hint, still answering the new tap.
    let mac = FakeMac()
    let sampler = Sampler(scope: scope, requiresTapForFocus: true)
    mac.run(sampler, tap: inEditor, fieldTap: tapA)
    mac.run(sampler, tap: inEditor, fieldTap: tapB)
    check(mac.texts.map(\.fieldTap) == [tapA, tapB], "re-tap: the second text answers the second token, never the first")
}

do {
    // The tap is identified by the caller as not naming the editor (a press
    // the host refused): no text hint may open a keyboard for it.
    let mac = FakeMac()
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor, fieldTap: tapA, identifiesEditor: false)
    check(mac.sent.isEmpty, "refused release: a tap that did not identify the editor sends nothing")
}

// MARK: - 5. The viewer's rule for opening its keyboard

/// `StreamClient.mirrorHintAnswersLatestTap`: a Mac that echoes taps opens the
/// keyboard only for the text hint that answers the person's latest release, on
/// its grant and picture; an older Mac keeps the view's own rule.
func viewerOpensKeyboard(_ hint: ScopedFieldFocus, echoesTaps: Bool,
                         latestTap: (token: String, scope: String, picture: String)?,
                         inputScope: String?, picture: String?) -> Bool {
    guard echoesTaps else { return true }
    guard let tap = latestTap, let echo = hint.fieldTap else { return false }
    return echo == tap.token && hint.scope == tap.scope && inputScope == tap.scope && picture == tap.picture
}

do {
    let mac = FakeMac()
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor, fieldTap: tapA)
    let hint = mac.texts.first!
    let tap = (token: tapA, scope: controlScope, picture: pictureScope)
    check(viewerOpensKeyboard(hint, echoesTaps: true, latestTap: tap, inputScope: controlScope, picture: pictureScope),
          "viewer: the hint echoing the latest tap on its grant and picture opens the keyboard")
    check(!viewerOpensKeyboard(hint, echoesTaps: true, latestTap: (tapB, controlScope, pictureScope),
                               inputScope: controlScope, picture: pictureScope),
          "viewer: a hint for another tap does not")
    check(!viewerOpensKeyboard(hint, echoesTaps: true, latestTap: tap, inputScope: foreignScope, picture: pictureScope),
          "viewer: a hint on another grant does not")
    check(!viewerOpensKeyboard(hint, echoesTaps: true, latestTap: tap, inputScope: controlScope, picture: generation),
          "viewer: a hint for another picture does not")
    let untagged = ScopedFieldFocus(scope: scope, seq: hint.seq + 1, state: .text)
    check(!viewerOpensKeyboard(untagged, echoesTaps: true, latestTap: tap, inputScope: controlScope, picture: pictureScope),
          "viewer: a text hint with no token does not open it on a Mac that echoes taps")
    check(viewerOpensKeyboard(untagged, echoesTaps: false, latestTap: nil, inputScope: controlScope, picture: pictureScope),
          "viewer: an older Mac keeps the conservative rule, no token needed")
}

/// `MirrorFocusKeyboard.receiveFieldHint`: the native reader's own filters
/// before the reducer sees a hint: engaged, this control scope, a newer
/// sequence, and for text a committed tap that is this hint's token and has
/// not expired.
func focusKeyboardTakes(_ payload: Data, engaged: Bool, controlScope: String, sequence: inout Int64,
                        latestTap: (token: String, committed: Bool, deadline: TimeInterval)?,
                        now: TimeInterval) -> Bool {
    struct Hint: Decodable {
        enum State: String, Decodable { case text, secure, none }
        let scope: String
        let seq: Int64
        let state: State
        let fieldTap: String?
    }
    guard engaged, payload.count <= 512, let hint = try? JSONDecoder().decode(Hint.self, from: payload),
          hint.scope == controlScope, hint.seq > sequence else { return false }
    sequence = hint.seq
    if hint.state == .text {
        guard let tap = latestTap, tap.committed, tap.token == hint.fieldTap, now < tap.deadline else { return false }
    }
    return true
}

do {
    let mac = FakeMac()
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor, fieldTap: tapA)
    let payload = Wire.encode(mac.texts.first!)
    var sequence: Int64 = 0
    check(focusKeyboardTakes(payload, engaged: true, controlScope: controlScope, sequence: &sequence,
                             latestTap: (tapA, true, 10), now: 1),
          "reader: a committed, current tap's text hint reaches the reducer")
    var repeatSequence: Int64 = sequence
    check(!focusKeyboardTakes(payload, engaged: true, controlScope: controlScope, sequence: &repeatSequence,
                              latestTap: (tapA, true, 10), now: 1),
          "reader: the same sequence again is dropped")
    var uncommitted: Int64 = 0
    check(!focusKeyboardTakes(payload, engaged: true, controlScope: controlScope, sequence: &uncommitted,
                              latestTap: (tapA, false, 10), now: 1),
          "reader: an uncommitted tap drops the text hint")
    var expired: Int64 = 0
    check(!focusKeyboardTakes(payload, engaged: true, controlScope: controlScope, sequence: &expired,
                              latestTap: (tapA, true, 0.5), now: 1),
          "reader: an expired tap drops the text hint")
    var otherScope: Int64 = 0
    check(!focusKeyboardTakes(payload, engaged: true, controlScope: foreignScope, sequence: &otherScope,
                              latestTap: (tapA, true, 10), now: 1),
          "reader: another control scope drops the hint")
    var disengaged: Int64 = 0
    check(!focusKeyboardTakes(payload, engaged: false, controlScope: controlScope, sequence: &disengaged,
                              latestTap: (tapA, true, 10), now: 1),
          "reader: a disengaged focus keyboard drops the hint")
}

// MARK: - 6. The hint is published only to the share's control recipient

do {
    let publication = ScopedPublication()
    let recipient = ObjectIdentifier(publication)
    let other = ObjectIdentifier(NSObject())
    publication.prepare(.init(generation: UUID(uuidString: generation)!, recipient: recipient,
                              clipboard: false, microphone: false, control: true))
    check(!publication.allows(.scopedFieldFocus, to: recipient, generation: UUID(uuidString: generation)!),
          "publication: a pending share sends no field hint")
    check(publication.activate(UUID(uuidString: generation)!),
          "publication: the control share activates")
    check(publication.allows(.scopedFieldFocus, to: recipient, generation: UUID(uuidString: generation)!),
          "publication: the live control recipient gets the hint")
    check(!publication.allows(.scopedFieldFocus, to: other, generation: UUID(uuidString: generation)!),
          "publication: another recipient does not")
    check(!publication.allows(.scopedFieldFocus, to: recipient, generation: UUID()),
          "publication: another generation does not")
    publication.prepare(.init(generation: UUID(uuidString: generation)!, recipient: recipient,
                              clipboard: false, microphone: false))
    check(publication.activate(UUID(uuidString: generation)!)
            && !publication.allows(.scopedFieldFocus, to: recipient, generation: UUID(uuidString: generation)!),
          "publication: a view-only share gets no field hint")

    // A live Mirror capture: its field hint needs the input scope, not just its generation.
    let mirrored = UUID()
    let epoch = UUID()
    publication.prepare(.init(generation: mirrored, recipient: recipient, clipboard: false,
                              microphone: false, mirrorDisplay: 5))
    check(publication.bindCapture(epoch, generation: mirrored) && publication.activateCapture(epoch, generation: mirrored),
          "publication: a Mirror capture goes live")
    check(!publication.allows(.scopedFieldFocus, to: recipient, generation: mirrored),
          "publication: a Mirror capture with no input scope gets no field hint")
    check(publication.setMirrorInput(true, generation: mirrored, epoch: epoch)
            && publication.allows(.scopedFieldFocus, to: recipient, generation: mirrored),
          "publication: a Mirror capture with an input scope gets the field hint")
}

if failures > 0 {
    print("\(failures) failed of \(checks)")
    exit(1)
}
print("all \(checks) passed")
