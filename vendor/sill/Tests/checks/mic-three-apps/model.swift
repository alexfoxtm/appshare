import Foundation

/// The device's identity as Core Audio sees it: the same object, stream and UID for the whole switch.
struct MicDeviceIdentity: Equatable {
    var objectID: UInt64
    var streamID: UInt64
    var uid: String
}

/// What one reader's 10 ms packet carries.
enum ReaderHearing: Equatable {
    case mac
    case phone
    case dropped
    case feedback
}

/// The reference model of AppShare Microphone carrying three readers at once (design v2.1): one app
/// following the Mac's default input, one pinned to AppShare Microphone, and one already running
/// before the arm. Test-only: it stands in for the pass-through device until that lands, and the
/// check's mutants prove every assertion catches its named failure.
final class ThreeAppDevice {
    let identity = MicDeviceIdentity(objectID: 42, streamID: 43, uid: "net.waypair.appshare.microphone")

    /// The source the device's input carries: the Mac's own input while the button is off, the phone's while it is on.
    private(set) var passthrough: ReaderHearing = .mac
    /// Packets a handoff would drop; the design allows at most one 10 ms packet, never more.
    private(set) var gap = 0
    /// How often the device was torn down and rebuilt: never during a switch.
    private(set) var restarts = 0

    private(set) var activeRunning = false
    private(set) var activeStarts = 0
    private(set) var activeStops = 0

    private let defaultUID: () -> String
    init(defaultUID: @escaping () -> String) { self.defaultUID = defaultUID }

    func startActive() {
        activeStarts += 1
        activeRunning = true
    }

    func arm() {
        passthrough = .phone
    }

    func disarm() {
        passthrough = .mac
    }

    /// One 10 ms packet for each reader, in the HAL's cycle.
    func render() -> [String: ReaderHearing] {
        if gap > 0 {
            gap -= 1
            return ["follower": .dropped, "pinned": .dropped, "active": .dropped]
        }
        let source = passthrough
        return [
            "follower": defaultUID() == identity.uid ? source : .mac,
            "pinned": source,
            "active": activeRunning ? source : .dropped,
        ]
    }
}
