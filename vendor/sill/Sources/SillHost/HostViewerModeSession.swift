import Foundation
import StreamProtocol

/// One instance belongs to one authenticated socket. Offers are single-use and bound to the
/// console revision. Delayed capture, picker and PTY work retain their original selection.
final class HostViewerModeSession: @unchecked Sendable {
    struct Selection: Equatable, Sendable {
        let mode: ViewerMode
        let lockRevision: UInt64
        let display: String?
        let control: Bool
        let id = UUID()

        init(mode: ViewerMode, lockRevision: UInt64, display: String? = nil, control: Bool = false) {
            self.mode = mode
            self.lockRevision = lockRevision
            self.display = display
            self.control = control
        }
    }

    static func negotiates(version: Int?, encrypted: Bool, paired: Bool, local: Bool) -> Bool {
        version == ViewerModeState.version && encrypted && paired && local
    }

    private let lock = NSLock()
    private var generation = UUID()
    private var offered: [ViewerMode] = []
    private var revision: UInt64?
    private var selection: Selection?
    private var active: ViewerMode?
    private var note: String?
    private var mirror: ViewerMirrorState?
    let automaticMirrorControl: Bool

    init(automaticMirrorControl: Bool = false) {
        self.automaticMirrorControl = automaticMirrorControl
    }

    var selected: Selection? { lock.withLock { selection } }
    var activeMode: ViewerMode? { lock.withLock { active } }

    func admitsMirror(generation: UUID?, at revision: UInt64) -> Bool {
        lock.withLock { active == .mirror && selection?.lockRevision == revision && selection?.id == generation }
    }

    func publishes(_ state: ViewerModeState) -> Bool {
        lock.withLock {
            state.generation == generation.uuidString.lowercased() && state.active == active
                && state.mirror == mirror && state.note == note
        }
    }

    func offer(_ modes: [ViewerMode], at revision: UInt64, mirror: ViewerMirrorState? = nil) -> ViewerModeState {
        lock.withLock {
            let displayOfferChanged = self.mirror?.displays != mirror?.displays || self.mirror?.display != mirror?.display
                || self.mirror?.canControl != mirror?.canControl || self.mirror?.controlScope != mirror?.controlScope
            if self.revision != revision || offered != modes || displayOfferChanged {
                generation = UUID()
                offered = modes
                self.revision = revision
            }
            self.mirror = mirror
            return ViewerModeState(generation: generation.uuidString.lowercased(), offered: offered,
                                   active: active, note: note, mirror: mirror)
        }
    }

    func rejected(_ request: ViewerModeRequest) {
        lock.withLock {
            if request.generation == generation.uuidString.lowercased() { generation = UUID() }
            note = "The Mac’s available views changed. Choose again."
        }
    }

    func begin(_ request: ViewerModeRequest, at revision: UInt64) -> Selection? {
        lock.withLock {
            guard self.revision == revision, offered.contains(request.mode),
                  request.generation == generation.uuidString.lowercased() else { return nil }
            if let display = request.display, mirror?.displays.contains(where: { $0.id == display }) != true { return nil }
            if request.control == true, mirror?.canControl != true { return nil }
            let control = request.mode == .mirror && (request.control ?? automaticMirrorControl)
            let next = Selection(mode: request.mode, lockRevision: revision, display: request.display, control: control)
            generation = UUID()
            selection = next
            active = nil
            note = nil
            mirror = nil
            return next
        }
    }

    /// Consume the current offer without replacing the selection that owns the picture.
    func regrantMirrorControl(_ request: ViewerModeRequest, at revision: UInt64) -> Bool {
        lock.withLock {
            guard request.mode == .mirror, let control = request.control, let mirror,
                  let selected = selection, selected.lockRevision == revision,
                  active == .mirror, self.revision == revision, offered.contains(.mirror),
                  request.generation == generation.uuidString.lowercased(),
                  request.display == mirror.display, !control || mirror.canControl else { return false }
            generation = UUID()
            note = nil
            return true
        }
    }

    func permitsPicker(_ action: WindowPickerMessage.Action, under candidate: Selection) -> Bool {
        lock.withLock {
            selection == candidate && (active == .windows || (active == .mirror && action != .choose))
        }
    }

    @discardableResult
    func mirrorFocusNote(_ message: String?, under candidate: Selection) -> Bool {
        lock.withLock {
            guard selection == candidate, active == .mirror else { return false }
            let bounded = message.map { String($0.prefix(WindowPickerState.maxNote)) }
            guard note != bounded else { return false }
            note = bounded
            return true
        }
    }

    @discardableResult
    func activate(_ candidate: Selection) -> Bool {
        lock.withLock {
            guard selection == candidate else { return false }
            active = candidate.mode
            return true
        }
    }

    func reset(note: String? = nil) {
        lock.withLock {
            generation = UUID()
            revision = nil
            offered = []
            selection = nil
            active = nil
            self.note = note
            mirror = nil
        }
    }
}
