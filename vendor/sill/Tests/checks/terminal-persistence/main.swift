import Foundation
import Network
import StreamProtocol

@MainActor final class MacTerminalProcess {
    enum Output { case idle, bytes(Data), ended, failed }
    static var created: [MacTerminalProcess] = []
    var output: [Data] = []
    var received: [Data] = []
    var discarded = 0
    var stopped = false
    var readFailed = false

    init?(columns: Int, rows: Int) { Self.created.append(self) }
    func resize(columns: Int, rows: Int) -> Bool { !stopped }
    func discardPendingInput() { discarded += 1 }
    func drainInput() -> Bool { !stopped }
    func appendInput(_ bytes: Data) -> Bool { received.append(bytes); return !stopped }
    func readOutput() -> Output {
        if readFailed { return .failed }
        return output.isEmpty ? .idle : .bytes(output.removeFirst())
    }
    func stop() { stopped = true }
}

@MainActor private final class Fixture {
    let server = StreamServer()
    let first = HostMacTerminal.ResumeOwner(fingerprint: Data([1]), pairedAt: 1)
    let second = HostMacTerminal.ResumeOwner(fingerprint: Data([2]), pairedAt: 1)
    let repaired = HostMacTerminal.ResumeOwner(fingerprint: Data([1]), pairedAt: 2)
    let token = UUID()
    var now = ContinuousClock.now
    var count = 0
    var allowed = true
    lazy var host = HostMacTerminal(server: server, detachedLifetime: .seconds(30),
                                    now: { [unowned self] in now }) { [unowned self] in count = $0 }

    init() { MacTerminalProcess.created = [] }

    func route() -> NWConnection { NWConnection(host: "127.0.0.1", port: 9, using: .tcp) }

    @discardableResult
    func send(_ command: MacTerminal.Command, from route: NWConnection,
              as pairing: HostMacTerminal.ResumeOwner?, id: UUID = UUID()) async -> UUID {
        await host.receive(.init(id: id, command: command), from: route, resumableOwner: pairing, live: { true }) {
            self.allowed
        }
        return id
    }

    func start(_ token: UUID) -> MacTerminal.Command { .start(session: token, columns: 80, rows: 24) }
    func attach(_ token: UUID) -> MacTerminal.Command { .reattach(session: token, columns: 80, rows: 24) }

    func wait(_ test: () -> Bool, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(4)
        while !test(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(test(), "Terminal fixture timed out", line: line)
    }
}

@main struct Check {
    @MainActor static func main() async throws {
        let scratch = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try await continuity(scratch)
        try pairingSaveFailure(scratch)
        await lifecycleFences()
        liveReadFailure()
    }

    @MainActor static func liveReadFailure() {
        typealias IPC = MacTerminalKeeperIPC
        let keeper = MacTerminalKeeper()
        let key = IPC.Shell(host: Data(repeating: 0, count: 32), peer: Data(repeating: 1, count: 32),
                            pairedAt: 1, session: UUID())
        let reply = keeper.handle(.init(operation: .start, shell: key, grid: [80, 24]))
        let process = MacTerminalProcess.created.last!
        process.readFailed = true
        let failed = keeper.handle(.init(operation: .pull, shell: key, lease: reply.lease))
        precondition(failed.result == .failed && failed.count == 0 && process.stopped)
        print("PASS live PTY read failure retires the exact shell and reports failure")
    }

    static func pairingSaveFailure(_ scratch: URL) throws {
        let folder = scratch.appendingPathComponent("pairing-fixture")
        let store = try FileIdentityStore(directory: folder)
        let old = PairedDevice(fingerprint: "fixture", name: "Old", model: nil, pairedAt: 1,
                               method: PairRequest.code, cableDevice: "fixture-cable")
        let newer = PairedDevice(fingerprint: old.fingerprint, name: "New", model: nil, pairedAt: 2, method: PairRequest.qr)
        try store.savePaired([old])
        var live = try store.loadPaired()
        let records = folder.appendingPathComponent("paired.json")
        let backup = folder.appendingPathComponent("original.json")
        try FileManager.default.moveItem(at: records, to: backup)
        try FileManager.default.createDirectory(at: records, withIntermediateDirectories: false)
        do {
            live = try PairedDevice.savingReplacement(newer, in: live, store: store)
            preconditionFailure("Re-pair was accepted despite a failed save")
        } catch {
            precondition(live == [old])
        }
        try FileManager.default.removeItem(at: records)
        try FileManager.default.moveItem(at: backup, to: records)
        let persisted = try store.loadPaired()
        precondition(persisted == [old])
        live = try PairedDevice.savingReplacement(newer, in: live, store: store)
        let committed = try store.loadPaired()
        precondition(live == committed && live.first?.pairedAt == 2 && live.first?.cableDevice == old.cableDevice)
        print("PASS failed same-key pairing save retains live and stored generation")
    }

