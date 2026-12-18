import Foundation
import CoreGraphics

// The first-run tour of the stream screen (docs/first-run-walkthrough-plan.md): the rules, pure.
// What each layout's tour teaches and where it points, when it shows by itself, what it remembers,
// where it goes after a rotation, where its card sits, and every word it says. Foundation and
// CoreGraphics only, so it compiles with swiftc beside the pure files whose words it borrows (the switches'
// titles: TouchHold, PhoneKeyRow, PhoneKeyboardLift, FullScreenPolicy; Tests/checks/tour). TourOverlay.swift
// draws it, StreamScreen feeds it.
//
// Version 3 has two parts: the basics for the viewer in use and one What's New card for updates.
// Replace the What's New rows and raise the tour version together when updating that card.

// MARK: - Steps, layouts and targets

/// One card of the tour: what it teaches. `allCases` is the tour's order, where things are: the
/// picture first, then the bar from left to right, then Settings at its end, then down the laptop
/// half; What's New, which is no part of the screen, last. The basics are `TourPolicy.steps`; What's
/// New is owed apart from them (`TourPolicy.owed`), saved as "whatsNew" in `Sill.tourSeen` once
/// passed, and cleared from it when a release brings a new one (`TourPolicy.upgraded`). Tour version
/// 2's "sharing" (the clipboard's and the sound's card, 0.6) is gone: a saved name this build does not
/// know is ignored.
enum TourTopic: String, CaseIterable, Comparable {
    case touch, bar, settings, laptop, whatsNew

    static func < (a: TourTopic, b: TourTopic) -> Bool { a.rank < b.rank }
    private var rank: Int { TourTopic.allCases.firstIndex(of: self) ?? 0 }
}

/// The layouts the tour knows: the bar over the picture (the Duo's inner and outer displays on
/// their side, phones and iPads held sideways); the laptop layout's halves held upright (the Duo's
/// inner display, an iPad, an iPad window narrower than 600 pt), the window bar and the keys under
/// the picture's half; and a phone held upright (`PhonePortraitLayout`: the picture in a 16:10 pane
/// at the top, then row 1 with Apps, Aa, Keyboard, Desktop and Settings, the thumbnails, six keys
/// and the trackpad; the Duo's outer display upright too). A phone with Larger Picture in effect (the
/// switch on while a window streams: no thumbnails, a taller picture) is still `.phone` to the rule,
/// so switching it, or a switch between the Desktop and a window that brings it or takes it away, is
/// no turn; only its bar card's targets and words differ (`thumbnails`).
enum TourLayout: String, Hashable {
    case landscape, portrait, phone

    /// Held upright: the halves or a phone's rows, both with the keys and the trackpad.
    var upright: Bool { self != .landscape }
}

/// What a step lights: each reported by its view as a frame in the stream screen's space. `apps` is
/// a phone's row 1 Apps button, lit only where the thumbnails are hidden (Larger Picture); `menus`
/// the Menus button, which reports itself wherever it is drawn (MacMenuButton), so only while the
/// Mac sent menus and the bar has room for it; `desktop` the Desktop button, in every bar (tour
/// version 3, which names Aa and the Keyboard button no more: they sit inside the bar card's one lit
/// span, between the windows and Desktop, with no target of their own).
enum TourTarget: String, CaseIterable, Hashable {
    case stream, apps, strip, menus, desktop, settings, keys, trackpad, sessionControls
}

/// A scoped tour belongs to the connection that delivered a picture for the active share.
struct ScopedTourPicture: Equatable {
    let owner: ObjectIdentifier
    let window: UInt32
    let scope: String

    init?(owner: ObjectIdentifier, window: UInt32, grantedScope: String?, pictureScope: String?) {
        guard let grantedScope, grantedScope == pictureScope else { return nil }
        self.owner = owner
        self.window = window
        scope = grantedScope
    }
}

struct TourPictureStart {
    let time: Double
    let owner: ScopedTourPicture?

    func availableAt(scoped: Bool, current: ScopedTourPicture?) -> Double? {
        guard !scoped || current != nil, owner == current else { return nil }
        return time
    }
}

/// What this device remembers (UserDefaults `Sill.tourSeen`, `Sill.tourSkipped`): the steps passed
/// with Next or Done, and whether Skip was ever tapped. Beside them `Sill.tourVersion`, the tour's
/// version they are of. An update keeps the basic steps seen and the user's skip preference.
struct TourMemory: Equatable {
    var seen: Set<TourTopic> = []
    var skipped = false

    init(seen: Set<TourTopic> = [], skipped: Bool = false) {
        self.seen = seen
        self.skipped = skipped
    }

    /// From the saved topic names: a name this build does not know is ignored.
    init(names: [String], skipped: Bool) {
        self.init(seen: Set(names.compactMap(TourTopic.init(rawValue:))), skipped: skipped)
    }

    /// What is saved: the topics seen, in the tour's order.
    var names: [String] { TourTopic.allCases.filter { seen.contains($0) }.map(\.rawValue) }
}

// MARK: - What it remembers

/// AppShare's existing defaults keys are per installation and shared by viewer windows.
/// Release migrates them once. Debug runs the automatic tour only with `-SillTourState` and
/// uses disposable memory for named fixtures. `saved` opts into the release migration.
final class TourStore {
    static let seenKey = "Sill.tourSeen"
    static let skippedKey = "Sill.tourSkipped"
    static let versionKey = "Sill.tourVersion"

