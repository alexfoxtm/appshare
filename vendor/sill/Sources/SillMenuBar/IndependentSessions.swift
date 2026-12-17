import Foundation

/// The sessions beside a share that each own their own Stop: a display's Mirror input control
/// and every dedicated Terminal. A row carries its session's opaque target and is matched by
/// that target alone, so one Stop never stands for another even when two rows name the same
/// device.
struct IndependentSessions<TerminalTarget: Equatable, MirrorTarget: Equatable>: Equatable {
    struct Terminal: Equatable {
        var target: TerminalTarget
        var recipient: String
        /// Waiting for its grant: the row says it is opening, not open.
        var pending: Bool

        /// The native menu's row. A pending request keeps its device unnamed, as before.
        var menuTitle: String { pending ? "Stop Terminal Request" : "Stop Terminal" }
        var menuSubtitle: String? { pending ? nil : recipient }

        /// The panel's row.
        var panelTitle: String { pending ? "Opening Terminal" : "Terminal" }
        var panelDetail: String {
            pending ? "A paired device is opening Terminal on this Mac."
                : "\(recipient) has Terminal access on this Mac."
        }
    }

    struct Mirror: Equatable {
        var target: MirrorTarget
        /// The person at the Mac stopped control: the row offers Allow Control instead of Stop.
        var stopped: Bool = false
        /// The device the row is about, named for every row.
        var recipient: String?
    }

    var terminals: [Terminal] = []
    var mirror: Mirror?
    var stoppedDevices: [Mirror] = []

    enum Row: Equatable {
        case mirror(Mirror)
        case terminal(Terminal)
    }

    /// Mirror first: it owns the picture. Stopped devices follow, then Terminals in the
    /// coordinator's order.
    var rows: [Row] {
        (mirror.map { [.mirror($0)] } ?? []) + stoppedDevices.map { .mirror($0) } + terminals.map { .terminal($0) }
    }

    /// The open menu can outlive a session. A row's Stop is offered only while its exact target
    /// is still live; a name or a position is never the identity.
    func stillLive(_ target: TerminalTarget) -> Bool {
        terminals.contains { $0.target == target }
    }

    func stillLiveMirror(_ target: MirrorTarget) -> Bool {
        mirror?.target == target || stoppedDevices.contains { $0.target == target }
    }
}
