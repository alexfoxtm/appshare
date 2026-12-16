import CryptoKit
import Foundation
import Network
import XCTest
import StreamProtocol
@testable import SillHostCore

/// The synthetic pairing enters at the TLS door's post-admission seam. Both endpoints
/// are disposable TCP sockets bound to IPv4 loopback; the host listener is never started.
final class FileUploadTransportTests: XCTestCase {
    private struct FixtureError: Error {}
    func withPeer(reverseFiles: Bool, bindsGrant: Bool = false, server existing: StreamServer? = nil,
                  viewerModeVersion: Int? = nil, mirrorControlConsent: Bool = false, singleWindow: Int = 1,
                  credit: Bool = true,
                  wireHello: Data? = nil, classify: Bool = false, route: ClientRoute? = nil,
                  run: (StreamServer, NWConnection, NWConnection) throws -> Void) throws {
        let server = try existing ?? StreamServer(advertise: false)
        // The ordinary identity every real Home Hello carries, marked or not.
        var hello = Hello(appVersion: "0.7.0", build: "1", protocol: SillProtocol.current, device: "Fixture")
        // A consent-marked Hello is the exact Home shape the Mac negotiates consent on:
        // singleWindow 1 or 2 and no mixed feature. A marker is never combined with file or terminal.
        hello.singleWindow = mirrorControlConsent ? singleWindow : nil
        hello.fileSend = mirrorControlConsent ? nil : UploadWire.generation
        hello.uploadGrantBinding = bindsGrant ? UploadWire.grantBindingGeneration : nil
        hello.fileReceive = mirrorControlConsent ? nil : (reverseFiles ? FileTransfer.generation : nil)
        hello.viewerCredit = credit ? 1 : nil
        hello.viewerModes = viewerModeVersion
        hello.mirrorControlConsent = mirrorControlConsent ? MirrorControl.generation : nil
        hello.macTerminal = mirrorControlConsent || viewerModeVersion == nil ? nil : MacTerminal.generation
        let gateHello = viewerModeVersion == nil ? hello : nil
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        defer { listener.cancel() }
        let listening = expectation(description: "listener ready")
        listener.stateUpdateHandler = { if case .ready = $0 { listening.fulfill() } }
        var accepted: NWConnection?
        let admitted = expectation(description: "loopback admission")
        listener.newConnectionHandler = { connection in
            accepted = connection
            connection.stateUpdateHandler = { state in
                guard case .ready = state else { return }
                let serve = { (hello: Hello?, first: StreamServer.FirstHeader?) in
                    server.serve(connection, route: route ?? .home(.loopback, peer: .init(fingerprint: Data(repeating: 7, count: 32),
                                 name: "Fixture", cableDevice: nil)), hello: hello, first: first, pairedAt: 1)
                }
                if classify || wireHello != nil { server.gate(connection, classify: true, admit: serve) }
                else { serve(gateHello, nil) }
                admitted.fulfill()
            }
            connection.start(queue: server.queue)
        }
        listener.start(queue: server.queue)
        wait(for: [listening], timeout: 4)
        let viewer = NWConnection(host: .ipv4(.loopback), port: try XCTUnwrap(listener.port), using: .tcp)
        viewer.start(queue: DispatchQueue(label: "fixture.viewer"))
        defer { viewer.cancel(); accepted?.cancel() }
        if let wireHello { send(.hello, wireHello, on: viewer) }
        wait(for: [admitted], timeout: 4)
        if viewerModeVersion != nil { send(.hello, Wire.encode(hello), on: viewer) }
        try run(server, XCTUnwrap(accepted), viewer)
    }

    func fixtureFolder() throws -> URL {
        // Resolve the physical path after creation, just as the destination chooser must.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let path = try XCTUnwrap(realpath(url.path, nil))
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }

    func send(_ kind: StreamMessageKind, _ payload: Data, on viewer: NWConnection) {
        let bytes = StreamMessage(kind: kind, timestamp: 0, isKeyframe: false, payload: payload).serialized()
        viewer.send(content: bytes, completion: .contentProcessed { _ in })
    }