    private var localMemory: TourMemory
    var memory: TourMemory { writes ? Self.read(defaults) : localMemory }
    /// Whether the automatic tour runs at all (Release: always).
    let automatic: Bool
    private let persists: Bool
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = Self.read(defaults)
        #if DEBUG
        let state = defaults.string(forKey: "SillTourState")
        let mock = defaults.string(forKey: "SillLayout") != nil && !defaults.bool(forKey: "SillLive")
        automatic = state != nil
        switch state {
        case "fresh":
            localMemory = TourMemory(seen: [.whatsNew])
            persists = false
        case "landscape":
            localMemory = TourMemory(seen: Set(TourPolicy.steps(.landscape, voiceOver: false) + [.whatsNew]))
            persists = false
        case "done":
            localMemory = TourMemory(seen: Set(TourTopic.allCases))
            persists = false
        case "skipped":
            localMemory = TourMemory(seen: [.whatsNew], skipped: true)
            persists = false
        case "upgrade":
            localMemory = TourMemory(seen: Set(TourPolicy.steps(.portrait, voiceOver: false)))
            persists = false
        case "saved":
            localMemory = Self.upgrade(saved, defaults)
            persists = true
        default:
            localMemory = saved
            persists = !mock
        }
        #else
        automatic = true
        localMemory = Self.upgrade(saved, defaults)
        persists = true
        #endif
    }

    private static func read(_ defaults: UserDefaults) -> TourMemory {
        TourMemory(names: defaults.stringArray(forKey: seenKey) ?? [], skipped: defaults.bool(forKey: skippedKey))
    }

    private static func upgrade(_ saved: TourMemory, _ defaults: UserDefaults) -> TourMemory {
        let version = defaults.object(forKey: versionKey).map { _ in defaults.integer(forKey: versionKey) }
        let names = defaults.stringArray(forKey: seenKey) ?? []
        let (memory, write) = TourPolicy.upgraded(saved, savedVersion: version, sawLegacySharing: names.contains("sharing"))
        guard write else { return memory }
        defaults.set(memory.names, forKey: seenKey)
        defaults.set(memory.skipped, forKey: skippedKey)
        defaults.set(TourPolicy.version, forKey: versionKey)
        #if DEBUG
        let was = version.map { "tour version \($0)" } ?? "unversioned memory"
        let seen = saved.names.isEmpty ? "none" : saved.names.joined(separator: ", ")
        let now = memory.names.isEmpty ? "none" : memory.names.joined(separator: ", ")
        print("tour: memory of \(was) (seen: \(seen)\(saved.skipped ? "; skipped" : "")) read as version \(TourPolicy.version)'s (seen: \(now)\(memory.skipped ? "; skipped" : ""))"
              + (memory.seen.contains(.whatsNew) ? "" : ": What’s New shows once"))
        #endif
        return memory
    }

    /// Merge progress from other viewer windows and keep newer versions' defaults intact.
    func save(_ m: TourMemory) {
        let current = memory
        localMemory = TourMemory(seen: current.seen.union(m.seen), skipped: current.skipped || m.skipped)
        guard writes else { return }
        defaults.set(localMemory.names, forKey: Self.seenKey)
        defaults.set(localMemory.skipped, forKey: Self.skippedKey)
    }

    /// Whether what is saved outlives this run, for the console.
    var writes: Bool { persists && defaults.integer(forKey: Self.versionKey) <= TourPolicy.version }
}

// MARK: - When it shows by itself

/// What the rule looks at, at one moment of a session. Times are `ProcessInfo.systemUptime`.
struct TourMoment: Equatable {
    var now: Double
    /// This session's first picture: the Mac's first window list, a frame size and a source.
    var pictureAt: Double?
    /// When the layout on screen (portrait or landscape) began.
    var layoutAt: Double
    /// This session's picture has had its decision.
    var decided: Bool
    /// The last touch anywhere on the screen, or input sent to the Mac.
    var lastActivityAt: Double?
    /// Touches on the screen now.
    var touchesDown: Int
    /// Something open (the Apps list, the Settings panel, a thumbnail's lights, the Aa ruler, the
    /// software keyboard, the pairing overlay or a link's confirmation), or the app not active.
    var busy: Bool
    /// This session has had its decision in this layout.
    var offered: Bool
    var voiceOver: Bool
    /// Release: always; Debug: only with `-SillTourState`.
    var enabled: Bool
    /// The scoped session pill is open, so its Session controls anchor is there to point at.
    /// A pill that tucked itself reports nothing; that is no reason to decide the tour against it.
    var controls = true
}

enum TourReason: String, Equatable {
    /// Nothing to show here: all of it seen, skipped, already decided, or the tour off.
    case nothingOwed
    /// Something was touched or sent since the picture, or since the turn.
    case used
    /// A touch still down, or something open, at the decision.
    case busy
}

/// Why the Settings tour rows cannot open now, in one sentence for the footnote and VoiceOver.
enum TourBlock: Equatable {
    /// The Mac is locked, unlocking, or off console: the stream's tour has no live picture to show.
    case locked
    /// A file from the Mac is offered, being received, ready, or being saved.
    case fileTransfer
    /// The scoped viewer or another session state is not ready for a card yet.
    case other

    /// One sentence saying why the row is unavailable now.
    var sentence: String {
        switch self {
        case .locked: return "The tour isn’t available while the Mac is locked."
        case .fileTransfer: return "The tour isn’t available while a file transfer from the Mac is in progress."
        case .other: return "The tour isn’t available until this session is ready."
        }
    }
}

enum TourDecision: Equatable {
    /// Show these steps now.
    case show([TourTopic])
    /// Ask again at this time (nil: at the next change).
    case wait(until: Double?)
    /// Not in this session and layout. The caller marks the layout offered and the picture decided
    /// on any pass or show that comes once there is a picture.
    case pass(TourReason)
}

/// What the automatic tour decided in a session. It outlives the session's stream screen
/// (StreamClient keeps it), so the automatic reconnect's session can go on with it
/// (`TourPolicy.nextSession`).
struct TourSession: Equatable {
    /// The picture's decision was made.
    var decided = false
    /// The layouts that had their decision.
    var offered: Set<TourLayout> = []
    /// A run is on screen, or put aside under the pairing overlay.
    var running = false
}

// MARK: - A run of the tour

/// The tour on screen: its steps, the one showing, and those this run has passed.
struct TourRun: Equatable {
    var steps: [TourTopic]
    var at: TourTopic
    var passed: Set<TourTopic> = []
    /// Take the Tour (every step of the layout), not the automatic tour (the steps owed).
    var replay: Bool

    var index: Int { steps.firstIndex(of: at) ?? 0 }
    var count: Int { steps.count }
    var isLast: Bool { at == steps.last }
    /// The laptop card's subtitle is its own only when it starts a run.
    var firstOfRun: Bool { at == steps.first }
}

// MARK: - Where the card goes

struct TourTail: Equatable {
    enum Edge: String, Equatable { case up, down }
    var edge: Edge
    /// The tip's x, in the screen's space.
    var x: CGFloat
}

