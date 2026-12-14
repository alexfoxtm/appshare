import Foundation

// Offline proof for the Home LAN browse exhaustion predicate.
//
// The live decision is fed by LANBrowseSource on the browse queue: the
// NWBrowser state (failed / policy-denied) and the generic NWPathMonitor's
// available interface kinds. This fixture compiles the exact pure seam and
// drives the truth table, including the two defects it fixes: Wi-Fi off with
// cellular active must exhaust, and a merely empty-but-live browse must not.
//
// Build + run (from the repo root):
//   swiftc -o /tmp/browse-terminal-proof \
//     apps/mobile/modules/appshare-network/ios/RemoteIdentity.swift \
//     apps/mobile/modules/appshare-network/ios/PairedMacs.swift \
//     apps/mobile/modules/appshare-network/ios/LANDiscoverySeam.swift \
//     apps/mobile/modules/appshare-network/ios/LANBrowseSeam.swift \
//     apps/mobile/modules/appshare-network/ios/BrowseTerminalProof/main.swift \
//   && /tmp/browse-terminal-proof
//
// Excluded from the pod on purpose: the podspec's `source_files = '*.swift'`
// glob is top-level only, so this subdirectory never joins the app build.

var failures = 0
func check(_ name: String, _ cond: @autoclosure () -> Bool, _ detail: String = "") {
    if cond() {
        print("PASS \(name)")
    } else {
        failures += 1
        print("FAIL \(name) \(detail)")
    }
}

// Before the first path update nothing is provable: keep the window.
check("unchecked-path-live",
      !LANBrowseSeam.browseExhausted(browserFailed: false, policyDenied: false,
                                    pathChecked: false, hasWifi: false, hasEthernet: false))

// An empty-but-live browse still waits: Wi-Fi present, nothing found yet.
check("empty-wifi-browse-live",
      !LANBrowseSeam.browseExhausted(browserFailed: false, policyDenied: false,
                                    pathChecked: true, hasWifi: true, hasEthernet: false))

// Wired-only (iPad / USB-C Ethernet) is a usable LAN route.
check("wired-only-live",
      !LANBrowseSeam.browseExhausted(browserFailed: false, policyDenied: false,
                                    pathChecked: true, hasWifi: false, hasEthernet: true))
check("wifi-and-wired-live",
      !LANBrowseSeam.browseExhausted(browserFailed: false, policyDenied: false,
                                    pathChecked: true, hasWifi: true, hasEthernet: true))

// Wi-Fi off with cellular active: the generic path is satisfied but offers no
// LAN interface, so the browse is exhausted immediately.
check("cellular-only-exhausted",
      LANBrowseSeam.browseExhausted(browserFailed: false, policyDenied: false,
                                   pathChecked: true, hasWifi: false, hasEthernet: false))

// Local Network denied and platform failure are terminal even when the path
// still looks usable; each can never yield a lease until restart.
check("policy-denied-exhausted",
      LANBrowseSeam.browseExhausted(browserFailed: false, policyDenied: true,
                                   pathChecked: true, hasWifi: true, hasEthernet: true))
check("policy-denied-before-path-exhausted",
      LANBrowseSeam.browseExhausted(browserFailed: false, policyDenied: true,
                                   pathChecked: false, hasWifi: false, hasEthernet: false))
check("browser-failed-exhausted",
      LANBrowseSeam.browseExhausted(browserFailed: true, policyDenied: false,
                                   pathChecked: true, hasWifi: true, hasEthernet: true))

if failures == 0 {
    print("browse terminal proof: all checks passed")
} else {
    print("browse terminal proof: \(failures) failure(s)")
    exit(1)
}
