import Network

/// Bounded TCP keepalive for an authenticated LAN connection.
///
/// The Mirror reader blocks on `receive` with no read deadline of its own, so
/// a Mac that sleeps and silently stops answering while its route stays valid
/// would leave the link connected forever and the retry owner idle. Keepalive
/// probes turn that silence into a connection error, which the reader already
/// reports as a lost transport.
enum LANKeepalive {
    /// Seconds of silence before the first probe.
    static let idleSeconds = 5
    /// Seconds between unanswered probes.
    static let intervalSeconds = 2
    /// Unanswered probes before the connection fails.
    static let probes = 3
    /// Seconds of unacknowledged data before the connection is dropped.
    static let dropSeconds = 15

    /// Worst-case silence before the kernel fails the connection. The probe
    /// budget bounds an idle link; the drop timer bounds unacknowledged data,
    /// which pauses probes, so the wider of the two wins.
    static var boundSeconds: Int { max(idleSeconds + intervalSeconds * probes, dropSeconds) }

    static func configure(_ tcp: NWProtocolTCP.Options) {
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = idleSeconds
        tcp.keepaliveInterval = intervalSeconds
        tcp.keepaliveCount = probes
        tcp.connectionDropTime = dropSeconds
    }
}