struct TourPlacement: Equatable {
    var card: CGRect
    var tail: TourTail?
    /// The card covers its step's lit part (a room too small beside it): the dim then has no cutout
    /// and no ring, since what is left of them would peek out beside the card as slivers.
    var coversTargets = false
}

// MARK: - The words

/// A stretch of a row's words; `strong` is a control's name (as its screen writes it), set semibold.
struct TourSpan: Equatable {
    var text: String
    var strong = false
}

struct TourRow: Equatable {
    /// An SF Symbol (iOS 17.0 or older), decorative: VoiceOver never reads it.
    var symbol: String
    var spans: [TourSpan]
    /// What VoiceOver reads for the row: its words, but the key row's caps by their full names and the
    /// arrow keys as words.
    var spoken: String
    var text: String { spans.map(\.text).joined() }
}

/// What some of the words depend on, on this Mac and this device as they are now (StreamScreen
/// builds it at each render): a row about something this Mac or this device lacks is left out or
/// worded for that, never said wrong.
struct TourFeatures: Equatable {
    /// The Menus button is on screen (its target reported: the Mac sent menus, and the bar holds it).
    var menus: Bool
    /// This device's Hold, Then Drag is on (TouchHold, PR #292): a hold on the picture right-clicks at its
    /// lift, or drags once it moves; off, a hold right-clicks at once. On unless set, as the switch itself
    /// (`TouchHold.defaultOn`; Noah, 2026-11-20); StreamScreen always passes the switch.
    var holdThenDrag = true
    /// A second tap on Desktop advances when the connected Mac advertises more than one display.
    var desktopStops = 1
    /// Full Screen can hide the controls in this viewer window.
    var fullScreen = true
    /// This iPhone's Arrow Keys (PhoneKeyRow, off unless turned on): nil where it is not offered (an iPad).
    var arrowKeys: Bool? = nil
    /// This iPhone's Hide Thumbnails While Typing (PhoneKeyboardLift, off unless turned on): nil where it is
    /// not offered (an iPad).
    var hideThumbnails: Bool? = nil
}

struct TourCopy: Equatable {
    var title: String
    var subtitle: String?
    var rows: [TourRow]
    /// Where the lit part is, as VoiceOver's hint on the title.
    var hint: String
}

// MARK: - The rules

enum TourPolicy {
    /// File consent inherits an interrupted tour's input claim only for the current offer.
    static func fileConsentClaim(offer: UUID?, retained: UUID?, interruptingTour: Bool) -> UUID? {
        guard let offer, interruptingTour || offer == retained else { return nil }
        return offer
    }

    /// The gates and the field hint the stream screen reads when it decides whether the scoped
    /// field's software keyboard is up. `hint` is the focus the Mac last sent: absent, `.none`,
    /// or a field that can take text.
    struct ScopedFieldKeyboard: Equatable {
        var export = false
        var focusReady = false
        var pictureReady = false
        var sceneActive = false
        var settingsOpen = false
        var overlayShown = false
        var handoff = false
        var tourRun = false
        var fileClaim = false
        var drawerOpen = false
        var menusOpen = false
        var windowPickerPresented = false
        var confirmDisconnect = false
        var composer = false
        var macTerminal = false
        enum Hint: Equatable { case absent, none, focused }
        var hint: Hint = .absent
    }

    /// Whether that keyboard is requested. A handoff, a tour run, or a file-consent claim keeps
    /// it down, and so does Settings, a composer, or a hint that is gone or `.none`.
    static func scopedFieldKeyboard(_ request: ScopedFieldKeyboard) -> Bool {
        if request.handoff {
            let handoffKeyboard = false
            return handoffKeyboard
        }
        let tourOwnsInput = request.handoff || request.tourRun || request.fileClaim
        let allowed = !request.export && request.focusReady && request.pictureReady && request.sceneActive
            && !request.settingsOpen
            && !request.overlayShown && !tourOwnsInput && !request.drawerOpen && !request.menusOpen
            && !request.windowPickerPresented && !request.confirmDisconnect
            && !request.composer
            && !request.macTerminal
        let hintShown = request.hint != .absent && request.hint != .none
        var keyboard = false
        keyboard = allowed && hintShown
        return keyboard
    }

    /// A second after the picture, or after a turn, with nothing happening in it.
    static let beat = 1.0

    /// The basics of a layout, in order: three sideways (the picture, the bar, Settings), four upright
    /// (and the keys with the trackpad). Under VoiceOver the picture's step goes: VoiceOver takes its
    /// gestures for itself, and the picture is no accessibility element. What's New is no basic.
    static func steps(_ layout: TourLayout, voiceOver: Bool, scoped: Bool = false) -> [TourTopic] {
        if scoped { return [.touch, .bar, .settings] }
        let all: [TourTopic] = layout == .landscape ? [.touch, .bar, .settings] : [.touch, .bar, .settings, .laptop]
        return voiceOver ? all.filter { $0 != .touch } : all
    }

    /// The steps only this layout has: all a turn offers. Upright: the keys and the trackpad;
    /// sideways: none.
    static func only(_ layout: TourLayout) -> [TourTopic] {
        layout.upright ? [.laptop] : []
    }

    /// What each step lights. The bar card: the windows (the strip; a phone with Larger Picture in effect,
    /// whose thumbnails are hidden, its row 1 Apps button instead), the Menus button where it is drawn (after
    /// the strip; a phone's at the end of row 2, under Settings, or with Larger Picture in row 1 after Apps;
    /// while it is not, the rest), and Desktop, as one span that takes in Aa and Keyboard between them.
    /// `thumbnails`: false for a phone with Larger Picture in effect (a window streaming with the switch on:
    /// PhonePortraitLayout.largerPicture(switchOn:streaming:)); with the Desktop streaming the switch changes
    /// nothing, and the thumbnails show. Settings and What's New light the Settings button: What's New is
    /// mostly its switches.
    static func targets(_ topic: TourTopic, _ layout: TourLayout, thumbnails: Bool = true, scoped: Bool = false) -> [TourTarget] {
        if scoped { return topic == .touch ? [.stream] : [.sessionControls] }
        switch topic {
        case .touch: return [.stream]
        case .bar where layout == .phone && !thumbnails: return [.apps, .menus, .desktop]
        case .bar: return [.strip, .menus, .desktop]
        case .settings, .whatsNew: return [.settings]
        case .laptop: return [.keys, .trackpad]
        }
    }