    @MainActor static func continuity(_ scratch: URL) async throws {
        let f = Fixture()
        defer { f.host.stopAll(reason: .exited) }
        let pin = Data(repeating: 1, count: 32)
        let mac = SavedMac(macID: MacID.make(fingerprint: pin), fingerprint: Base64URL.encode(pin), name: "Fixture",
                           recognitionKey: "", remotePort: 0, addresses: [], infoIssuedAt: 0,
                           pairedAt: Date(timeIntervalSinceReferenceDate: 811_234_567.1234567), method: "code")
        let pairing = MacTerminalSessionStore.Pairing(macID: mac.macID, fingerprint: mac.fingerprint, pairedAt: mac.pairedAt)
        let initial = MacTerminalSessionStore(directory: scratch)
        let scene = "fixture-window"
        try initial.save(f.token, for: pairing)
        let legacyVisible = try initial.visibleSession(for: pairing, in: scene)
        precondition(legacyVisible == nil)
        try initial.save(f.token, for: pairing, visibleScene: scene)
        let records = scratch.appendingPathComponent("sessions.json")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: records)) as! [String: Any]
        json["damaged-neighbour"] = ["pairing": false]
        try JSONSerialization.data(withJSONObject: json).write(to: records, options: .atomic)
        let original = f.route()
        let firstID = await f.send(f.start(f.token), from: original, as: f.first)
        await f.wait { f.server.commands(firstID).contains(.opened) }
        precondition(f.count == 1)
        let shell = MacTerminalProcess.created[0]
        let typed = Data([0x78])
        await f.send(.input(typed), from: original, as: f.first, id: firstID)
        precondition(shell.received == [typed])
        f.host.disconnect(ObjectIdentifier(original))
        precondition(!shell.stopped && shell.discarded == 1)

