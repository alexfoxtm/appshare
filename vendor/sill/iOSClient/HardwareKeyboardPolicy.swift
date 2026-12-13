import CoreGraphics
import Foundation

/// The stream's input view (InputOverlayView) and a hardware keyboard on this device: whether the view
/// holds the keyboard, whose holding it is, and what to do when something changes
/// (docs/hardware-keyboard-plan.md §2). Keys and typed text reach the Mac only while the view is first
/// responder. With a hardware keyboard attached the view takes the keyboard by itself (`automatic`),
/// so typing reaches the Mac without the Keyboard button, after a rotation, a reconnect and whatever
/// took the keyboard meanwhile; the button keeps its meaning for the software keyboard (`own`, the
/// person's).
///
/// Only the person's own holding is the person's: it lights the Keyboard button, and it is what the
/// first-run tour's rule counts as the keyboard being up and its changes as something happening, so a
/// person with a keyboard attached still gets the tour (StreamScreen's `tourBusy`, `noteAction`).
///
/// The stream screen's `InputOverlayProxy` owns one (it outlives a rotation; a new session's screen
/// makes a new one), tells it what happens and does what it answers. Pure: Foundation only, checked
/// in Tests/checks/hardware-keyboard.
struct HardwareKeyboardPolicy: Equatable {
    /// What can be open over the stream that takes the keyboard for itself, or must keep keys from the
    /// Mac: the Settings panel, the pairing overlay (Pair This iPad…, an outside link), the first-run
    /// tour, the Apps drawer (its search field), the Menus pull-down. The Add a Mac card is the connect
    /// screen's, where no input view is on screen.
    enum Taker: String, CaseIterable, Hashable {
        case settings, pairing, tour, drawer, menus, terminalComposer, inlineField
    }

    /// Who holds the keyboard now: nobody, this rule for the hardware keyboard, or the person.
    enum Hold: String, Equatable {
        case none, automatic, own
    }

    /// What the input view does (the proxy does it).
    enum Action: Equatable, CustomStringConvertible {
        /// Become first responder: for the hardware keyboard (an empty input view, nothing drawn, not
        /// the person's) or as the person's own (the system keyboard).
        case take(automatic: Bool)
        /// Already first responder for the hardware keyboard, now the person's: the system keyboard's
        /// views come back, the Keyboard button lights.
        case makeOwn
        /// Already first responder as the person's, now the hardware keyboard's: the software keyboard
        /// goes, keys still reach the Mac.
        case makeAutomatic
        /// Resign first responder.
        case letGo

        var description: String {
            switch self {
            case .take(let automatic): return automatic ? "take (hardware keyboard)" : "take (the person's)"
            case .makeOwn: return "make it the person's"
            case .makeAutomatic: return "make it the hardware keyboard's"
            case .letGo: return "let go"
            }
        }
    }

    /// Who holds it now, as UIKit has confirmed (`became`, `resigned`), or as `makeOwn` and
    /// `makeAutomatic` set it.
    private(set) var hold: Hold = .none
    /// A hardware keyboard is attached (GameController's coalesced keyboard).
    private(set) var attached: Bool
    /// What is open that takes the keyboard.
    private(set) var takers: Set<Taker> = []
    /// The current input view is in a window: a session's stream screen shows.
    private(set) var onScreen = false
    /// What this view held before it last let go, for a first responder UIKit gives back by itself
    /// (after a presentation): the same again.
    private(set) var lastHeld: Hold = .none

    init(attached: Bool = false) {
        self.attached = attached
    }

    /// The hardware keyboard's hold is wanted: a session's input view in a window, a keyboard attached,
    /// nothing open that takes the keyboard.
    var wantsAutomatic: Bool { onScreen && attached && takers.isEmpty }

    /// The person's own keyboard is up: the Keyboard button lights, the tour counts it.
    var isOwn: Bool { hold == .own }

    /// Take it for the hardware keyboard when wanted and nobody holds it.
    private var takeIfWanted: [Action] { hold == .none && wantsAutomatic ? [.take(automatic: true)] : [] }

    // MARK: Events

    /// A new input view joined a window and is now the current one: a session's start, a rotation's
    /// other layout, a reconnect's new screen. It holds nothing yet. The old view's resignation, when it
    /// comes, is the old view's (the proxy does not pass it on).
    mutating func joined() -> [Action] {
        onScreen = true
        hold = .none
        lastHeld = .none
        return takeIfWanted
    }

    /// The current input view left its window (UIKit takes its first responder with it).
    mutating func left() {
        onScreen = false
        hold = .none
    }

    /// A hardware keyboard attached or the last one went. Only a change acts: an attach takes the
    /// keyboard if wanted; a detach lets the hardware keyboard's hold go (the person's own stays: they
    /// asked for the keyboard, and iPadOS now shows its software one).
    mutating func keyboard(attached now: Bool) -> [Action] {
        guard now != attached else { return [] }
        attached = now
        if now { return takeIfWanted }
        return hold == .automatic ? [.letGo] : []
    }

