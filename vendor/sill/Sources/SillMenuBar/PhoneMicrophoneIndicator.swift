import AppKit
import Foundation

/// One phone's claim on the Mac's microphone: the session feeding it and the name shown for it.
///
/// A phone is identified by its session, as `MicrophoneReceiver` numbers connections: a reconnect is a
/// new session, so the phone it replaced is told so rather than left thinking it still feeds the Mac.
/// The name is the cleaned display name ("Galaxy S24", "iPad"), never a serial or an account.
package struct PhoneMicrophoneSource: Equatable, Sendable {
    package var session: Int
    package var name: String

    package init(session: Int, name: String) {
        self.session = session
        self.name = name
    }
}

/// A control the Mac sends a phone about the microphone (design-v2.1, "Wire"): the names on the wire.
/// `replaced` is the visible notice to the phone that just lost the input; `stopped` answers Stop.
package enum PhoneMicrophoneControl: String, Equatable, Sendable {
    case armed = "microphone.armed"
    case replaced = "microphone.replaced"
    case stopped = "microphone.stopped"
}

/// One control and the session it goes to.
package struct PhoneMicrophoneCommand: Equatable, Sendable {
    package var control: PhoneMicrophoneControl
    package var session: Int

    package init(control: PhoneMicrophoneControl, session: Int) {
        self.control = control
        self.session = session
    }
}

/// The rules between the phones and the Mac's microphone: one phone feeds it at a time.
///
/// Arming a phone makes it the source. Arming another replaces it: the first is told
/// `microphone.replaced` and the second `microphone.armed`, and the first's sound is no longer taken
/// (`takesSound`), so two voices are never mixed. Stop tells the source `microphone.stopped` and
/// clears it; a phone's own stop (or a session ending) only clears it. Pure: the indicator applies
/// the commands, and the receiver asks `takesSound` before a packet is played.
package struct PhoneMicrophoneArbiter: Equatable, Sendable {
    /// The phone feeding the Mac's microphone now; nil when none is.
    package private(set) var source: PhoneMicrophoneSource?

    package var isArmed: Bool { source != nil }

    package init() {}

    /// `phone` turned the session mic on (the Mac already trusted it): it becomes the source.
    /// Returns the controls to send: `armed` to it, and `replaced` to the phone it took the input
    /// from. Arming the phone that is already the source changes nothing (its name may be updated).
    @discardableResult
    package mutating func arm(_ phone: PhoneMicrophoneSource) -> [PhoneMicrophoneCommand] {
        if let source, source.session == phone.session {
            self.source = phone
            return []
        }
        var commands: [PhoneMicrophoneCommand] = []
        if let previous = source {
            commands.append(PhoneMicrophoneCommand(control: .replaced, session: previous.session))
        }
        source = phone
        commands.append(PhoneMicrophoneCommand(control: .armed, session: phone.session))
        return commands
    }

    /// `session` turned the mic off, or its connection ended: the source is cleared, nothing is sent
    /// back (the phone asked for it). A phone that is not the source changes nothing.
    @discardableResult
    package mutating func disarm(session: Int) -> [PhoneMicrophoneCommand] {
        guard source?.session == session else { return [] }
        source = nil
        return []
    }

    /// The Mac's Stop: the source is told `microphone.stopped` and cleared.
    @discardableResult
    package mutating func stop() -> [PhoneMicrophoneCommand] {
        guard let source else { return [] }
        self.source = nil
        return [PhoneMicrophoneCommand(control: .stopped, session: source.session)]
    }

    /// Whether sound from `session` may be taken: only the one source's, never a replaced phone's.
    package func takesSound(from session: Int) -> Bool { source?.session == session }
}