    private func read(_ count: Int, from viewer: NWConnection) throws -> Data {
        if count == 0 { return Data() }
        let ready = DispatchSemaphore(value: 0)
        var bytes: Data?
        viewer.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in bytes = data; ready.signal() }
        guard ready.wait(timeout: .now() + 3) == .success, let bytes, bytes.count == count else { throw FixtureError() }
        return bytes
    }

    func message(_ viewer: NWConnection) throws -> (StreamMessageKind, Data) {
        let header = try XCTUnwrap(StreamMessage.parseHeader(read(StreamMessage.headerLength, from: viewer)))
        return (header.kind, try read(header.payloadLength, from: viewer))
    }

    private func issue(_ server: StreamServer, to host: NWConnection, bindsGrant: Bool = false) throws -> UUID {
        try XCTUnwrap(server.issueUploadGrant(for: ObjectIdentifier(host), at: server.lockGate.snapshot, bindsGrant: bindsGrant)).grant.id
    }

    private func uploadList(_ grant: UUID) -> StreamMessage {
        var list = WindowList(macName: "Fixture Mac", windows: [
            WindowInfo(id: 1, title: "Fixture", appName: "Fixture", bundleID: "dev.appshare.fixture", width: 640, height: 480),
        ], active: .window(1))
        list.hostFileReceive = UploadWire.generation
        list.uploadGrant = grant.uuidString
        return StreamMessage(kind: .windowList, timestamp: 0, isKeyframe: false, payload: Wire.encode(list))
    }

    func testCurrentUploadGrantPublishesAndSaves() async throws {
        try await Task.detached { [self] in
            try withPeer(reverseFiles: false, bindsGrant: true) { server, host, viewer in
                let folder = try fixtureFolder()
                defer { try? FileManager.default.removeItem(at: folder) }
                let receiver = DispatchQueue.main.sync { HostFileReceiver(server: server, gate: server.lockGate) }
                let previous = try issue(server, to: host, bindsGrant: true)
                server.lockGate.set(.screenLocked)
                server.lockGate.set(.unlocked)
                let id = ObjectIdentifier(host), lock = server.lockGate.snapshot
                let grant = try issue(server, to: host, bindsGrant: true)
                XCTAssertNotEqual(grant, previous)
                server.queue.sync {
                    server.onUpload = { frame, owner, token, lock, foreground, done in
                        DispatchQueue.main.async {
                            receiver.receive(frame, connection: owner, grant: token, folder: folder.path, lock: lock,
                                             foreground: foreground, authorized: { server.uploadGrant(for: id, at: lock)?.id == token },
                                             done: done)
                        }
                    }
                }
                XCTAssertEqual(try message(viewer).0, .viewerCredit)
                server.sendUploadList(uploadList(grant), to: host, grant: grant, at: lock)
                let (kind, payload) = try message(viewer)
                XCTAssertEqual(kind, .windowList)
                let list = try XCTUnwrap(Wire.decode(WindowList.self, from: payload))
                XCTAssertEqual(list.hostFileReceive, UploadWire.generation)
                XCTAssertEqual(list.uploadGrant, grant.uuidString)
                let bytes = Data([17])
                let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                let offer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "epoch.bin", size: 1,
                                               sha256: digest, uploadGrant: UUID(uuidString: try XCTUnwrap(list.uploadGrant)))
                send(.fileTransfer, try XCTUnwrap(UploadWire.Frame.offer(offer).encoded()), on: viewer)
                guard case .accept? = UploadWire.Frame.parse(try message(viewer).1, fromDevice: false) else { throw FixtureError() }
                send(.fileTransfer, try XCTUnwrap(UploadWire.Frame.chunk(.init(id: offer.id, offset: 0, data: bytes)).encoded()), on: viewer)
                guard case .complete(let receipt)? = UploadWire.Frame.parse(try message(viewer).1, fromDevice: false) else { throw FixtureError() }
                XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(receipt.savedName)), bytes)
            }
        }.value
    }

    func testCoalescedLockDropsQueuedUploadListAndStaleOffer() throws {
        try withPeer(reverseFiles: false, bindsGrant: true) { server, host, viewer in
            let id = ObjectIdentifier(host), lock = server.lockGate.snapshot
            let grant = try issue(server, to: host, bindsGrant: true)
            let list = uploadList(grant)
            XCTAssertEqual(try message(viewer).0, .viewerCredit)
            server.queue.sync {
                server.onUpload = { _, _, _, _, _, done in
                    XCTFail("stale offer reached main dispatch")
                    done()
                }
                server.sendUploadList(list, to: host, grant: grant, at: lock)
                server.lockGate.set(.screenLocked)
                server.lockGate.set(.unlocked)
            }
            // No coordinator callback or refresh has run. A pong is a barrier for both wire sends.
            let offer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "stale.bin", size: 1,
                                           sha256: String(repeating: "a", count: 64), uploadGrant: grant)
            let stale = try XCTUnwrap(UploadWire.Frame.offer(offer).encoded())
            send(.fileTransfer, stale, on: viewer)
            let ping = Data([1, 3, 5])
            send(.ping, ping, on: viewer)
            let (kind, payload) = try message(viewer)
            XCTAssertEqual(kind, .pong)
            XCTAssertEqual(payload, ping)
            XCTAssertNil(server.uploadGrant(for: id, at: lock))

            let currentLock = server.lockGate.snapshot
            XCTAssertNil(server.uploadGrant(for: id, at: currentLock))
            let fresh = try issue(server, to: host, bindsGrant: true)
            XCTAssertNotEqual(fresh, grant)
            XCTAssertEqual(try issue(server, to: host, bindsGrant: true), fresh)
            // A pre-lock wire token also fails when its header arrives after the refresh.
            send(.fileTransfer, stale, on: viewer)
            send(.ping, ping, on: viewer)
            XCTAssertEqual(try message(viewer).0, .pong)

            let freshList = uploadList(fresh)
            server.queue.sync {
                server.sendUploadList(freshList, to: host, grant: fresh, at: currentLock)
                server.lockGate.set(.offConsole)
            }
            let (lockedKind, lockedPayload) = try message(viewer)
            XCTAssertEqual(lockedKind, .windowList)
            let safe = try XCTUnwrap(Wire.decode(WindowList.self, from: lockedPayload))
            XCTAssertEqual(safe.locked, true)
            XCTAssertEqual(safe.offConsole, true)
            XCTAssertTrue(safe.windows.isEmpty)
            XCTAssertNil(safe.hostFileReceive)
            XCTAssertNil(safe.uploadGrant)
        }
    }

    func testUploadReplyCountsTowardCredit() throws {
        try withPeer(reverseFiles: true) { server, host, viewer in
            let grant = try issue(server, to: host)
            server.lockGate.set(.screenLocked)
            server.lockGate.set(.unlocked)
            XCTAssertEqual(server.uploadGrant(for: ObjectIdentifier(host), at: server.lockGate.snapshot)?.id, grant)
            let offer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "fixture.txt", size: 1,
                                          sha256: String(repeating: "a", count: 64))
            server.queue.sync {
                server.onUpload = { [weak server] frame, conn, grant, lock, fg, done in
                    server?.replyUpload(.accept(.init(id: frame.id, window: UInt64(FileTransfer.chunkSize))), to: conn, grant: grant, lock: lock, foreground: fg)
                    done()
                }
            }
            XCTAssertEqual(try message(viewer).0, .viewerCredit)
            send(.fileTransfer, try XCTUnwrap(UploadWire.Frame.offer(offer).encoded()), on: viewer)
            let (kind, payload) = try message(viewer)
            XCTAssertEqual(kind, .fileTransfer)
            guard case .accept? = UploadWire.Frame.parse(payload, fromDevice: false) else { throw FixtureError() }
            var reader = ViewerCreditReader(hostTime: 0, now: 0)
            reader.receivedBufferedMessage(payloadBytes: payload.count)
            // A normal download chunk remains queued until the real StreamServer accepts
            // this viewer's first cumulative offset, including the entire upload reply.
            server.sendFileTransfer(.chunk(.init(id: offer.id, offset: 0, data: Data([17]))), to: host)
            send(.viewerCredit, try XCTUnwrap(reader.acknowledgement(now: 1, force: true)), on: viewer)
            let chunk = try message(viewer)
            XCTAssertEqual(chunk.0, .fileTransfer)
            guard case .chunk(let value)? = FileTransfer.Message.parse(chunk.1), value.data == Data([17]) else { throw FixtureError() }
        }
    }

    func testWithdrawAfterAcknowledgementKeepsViewerConnected() async throws {
        try await Task.detached { [self] in
            try withPeer(reverseFiles: true) { server, host, viewer in
                let folder = try fixtureFolder()
                XCTAssertTrue(HostFileStore.validate(folder.path), "fixture folder: \(folder.path)")
                defer { try? FileManager.default.removeItem(at: folder) }
                let receiver = DispatchQueue.main.sync { HostFileReceiver(server: server, gate: server.lockGate) }
                let id = ObjectIdentifier(host), grant = try issue(server, to: host)
                server.queue.sync {
                    server.onUpload = { frame, owner, admittedGrant, lock, foreground, done in
                        DispatchQueue.main.async {
                            XCTAssertEqual(server.uploadGrant(for: id, at: lock)?.id, grant, "discarded chunk reached receiver")
                            receiver.receive(frame, connection: owner, grant: admittedGrant, folder: folder.path,
                                             lock: lock, foreground: foreground,
                                             authorized: { server.uploadGrant(for: id, at: lock)?.id == grant }, done: done)
                        }
                    }
                }
                XCTAssertEqual(try message(viewer).0, .viewerCredit)
                let bytes = Data(repeating: 0x63, count: FileTransfer.chunkSize)
                let digest = SHA256.hash(data: bytes + bytes).map { String(format: "%02x", $0) }.joined()
                let offer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "withdraw.bin",
                                               size: UInt64(2 * bytes.count), sha256: digest)
                send(.fileTransfer, try XCTUnwrap(UploadWire.Frame.offer(offer).encoded()), on: viewer)
                guard case .accept? = UploadWire.Frame.parse(try message(viewer).1, fromDevice: false) else { throw FixtureError() }
                send(.fileTransfer, try XCTUnwrap(UploadWire.Frame.chunk(.init(id: offer.id, offset: 0, data: bytes)).encoded()), on: viewer)
                guard case .ack(let ack)? = UploadWire.Frame.parse(try message(viewer).1, fromDevice: false) else { throw FixtureError() }
                XCTAssertEqual(ack.received, UInt64(bytes.count))
                let inFlight = try XCTUnwrap(UploadWire.Frame.chunk(.init(id: offer.id, offset: ack.received, data: bytes)).encoded())
                let staging = folder.appendingPathComponent(HostFileStore.staging)
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path).count, 1)
                DispatchQueue.main.sync {
                    server.revokeUploadGrant(for: id)
                    receiver.interrupt(id, reason: "unconsented")
                }
                send(.fileTransfer, inFlight, on: viewer)
                let ping = Data([1, 3, 5])
                send(.ping, ping, on: viewer)
                let (kind, pong) = try message(viewer)
                XCTAssertEqual(kind, .pong)
                XCTAssertEqual(pong, ping)
                XCTAssertNil(server.uploadGrant(for: id, at: server.lockGate.snapshot))
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), [])
                XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(offer.name).path))
            }
        }.value
    }

    func testDestinationStaysUntilReceiptOrCancellationDispatched() async throws {
        try await Task.detached { [self] in
            try withPeer(reverseFiles: false) { server, host, viewer in
                let fm = FileManager.default
                let root = try fixtureFolder()
                let first = root.appendingPathComponent("first"), second = root.appendingPathComponent("second")
                for url in [first, second] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
                defer { try? fm.removeItem(at: root) }
                let store = MemoryIdentityStore()
                try store.saveFileFolder(first.path)
                let (remote, receiver) = DispatchQueue.main.sync {
                    let remote = RemoteAccess(store: store, addressRoutingAllowed: false)
                    let receiver = HostFileReceiver(server: server, gate: server.lockGate)
                    remote.canChangeFileFolder = { receiver.canChangeFolder }
                    remote.onFilesChanged = { _, invalidate in
                        if invalidate { server.revokeUploadGrant(for: ObjectIdentifier(host)) }
                    }
                    return (remote, receiver)
                }
                server.queue.sync {
                    server.onUpload = { frame, owner, grant, lock, foreground, done in
                        DispatchQueue.main.async {
                            let folder = remote.fileFolder!
                            let other = folder == first.path ? second.path : first.path
                            receiver.receive(frame, connection: owner, grant: grant, folder: folder, lock: lock,
                                             foreground: foreground, authorized: {
                                server.uploadGrant(for: ObjectIdentifier(owner), at: lock)?.id == grant && remote.fileFolder == folder
                            }) {
                                done()
                                // Main owns both operations. This is the first opportunity after rename/cancel.
                                if case .offer = frame { return }
                                XCTAssertNil(remote.setFileFolder(other))
                                XCTAssertEqual(try? store.loadFileFolder(), other)
                            }
                            guard case .receiving = receiver.status else { return }
                            XCTAssertNil(remote.setFileFolder(folder))
                            XCTAssertNotNil(remote.setFileFolder(other))
                            XCTAssertEqual(remote.fileFolder, folder)
                            XCTAssertEqual(try? store.loadFileFolder(), folder)
                            XCTAssertEqual(server.uploadGrant(for: ObjectIdentifier(owner), at: lock)?.id, grant)
                        }
                    }
                }
                XCTAssertEqual(try message(viewer).0, .viewerCredit)
                let bytes = Data([17])
                let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                for cancel in [false, true] {
                    _ = try DispatchQueue.main.sync { try issue(server, to: host) }
                    let offer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "destination.bin", size: 1, sha256: digest)
                    send(.fileTransfer, try XCTUnwrap(UploadWire.Frame.offer(offer).encoded()), on: viewer)
                    guard case .accept? = UploadWire.Frame.parse(try message(viewer).1, fromDevice: false) else { throw FixtureError() }
                    let last: UploadWire.Frame = cancel ? .cancel(.init(id: offer.id, reason: "cancelled"))
                                                        : .chunk(.init(id: offer.id, offset: 0, data: bytes))
                    send(.fileTransfer, try XCTUnwrap(last.encoded()), on: viewer)
                    let reply = UploadWire.Frame.parse(try message(viewer).1, fromDevice: false)
                    if cancel {
                        guard case .cancel(let value)? = reply, value.id == offer.id else { throw FixtureError() }
                    } else {
                        guard case .complete(let receipt)? = reply, receipt.savedFolder == first.path else { throw FixtureError() }
                        XCTAssertEqual(try Data(contentsOf: first.appendingPathComponent(receipt.savedName)), bytes)
                    }
                }
                DispatchQueue.main.sync { XCTAssertEqual(remote.fileFolder, first.path) }
                XCTAssertFalse(fm.fileExists(atPath: second.appendingPathComponent("destination.bin").path))
            }
        }.value
    }

    func testUploadOnlyForegroundAndQuit() throws {
        try withPeer(reverseFiles: false) { server, host, viewer in
            let id = ObjectIdentifier(host), grant = try issue(server, to: host)
            let offer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "fixture.txt", size: 1,
                                          sha256: String(repeating: "a", count: 64))
            let arrived = expectation(description: "upload offer")
            let ended = expectation(description: "original foreground ended")
            var original: UploadForeground?
            server.queue.sync {
                server.onUpload = { _, _, _, _, fg, done in original = fg; done(); arrived.fulfill() }
                server.onUploadForegroundEnded = { _, stamp in XCTAssertEqual(stamp, original?.stamp); ended.fulfill() }
            }
            XCTAssertEqual(try message(viewer).0, .viewerCredit)
            send(.fileTransfer, try XCTUnwrap(UploadWire.Frame.offer(offer).encoded()), on: viewer)
            wait(for: [arrived], timeout: 3)
            send(.goodbye, Wire.encode(Goodbye(reason: "background")), on: viewer)
            send(.goodbye, Wire.encode(Goodbye(reason: "foreground")), on: viewer)
            send(.ping, Data([1]), on: viewer)
            XCTAssertEqual(try message(viewer).0, .pong)
            wait(for: [ended], timeout: 3)
            let old = try XCTUnwrap(original)
            XCTAssertFalse(old.current)
            server.replyUpload(.ack(.init(id: offer.id, received: 1)), to: host, grant: grant, lock: server.lockGate.snapshot, foreground: old)
            server.queue.sync {}
            send(.ping, Data([2]), on: viewer)
            XCTAssertEqual(try message(viewer).0, .pong, "old receipt escaped after resume")
            server.closeUploadAdmission()
            XCTAssertNil(server.issueUploadGrant(for: id, at: server.lockGate.snapshot, bindsGrant: false))
            XCTAssertFalse(server.uploadAdmissionOpen)
            XCTAssertNil(server.uploadGrant(for: id, at: server.lockGate.snapshot))
            server.queue.sync { server.onUpload = { _, _, _, _, _, done in XCTFail("admitted after Quit"); done() } }
            send(.fileTransfer, try XCTUnwrap(UploadWire.Frame.offer(offer).encoded()), on: viewer)
            send(.ping, Data([3]), on: viewer)
            XCTAssertEqual(try message(viewer).0, .pong)
        }
    }
}