    /// What is open changed. Something open: the hardware keyboard's hold lets go (the person's own
    /// stays, as before: the Settings panel, the tour and the pairing overlay take it down themselves,
    /// the drawer and the Menus pull-down never did). The last one closed: taken for the hardware
    /// keyboard if wanted, unless the person's own came back first.
    mutating func takers(_ now: Set<Taker>) -> [Action] {
        let was = takers
        takers = now
        if !now.isEmpty { return hold == .automatic ? [.letGo] : [] }
        return was.isEmpty ? [] : takeIfWanted
    }

    /// The Keyboard button (and the portrait key row's keyboard cap). Nobody holds it: the person's
    /// own (the software keyboard; with a hardware keyboard attached, iPadOS's own small bar), while a
    /// view is in a window (between a rotation's two views, nothing). The hardware keyboard holds it:
    /// now the person's. The person holds it: down, and back to the hardware keyboard at once when it
    /// is wanted, so the software keyboard goes and keys still reach the Mac.
    mutating func toggled() -> [Action] {
        switch hold {
        case .none: return onScreen ? [.take(automatic: false)] : []
        case .automatic:
            hold = .own
            return [.makeOwn]
        case .own:
            guard wantsAutomatic else { return [.letGo] }
            hold = .automatic
            return [.makeAutomatic]
        }
    }

    /// `setKeyboard(shown:)`. True: the person's keyboard put back (the Settings panel or the tour
    /// closing over the keyboard they had up, the Menus pull-down after Settings; DEBUG
    /// `-SillKeyboard 1`), while a view is in a window. False: whoever holds it lets go (the Settings
    /// panel, the tour and the pairing overlay opening).
    mutating func shown(_ show: Bool) -> [Action] {
        guard show else { return hold == .none ? [] : [.letGo] }
        switch hold {
        case .none: return onScreen ? [.take(automatic: false)] : []
        case .automatic:
            hold = .own
            return [.makeOwn]
        case .own: return []
        }
    }

    /// The kind a first responder UIKit gives back by itself would be (the view needs it before it
    /// becomes first responder, for its input view): what this view last held, else the hardware
    /// keyboard's when that is wanted, else the person's.
    var unpromptedKind: Hold {
        if lastHeld != .none { return lastHeld }
        return wantsAutomatic ? .automatic : .own
    }

    /// The current view became first responder. `automatic`: what was asked (`take`); nil when UIKit
    /// did it by itself, which counts as `unpromptedKind`. A hardware keyboard's hold that is not
    /// wanted any more lets go at once.
    mutating func became(automatic: Bool?) -> [Action] {
        if let automatic {
            hold = automatic ? .automatic : .own
        } else {
            hold = unpromptedKind
        }
        return hold == .automatic && !wantsAutomatic ? [.letGo] : []
    }

    /// The current view resigned: let go of here, or another responder took the keyboard (a text field
    /// this rule does not know). Not fought: the next moment above takes it back.
    mutating func resigned() {
        if hold != .none { lastHeld = hold }
        hold = .none
    }
}

/// A scroll from the iPad's own trackpad (two fingers), a Magic Mouse or a mouse's wheel over the picture
/// (docs/hardware-keyboard-plan.md §3, issue #130, PR #217): how far it has gone, and where on the picture
/// all of it goes. Its pan (InputOverlayView's `trackpadScroll` and `wheelScroll`) has no touch and the
/// pointer stays where it is, but UIKit moves the pan's location on by its translation, as if a finger had
/// been dragged from the pointer (measured in the iOS 27 simulator, three notches of a wheel over a pointer
/// at y 308.8: the pan's translation 3, 6 and 9 pt, its location at y 311.8, 314.8 and 317.8). Posted at
/// the pan's location, a scroll's events walked off the pointer by as much as it scrolled (a synthetic
/// host's log: ten notches from y 447 to 497 of the picture's 949, phased events of 194 points from 459 to 636),
/// and the Mac takes each to what is under it (InputInjector's `postScroll`): at first the window under the
/// pointer, then whatever the point had reached, or the picture's edge it is held to.
/// Every event of the scroll, its end and its coast now go where the pointer was as it began: the pan's
/// first location less its first reading.
///
/// Each reading is taken and the pan's translation zeroed (InputOverlayView), so a reading is what moved
/// since the last one whether UIKit adds a scroll's events up, as it does in the simulator (and as it does
/// a finger's), or hands each event only its own movement, as PR #217 reasoned a Magic Keyboard does: `total`
/// adds the readings up into the translation a finger's pan would have, which the scroll path diffs as it
/// does a finger's.
///
/// Pure: Foundation and CoreGraphics, checked in Tests/checks/hardware-keyboard.
struct PointerScroll {
    /// Where the pointer was as the scroll began, in the view's points: where every event of it goes.
    private(set) var at: CGPoint = .zero
    /// The scroll so far: every reading since it began added up.
    private(set) var total: CGPoint = .zero

