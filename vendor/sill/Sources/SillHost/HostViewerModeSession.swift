import Foundation
import StreamProtocol

/// One instance belongs to one authenticated socket. Offers are single-use and bound to the
/// console revision. Delayed capture, picker and PTY work retain their original selection.
final class HostViewerModeSession: @unchecked Sendable {
    struct Selection: Equatable, Sendable {
        let mode: ViewerMode
        let lockRevision: UInt64
        let id = UUID()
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

    var selected: Selection? { lock.withLock { selection } }
    var activeMode: ViewerMode? { lock.withLock { active } }

    func admitsMirror(generation: UUID?, at revision: UInt64) -> Bool {
        lock.withLock { active == .mirror && selection?.lockRevision == revision && selection?.id == generation }
    }

    func publishes(_ state: ViewerModeState) -> Bool {
        lock.withLock { state.generation == generation.uuidString.lowercased() && state.active == active }
    }

    func offer(_ modes: [ViewerMode], at revision: UInt64) -> ViewerModeState {
        lock.withLock {
            if self.revision != revision || offered != modes {
                generation = UUID()
                offered = modes
                self.revision = revision
            }
            return ViewerModeState(generation: generation.uuidString.lowercased(), offered: offered,
                                   active: active, note: note)
        }
    }

    func begin(_ request: ViewerModeRequest, at revision: UInt64) -> Selection? {
        lock.withLock {
            guard self.revision == revision, offered.contains(request.mode),
                  request.generation == generation.uuidString.lowercased() else { return nil }
            let next = Selection(mode: request.mode, lockRevision: revision)
            generation = UUID()
            selection = next
            active = nil
            note = nil
            return next
        }
    }

    func permitsPicker(_ action: WindowPickerMessage.Action, under candidate: Selection) -> Bool {
        lock.withLock {
            selection == candidate && (active == .windows || (active == .mirror && action != .choose))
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
        }
    }
}