    /// What's New is offered once per tour version, separately from any remaining basic steps.
    static func owed(_ layout: TourLayout, voiceOver: Bool, _ m: TourMemory, scoped: Bool = false) -> [TourTopic] {
        let basics = m.skipped ? [] : steps(layout, voiceOver: voiceOver, scoped: scoped).filter { !m.seen.contains($0) }
        return basics + (m.seen.contains(.whatsNew) ? [] : [.whatsNew])
    }

    /// The automatic tour's one decision per session and layout (§4): at the picture, or at the
    /// first turn after it, a beat later and only if nothing has happened since.
    static func automatic(_ m: TourMoment, _ layout: TourLayout, _ memory: TourMemory, scoped: Bool = false) -> TourDecision {
        guard m.enabled else { return .pass(.nothingOwed) }
        guard !m.offered else { return .pass(.nothingOwed) }
        guard let picture = m.pictureAt else { return .wait(until: nil) }
        // Before the picture's decision every step owed in this layout, from the picture or from
        // a rotation during the beat, which starts it again. After it, a turn: only the steps this
        // layout has alone, from the turn, or from the picture of a session that went on with an
        // earlier one's decision (the automatic reconnect's: `nextSession`) in a layout that one
        // never decided in.
        let owedHere = owed(layout, voiceOver: m.voiceOver, memory, scoped: scoped)
        let list = m.decided ? owedHere.filter { !scoped && only(layout).contains($0) } : owedHere
        let opens = max(picture, m.layoutAt)
        if list.isEmpty { return .pass(.nothingOwed) }
        if let activity = m.lastActivityAt, activity >= opens { return .pass(.used) }
        if m.now < opens + beat { return .wait(until: opens + beat) }
        if m.touchesDown > 0 { return .pass(.busy) }
        if m.busy { return .pass(.busy) }
        // The pill tucked itself before the picture: its Session controls anchor is not in the
        // tree, so wait for the pill to be held open rather than marking the session decided
        // (issue #156). A tap on the picture still counts as activity above and skips the tour.
        if scoped && !m.controls { return .wait(until: nil) }
        return .show(list)
    }

    // MARK: Memory

    /// Tour version, independent of the AppShare release and build numbers.
    static let version = 3

    /// Keep the recognized basics and Skip for every existing device, including unversioned memory.
    /// A retired sharing step still counts as prior use. Fresh installs owe only the basics.
    /// The same or a newer version is read without migrating it.
    static func upgraded(_ saved: TourMemory, savedVersion: Int?, sawLegacySharing: Bool = false) -> (memory: TourMemory, write: Bool) {
        if let savedVersion, savedVersion >= version { return (saved, false) }
        var memory = saved
        let used = savedVersion != nil || sawLegacySharing || !saved.seen.isEmpty || saved.skipped
        if used {
            memory.seen.remove(.whatsNew)
        } else {
            memory.seen.insert(.whatsNew)
        }
        return (memory, true)
    }

    /// Next or Done passed a step.
    static func passed(_ t: TourTopic, _ m: TourMemory) -> TourMemory {
        var memory = m
        memory.seen.insert(t)
        return memory
    }

    /// Skip: no automatic tour of the basics again on this device. Take the Tour still shows it.
    static func skipped(_ m: TourMemory) -> TourMemory {
        var memory = m
        memory.skipped = true
        return memory
    }

    /// Skip during the automatic basics dismisses that run, including any queued What's New card.
    /// Dismissing What's New alone leaves the basic preferences intact. A replay can be closed
    /// without saving any new preference.
    static func skip(_ run: TourRun, _ m: TourMemory) -> TourMemory {
        if run.replay { return m }
        let off = run.steps == [.whatsNew] ? m : skipped(m)
        return run.steps.contains(.whatsNew) ? passed(.whatsNew, off) : off
    }

    // MARK: Sessions

    /// A new session's start. The automatic reconnect's session (a Wi-Fi drop, the Mac waking, an
    /// eviction after a trip to another app, Sill.app relaunched) goes on with the last session's
    /// decisions, so someone who started at once is not walked through the tour when the picture
    /// comes back; unless the last one ended before its picture's decision, or in the middle of a
    /// run, which then comes back with a beat of its own. A session the person starts (a row's
    /// tap, pairing, a link, a launch) decides afresh.
    static func nextSession(after last: TourSession, reconnected: Bool) -> TourSession {
        guard reconnected, last.decided, !last.running else { return TourSession() }
        return TourSession(decided: true, offered: last.offered, running: false)
    }

    // MARK: Runs

    /// The automatic tour: the steps owed, from the first.
    static func run(owed list: [TourTopic]) -> TourRun? {
        guard let first = list.first else { return nil }
        return TourRun(steps: list, at: first, replay: false)
    }

    /// Take the Tour: the basics of the layout on screen (under VoiceOver, less what it leaves out),
    /// from `start` when the layout has it, else from the first. `start` What's New: its own run.
    static func replay(_ layout: TourLayout, voiceOver: Bool, from start: TourTopic? = nil, scoped: Bool = false) -> TourRun? {
        if start == .whatsNew { return whatsNewRun }
        let list = steps(layout, voiceOver: voiceOver, scoped: scoped)
        guard let first = list.first else { return nil }
        let at = start.flatMap { list.contains($0) ? $0 : nil } ?? first
        return TourRun(steps: list, at: at, replay: true)
    }

    /// Settings › What's New: that card alone, in every layout.
    static let whatsNewRun = TourRun(steps: [.whatsNew], at: .whatsNew, replay: true)

    /// Next or Done: the step showing is passed; the next step, or nil when that was the last.
    static func next(_ run: TourRun) -> TourRun? {
        var moved = run
        moved.passed.insert(run.at)
        guard let i = run.steps.firstIndex(of: run.at), i + 1 < run.steps.count else { return nil }
        moved.at = run.steps[i + 1]
        return moved
    }

