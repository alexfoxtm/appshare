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
    func run(_ sampler: Sampler, tap point: CGPoint? = nil) {
        if let point { sampler.tap(at: point, now: clock) }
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

// A Mirror sample that a focus notification started, with no tap waiting, keeps that budget as well.

do {
    let mac = FakeMac()
    mac.targetDelay = 0.02
    mac.focus = .init()
    mac.run(Sampler(scope: scope, requiresTapForFocus: true))
    check(mac.sentLog == "none 1 at 0.120" && mac.samples == 1 && mac.budgets.count == 1
            && abs(mac.budgets[0] - 0.35) < 1e-9,
          "Mirror focus notification with a 20 ms window check: the budget runs from the sample's start", mac)
}

do {
    let mac = FakeMac()
    reviewTimings(mac)
    mac.run(Sampler(scope: scope, requiresTapForFocus: true))
    check(mac.sentLog == "none 1 at 0.350" && mac.samples == 1,
          "Mirror focus notification, window check 20 ms, context 222 ms, focus 12 ms: none, as e88e6aab sends", mac)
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
// drop (`land`), as the observer's Task does: a withdrawal that asks for a sample schedules an ordinary one 100 ms
// later (`refresh()`), and `runDue` runs it.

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
    /// When the sample the observer scheduled after a drop report is due, if one is.
    var due: TimeInterval?

    /// The send point gets to the outcome's hint at `time`. A drop posts its report; `land` runs it.
    func queue(_ outcome: Sampler.Outcome, at time: TimeInterval) {
        guard let hint = outcome.publish else { return }
        if ScopedTapDeadline.admits(outcome.deadline, at: time, dropped: { self.reports.append(hint.seq) }),
           let received = wire(hint), received.follows(viewer, scope: scope) {
            viewer = received
        }
    }

    /// The main actor runs the posted drop reports at `time`, as the observer's report does: it withdraws the hint,
    /// and when the sampler asks for a sample, `refresh()` schedules an ordinary one 100 ms later.
    func land(at time: TimeInterval) {
        for seq in reports {
            if sampler.withdraw(seq) { due = time + 0.1 }
        }
        reports = []
    }

    /// The sample a drop report scheduled, if any, its hint reaching the send point at once.
    @discardableResult
    func runDue() -> Sampler.Outcome? {
        guard let time = due else { return nil }
        due = nil
        return step(at: time)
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

if failures > 0 {
    print("\(failures) failed")
    exit(1)
}
print("all passed")
