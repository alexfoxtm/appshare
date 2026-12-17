import Foundation

/// Replay CG rows through the host filters and serialize the actual broker offer for the Galaxy test.
func writeRecordedPickerOffer(to output: URL) throws {
    let fixture = "Tests/checks/running-apps/macos-0630.tsv"
    let rows = try String(contentsOfFile: fixture, encoding: .utf8).split(separator: "\n")
        .map { $0.components(separatedBy: "\t") }
    let launched = WindowOwnerLaunch.launchServices(Date(timeIntervalSince1970: 50))
    let ownPID: Int32 = 11926
    let apps = rows.filter { $0[0] == "APP" }.map { row in
        RunningApps.App(pid: Int32(row[1])!, bundleID: row[2], name: row[3], isRegular: true,
                        // Model a hidden app. The capture itself has no hidden regular apps.
                        isHidden: row[4] == "true" || row[2] == "com.apple.mail",
                        isScopedOwner: false, launched: launched)
    }
    let byPID = Dictionary(uniqueKeysWithValues: apps.map { ($0.pid, $0) })
    var windowStates: [Int32: [String: Bool]] = [:]
    let windows = rows.filter { $0[0] == "WIN" }.compactMap { row -> RunningApps.Window? in
        let id = UInt32(row[1])!
        let owner = byPID[Int32(row[2])!]!
        let title = row[5]
        let size = row[6].split(separator: ",").last!.split(separator: "x").map { Double($0)! }
        let window = CatalogWindows.Window(title: title, appName: owner.name, bundleID: owner.bundleID,
                                           pid: owner.pid, layer: Int(row[3])!, width: size[0], height: size[1])
        guard CatalogWindows.lists(window, ownPID: ownPID) else { return nil }
        // CG did not record AX state. Model proof for these rows only and leave the others unknown.
        switch id {
        case 45: windowStates[owner.pid, default: [:]][title] = true
        case 161, 162, 13416, 19543, 19704: windowStates[owner.pid, default: [:]][title] = false
        default: break
        }
        return .init(windowID: id, pid: owner.pid, bundleID: owner.bundleID, appName: owner.name,
                     title: title, isOnScreen: row[4] == "true", intersectsDisplay: true)
    }
    precondition(apps.count == 19 && windows.count == 36, "Keep the recorded app and filtered window counts")
    let sources = RunningApps.sources(apps: apps, windows: windows, ownPID: ownPID,
                                      windowStates: { windowStates[$0.pid] ?? [:] })
    let expectedWindows: Set<UInt32> = [45, 148, 156, 159, 161, 162, 2863, 2892, 5515, 5516,
                                       13029, 13416, 13773, 19543, 19566, 19589, 19704]
    precondition(Set(sources.filter(\.isExactWindow).map(\.windowID)) == expectedWindows,
                 "Every titled open window is a choice, with or without an AX answer")

    let session = ObjectIdentifier(NSObject.self)
    let key = Data([1])
    var broker = WindowPickerBroker()
    guard case .lookup(let request) = broker.request(from: session, key: key, now: 10) else {
        fatalError("Expected a Running lookup")
    }
    precondition(broker.fill(request, sources: WindowPickerCatalog.arrange(sources), now: 10) == session)
    let offer = broker.state(for: session, key: key)
    precondition(offer.state == .ready && offer.pageCount == 1)
    try Wire.encode(offer).write(to: output, options: .atomic)
}
