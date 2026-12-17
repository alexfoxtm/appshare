// InstalledAppOpen: an installed row's press opens the app without activating it, starts no
// second copy of one already running, and shares nothing.
import AppKit

var failures = 0
var cases = 0
func check(_ ok: Bool, _ what: String) {
    cases += 1
    print((ok ? "ok   " : "FAIL ") + what)
    if !ok { failures += 1 }
}

let url = URL(fileURLWithPath: "/Applications/Sample.app")
let bundle = "com.example.sample"
var launches: [(URL, NSWorkspace.OpenConfiguration)] = []

let running = InstalledAppOpen.Opener(
    isRunning: { $0 == bundle },
    launch: { launches.append(($0, $1)); return nil })
let already = await InstalledAppOpen.open(url: url, bundleID: bundle, using: running)
check(already == .alreadyOpen, "an app already running is already open")
check(launches.isEmpty, "an app already running is not opened again")

let closed = InstalledAppOpen.Opener(
    isRunning: { _ in false },
    launch: { launches.append(($0, $1)); return nil })
let opened = await InstalledAppOpen.open(url: url, bundleID: bundle, using: closed)
check(opened == .opened, "a closed app opens")
check(launches.count == 1, "one open ask")
check(launches.first?.0 == url, "the verified url is the one opened")
check(launches.first?.1.activates == false, "the open does not activate the app")
check(launches.first?.1.createsNewApplicationInstance == false, "the open starts no new instance")
check(launches.first?.1.allowsRunningApplicationSubstitution == false, "the open allows no substitution")

let failing = InstalledAppOpen.Opener(
    isRunning: { _ in false },
    launch: { _, _ in NSError(domain: "check", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not open."]) })
let failed = await InstalledAppOpen.open(url: url, bundleID: bundle, using: failing)
check(failed == .failed("Could not open."), "a launch error is reported")

print("\(cases - failures) of \(cases) checks passed")
exit(failures == 0 ? 0 : 1)
