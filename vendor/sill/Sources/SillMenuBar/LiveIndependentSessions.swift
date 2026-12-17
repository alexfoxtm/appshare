import SillHostCore

/// The Mac app's independent sessions, read from the coordinator: every dedicated Terminal and
/// the live Mirror input control. Each row keeps the coordinator's opaque stop target.
typealias LiveIndependentSessions = IndependentSessions<StreamCoordinator.TerminalStopTarget,
                                                        StreamCoordinator.MirrorStopTarget>

extension LiveIndependentSessions {
    @MainActor init(coordinator: StreamCoordinator) {
        self.init(terminals: coordinator.terminalSessions.map {
            .init(target: $0.target, recipient: $0.recipientName, pending: $0.pending)
        }, mirror: coordinator.mirrorStopTarget.map {
            .init(target: $0, stopped: $0.offersAllow, recipient: coordinator.mirrorStopTargetName)
        },
                  stoppedDevices: coordinator.stoppedMirrorDevices.map {
            .init(target: $0.target, stopped: true, recipient: $0.recipientName)
        })
    }
}