/// The Mac's microphone indicator in the menu bar while a phone feeds AppShare Microphone, and Stop.
///
/// It is a second status item, shown only while the microphone is armed: a microphone icon, the
/// phone's name, the apps reading the input when known, and Stop Phone Microphone. Stop tells the
/// phone (`microphone.stopped`) and runs `stopFeed` for the Mac's half (clear the allow list, fence
/// the feed, restore the input), in that order: the local feed is silenced even if the phone never
/// hears the control. One source at a time: a second phone's arm replaces the first, which is told
/// `microphone.replaced`, and only the new source's sound is taken (never mixed).
///
/// The app wires it (`send` to the phone's connection, `stopFeed` to the coordinator) and feeds it
/// the phones' arms and the readers' names; nothing here touches the wire or Core Audio itself.
@MainActor
package final class PhoneMicrophoneIndicator: NSObject {
    /// The app's one indicator: a second one would be a second icon.
    package static let shared = PhoneMicrophoneIndicator()

    /// Sends one control to a phone's session: the coordinator's connection lookup in the app.
    package var send: ((PhoneMicrophoneCommand) -> Void)?
    /// Stop's Mac half, run before the phone is told: clear the allow list, fence the feed and restore
    /// the Mac's input (the coordinator).
    package var stopFeed: (() -> Void)?

    package private(set) var arbiter = PhoneMicrophoneArbiter()
    /// Shown in the menu bar now (false while no phone feeds the microphone).
    package var isVisible: Bool { item.isVisible }
    package var source: PhoneMicrophoneSource? { arbiter.source }

    private let item: NSStatusItem
    private let menu = NSMenu()
    private let sourceRow = NSMenuItem()
    private let readersRow = NSMenuItem()
    private let stopRow = NSMenuItem()
    private var readers: [String] = []
    /// At most this many reading apps are named; the rest are counted.
    private static let namedReaders = 3

    package override init() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        let image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Microphone in use")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.setAccessibilityLabel("Microphone in use")
        item.isVisible = false
        menu.autoenablesItems = false
        sourceRow.isEnabled = false
        readersRow.isEnabled = false
        readersRow.isHidden = true
        stopRow.title = "Stop Phone Microphone"
        stopRow.target = self
        stopRow.action = #selector(stopFromMenu(_:))
        menu.addItem(sourceRow)
        menu.addItem(readersRow)
        menu.addItem(.separator())
        menu.addItem(stopRow)
        item.menu = menu
    }

    /// `phone` armed: it is the source, the menu-bar indicator shows it, and the controls the arbiter
    /// returns go to the phones. Returns them (the tests read them).
    @discardableResult
    package func arm(_ phone: PhoneMicrophoneSource) -> [PhoneMicrophoneCommand] {
        let commands = arbiter.arm(phone)
        for command in commands { send?(command) }
        refresh()
        return commands
    }

    /// `session` disarmed (its mic went off, or it left): the indicator hides when nothing is left.
    @discardableResult
    package func disarm(session: Int) -> [PhoneMicrophoneCommand] {
        let commands = arbiter.disarm(session: session)
        for command in commands { send?(command) }
        if arbiter.source == nil { readers = [] }
        refresh()
        return commands
    }

    /// Stop Phone Microphone: the Mac's feed first, then the phone is told, and the indicator hides.
    package func stop() {
        let commands = arbiter.stop()
        stopFeed?()
        for command in commands { send?(command) }
        readers = []
        refresh()
    }

    /// The source is gone (its mic went off, its session ended, a route failed, or the Mac
    /// stopped it): hide the item without running Stop again. Stop's phone half already ran.
    package func hide() {
        if let session = arbiter.source?.session { arbiter.disarm(session: session) }
        readers = []
        refresh()
    }

    /// The apps reading AppShare Microphone now, as the menu names them (none: the row is hidden).
    package func show(readers: [String]) {
        self.readers = readers
        showReaders()
    }

    @objc private func stopFromMenu(_ sender: Any?) { stop() }

    private func refresh() {
        guard let source = arbiter.source else {
            item.isVisible = false
            sourceRow.title = ""
            sourceRow.toolTip = nil
            readersRow.isHidden = true
            return
        }
        item.isVisible = true
        item.button?.toolTip = "\(source.name) is the Mac’s microphone"
        item.button?.setAccessibilityValue(source.name)
        sourceRow.title = "Microphone: \(source.name)"
        if #available(macOS 14.4, *) {
            sourceRow.subtitle = "In use"
        } else {
            sourceRow.toolTip = "In use"
        }
        showReaders()
    }

    private func showReaders() {
        guard arbiter.source != nil, !readers.isEmpty else { readersRow.isHidden = true; return }
        let named = readers.prefix(Self.namedReaders)
        let rest = readers.count - named.count
        readersRow.title = "Used by " + named.joined(separator: ", ") + (rest > 0 ? " and \(rest) more" : "")
        readersRow.isHidden = false
    }
}