        // Fill the detached replay window, then finish a split OSC string between reads.
        shell.output = Array(repeating: Data(repeating: 0x78, count: 3900), count: 70)
        await f.wait { shell.output.isEmpty }
        shell.output = [Data("tail\u{1b}]52;fixture".utf8), Data("\u{7}✓".utf8)]
        let reopened = MacTerminalSessionStore(directory: scratch)
        let savedAgain = SavedMacs.decode(SavedMacs.encode([mac]))[0]
        let reopenedPairing = MacTerminalSessionStore.Pairing(macID: savedAgain.macID,
                                                          fingerprint: savedAgain.fingerprint, pairedAt: savedAgain.pairedAt)
        let differentPairing = MacTerminalSessionStore.Pairing(macID: mac.macID, fingerprint: mac.fingerprint, pairedAt: .distantFuture)
        let persisted = try reopened.session(for: reopenedPairing)
        let wrongPairing = try reopened.session(for: differentPairing)
        precondition(persisted == f.token && wrongPairing == nil)
        let visible = try reopened.visibleSession(for: reopenedPairing, in: scene)
        let wrongVisible = try reopened.visibleSession(for: differentPairing, in: scene)
        try reopened.hide(f.token, for: reopenedPairing, in: "other-window")
        let otherWindow = try reopened.visibleSession(for: reopenedPairing, in: "other-window")
        let stillVisible = try reopened.visibleSession(for: reopenedPairing, in: scene)
        precondition(visible == f.token && wrongVisible == nil && otherWindow == nil && stillVisible == f.token)
        try reopened.hide(f.token, for: reopenedPairing, in: scene)
        let hidden = try reopened.visibleSession(for: reopenedPairing, in: scene)
        let stillSaved = try reopened.session(for: reopenedPairing)
        precondition(hidden == nil && stillSaved == f.token)
        try reopened.prune(keeping: [reopenedPairing])
        let pruned = try JSONSerialization.jsonObject(with: Data(contentsOf: records)) as! [String: Any]
        precondition(pruned.keys.count == 1 && pruned["damaged-neighbour"] == nil)
        let blocked = scratch.appendingPathComponent("blocked", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked.appendingPathComponent("sessions.json"), withIntermediateDirectories: true)
        do {
            _ = try MacTerminalSessionStore(directory: blocked).session(for: reopenedPairing)
            preconditionFailure("A filesystem read error was treated as an empty session store")
        } catch let error as CocoaError {
            precondition(error.code != .fileReadNoSuchFile)
        }
        let secondRoute = f.route()
        let secondID = await f.send(f.attach(persisted!), from: secondRoute, as: f.first)
        await f.send(.input(typed), from: secondRoute, as: f.first, id: secondID)
        await f.send(.close, from: original, as: f.first, id: firstID)
        precondition(shell.received == [typed] && f.count == 1)
        await f.wait { f.server.commands(secondID).contains(.opened) }
        let replay = f.server.commands(secondID).prefix { $0 != .opened }.compactMap {
            if case .output(let bytes) = $0 { return bytes }
            return nil
        }
        let whole = replay.reduce(into: Data()) { $0.append($1) }
        precondition(replay.count <= 64 && whole.count <= 256 * 1024 && whole.count > 240 * 1024)
        precondition(whole.suffix(7) == Data("tail✓".utf8) && !whole.contains(0x1b))
        await f.send(.input(typed), from: secondRoute, as: f.first, id: secondID)
        precondition(MacTerminalProcess.created.count == 1 && shell.received == [typed, typed])
        await f.send(.close, from: secondRoute, as: f.first, id: secondID)
        precondition(shell.stopped && f.count == 0)
        let absent = await f.send(f.attach(f.token), from: secondRoute, as: f.first)
        precondition(f.server.commands(absent) == [.ended(.missing)])
        let removed = try reopened.remove(f.token, for: pairing)
        precondition(removed)
        print("PASS reopen, bounded filtered replay before input, exact attachment and explicit End")
    }

    @MainActor static func lifecycleFences() async {
        let f = Fixture()
        let unavailable = HostMacTerminal(server: f.server, requiresKeeper: true) { _ in }
        precondition(!unavailable.offersPersistence && f.host.offersPersistence)
        let rejected = UUID()
        await unavailable.receive(.init(id: rejected, command: f.start(f.token)), from: f.route(),
                                  resumableOwner: f.first, live: { true }, allowed: { true })
        precondition(f.server.commands(rejected) == [.ended(.unavailable)] && MacTerminalProcess.created.isEmpty)
        defer { f.host.stopAll(reason: .exited) }
        let original = f.route(), foreign = f.route(), newRoute = f.route()
        let firstID = await f.send(f.start(f.token), from: original, as: f.first)
        let wrongDevice = await f.send(f.attach(f.token), from: foreign, as: f.second)
        let wrongEpoch = await f.send(f.attach(f.token), from: newRoute, as: f.repaired)
        precondition(f.server.commands(wrongDevice) == [.ended(.missing)])
        precondition(f.server.commands(wrongEpoch) == [.ended(.missing)])
        let otherToken = UUID()
        let occupied = await f.send(f.start(otherToken), from: original, as: f.first)
        precondition(f.server.commands(occupied) == [.ended(.busy)] && f.count == 1)
        let ownSameId = await f.send(f.start(f.token), from: foreign, as: f.second)
        let secondShell = MacTerminalProcess.created[1]
        await f.send(.detach, from: original, as: f.first, id: firstID)
        let otherID = await f.send(f.start(otherToken), from: original, as: f.first)
        precondition(f.count == 3)
        f.allowed = false
        let locked = await f.send(f.attach(f.token), from: newRoute, as: f.first)
        precondition(f.server.commands(locked).isEmpty)
        f.allowed = true
        let attached = await f.send(f.attach(f.token), from: newRoute, as: f.first)
        await f.wait { f.server.commands(attached).contains(.opened) && f.server.commands(ownSameId).contains(.opened) }
        let replacing = f.route()
        let replacement = await f.send(f.attach(f.token), from: replacing, as: f.first)
        await f.send(.close, from: newRoute, as: f.first, id: attached)
        precondition(f.count == 3 && f.server.commands(attached).contains(.ended(.disconnected)))
        f.host.disconnect(ObjectIdentifier(replacing))
        f.now += .seconds(30)
        await f.wait { f.count == 2 }
        let expired = await f.send(f.attach(f.token), from: newRoute, as: f.first)
        precondition(f.server.commands(expired) == [.ended(.missing)] && f.server.commands(replacement) == [.ended(.disconnected)])
        precondition(MacTerminalProcess.created[0].stopped && !secondShell.stopped)
        f.host.revoke(f.first.fingerprint)
        precondition(f.count == 1 && f.server.commands(otherID).contains(.ended(.unavailable)))

        let legacy = f.route()
        let old = await f.send(.open(columns: 80, rows: 24), from: legacy, as: f.second)
        await f.send(.detach, from: legacy, as: f.second, id: old)
        let rejoined = await f.send(.open(columns: 80, rows: 24), from: legacy, as: f.second)
        await f.wait { f.server.commands(rejoined).contains(.opened) }
        precondition(f.count == 2 && MacTerminalProcess.created.count == 4)
        await f.send(.close, from: legacy, as: f.second, id: rejoined)
        await f.send(.open(columns: 80, rows: 24), from: legacy, as: nil)
        f.host.disconnect(ObjectIdentifier(legacy))
        precondition(f.count == 1 && MacTerminalProcess.created.last?.stopped == true && !secondShell.stopped)
        print("PASS cross-device and pairing isolation, one lease, idle reaping, revocation and legacy behavior")
    }
}