    /// A layout change mid-run (a rotation, a resize, the Duo folded): the run as the new layout
    /// has it, or nil when that layout has nothing left of it (the tour ends, nothing more saved).
    /// Its steps are the new layout's basics (Take the Tour: all of them; the automatic tour: those
    /// owed, and those this run passed, so the count goes on where it was), then What's New when the
    /// run holds it; Settings › What's New stays that card alone. The step on screen stays when the new
    /// layout has it; otherwise the next step after it that this run has not passed.
    static func carry(_ run: TourRun, to layout: TourLayout, voiceOver: Bool, memory: TourMemory, scoped: Bool = false) -> TourRun? {
        let basics = run.steps == [.whatsNew] ? [] : steps(layout, voiceOver: voiceOver, scoped: scoped)
        let all = basics + (run.steps.contains(.whatsNew) ? [.whatsNew] : [])
        let list = run.replay ? all : all.filter { !memory.seen.contains($0) || run.passed.contains($0) }
        var carried = run
        carried.steps = list
        if list.contains(run.at) { return carried }
        guard let next = list.first(where: { $0 > run.at && !run.passed.contains($0) }) else { return nil }
        carried.at = next
        return carried
    }

    // MARK: Where the card goes

    /// From the screen's edges; the bottom one sits above the home indicator.
    static let margin: CGFloat = 16
    /// Between a card and the targets it sits beside.
    static let gap: CGFloat = 12
    static let tailSize = CGSize(width: 16, height: 7)
    /// The tail's tip keeps this far from the card's corners, so its base stays on the straight edge.
    static let tailCorner: CGFloat = 28
    /// Upright, a tail points down only at targets that begin this close below the card.
    static let tailReach: CGFloat = 48
    /// The cutout is this much larger than its targets all round.
    static let cutoutOutset: CGFloat = 4
    /// The least room beside its targets a card takes: its footer and a line or two of words at the
    /// largest text size. Only a smaller room (a tiny window) makes a card cover its targets.
    static let minimumRoom: CGFloat = 200

    /// The card's width: 360 pt; 480 on a screen held sideways that is under 520 pt tall (a phone,
    /// the Duo's outer display), where height is what runs out; 560 at accessibility text sizes;
    /// never more than the screen less its margins, nor, across the book pose's fold, than the page
    /// its `targets` are on (DuoPosture.pageWidth), so the card stays beside them.
    static func width(screen: CGSize, layout: TourLayout, accessibilityText: Bool, fold: FoldInfo = .inferred,
                      targets: CGRect? = nil) -> CGFloat {
        let short = layout == .landscape && screen.height < 520
        let preferred: CGFloat = accessibilityText ? 560 : (short ? 480 : 360)
        let page = DuoPosture.pageWidth(screenWidth: screen.width, margin: margin, fold: fold, for: targets) ?? .infinity
        return max(0, min(preferred, page, screen.width - 2 * margin))
    }

    /// The crease of the Duo half-folded upright, its laptop pose: on iOS 27.1 the top of the fold's
    /// real band; before it `ConnectLayout.topHalf`'s rule (taller than wide, 600 to 740 pt wide,
    /// under 1100 pt tall), where it is the portrait layout's own split (DuoPosture.crease). Nothing
    /// of the tour crosses it.
    static func crease(_ screen: CGSize, _ fold: FoldInfo = .inferred) -> CGFloat? {
        guard let band = DuoPosture.crease(screen, fold) else { return nil }
        if case .inferred = fold { return band.top.rounded() }
        return band.top
    }

    /// The lit part: the step's targets as one rectangle, `cutoutOutset` larger all round and
    /// clipped to the screen.
    static func cutout(_ targets: [CGRect], screen: CGSize) -> CGRect? {
        let found = targets.filter { !$0.isNull && !$0.isEmpty }
        guard let first = found.first else { return nil }
        let union = found.dropFirst().reduce(first) { $0.union($1) }
        let lit = union.insetBy(dx: -cutoutOutset, dy: -cutoutOutset).intersection(CGRect(origin: .zero, size: screen))
        return lit.isNull || lit.isEmpty ? nil : lit
    }

    /// The cutout's corner radius: the picture's 12 plus the outset; the bar's buttons (Settings for
    /// What's New too) and the laptop half's caps and pad, 20.
    static func radius(_ topic: TourTopic) -> CGFloat {
        topic == .touch ? 16 : 20
    }

