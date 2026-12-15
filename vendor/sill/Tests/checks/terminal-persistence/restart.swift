import Darwin
import Foundation
import MacTerminalBridge
import Network
import os
import Security
import StreamProtocol

private typealias IPC = MacTerminalKeeperIPC

@main struct RestartCheck {
    @MainActor static func main() async throws {
        let arguments = CommandLine.arguments
        precondition(IPC.requirement != nil, "Invalid production signing requirement")
        if arguments[1] == "keeper" || arguments[1] == "--appshare-terminal-keeper" { exit(serve()) }
        if arguments[1] == "broker" {
            initialBroker(session: UUID(uuidString: arguments[2])!, abrupt: arguments[3] == "abrupt")
            return
        }
        if arguments[1] == "cleanup-broker" {
            await dieAfterAcceptingCleanup(token: UUID(uuidString: arguments[2])!, keeperPID: Int32(arguments[3])!,
                                           clear: arguments[4] == "clear")
            return
        }
        if arguments[1] == "failed-clear-broker" {
            let client = fixtureClient()
            let disable = await changeAccess(false, on: client)
            let enable = await changeAccess(true, on: client)
            precondition(disable == .cleanupUnconfirmed && enable == .cleanupUnconfirmed)
            kill(getpid(), SIGKILL)
            return
        }
        if arguments[1] == "failed-off-broker" {
            let client = profileFreeClient()
            let clear = await retire(.init(operation: .clear), on: client)
            precondition(clear == nil)
            let disable = await changeAccess(false, on: client, rejectSave: true)
            precondition(disable == .preferenceRejected)
            kill(getpid(), SIGKILL)
            return
        }
        if arguments[1] == "profile-free" {
            try await profileFreeBootstrapAndUnlink()
            return
        }
        let root = URL(fileURLWithPath: arguments[1], isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        precondition(FileManager.default.changeCurrentDirectoryPath(root.path))
        try FileManager.default.createDirectory(atPath: "fixture-anchor", withIntermediateDirectories: false)
        try imageSurvivesReplacement(in: root)
        let stock = root.appendingPathComponent("fixture-profile-free")
        try FileManager.default.createDirectory(at: stock, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let profileFree = try child(["profile-free"], in: stock)
        profileFree.waitUntilExit()
        precondition(profileFree.terminationStatus == 0)
        _ = try fixtureJournal.first(keeperAbsent: { true })
        let keeper = try child(["keeper"], in: root)
        defer {
            if keeper.isRunning { keeper.terminate() }
            keeper.waitUntilExit()
        }

        for abrupt in [false, true] {
            let token = UUID()
            let broker = try child(["broker", token.uuidString, abrupt ? "abrupt" : "normal"], in: root)
            broker.waitUntilExit()
            precondition(broker.terminationStatus == (abrupt ? SIGKILL : 0))
            let fd = connect()
            let key = shell(token)
            let wrongOwner = shell(token, peer: 3)
            let wrongEpoch = shell(token, pairedAt: 2)
            let wrongHost = shell(token, host: 4)
            for other in [wrongOwner, wrongEpoch, wrongHost] {
                precondition(rpc(.init(operation: .reattach, shell: other, grid: [80, 24]), fd).result == .missing)
            }
            let attachment = rpc(.init(operation: .reattach, shell: key, grid: [100, 30]), fd)
            precondition(attachment.result == .ok)
            let previous = text(attachment)
            let prefix = "fixture-original:"
            guard let anchor = previous.range(of: prefix),
                  let pid = Int32(previous[anchor.upperBound...].prefix(while: \.isNumber)) else {
                preconditionFailure("Replay lost the original synthetic output")
            }
            precondition(!previous.contains("fixture-osc"))
            let lease = attachment.lease!
            precondition(rpc(.init(operation: .input, shell: key, lease: UUID(), bytes: Data([3])), fd).result == .failed)
            let newText = "fixture-current"
            precondition(rpc(.init(operation: .input, shell: key, lease: lease, bytes: Data((newText + "\n").utf8)), fd).result == .ok)
            waitForOutput("\(newText):\(pid)", shell: key, lease: lease, fd: fd)
            if abrupt {
                precondition(rpc(.init(operation: .revoke, host: key.host, peer: key.peer), fd).count == 0)
            } else {
                precondition(rpc(.init(operation: .end, shell: key, lease: lease), fd).count == 0)
            }
            precondition(rpc(.init(operation: .reattach, shell: key, grid: [80, 24]), fd).result == .missing)
            wait { kill(pid, 0) == -1 && errno == ESRCH }
            close(fd)
        }

        let fd = connect()
        let expiring = shell(UUID())
        let opened = rpc(.init(operation: .start, shell: expiring, grid: [80, 24]), fd)
        precondition(opened.count == 1)
        close(fd)
        let observe = connect()
        precondition(rpc(.init(operation: .status), observe).count == 1)
        close(observe)
        try Data("1799".utf8).write(to: root.appendingPathComponent("clock"), options: .atomic)
        let check = connect()
        let pairings = [Base64URL.encode(expiring.peer): expiring.pairedAt]
        precondition(rpc(.init(operation: .reconcile, host: expiring.host, pairings: pairings), check).count == 1)
        close(check)
        try Data("1801".utf8).write(to: root.appendingPathComponent("clock"), options: .atomic)
        let afterExpiry = connect()
        precondition(rpc(.init(operation: .reattach, shell: expiring, grid: [80, 24]), afterExpiry).result == .missing)
        let invalidated = shell(UUID())
        precondition(rpc(.init(operation: .start, shell: invalidated, grid: [80, 24]), afterExpiry).count == 1)
        let staleEpoch = [Base64URL.encode(invalidated.peer): invalidated.pairedAt + 1]
        precondition(rpc(.init(operation: .reconcile, host: invalidated.host, pairings: staleEpoch), afterExpiry).count == 0)
        precondition(rpc(.init(operation: .reattach, shell: invalidated, grid: [80, 24]), afterExpiry).result == .missing)
        close(afterExpiry)

        try await cleanupThroughProcessDeath(in: root, keeperPID: keeper.processIdentifier)
        try await blockedHandoff()
        try await rejectedStorageAndEnablement(in: root)
        try await confirmationOnlyCleanup()
        try await repairCases(keeperPID: keeper.processIdentifier, clock: root.appendingPathComponent("clock"))
        await waitAsync(for: .seconds(8)) { !keeper.isRunning }
        precondition(keeper.terminationStatus == 0 && fixtureAbsent)
        print("PASS actual PTY across graceful and SIGKILL broker restart, replay, exact owner and lease, End, revoke and original idle deadline")
        print("PASS keeper exited on its own after the final shell")
    }

    private static var fixtureAbsent: Bool {
        MacTerminalKeeperClient.isAbsent(directory: ".", processDirectory: "fixture-anchor", requireSystemParent: false)
    }

    private static func profileFreeClient() -> MacTerminalKeeperClient {
        .init(directory: ".", processDirectory: "fixture-anchor", executable: CommandLine.arguments[0],
              trust: { peerToken($0) })
    }

    @MainActor private static func profileFreeBootstrapAndUnlink() async throws {
        try FileManager.default.createDirectory(atPath: "fixture-anchor", withIntermediateDirectories: false)
        precondition(appshare_terminal_process_lock("fixture-anchor", 1) < 0)
        let key = shell(UUID())
        // A first enable can start an empty keeper and get a real reply. A plain End
        // or clear without a peer cannot turn absence into a successful receipt.
        try await firstProfileFreeOpen(key)
        let live = connect()
        let attachment = rpc(.init(operation: .reattach, shell: key, grid: [80, 24]), live)
        let lease = attachment.lease!
        precondition(attachment.count == 1)
        var liveOpen = true
        defer { if liveOpen { _ = rpc(.init(operation: .clear), live); close(live) } }
        precondition(unlink("./pty") == 0 && unlink("./lock") == 0)
        precondition(appshare_terminal_absent(".", "./pty") != 0 && !fixtureAbsent)
        let restarted = profileFreeClient()
        let end = await retire(.init(operation: .end, shell: key, lease: lease), on: restarted)
        let clear = await retire(.init(operation: .clear), on: restarted, allowEmptyKeeper: true)
        precondition(end == nil && clear == nil)

        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let rejected = try child(["failed-off-broker"], in: folder)
        rejected.waitUntilExit()
        precondition(rejected.terminationReason == .uncaughtSignal && rejected.terminationStatus == SIGKILL)
        let preference = folder.appendingPathComponent("fixture-terminal-allowed")
        let unchanged = try Data(contentsOf: preference)
        precondition(unchanged == Data([1]), "Rejected disable did not preserve the previously visible preference")

        try Data([0]).write(to: preference, options: .atomic)
        let enable = await changeAccess(true, on: restarted)
        let stillOff = try Data(contentsOf: preference)
        let denied = await restarted.request(.init(operation: .reattach, shell: key, grid: [80, 24]))
        precondition(enable == .cleanupUnconfirmed && stillOff == Data([0]) && denied == nil)
        precondition(rpc(.init(operation: .status), live).count == 1)
        precondition(rpc(.init(operation: .clear), live).count == 0)
        close(live)
        liveOpen = false
        await waitAsync(for: .seconds(8)) { fixtureAbsent }
        print("PASS profile-free rejects End, clear and re-enable with a live unlinked keeper, and reports a failed OFF save")

        let idleClient = profileFreeClient()
        let disabled = await changeAccess(false, on: idleClient)
        precondition(disabled == .applied, "Explicit disable needs an authenticated clear after idle exit")
        let persisted = try Data(contentsOf: preference)
        precondition(persisted == Data([0]))
        await waitAsync(for: .seconds(8)) { fixtureAbsent }

        let host = HostMacTerminal(server: StreamServer(), keeper: idleClient, requiresKeeper: true) { _ in }
        let ended = await withCheckedContinuation { continuation in
            host.stopAll(reason: .exited) { continuation.resume(returning: $0) }
        }
        precondition(ended, "End Terminal Sessions needs an authenticated clear after idle exit")
        await waitAsync(for: .seconds(8)) { fixtureAbsent }
        print("PASS explicit disable and End Terminal Sessions confirm cleanup after normal keeper exit")
    }

    @MainActor private static func firstProfileFreeOpen(_ key: IPC.Shell) async throws {
        let client = profileFreeClient()
        let missingEnd = await retire(.init(operation: .end, shell: key, lease: UUID()), on: client)
        let missingClear = await retire(.init(operation: .clear), on: client)
        precondition(missingEnd == nil && missingClear == nil && fixtureAbsent)
        let enabled = await changeAccess(true, on: client)
        precondition(enabled == .applied)
        let opened = await client.request(.init(operation: .start, shell: key, grid: [80, 24]))
        precondition(opened?.generation != nil && opened?.reply.count == 1 && opened?.reply.lease != nil)
        print("PASS first profile-free enable opens a shell after a genuine keeper reply")
    }

    private static func confirmationOnlyCleanup() async throws {
        // This is the profile-free production path. The untrusted legacy file from the
        // preceding fixture is still present, with a well-formed clear it cannot authorize.
        let client = profileFreeClient()
        let key = shell(UUID())
        let opened = await client.request(.init(operation: .start, shell: key, grid: [80, 24]))
        precondition(opened?.reply.count == 1)
        let pending = await client.request(.init(operation: .status))
        precondition(pending?.reply.count == 1)
        let stopped = await withCheckedContinuation { continuation in
            let acceptedOffline = client.retire(.init(operation: .clear)) { continuation.resume(returning: $0) }
            precondition(!acceptedOffline)
        }
        precondition(stopped?.reply.result == .ok && stopped?.reply.count == 0)
        let entry = try fixtureJournal.first()
        precondition(entry == nil)
        print("PASS profile-free broker ignores untrusted records and accepts clear only on keeper confirmation")
    }

    private static func dieAfterAcceptingCleanup(token: UUID, keeperPID: Int32, clear: Bool) async {
        let client = fixtureClient()
        let key = shell(token)
        let attached = await client.request(.init(operation: .reattach, shell: key, grid: [80, 24]))
        let lease = attached!.reply.lease!
        // The journal must be committed before this operation reports acceptance. The stopped
        // fixture keeper cannot answer the status check that precedes the actual cleanup IPC.
        precondition(kill(keeperPID, SIGSTOP) == 0)
        let command: IPC.Request = clear ? .init(operation: .clear) : .init(operation: .end, shell: key, lease: lease)
        precondition(client.retire(command))
        kill(getpid(), SIGKILL)
    }

    private static func cleanupThroughProcessDeath(in root: URL, keeperPID: Int32) async throws {
        for mode in ["end", "replacement", "clear"] {
            let fd = connect()
            let target = shell(UUID())
            precondition(rpc(.init(operation: .start, shell: target, grid: [80, 24]), fd).result == .ok)
            close(fd)
            let broker = try child(["cleanup-broker", target.session.uuidString, String(keeperPID), mode], in: root)
            broker.waitUntilExit()
            // Always release the disposable keeper before asserting the broker's receipt.
            precondition(kill(keeperPID, SIGCONT) == 0)
            precondition(broker.terminationReason == .uncaughtSignal && broker.terminationStatus == SIGKILL)
            let journal = fixtureJournal
            let entry = try journal.first()
            precondition(entry != nil)
            let beforeRetry = connect()
            precondition(rpc(.init(operation: .status), beforeRetry).count == 1,
                         "The keeper had already received the cleanup before broker death")
            if mode == "replacement" {
                // Represent a newer lease that already won. A retry of the old End must leave it alive.
                precondition(rpc(.init(operation: .reattach, shell: target, grid: [80, 24]), beforeRetry).result == .ok)
            }
            close(beforeRetry)
            let reopened = fixtureClient()
            let admitted = await requestEventually(.init(operation: .reattach, shell: target, grid: [80, 24]), on: reopened)
            if mode == "replacement" {
                precondition(admitted.reply.result == .ok)
                let closed = await retire(.init(operation: .end, shell: target, lease: admitted.reply.lease), on: reopened)
                precondition(closed?.reply.count == 0)
            } else {
                precondition(admitted.reply.result == .missing && admitted.reply.count == 0)
            }
            let remaining = try journal.first()
            precondition(remaining == nil)
        }
        print("PASS durable End and clear survive whole-broker death before IPC, with exact replacement protection")
    }

    @MainActor private static func blockedHandoff() async throws {
        let key = shell(UUID())
        let previousBroker = connect()
        let lease = rpc(.init(operation: .start, shell: key, grid: [80, 24]), previousBroker).lease!
        let waiting = OSAllocatedUnfairLock(initialState: false)
        let nextBroker = MacTerminalKeeperClient(directory: ".", processDirectory: "fixture-anchor", storage: fixtureStorage, trust: {
            let trusted = peerToken($0)
            waiting.withLock { $0 = trusted }
            return trusted
        })
        let trying = Task {
            await nextBroker.request(.init(operation: .reattach, shell: key, grid: [80, 24]))
        }
        await waitAsync { waiting.withLock { $0 } }
        // The new broker already checked empty state and connected to the listener,
        // but the old broker still owns the keeper's channel.
        _ = try fixtureJournal.record(.end(key, lease: lease), keeperAbsent: { false })
        close(previousBroker)
        let reply = await trying.value
        precondition(reply?.reply.result == .missing && reply?.reply.count == 0)
        let pending = try fixtureJournal.first()
        precondition(pending == nil)
        print("PASS accepted End wins against a reattach queued behind the previous broker")
    }

    @MainActor private static func rejectedStorageAndEnablement(in root: URL) async throws {
        let key = shell(UUID())
        let fd = connect()
        precondition(rpc(.init(operation: .start, shell: key, grid: [80, 24]), fd).result == .ok)
        close(fd)

        let preference = root.appendingPathComponent("fixture-terminal-allowed")
        let denied = root.appendingPathComponent("fixture-deny-storage")
        try Data([1]).write(to: preference, options: .atomic)
        try Data().write(to: denied, options: .atomic)
        let failed = try child(["failed-clear-broker"], in: root)
        failed.waitUntilExit()
        precondition(failed.terminationReason == .uncaughtSignal && failed.terminationStatus == SIGKILL)
        let savedOff = try Data(contentsOf: preference)
        precondition(savedOff == Data([0]))
        let restarted = fixtureClient()
        let failedEnable = await changeAccess(true, on: restarted)
        let stillOff = try Data(contentsOf: preference)
        precondition(failedEnable == .cleanupUnconfirmed && stillOff == Data([0]))
        try FileManager.default.removeItem(at: denied)

        // A former same-user JSON file contains a well-formed destructive intent. It is
        // outside the protected storage used by this broker and must never be replayed.
        let untrusted = [MacTerminalCleanupJournal.Entry(id: UUID(), intent: .clear)]
        try JSONEncoder().encode(untrusted).write(to: root.appendingPathComponent("cleanup.json"), options: .atomic)
        let stillRunning = await restarted.request(.init(operation: .status))
        precondition(stillRunning?.reply.count == 1)
        let accepted = await changeAccess(true, on: restarted)
        let savedOn = try Data(contentsOf: preference)
        precondition(accepted == .applied && savedOn == Data([1]))
        let probe = await restarted.request(.init(operation: .reattach, shell: key, grid: [80, 24]))
        precondition(probe?.reply.result == .missing)

        let held = shell(UUID())
        let opened = await restarted.request(.init(operation: .start, shell: held, grid: [80, 24]))
        let lease = opened!.reply.lease!
        let file = root.appendingPathComponent("fixture-protected-state")
        let original = try Data(contentsOf: file)
        for damage: Data? in [nil, Data("damaged protected bytes".utf8)] {
            if let damage { try damage.write(to: file, options: .atomic) }
            else { try FileManager.default.removeItem(at: file) }
            let refused = await restarted.request(.init(operation: .reattach, shell: held, grid: [80, 24]))
            let rejected = await retire(.init(operation: .clear), on: restarted)
            precondition(refused == nil && rejected == nil)
            try original.write(to: file, options: .atomic)
            let status = await restarted.request(.init(operation: .status))
            precondition(status?.reply.count == 1)
        }
        // The entitled store is the authority. Explicitly replacing it with valid old
        // bytes in this fixture demonstrates the boundary of the in-process validation.
        _ = try fixtureJournal.record(.end(held, lease: lease), keeperAbsent: { false })
        let withEnd = try Data(contentsOf: file)
        try original.write(to: file, options: .atomic)
        let restoredOld = try fixtureJournal.first()
        precondition(restoredOld == nil)
        try withEnd.write(to: file, options: .atomic)
        let gate = root.appendingPathComponent("cleanup.lock")
        let pinned = root.appendingPathComponent("fixture-pinned-lock")
        try FileManager.default.moveItem(at: gate, to: pinned)
        let split = await restarted.request(.init(operation: .reattach, shell: held, grid: [80, 24]))
        precondition(split == nil)
        try FileManager.default.removeItem(at: gate)
        try FileManager.default.moveItem(at: pinned, to: gate)
        let ended = await retire(.init(operation: .end, shell: held, lease: lease), on: restarted)
        precondition(ended?.reply.count == 0)
        print("PASS failed clear keeps restart preference off, re-enable requires protected intent or confirmation, and damaged state fails safely")
    }

    @MainActor private static func changeAccess(_ enabled: Bool, on client: MacTerminalKeeperClient,
                                               rejectSave: Bool = false) async -> MacTerminalAccessChange.Result {
        await withCheckedContinuation { continuation in
            MacTerminalAccessChange.apply(enabled, save: { value in
                let target = URL(fileURLWithPath: rejectSave ? "fixture-anchor" : "fixture-terminal-allowed")
                do {
                    try Data([value ? 1 : 0]).write(to: target, options: .atomic)
                    return true
                } catch { return false }
            }, clear: { completed in
                precondition(!rejectSave, "Cleanup started after a rejected preference save")
                client.clear(acceptDurableIntent: enabled, completed: completed)
            }, completed: { continuation.resume(returning: $0) })
        }
    }

    private static var fixtureStorage: MacTerminalCleanupJournal.Storage {
        .init(read: {
            do { return try Data(contentsOf: URL(fileURLWithPath: "fixture-protected-state")) }
            catch CocoaError.fileReadNoSuchFile { return nil }
        }, write: { data, create in
            let manager = FileManager.default
            let state = URL(fileURLWithPath: "fixture-protected-state")
            guard !manager.fileExists(atPath: "fixture-deny-storage"),
                  manager.fileExists(atPath: state.path) != create else { throw CocoaError(.fileWriteNoPermission) }
            try data.write(to: state, options: .atomic)
            let handle = try FileHandle(forUpdating: state)
            defer { try? handle.close() }
            try handle.synchronize()
        })
    }

    private static var fixtureJournal: MacTerminalCleanupJournal {
        .init(directory: ".", storage: fixtureStorage)
    }

    private static func fixtureClient() -> MacTerminalKeeperClient {
        .init(directory: ".", processDirectory: "fixture-anchor", storage: fixtureStorage, trust: { peerToken($0) })
    }

    @MainActor private static func repairCases(keeperPID: Int32, clock: URL) async throws {
        let client = fixtureClient()
        let backendOne = shell(UUID()), backendTwo = shell(UUID(), peer: 3)
        for key in [backendOne, backendTwo] {
            let reply = await client.request(.init(operation: .start, shell: key, grid: [80, 24]))
            precondition(reply?.reply.lease != nil)
        }
        let server = StreamServer()
        var count = 0
        let host = HostMacTerminal(server: server, keeper: client, requiresKeeper: true) { count = $0 }
        await host.reconcileKeeper(host: nil, pairings: [:], enabled: true)
        let provisional = await client.request(.init(operation: .status))
        precondition(provisional?.reply.count == 2)
        let pairings = [Base64URL.encode(backendOne.peer): backendOne.pairedAt,
                        Base64URL.encode(backendTwo.peer): backendTwo.pairedAt]
        precondition(kill(keeperPID, SIGSTOP) == 0)
        var resumed = false
        defer { if !resumed { kill(keeperPID, SIGCONT) } }
        await host.reconcileKeeper(host: backendOne.host, pairings: pairings, enabled: true)
        precondition(kill(keeperPID, SIGCONT) == 0)
        resumed = true
        precondition(count == 0)
        // Only the coordinator's status task can update the count. No viewer or status RPC here.
        await waitAsync { count == 2 }

        let routes = [NWConnection(host: "127.0.0.1", port: 9, using: .tcp),
                      NWConnection(host: "127.0.0.1", port: 9, using: .tcp)]
        let keys = [backendOne, backendTwo]
        let owners = keys.map { HostMacTerminal.ResumeOwner(fingerprint: $0.peer, pairedAt: $0.pairedAt) }
        let ids = [UUID(), UUID()]
        for index in keys.indices {
            await host.receive(.init(id: ids[index], command: .reattach(session: keys[index].session, columns: 80, rows: 24)),
                               from: routes[index], resumableOwner: owners[index], hostIdentity: keys[index].host,
                               live: { true }, allowed: { true })
        }
        await waitAsync { ids.allSatisfy { server.commands($0).contains(.opened) } }
        let oldFences = ids.map { server.sendFences[$0]! }
        precondition(oldFences.allSatisfy { $0() })

        // Only the disposable keeper is suspended. End cannot get an authenticated receipt.
        precondition(kill(keeperPID, SIGSTOP) == 0)
        resumed = false
        await host.receive(.init(id: ids[0], command: .close), from: routes[0], resumableOwner: owners[0],
                           hostIdentity: backendOne.host, live: { true }, allowed: { true })
        await waitAsync { !oldFences[1]() }
        await waitAsync { server.commands(ids[0]).contains(.ended(.disconnected)) }
        precondition(!server.commands(ids[0]).contains(.ended(.exited)))
        let blocked = UUID()
        await host.receive(.init(id: blocked, command: .open(columns: 80, rows: 24)), from: routes[0],
                           resumableOwner: owners[0], live: { true }, allowed: { true })
        precondition(server.commands(blocked) == [.ended(.unavailable)])
        precondition(kill(keeperPID, SIGCONT) == 0)
        resumed = true
        let recovered = await requestEventually(.init(operation: .status), on: client)
        precondition(recovered.reply.count == 1)
        let ended = await client.request(.init(operation: .reattach, shell: backendOne, grid: [80, 24]))
        precondition(ended?.reply.result == .missing)

        let renewed = await client.request(.init(operation: .reattach, shell: backendTwo, grid: [80, 24]))
        let earlierLease = renewed!.reply.lease!
        let latest = await client.request(.init(operation: .reattach, shell: backendTwo, grid: [80, 24]))
        let stale = await retire(.init(operation: .end, shell: backendTwo, lease: earlierLease), on: client)
        precondition(stale?.reply.result == .replaced && stale?.reply.count == 1)
        let lease = latest!.reply.lease!
        let wrote = await client.request(.init(operation: .input, shell: backendTwo, lease: lease,
                                                bytes: Data("fixture-quit\n".utf8)))
        precondition(wrote?.reply.result == .ok)
        // Let the collector observe EOF with final output still waiting for its viewer.
        try await Task.sleep(for: .milliseconds(150))
        var finalOutput = ""
        var didExit = false
        var sawClosedInput = false
        for _ in 0..<100 where !didExit {
            let reply = await client.request(.init(operation: .pull, shell: backendTwo, lease: lease))!.reply
            finalOutput += text(reply)
            sawClosedInput = sawClosedInput || (reply.inputClosed == true)
            didExit = reply.result == .exited
            if !didExit { try await Task.sleep(for: .milliseconds(20)) }
        }
        precondition(sawClosedInput, "EOF did not fence input while returning pending output")
        precondition(didExit && finalOutput.contains("fixture-quit:"), "EOF did not deliver the final marker before exit")
        precondition(!finalOutput.contains("fixture-osc"))
        try await verifyOverflow(on: client)

        let revoked = shell(UUID()), cleared = shell(UUID(), peer: 3)
        for key in [revoked, cleared] {
            let started = await client.request(.init(operation: .start, shell: key, grid: [80, 24]))
            precondition(started?.reply.lease != nil)
        }
        for (request, target, expected) in [
            (IPC.Request(operation: .revoke, host: revoked.host, peer: revoked.peer), revoked, 1),
            (IPC.Request(operation: .clear), cleared, 0),
        ] {
            precondition(kill(keeperPID, SIGSTOP) == 0)
            resumed = false
            if request.operation == .clear {
                host.stopAll(reason: .exited)
                let accepted = try fixtureJournal.first()
                precondition(accepted?.intent == .clear)
            } else {
                let missed = await retire(request, on: client)
                precondition(missed == nil)
            }
            let blocked = await client.request(.init(operation: .reattach, shell: target, grid: [80, 24]))
            precondition(blocked == nil)
            precondition(kill(keeperPID, SIGCONT) == 0)
            resumed = true
            let settled = await requestEventually(.init(operation: .status), on: client)
            precondition(settled.reply.count == expected)
            let absent = await client.request(.init(operation: .reattach, shell: target, grid: [80, 24]))
            precondition(absent?.reply.result == .missing)
        }

        let overdue = shell(UUID())
        let leased = await client.request(.init(operation: .start, shell: overdue, grid: [80, 24]))
        precondition(leased?.reply.count == 1)
        try Data("3633".utf8).write(to: clock, options: .atomic)
        let expired = await requestEventually(.init(operation: .status), on: client)
        precondition(expired.reply.count == 0)
        print("PASS provisional startup, uncertain End/revoke/clear, count and generation fences, replacement lease, final EOF output and overdue expiry")
    }

    private static func verifyOverflow(on client: MacTerminalKeeperClient) async throws {
        let key = shell(UUID())
        let opened = await client.request(.init(operation: .start, shell: key, grid: [80, 24]))
        let lease = opened!.reply.lease!
        let signal = await client.request(.init(operation: .input, shell: key, lease: lease,
                                               bytes: Data("fixture-stall\n".utf8)))
        precondition(signal?.reply.result == .ok)
        var ready = false
        for _ in 0..<100 where !ready {
            let reply = await client.request(.init(operation: .pull, shell: key, lease: lease))!.reply
            ready = text(reply).contains("fixture-ready")
            if !ready { try await Task.sleep(for: .milliseconds(20)) }
        }
        precondition(ready)
        let chunk = Data(repeating: 0x78, count: MacTerminal.maxChunkBytes)
        var failed = false
        for _ in 0..<128 where !failed {
            let reply = await client.request(.init(operation: .input, shell: key, lease: lease, bytes: chunk))!.reply
            precondition(reply.result == .ok || reply.result == .failed)
            failed = reply.result == .failed && reply.count == 0 && reply.inputClosed != true
        }
        precondition(failed, "Input overflow did not retire the live session as a failure")
        let gone = await client.request(.init(operation: .reattach, shell: key, grid: [80, 24]))
        precondition(gone?.reply.result == .missing)
        print("PASS live PTY overflow is reported as failure without an EOF drain")
    }

    private static func retire(_ message: IPC.Request, on client: MacTerminalKeeperClient,
                               allowEmptyKeeper: Bool = false) async -> MacTerminalKeeperClient.Receipt? {
        await withCheckedContinuation { continuation in
            client.retire(message, allowEmptyKeeper: allowEmptyKeeper) { continuation.resume(returning: $0) }
        }
    }

    private static func requestEventually(_ message: IPC.Request, on client: MacTerminalKeeperClient) async -> MacTerminalKeeperClient.Receipt {
        for _ in 0..<10 {
            if let receipt = await client.request(message), receipt.isCurrent { return receipt }
            try? await Task.sleep(for: .milliseconds(80))
        }
        preconditionFailure("Keeper did not reconnect")
    }

    @MainActor private static func waitAsync(for timeout: Duration = .seconds(4), _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + timeout
        while !condition(), .now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        precondition(condition(), "Keeper fixture timed out")
    }

    @MainActor private static func serve() -> Int32 {
        let processLock = appshare_terminal_process_lock("fixture-anchor", 0)
        guard processLock >= 0 else { return EXIT_FAILURE }
        defer { close(processLock) }
        let clock = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("clock")
        let keeper = MacTerminalKeeper(now: {
            let seconds = (try? String(contentsOf: clock, encoding: .utf8)).flatMap(Int64.init) ?? 0
            return .now + .seconds(seconds)
        }, makeProcess: { columns, rows in
            let script = #"""
            stty -echo
            while IFS= read -r line; do
                printf '\033]52;fixture-osc\007%s:%s\n' "$line" "$$"
                if [ "$line" = fixture-quit ]; then exit; fi
                if [ "$line" = fixture-stall ]; then
                    stty -icanon
                    printf 'fixture-ready\n'
                    kill -STOP "$$"
                fi
            done
            """#
            return MacTerminalProcess(columns: columns, rows: rows, executable: "/bin/sh",
                                      arguments: ["sh", "-c", script], environment: ["PATH=/bin:/usr/bin", "TERM=xterm-256color"],
                                      directory: FileManager.default.currentDirectoryPath)
        })
        var gate: Int32 = -1
        let listener = appshare_terminal_listen(".", "./pty", &gate)
        precondition(listener >= 0)
        defer { unlink("./pty"); close(listener); close(gate) }
        // The fixture is unsigned. Production requires this kernel proof plus its Apple signing requirement.
        return keeper.serve(listener: listener, trust: peerToken)
    }

    private static func initialBroker(session: UUID, abrupt: Bool) {
        let fd = connect()
        let key = shell(session)
        let started = rpc(.init(operation: .start, shell: key, grid: [80, 24]), fd)
        let lease = started.lease!
        precondition(rpc(.init(operation: .input, shell: key, lease: lease, bytes: Data("fixture-original\n".utf8)), fd).result == .ok)
        waitForOutput("fixture-original:", shell: key, lease: lease, fd: fd)
        if abrupt { kill(getpid(), SIGKILL) }
        else { precondition(rpc(.init(operation: .detach, shell: key, lease: lease), fd).result == .ok) }
        close(fd)
    }

    private static func child(_ args: [String], in directory: URL, executable: URL? = nil) throws -> Process {
        let child = Process()
        child.executableURL = executable ?? URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = args
        child.currentDirectoryURL = directory
        try child.run()
        return child
    }

    private static func connect(_ path: String = "./pty") -> Int32 {
        var fd: Int32 = -1
        wait { fd = appshare_terminal_connect(path); return fd >= 0 }
        precondition(peerToken(fd))
        precondition(!IPC.trusted(fd), "An unsigned broker passed production's signing gate")
        return fd
    }

    private static func peerToken(_ fd: Int32) -> Bool {
        var token = audit_token_t()
        return appshare_terminal_peer(fd, &token, UInt32(MemoryLayout.size(ofValue: token))) != 0
    }

    private static func imageSurvivesReplacement(in root: URL) throws {
        let files = FileManager.default
        let dir = root.appendingPathComponent("image-peer")
        try files.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try files.createDirectory(at: dir.appendingPathComponent("fixture-anchor"), withIntermediateDirectories: false)
        let executable = dir.appendingPathComponent("AppShare")
        let info = dir.appendingPathComponent("Info.plist")
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "AppShare"],
                                                      format: .xml, options: 0)
        try files.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]), to: executable)
        try plist.write(to: info)
        let peer = try child(["keeper"], in: dir, executable: executable)
        defer { if peer.isRunning { peer.terminate() }; peer.waitUntilExit() }
        let fd = connect("image-peer/pty")
        defer { close(fd) }
        var token = audit_token_t()
        precondition(appshare_terminal_peer(fd, &token, UInt32(MemoryLayout.size(ofValue: token))) != 0)
        let attributes = [kSecGuestAttributeAudit as String: withUnsafeBytes(of: &token) { Data($0) }] as CFDictionary
        func guestResolves() -> Bool {
            var guest: SecCode?
            return SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess && guest != nil
        }
        precondition(guestResolves())
        let runtime = dir.appendingPathComponent("runtime")
        let pin = appshare_terminal_pin_image(runtime.path, executable.path, info.path)
        precondition(pin >= 0)
        for file in [executable, info] {
            var source = stat(), retained = stat()
            precondition(lstat(file.path, &source) == 0 &&
                         fstatat(pin, file.lastPathComponent, &retained, AT_SYMLINK_NOFOLLOW) == 0 &&
                         source.st_dev == retained.st_dev && source.st_ino == retained.st_ino)
            try files.removeItem(at: file)
        }
        precondition(guestResolves(), "the original audit-token peer lost its image on replacement")
        precondition(!IPC.trusted(fd), "retaining an unsigned fixture must not grant it AppShare trust")
        appshare_terminal_unpin_image(pin)
        let image = runtime.appendingPathComponent(".keeper-identity.app")
        precondition(!files.fileExists(atPath: image.appendingPathComponent("AppShare").path) &&
                     !files.fileExists(atPath: image.appendingPathComponent("Info.plist").path))
        try plist.write(to: info)
        try Data([1]).write(to: executable)
        let retainedInfo = image.appendingPathComponent("Info.plist")
        try Data([2]).write(to: retainedInfo)
        let recovered = appshare_terminal_pin_image(runtime.path, executable.path, info.path)
        precondition(recovered >= 0)
        let replacement = try Data(contentsOf: retainedInfo)
        precondition(replacement == plist)
        appshare_terminal_unpin_image(recovered)
        try files.createSymbolicLink(at: retainedInfo, withDestinationURL: info)
        precondition(appshare_terminal_pin_image(runtime.path, executable.path, info.path) < 0)
        let refusedLink = try files.destinationOfSymbolicLink(atPath: retainedInfo.path)
        let untouched = try Data(contentsOf: info)
        precondition(refusedLink == info.path && untouched == plist)
        print("PASS original keeper audit token survives image removal, signature rejection, link cleanup and symlink refusal")
    }

    private static func shell(_ id: UUID, host: UInt8 = 1, peer: UInt8 = 2, pairedAt: Double = 1) -> IPC.Shell {
        .init(host: Data(repeating: host, count: 32), peer: Data(repeating: peer, count: 32), pairedAt: pairedAt, session: id)
    }

    private static func rpc(_ request: IPC.Request, _ fd: Int32) -> IPC.Reply {
        precondition(IPC.send(request, to: fd))
        guard let reply = IPC.receive(IPC.Reply.self, from: fd) else { preconditionFailure("Keeper IPC failed") }
        return reply
    }

    private static func text(_ reply: IPC.Reply) -> String {
        String(decoding: reply.output.reduce(into: Data()) { $0.append($1) }, as: UTF8.self)
    }

    private static func waitForOutput(_ marker: String, shell: IPC.Shell, lease: UUID, fd: Int32) {
        var output = ""
        wait {
            output += text(rpc(.init(operation: .pull, shell: shell, lease: lease), fd))
            return output.contains(marker)
        }
    }

    private static func wait(_ condition: () -> Bool, line: UInt = #line) {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition() && ContinuousClock.now < deadline { usleep(20_000) }
        precondition(.now < deadline, "Keeper fixture timed out", line: line)
    }
}