    /// The pan began: its location, and its first reading (what moved before it began, which that
    /// location already has in it).
    mutating func began(at location: CGPoint, reading: CGPoint) {
        at = CGPoint(x: location.x - reading.x, y: location.y - reading.y)
        total = reading
    }

    /// A later event (a change, the end, a cancel): what moved since the last reading.
    mutating func moved(_ reading: CGPoint) {
        total = CGPoint(x: total.x + reading.x, y: total.y + reading.y)
    }
}

/// Whether the stream's input view asks the focus system to move to it (Sill #471, an open
/// report with no published patch). The focus system delivers a key to the focused item
/// before the first responder. A bar button it focused on its own turns Space into a press,
/// the Apps drawer opens, and `pressesBegan` never sees the key.
///
/// UIKit's `becomeFirstResponder` returns true when the view is already first responder,
/// and the hardware-keyboard rule's `take` calls it every time. Only a transition from
/// not first responder asks for focus, so a repeated take does not pull focus off a
/// control Full Keyboard Access has moved to. A taker that has the keyboard (the drawer,
/// Menus, Settings, a field) is not asked either.
enum StreamKeyFocus {
    /// Ask for keyboard focus. `wasFirstResponder` is the view's state before
    /// `becomeFirstResponder`. `takerOpen` is the hardware-keyboard rule's takers.
    static func claim(wasFirstResponder: Bool, takerOpen: Bool) -> Bool {
        !wasFirstResponder && !takerOpen
    }
}

/// What `InputOverlayView` does with one hardware press while UIKit may still deliver it
/// to a focused overlay that no longer owns the Mac's keyboard (Sill #471). The Apps
/// drawer and Menus leave the person's own hold (`.own`) as first responder, so handing
/// the press to `super` would insert it through this same view. A new down is admitted
/// only while this view is the stream's first responder and no taker is open. An up of a
/// key already forwarded, consumed, or swallowed (an Escape a key command already sent)
/// uses that bookkeeping. An up UIKit owned before the taker, which this overlay never
/// tracked, still goes to `super`. A new down is dropped while this view is first
/// responder, so it cannot become remote text. Teardown is `ForwardedKeys.releaseAll`,
/// which also clears `swallowed`.
enum HardwareKeyGate {
    enum Route: Equatable {
        /// The existing down path: terminal keys, modifiers, and `ForwardedKeys`.
        case admit
        /// The existing up or cancel of a key this overlay already took.
        case settle
        /// Do not send it and do not call `super`. This view would type it.
        case drop
        /// `super`. An untracked up or cancel, or a down when this view is not first responder.
        case system
    }

    /// `tracked`: the usage is in the forwarded downs, the consumed set, or `swallowed`.
    /// `admits`: current stream first responder, and no keyboard taker.
    /// A tracked up settles before anything else. An untracked up goes to UIKit even
    /// while this view is first responder and a taker is open. A new down does not.
    static func route(down: Bool, tracked: Bool, admits: Bool, firstResponder: Bool) -> Route {
        if !down && tracked { return .settle }
        if !down { return .system }
        if admits { return .admit }
        return firstResponder ? .drop : .system
    }

    /// Whether this press is already in the overlay's bookkeeping. A swallowed Escape is
    /// included: its up must settle, not fall through to UIKit, even while keys are admitted.
    static func tracks(down: [UInt16], consumed: Set<UInt16>, swallowed: Set<UInt16>, usage: UInt16) -> Bool {
        down.contains(usage) || consumed.contains(usage) || swallowed.contains(usage)
    }
}

/// The one return when the last taker closes (Sill #471). The person's own keyboard
/// (`.own`) does not resign, so closing Apps or Menus does not become first responder
/// again and does not claim focus. The overlay remembers a return only after it has
/// seen that it itself was the focused item and has moved focus. `closing` restores
/// once, only while this overlay still owns input, in the same window and scene, and
/// the live focused item is the same non-nil item the fence landed on. A missing
/// landing and a missing live item do not match.
enum FocusReturn {
    enum Close: Equatable { case restore, leave }

    /// The last taker closed. `recorded` and `live` are focus-item identities.
    /// Nil is not an identity. `ownsInput` is the current overlay still admitting
    /// hardware keys. `sameScene` is this window and scene.
    static func closing(recorded: ObjectIdentifier?, live: ObjectIdentifier?, ownsInput: Bool, sameScene: Bool) -> Close {
        guard ownsInput, sameScene, let recorded, let live, recorded == live else { return .leave }
        return .restore
    }
}