    /// Where the card goes, in the screen's space (§6.3). `card` is its width and the height its
    /// words want there; `targets` the union of what its step lights (nil before they are
    /// measured: centred in the picture); `stream` the picture's panel; `room`, with Larger Picture
    /// on a phone, the room the picture's frame sits at the top of, which counts as the picture's
    /// half (so a card can stand in the black under a short picture, its tail at row 1).
    ///
    /// - The picture's step: centred in the picture. Too tall for the picture, it grows toward the
    ///   top margin, then, upright without a crease, toward the bottom margin.
    /// - Sideways, a bar step: 12 pt below its targets, centred on them, with a tail up; too tall
    ///   for the room down to the bottom margin, as tall as that room, its words scrolling.
    /// - Upright: in the picture's half, so it never covers the laptop half it is about and never
    ///   crosses the crease; a lower step's bottom 12 pt above the picture's bottom, with a tail
    ///   down only when its targets begin within 48 pt and no crease lies between. Too tall for
    ///   that: it grows toward the top margin, then down to 12 pt above its targets (with a crease,
    ///   the picture's half), the same tail rule, its words scrolling past that.
    /// - A phone held upright has a short picture over its controls, whose rows sit in the middle
    ///   of the screen: a card too tall for the picture's pane stands 12 pt above its targets,
    ///   growing toward the top margin (from the top margin down, it would half cover a row), and
    ///   one that does not fit above them goes 12 pt under them when it fits there, or when the
    ///   room there is the larger (and holds a card), with a tail up, as sideways. The laptop
    ///   card's targets reach the bottom, so it stays above them.
    /// - A card never covers its own step's targets, so the lit control stays in view at every text
    ///   size; only a room beside them smaller than `minimumRoom` makes it grow over them (toward
    ///   the top sideways, toward the bottom margin upright), with no tail, `coversTargets`.
    /// - Past the whole screen less its margins (with a crease, the upper half), a card is as tall
    ///   as the room, and its words scroll.
    /// - The book pose (the Duo half-folded sideways, `info` its fold): a card that would cross the
    ///   fold goes onto the page its middle is on, or the other when only that one holds it.
    static func place(card: CGSize, targets: CGRect?, isStream: Bool, screen: CGSize, layout: TourLayout,
                      stream: CGRect, room: CGRect? = nil, bottomInset: CGFloat, fold info: FoldInfo = .inferred,
                      topAnchor: Bool = false) -> TourPlacement {
        let w = card.width
        let h = max(0, card.height)
        let top = margin
        let bottom = max(top, screen.height - margin - max(0, bottomInset))
        let fold = crease(screen, info)
        // Upright, how low a card goes while it stays in the picture's half: the picture's, or with
        // Larger Picture its room's, which a short picture leaves black below it.
        let half = room ?? stream
        let pictureBottom = min(bottom, max(top, min(half.maxY - gap, fold.map { $0 - margin } ?? .infinity)))

        func x(centredOn mid: CGFloat) -> CGFloat {
            DuoPosture.offTheFold(x: clamped(mid), width: w, screenWidth: screen.width, margin: margin, fold: info)
        }
        func clamped(_ mid: CGFloat) -> CGFloat {
            let lo = margin, hi = screen.width - margin - w
            return hi < lo ? (screen.width - w) / 2 : min(max(mid - w / 2, lo), hi)
        }
        func tip(_ card: CGRect, _ mid: CGFloat) -> CGFloat {
            card.width < 2 * tailCorner ? card.midX : min(max(mid, card.minX + tailCorner), card.maxX - tailCorner)
        }

        guard !isStream, let t = targets, !t.isNull, !t.isEmpty else {
            // The picture's step (or targets not measured yet): centred in the picture, then
            // toward the top; upright on a screen without a crease, also toward the bottom.
            let lowest = layout == .landscape ? bottom : pictureBottom
            let cardX = x(centredOn: stream.midX)
            if lowest - h >= top {
                let y = min(max(stream.midY - h / 2, top), lowest - h)
                return TourPlacement(card: CGRect(x: cardX, y: y, width: w, height: h), tail: nil)
            }
            let reach = layout.upright && fold == nil ? bottom : lowest
            return TourPlacement(card: CGRect(x: cardX, y: top, width: w, height: min(h, reach - top)), tail: nil)
        }

        let cardX = x(centredOn: t.midX)
        let lit = t.insetBy(dx: -cutoutOutset, dy: -cutoutOutset)
        if layout == .landscape || (topAnchor && fold == nil) {
            // Below a top header, as tall as its words or as the room down to the bottom
            // margin; only a room too small for a card makes it grow toward the top, over them.
            let below = t.maxY + gap
            let room = bottom - below
            if h <= room || room >= minimumRoom {
                let rect = CGRect(x: cardX, y: below, width: w, height: min(h, room))
                return TourPlacement(card: rect, tail: TourTail(edge: .up, x: tip(rect, t.midX)))
            }
            let y = max(top, bottom - h)
            let rect = CGRect(x: cardX, y: y, width: w, height: min(h, bottom - y))
            return TourPlacement(card: rect, tail: nil, coversTargets: rect.intersects(lit))
        }

        // Upright: a tail down only at targets that begin within 48 pt, with no crease between.
        func tailDown(_ rect: CGRect) -> TourTail? {
            let reaches = t.minY >= rect.maxY && t.minY - rect.maxY <= tailReach
            let noFold = fold.map { !(rect.maxY <= $0 && $0 <= t.minY) } ?? true
            return reaches && noFold ? TourTail(edge: .down, x: tip(rect, t.midX)) : nil
        }
        // Its bottom 12 pt above the picture's bottom while it fits in the picture's half.
        if pictureBottom - h >= top {
            let rect = CGRect(x: cardX, y: pictureBottom - h, width: w, height: h)
            return TourPlacement(card: rect, tail: tailDown(rect))
        }
        // Too tall: from the top margin down to 12 pt above its targets (with a crease, the
        // picture's half); on a phone under its targets when it fits there, or when that room is
        // the larger; only a room too small for a card makes it grow toward the bottom margin, over
        // them.
        let above = fold == nil ? min(bottom, max(top, t.minY - gap)) : pictureBottom
        if layout == .phone && h > above - top {
            let under = t.maxY + gap
            let room = bottom - under
            if h <= room || (room > above - top && room >= minimumRoom) {
                let rect = CGRect(x: cardX, y: under, width: w, height: min(h, room))
                return TourPlacement(card: rect, tail: TourTail(edge: .up, x: tip(rect, t.midX)))
            }
        }
        if fold != nil || h <= above - top || above - top >= minimumRoom {
            // A phone's card stands on its targets; the halves' grows from the top margin, over the
            // picture, which is the most room there is.
            let y = layout == .phone ? max(top, above - h) : top
            let rect = CGRect(x: cardX, y: y, width: w, height: min(h, above - top))
            return TourPlacement(card: rect, tail: tailDown(rect))
        }
        let rect = CGRect(x: cardX, y: top, width: w, height: min(h, bottom - top))
        return TourPlacement(card: rect, tail: nil, coversTargets: rect.intersects(lit))
    }

    // MARK: The words (§7)

    static let skipTitle = "Skip"
    static let nextTitle = "Next"
    static let doneTitle = "Done"
    static let skipHint = "Closes the tour. You can open it again from Settings."
    static let openSettingsTitle = "Open Settings"
    static let openSettingsHint = "Finishes What’s New and returns to the session settings."
    static let takeTourTitle = "Take the Tour"
    static func takeTourHint(device: String) -> String { "Walks through the Mac controls on this \(device)." }
    static let whatsNewTitle = "What’s New"
    static let whatsNewHint = "Shows recent AppShare controls and settings."
    static func takeTourFootnote(device: String, reason: String? = nil) -> String {
        if let reason { return reason }
        return "Review the controls on this \(device) or see what’s new in AppShare."
    }

    /// The title as VoiceOver reads it: its place in the run, when the run has more than one card.
    static func spokenTitle(_ copy: TourCopy, index: Int, count: Int) -> String {
        count > 1 ? "\(copy.title), step \(index + 1) of \(count)" : copy.title
    }

