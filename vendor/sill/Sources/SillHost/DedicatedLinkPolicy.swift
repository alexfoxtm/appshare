import StreamProtocol

/// What a dedicated single-window or Terminal consent link carries as it is (#390). A pure rule
/// so the socket's private send and the checks agree on one list.
enum DedicatedLinkPolicy {
    /// The kinds delivered unchanged: the granted list, the capture geometry, the shared
    /// window's wait (the same kind says the window waits and that it is back, and it is not a
    /// picture, so the picture's liveness rule must not swallow it), the keepalives, and the
    /// Terminal session only on a consent link. Everything else is refused. Picture and
    /// parameter sets are judged by their own rules before this.
    static func admits(_ kind: StreamMessageKind, terminalConsent: Bool) -> Bool {
        switch kind {
        case .windowList, .captureGeometry, .sharedWindowWait, .pong, .tick: return true
        case .terminalSession: return terminalConsent
        default: return false
        }
    }
}
