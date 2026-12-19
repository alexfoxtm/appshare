import CoreGraphics
import Foundation

var count = 0
func waits(_ decision: TextInputFocusDebouncer.Decision, _ expected: TimeInterval, _ label: String) {
    guard case .wait(let delay) = decision, abs(delay - expected) < 1e-9 else {
        print("FAIL \(label)")
        exit(1)
    }
    count += 1
}
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    guard condition() else {
        print("FAIL \(label)")
        exit(1)
    }
    count += 1
}

let source = CGRect(x: 100, y: 50, width: 800, height: 600)

// MARK: The wire (kind 225)

check(StreamMessageKind(rawValue: 225) == .textInputFocus, "kind 225 is text focus")
check(StreamMessageKind(rawValue: 227) == nil, "227 is still free")
let text = TextInputFocus(editable: true, frame: .init(x: 12.5, y: 80, width: 240, height: 22))
let serialized = StreamMessage(kind: .textInputFocus, timestamp: 0, isKeyframe: false,
                               payload: Wire.encode(text)).serialized()
check(serialized.first == 225, "text focus kind")
let payload = Data(serialized.dropFirst(StreamMessage.headerLength))
check(TextInputFocus.decode(payload) == text, "round trip")
let json = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] ?? [:]
check(Set(json.keys) == ["type", "editable", "frame"], "exact keys")
check(json["type"] as? String == "textInputFocus", "type name")
check((json["frame"] as? [String: Any]).map { Set($0.keys) == ["x", "y", "width", "height"] } == true, "frame keys")
check(TextInputFocus.decode(Wire.encode(TextInputFocus(editable: false)))?.frame == nil, "no frame is fine")
let noFrame = (try? JSONSerialization.jsonObject(with: Wire.encode(TextInputFocus(editable: true)))) as? [String: Any]
check(noFrame?["frame"] == nil, "a nil frame is left out")
check(TextInputFocus.decode(Data(#"{"editable":true}"#.utf8))?.editable == true, "type may be left out")
check(TextInputFocus.decode(Data(#"{"editable":"yes"}"#.utf8)) == nil, "editable is a bool")
check(TextInputFocus.decode(Data(#"{"type":"textInputFocus"}"#.utf8)) == nil, "editable is required")
check(TextInputFocus.decode(Data(#"{"type":"textInputFocus","editable":true,"frame":{"x":0,"y":0,"width":-1,"height":2}}"#.utf8)) == nil,
      "a negative frame refused")
check(TextInputFocus.decode(Data(#"{"type":"textInputFocus","editable":true,"frame":{"x":0,"y":0,"width":2000000,"height":2}}"#.utf8)) == nil,
      "an out-of-bounds frame refused")
check(TextInputFocus.decode(Data(#"{"type":"textInputFocus","editable":true,"frame":{"x":0,"y":0,"width":1e999,"height":2}}"#.utf8))?.frame == nil,
      "an unreadable or infinite frame is no frame")
let long = String(repeating: "x", count: 600)
check(TextInputFocus.decode(Data("{\"type\":\"\(long)\",\"editable\":true}".utf8)) == nil, "over 512 bytes refused")
check(TextInputFocus.Frame(x: 0, y: 0, width: 0, height: 0).isValid, "a zero size is valid JSON")
check(!TextInputFocus.Frame(x: 0, y: 0, width: 1, height: .nan).isValid, "NaN is not")

// MARK: What takes text

let textRoles = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
for role in textRoles {
    check(TextInputFocusPolicy.takesText(.init(role: role)), "\(role) takes text")
    check(TextInputFocusPolicy.takesText(.init(role: role, bundleID: "com.apple.finder")), "\(role) anywhere")
}
check(!TextInputFocusPolicy.takesText(.init(role: "AXButton")), "a button does not")
check(!TextInputFocusPolicy.takesText(.init(role: nil)), "no role does not")
check(TextInputFocusPolicy.takesText(.init(role: "AXGroup", isEditable: true)), "macOS says editable")
check(!TextInputFocusPolicy.takesText(.init(role: "AXGroup", isEditable: false)), "macOS says not")
check(TextInputFocusPolicy.takesText(.init(role: "AXGroup", bundleID: "com.apple.Terminal")), "a terminal's group")
check(TextInputFocusPolicy.takesText(.init(role: "AXScrollArea", bundleID: "com.googlecode.iterm2")), "iTerm's scroll area")
check(!TextInputFocusPolicy.takesText(.init(role: "AXGroup", bundleID: "com.apple.finder")), "not another app's group")
check(!TextInputFocusPolicy.takesText(.init(role: "AXButton", bundleID: "com.apple.Terminal")), "a terminal's button no")
check(TextInputFocusPolicy.isTerminal("com.mitchellh.ghostty") && !TextInputFocusPolicy.isTerminal(nil), "terminal names")

// MARK: The frame, in the shared source's own space

check(TextInputFocusPolicy.frame(CGRect(x: 120, y: 80, width: 200, height: 20), in: source)
    == TextInputFocus.Frame(x: 20, y: 30, width: 200, height: 20), "moved into the source's space")
check(TextInputFocusPolicy.frame(CGRect(x: -50, y: 40, width: 200, height: 30), in: source)
    == TextInputFocus.Frame(x: 0, y: 0, width: 50, height: 20), "clipped to it")
check(TextInputFocusPolicy.frame(CGRect(x: 20, y: 20, width: 10, height: 10), in: source) == nil, "off it is nil")
check(TextInputFocusPolicy.frame(CGRect(x: 120, y: 80, width: 0, height: 20), in: source) == nil, "no width is nil")
check(TextInputFocusPolicy.frame(CGRect(x: 900, y: 60, width: 10, height: 10), in: source) == nil, "past its right edge")
check(TextInputFocusPolicy.frame(nil, in: source) == nil, "no frame")
check(TextInputFocusPolicy.frame(CGRect(x: 100.14, y: 50.16, width: 10.04, height: 10), in: source)
    == TextInputFocus.Frame(x: 0.1, y: 0.2, width: 10, height: 10), "rounded to 0.1")
check(TextInputFocusPolicy.frame(CGRect(x: 10, y: 10, width: 10, height: 10), in: .zero) == nil, "no source")

// MARK: The message

check(TextInputFocusPolicy.message(.init(role: "AXTextField", frame: CGRect(x: 120, y: 80, width: 200, height: 20)),
                                   in: source, window: nil) == TextInputFocus(editable: true, frame: .init(x: 20, y: 30, width: 200, height: 20)),
      "text on the display")
check(TextInputFocusPolicy.message(.init(role: "AXTextField", frame: CGRect(x: 20, y: 20, width: 10, height: 10)),
                                   in: source, window: nil) == TextInputFocus(editable: false), "text off the display")
check(TextInputFocusPolicy.message(.init(role: "AXButton", frame: source), in: source, window: nil)
    == TextInputFocus(editable: false), "no text")
check(TextInputFocusPolicy.message(.init(role: "AXTextField", frame: CGRect(x: 120, y: 80, width: 200, height: 20),
                                        windowFrame: CGRect(x: 90, y: 40, width: 900, height: 700)),
                                   in: source, window: 7).editable == true, "the shared window")
check(TextInputFocusPolicy.message(.init(role: "AXTextField", frame: CGRect(x: 120, y: 80, width: 200, height: 20),
                                        windowFrame: CGRect(x: 2000, y: 2000, width: 300, height: 300)),
                                   in: source, window: 7) == TextInputFocus(editable: false), "another window")
check(TextInputFocusPolicy.message(.init(role: "AXTextField", frame: CGRect(x: 120, y: 80, width: 200, height: 20)),
                                   in: source, window: 7).editable == true, "an unread window frame is not a refusal")
check(TextInputFocusPolicy.message(.init(role: "AXTextField", isEditable: nil, frame: CGRect(x: 120, y: 80, width: 200, height: 20)),
                                   in: source, window: nil).frame != nil, "a field with no editable flag still takes text")

// MARK: The debounce

let off = TextInputFocus(editable: false)
let on = TextInputFocus(editable: true, frame: .init(x: 1, y: 2, width: 3, height: 4))
let moved = TextInputFocus(editable: true, frame: .init(x: 5, y: 6, width: 3, height: 4))
var debouncer = TextInputFocusDebouncer(sent: off)
check(debouncer.offer(off, at: 0) == .none, "the sent state is never repeated")
check(debouncer.offer(on, at: 0) == .send(on), "a first change goes at once")
check(debouncer.offer(on, at: 0.02) == .none, "a duplicate waits for nothing")
waits(debouncer.offer(off, at: 0.04), 0.06, "inside the interval it waits")
check(debouncer.flush(at: 0.09) == nil, "too early sends nothing")
check(debouncer.flush(at: 0.1) == off, "the newest state goes when the interval ends")
check(debouncer.offer(off, at: 0.2) == .none, "and is the sent one now")
check(debouncer.offer(on, at: 0.3) == .send(on), "after it, at once again")
waits(debouncer.offer(moved, at: 0.32), 0.08, "a moved frame waits")
check(debouncer.flush(at: 0.4) == moved, "and replaces the older one")
// A burst inside one interval sends only its newest state.
var burst = TextInputFocusDebouncer(sent: off)
check(burst.offer(on, at: 0) == .send(on), "burst first")
waits(burst.offer(off, at: 0.01), 0.09, "burst second")
waits(burst.offer(moved, at: 0.02), 0.08, "burst third")
check(burst.flush(at: 0.1) == moved, "only the newest")
// A bounce back to the sent state inside the interval sends nothing at all.
var bounce = TextInputFocusDebouncer(sent: off)
check(bounce.offer(on, at: 0) == .send(on), "bounce first")
waits(bounce.offer(off, at: 0.01), 0.09, "bounce away")
check(bounce.offer(on, at: 0.02) == .none, "bounce back is moot")
check(bounce.flush(at: 0.1) == nil, "nothing to send")
// No sent state: the first state goes at once, whatever it is.
var fresh = TextInputFocusDebouncer()
check(fresh.offer(off, at: 5) == .send(off), "a fresh debouncer sends")
// The end of a state: a false that closes the keyboard, once, dropping any wait.
var ending = TextInputFocusDebouncer(sent: off)
check(ending.stop() == nil, "nothing to close when the client has false")
check(ending.offer(on, at: 0) == .send(on), "on")
waits(ending.offer(moved, at: 0.05), 0.05, "a change waits")
check(ending.stop() == off, "a stop closes what was open")
check(ending.stop() == nil, "and only once")
check(ending.flush(at: 1) == nil, "the wait is gone")
check(ending.offer(off, at: 1) == .none, "the stop's false is the sent one")
// After a lock whose false may not have crossed the gate, resend forgets what the client has.
var afterLock = TextInputFocusDebouncer(sent: off)
check(afterLock.offer(off, at: 0) == .none, "already false")
afterLock.resend()
check(afterLock.offer(off, at: 1) == .send(off), "resend sends the same state again")

print("text-input-focus: \(count) checks passed")