    static func scopedCopy(_ topic: TourTopic, chooseApp: Bool, trackpadShown: Bool) -> TourCopy {
        let menuHint = "Session controls is in the shared app’s header."
        switch topic {
        case .touch:
            return TourCopy(title: "Shared Window", subtitle: nil, rows: [
                row("macwindow", [strong("Shared window"), plain(" shows the Mac window approved for this session.")]),
                row("hand.point.up.left", [strong("Input"), plain(" uses the permissions set for this share.")])
            ], hint: "The large picture shows the shared window.")
        case .bar, .laptop:
            var rows: [TourRow] = []
            if chooseApp {
                rows.append(row("macwindow.on.rectangle", [strong("Choose App"), plain(" opens the Mac’s app list. The Mac checks what can be shared.")]))
            }
            rows.append(row("arrow.up.left.and.arrow.down.right", [strong("Fit Window"), plain(" fits the shared window in the viewer.")]))
            rows.append(row("plus.magnifyingglass", [strong("Zoom In"), plain(" and "), strong("Zoom Out"), plain(" adjust your view.")]))
            return TourCopy(title: "Session Controls", subtitle: nil, rows: rows, hint: menuHint)
        case .settings:
            return TourCopy(title: "Session Settings", subtitle: nil, rows: [
                row("gearshape", [strong("Settings"), plain(" is in Session controls.")]),
                row("questionmark.circle", [strong(takeTourTitle), plain(" and "), strong(whatsNewTitle), plain(" are under About.")]),
                row("xmark.circle", [strong("Disconnect"), plain(" ends this connection after you confirm.")])
            ], hint: menuHint)
        case .whatsNew:
            let trackpad = trackpadShown ? "Hide Trackpad" : "Show Trackpad"
            return TourCopy(title: "What’s New in AppShare", subtitle: nil, rows: [
                row("rectangle.dashed", [strong(trackpad), plain(" is in Session controls. The trackpad follows the share’s input permissions.")]),
                row("keyboard", [strong("Soft Line Breaks"), plain(" is under Input in Settings. It applies to supported text fields.")])
            ], hint: menuHint)
        }
    }

    /// A step's card. ‹Mac› is the Mac's name ("your Mac" when there is none yet); ‹device› is
    /// "iPad" or "iPhone". Under VoiceOver the rows that name a gesture say VoiceOver's way instead,
    /// or go (the trackpad's, and the picture's hold, then drag: the trackpad and the picture are no
    /// accessibility elements, and VoiceOver has no drag or hold of its own). `keysOnItsSide`: the
    /// iPhone Duo open (its inner display), which shows the keys and the trackpad with the device
    /// turned on its side, so its words say so where an iPhone's say upright. `thumbnails`: false for
    /// a phone with Larger Picture in effect (a window streaming with the switch on), whose bar card
    /// is about Apps where the thumbnails were. `features`: what this Mac and this device have now;
    /// a row about what they lack is left out or worded for that.
    ///
    /// Up to four rows per basic card. Additional controls are explained where they appear in Settings.
    static func copy(_ t: TourTopic, _ layout: TourLayout, mac: String, device: String,
                     voiceOver: Bool, firstOfRun: Bool, keysOnItsSide: Bool = false, thumbnails: Bool = true,
                     features: TourFeatures) -> TourCopy {
        let mac = mac.isEmpty ? "your Mac" : mac
        let iPad = device == "iPad"
        // The Settings button's place, which Settings and What's New light.
        let settingsHint = layout == .phone ? "The last button in the row under the picture." : "The last button in the bar."
        switch t {
        case .touch:
            var rows = [row("hand.tap", [strong("Tap"), plain(" to click. "), strong("Touch and hold"), plain(" to right-click.")]),
                        features.holdThenDrag
                            ? row("hand.draw", [strong("Drag"), plain(" to scroll. "), strong("Hold, then drag"), plain(" to move windows or select text.")])
                            : row("hand.draw", [strong("Drag"), plain(" to scroll.")]),
                        row("plus.magnifyingglass", [strong("Pinch"), plain(" to magnify the stream up to 5×.")])]
            if iPad { rows.append(row("applepencil", [strong("Apple Pencil"), plain(" can point and click.")])) }
            let hint: String
            switch layout {
            case .landscape: hint = "The picture of \(mac) fills the screen below the bar."
            case .portrait: hint = "The picture of \(mac) fills the top half of the screen."
            case .phone: hint = "The picture of \(mac) is at the top of the screen."
            }
            return TourCopy(title: "Control Your Mac", subtitle: "Control \(mac) with touch.", rows: rows, hint: hint)
        case .bar:
            var rows: [TourRow]
            // A phone with Larger Picture has no thumbnails: windows come from Apps, which shows an
            // open app's next window when it is chosen again (AppDrawer).
            if layout == .phone && !thumbnails {
                rows = [voiceOver
                    ? row("magnifyingglass", [strong("Apps"), plain(" lists apps on \(mac). Select the active app again to cycle its windows.")])
                    : row("magnifyingglass", [strong("Apps"), plain(" lists apps on \(mac). Tap the active app again to cycle its windows.")])]
            } else if voiceOver {
                rows = [row("hand.point.up.left", [strong("Window thumbnails"), plain(" offer Close window, Minimize window, Full screen, Move left and Move right. Swipe up or down.")])]
            } else {
                rows = [row("hand.point.up.left", [strong("Window thumbnails"), plain(" switch windows. Touch and hold a thumbnail for its window controls.")])]
            }
            // The Menus button (MacMenuButton): only while it is on screen.
            if features.menus {
                rows.append(row("filemenu.and.selection", [strong("Menus"), plain(" shows commands for the current Mac app.")]))
            }
            let again = voiceOver ? "Select it again" : "Tap it again"
            if features.desktopStops < 2 {
                rows.append(row("desktopcomputer", [strong("Desktop"), plain(" switches to the full display on \(mac).")]))
            } else {
                rows.append(row("desktopcomputer", [strong("Desktop"), plain(" switches to the full display. \(again) to cycle through \(mac)’s displays.")]))
            }
            let hint: String
            switch layout {
            case .landscape: hint = "In the bar at the top, from the windows to Desktop."
            case .portrait: hint = "In the bar below the picture, from the windows to Desktop."
            case .phone where !thumbnails: hint = features.menus ? "Under the picture, in the row of buttons: Apps, Menus and Desktop."
                                                                 : "Under the picture, in the row of buttons: Apps and Desktop."
            case .phone: hint = features.menus ? "Under the picture: Desktop in the first row, the windows and Menus in the second."
                                               : "Under the picture: Desktop in the first row, the windows in the second."
            }
            return TourCopy(title: "Windows and Desktop", subtitle: nil, rows: rows, hint: hint)
        case .settings:
            // Settings is a whole-screen pane (#393): the Mac's part, then this device's. Full Screen (#360) and its
            // way back, while it can hide the controls here; where Disconnect is; the tour's own rows.
            var rows: [TourRow] = []
            // Its row's and its hint's own words (FullScreenPolicy.Copy), VoiceOver's way back for VoiceOver.
            if features.fullScreen {
                let back = voiceOver ? "The \(FullScreenPolicy.Copy.action) action, or the escape gesture, brings them back." : FullScreenPolicy.Copy.hintLine
                rows.append(row("arrow.up.left.and.arrow.down.right", [strong(FullScreenPolicy.Copy.rowTitle), plain(" hides AppShare’s controls. " + back)]))
            }
            rows.append(row("xmark.circle", [strong("Disconnect"), plain(" is pinned at the bottom.")]))
            rows.append(row("questionmark.circle", [strong(takeTourTitle), plain(" and "), strong(whatsNewTitle), plain(" are under About.")]))
            if layout == .landscape {
                let turn = keysOnItsSide ? "Turn your \(device) on its side" : "Hold your \(device) upright"
                rows.append(row(iPad ? "ipad" : "iphone", [strong(turn), plain(" for a trackpad and keys.")]))
            }
            return TourCopy(title: "Session Settings", subtitle: "\(mac)’s settings above this \(device)’s.", rows: rows, hint: settingsHint)
        case .laptop:
            var rows: [TourRow]
            if voiceOver {
                rows = [row("command", [strong("cmd, opt, ctrl and shift"), plain(" stay on for the next key: cmd, then C, copies.")],
                            spoken: "Command, Option, Control and Shift stay on for the next key: Command, then C, copies.")]
            } else {
                rows = [row("command", [strong("cmd, opt, ctrl and shift"), plain(" stay on for the next key or click: tap cmd, then C, to copy.")],
                            spoken: "Command, Option, Control and Shift stay on for the next key or click: tap Command, then C, to copy."),
                        row("cursorarrow.click.2", [strong("Tap with two fingers"), plain(" on the trackpad to right-click.")]),
                        row("hand.draw", [strong("Touch and hold"), plain(" the trackpad, "), strong("then drag"), plain(", to move a window or select text.")])]
            }
            // An iPhone's key row (PhoneKeyRow): Arrow Keys, where the card lights it.
            if layout == .phone, let on = features.arrowKeys {
                rows.append(arrowKeysRow(on: on, voiceOver: voiceOver, in: "this row"))
            }
            let subtitle = keysOnItsSide ? "This sideways layout includes keys and a trackpad." : "This upright layout includes keys and a trackpad."
            let hint: String
            switch layout {
            case .landscape, .portrait: hint = "Below the bar: the row of keys, then the trackpad."
            case .phone: hint = thumbnails ? "Under the windows: the row of keys, then the trackpad." : "Under the buttons: the row of keys, then the trackpad."
            }
            return TourCopy(title: "Keys and Trackpad", subtitle: firstOfRun ? subtitle : nil, rows: rows, hint: hint)
        case .whatsNew:
            return TourCopy(title: "What’s New in AppShare", subtitle: nil,
                            rows: whatsNewRows(voiceOver: voiceOver, features: features), hint: settingsHint)
        }
    }

