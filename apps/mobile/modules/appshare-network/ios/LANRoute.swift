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

    /// Whether a live path can carry pairing on this build.
    static func isPairingPath(_ path: NWPath) -> Bool {
        isPairingPath(satisfied: path.status == .satisfied,
                      usesWifi: path.usesInterfaceType(.wifi),
                      usesWiredEthernet: path.usesInterfaceType(.wiredEthernet))
    }

    /// Pure path policy: a device requires a satisfied Wi-Fi path (its
    /// monitor is Wi-Fi-filtered), while the Simulator, which has no Wi-Fi
    /// radio, also accepts the host's wired Ethernet. `simulator` is
    /// `isSimulator` at every production call site; the offline proofs pass
    /// both values to pin the device and Simulator builds.
    static func isPairingPath(satisfied: Bool, usesWifi: Bool, usesWiredEthernet: Bool,
                              simulator: Bool = isSimulator) -> Bool {
        guard satisfied else { return false }
        if usesWifi { return true }
        return simulator && usesWiredEthernet
    }
}
