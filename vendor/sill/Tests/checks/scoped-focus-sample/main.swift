import CoreGraphics
import Foundation

// Drives ScopedFocusSampler, the decision behind each ScopedFocusedKeyboard sample, with a fake clock,
// a fake window check and fake Accessibility answers. `run` stands in for the observer's refresh:
// a sample 100 ms after the tap, and another 100 ms after each sample that asks for one.

var failures = 0
func check(_ condition: Bool, _ label: String) {
    if condition {
        print("ok \(label)")
    } else {
        failures += 1
        print("FAIL \(label)")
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

    /// The observer's `refresh(afterTapAt:)` and the samples that follow, until none asks for another.
    func run(_ sampler: Sampler, tap point: CGPoint? = nil) {
        if let point { sampler.tap(at: point, now: clock) }
        var due = true
        while due, samples < 40 {
            samples += 1
            clock += 0.1
            let outcome = sampler.sample(io)
            if let hint = outcome.publish {
                sent.append((clock, hint))
                note("send " + describe(hint))
            }
            due = outcome.resample
        }
    }

    var texts: [ScopedFieldFocus] { sent.map(\.hint).filter { $0.state == .text } }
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
// at the same times, and no extra samples. These traces hold on the unchanged decision too.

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
    expected += sample(at: "0.800", "target", "context", "focus")
    check(mac.trace == expected, "fast path: a toolbar tap beside the focused editor watches until the tap expires and sends nothing")
}

do {
    let mac = FakeMac()
    mac.focus = .init()
    mac.run(Sampler(scope: scope, requiresTapForFocus: true), tap: inEditor)
    var expected = sample(at: "0.100", "target", "context", "focus", "send none 1")
    for time in ["0.200", "0.300", "0.400", "0.500", "0.600", "0.700", "0.800"] {
        expected += sample(at: time, "target", "context", "focus")
    }
    check(mac.trace == expected, "fast path: a tap on no editor sends none once")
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

if failures > 0 {
    print("\(failures) failed")
    exit(1)
}
print("all passed")