    /// Start with the controls available on this device, then the Mac's opt-in lock setting.
    private static func whatsNewRows(voiceOver: Bool, features f: TourFeatures) -> [TourRow] {
        var rows: [TourRow] = []
        if !voiceOver {
            rows.append(f.holdThenDrag
                ? row("hand.draw", [strong(TouchHold.title), plain(" is on. Pause with a finger down before dragging a window or selecting text.")])
                : row("hand.draw", [strong(TouchHold.title), plain(" is off. Turn it on under Input for touch dragging and text selection.")]))
        }
        // An iPhone's two (#410, #418), both off by default.
        if let on = f.arrowKeys { rows.append(arrowKeysRow(on: on, voiceOver: voiceOver, in: "the key row")) }
        if let on = f.hideThumbnails {
            rows.append(on
                ? row("rectangle.compress.vertical", [strong(PhoneKeyboardLift.Copy.title), plain(" is on. With the phone upright, opening the keyboard hides the thumbnails.")])
                : row("rectangle.compress.vertical", [strong(PhoneKeyboardLift.Copy.title), plain(" frees up space for the keyboard. Turn it on under Display.")]))
        }
        rows.append(row("lock", [strong("Lock this Mac when the last device leaves"),
                                plain(" is optional in AppShare Settings › Devices on the Mac.")]))
        return rows
    }

    /// Arrow Keys (PhoneKeyRow, #410), on the laptop card (`this row`, the one it lights) and What's New (`the
    /// key row`): off, where it is and what it adds; on, how to reach them. VoiceOver hears the arrows' names.
    private static func arrowKeysRow(on: Bool, voiceOver: Bool, in place: String) -> TourRow {
        let name = PhoneKeyRow.Copy.title
        if on {
            return voiceOver
                ? row("arrowkeys", [strong(name), plain(" is on. Use the \(PhoneKeyRow.Copy.showArrows) action in \(place).")])
                : row("arrowkeys", [strong(name), plain(" is on. Swipe \(place) to reach \(arrows).")],
                      spoken: "\(name) is on. Swipe \(place) to reach the arrow keys.")
        }
        return row("arrowkeys", [strong(name), plain(" adds \(arrows) to \(place) when enabled in Settings.")],
                   spoken: "\(name) adds arrow keys to \(place) when enabled in Settings.")
    }

    /// Keep the four glyphs together when the row wraps.
    static let arrows = "←\u{00A0}↓\u{00A0}↑\u{00A0}→"

    private static func strong(_ text: String) -> TourSpan { TourSpan(text: text, strong: true) }
    private static func plain(_ text: String) -> TourSpan { TourSpan(text: text, strong: false) }
    /// A row, read by VoiceOver as its words unless `spoken` says otherwise.
    private static func row(_ symbol: String, _ spans: [TourSpan], spoken: String? = nil) -> TourRow {
        TourRow(symbol: symbol, spans: spans, spoken: spoken ?? spans.map(\.text).joined())
    }
}
