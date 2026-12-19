import Network

/// Which observed interface may carry pairing and Wi-Fi-saved sessions.
///
/// A device pairs over Wi-Fi only. The iOS Simulator has no Wi-Fi radio: its
/// traffic leaves through the host's interface, and a Mac Studio host is on
/// wired Ethernet. Saved records keep `source: "wifi"` either way, so a
/// Simulator pairing behaves like a device pairing in every other respect.
enum LANRoute {
    /// Whether this binary was built for the iOS Simulator. Compile-time
    /// only: there is no runtime switch or Info.plist flag.
    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    /// The interface kinds pairing and Wi-Fi-saved sessions may use.
    ///
    /// `simulator` is `isSimulator` at every production call site; the
    /// offline proofs pass both values to pin the device and Simulator
    /// builds. Device builds are exactly Wi-Fi-only.
    static func isPairingInterface(_ type: NWInterface.InterfaceType,
                                   simulator: Bool = isSimulator) -> Bool {
        type == .wifi || (simulator && type == .wiredEthernet)
    }

    /// Enrollment monitor. On device this stays filtered to Wi-Fi; the
    /// Simulator watches the host path and gates it through `isPairingPath`.
    static func makePairingMonitor() -> NWPathMonitor {
        #if targetEnvironment(simulator)
        return NWPathMonitor()
        #else
        return NWPathMonitor(requiredInterfaceType: .wifi)
        #endif
    }

    /// Whether a path can carry pairing on this build. On device the monitor
    /// above already filtered to Wi-Fi, so a satisfied path is enough exactly
    /// as before; the Simulator accepts its Wi-Fi or wired host interface.
    static func isPairingPath(_ path: NWPath) -> Bool {
        guard path.status == .satisfied else { return false }
        #if targetEnvironment(simulator)
        return path.availableInterfaces.contains { isPairingInterface($0.type) }
        #else
        return true
        #endif
    }
}
