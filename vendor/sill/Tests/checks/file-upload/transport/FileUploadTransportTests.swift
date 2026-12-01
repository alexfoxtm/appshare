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
    private func withPeer(reverseFiles: Bool, run: (StreamServer, NWConnection, NWConnection) throws -> Void) throws {
        let server = try StreamServer(advertise: false)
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
                var hello = Hello()
                hello.fileSend = UploadWire.generation
                hello.fileReceive = reverseFiles ? FileTransfer.generation : nil
                hello.viewerCredit = 1
                server.serve(connection, route: .home(.loopback, peer: .init(fingerprint: Data(repeating: 7, count: 32),
                             name: "Fixture", cableDevice: nil)), hello: hello, pairedAt: 1)
                admitted.fulfill()
            }
            connection.start(queue: server.queue)
        }
        listener.start(queue: server.queue)
        wait(for: [listening], timeout: 4)
        let viewer = NWConnection(host: .ipv4(.loopback), port: try XCTUnwrap(listener.port), using: .tcp)
        viewer.start(queue: DispatchQueue(label: "fixture.viewer"))
        defer { viewer.cancel(); accepted?.cancel() }
        wait(for: [admitted], timeout: 4)
        try run(server, XCTUnwrap(accepted), viewer)
    }

    private func fixtureFolder() throws -> URL {
        // Resolve the physical path after creation, just as the destination chooser must.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let path = try XCTUnwrap(realpath(url.path, nil))
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }

    private func send(_ kind: StreamMessageKind, _ payload: Data, on viewer: NWConnection) {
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

    private func message(_ viewer: NWConnection) throws -> (StreamMessageKind, Data) {
        let header = try XCTUnwrap(StreamMessage.parseHeader(read(StreamMessage.headerLength, from: viewer)))
        return (header.kind, try read(header.payloadLength, from: viewer))
    }

    func testUploadReplyCountsTowardCredit() throws {
        try withPeer(reverseFiles: true) { server, host, viewer in
            let grant = UUID()
            let offer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "fixture.txt", size: 1,
                                          sha256: String(repeating: "a", count: 64))
            server.setUploadGrant(grant, for: ObjectIdentifier(host))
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
                let id = ObjectIdentifier(host), grant = UUID()
                server.setUploadGrant(grant, for: id)
                server.queue.sync {
                    server.onUpload = { frame, owner, admittedGrant, lock, foreground, done in
                        DispatchQueue.main.async {
                            XCTAssertEqual(server.uploadGrant(id), grant, "discarded chunk reached receiver")
                            receiver.receive(frame, connection: owner, grant: admittedGrant, folder: folder.path,
                                             lock: lock, foreground: foreground, authorized: { server.uploadGrant(id) == grant }, done: done)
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
                    server.setUploadGrant(nil, for: id)
                    receiver.interrupt(id, reason: "unconsented")
                }
                send(.fileTransfer, inFlight, on: viewer)
                let ping = Data([1, 3, 5])
                send(.ping, ping, on: viewer)
                let (kind, pong) = try message(viewer)
                XCTAssertEqual(kind, .pong)
                XCTAssertEqual(pong, ping)
                XCTAssertNil(server.uploadGrant(id))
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
                        if invalidate { server.setUploadGrant(nil, for: ObjectIdentifier(host)) }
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
                                server.uploadGrant(ObjectIdentifier(owner)) == grant && remote.fileFolder == folder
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
                            XCTAssertEqual(server.uploadGrant(ObjectIdentifier(owner)), grant)
                        }
                    }
                }
                XCTAssertEqual(try message(viewer).0, .viewerCredit)
                let bytes = Data([17])
                let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                for cancel in [false, true] {
                    DispatchQueue.main.sync { server.setUploadGrant(UUID(), for: ObjectIdentifier(host)) }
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
            let grant = UUID(), id = ObjectIdentifier(host)
            let offer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "fixture.txt", size: 1,
                                          sha256: String(repeating: "a", count: 64))
            let arrived = expectation(description: "upload offer")
            let ended = expectation(description: "original foreground ended")
            var original: UploadForeground?
            server.setUploadGrant(grant, for: id)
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
            server.setUploadGrant(UUID(), for: id)
            XCTAssertFalse(server.uploadAdmissionOpen)
            XCTAssertNil(server.uploadGrant(id))
            server.queue.sync { server.onUpload = { _, _, _, _, _, done in XCTFail("admitted after Quit"); done() } }
            send(.fileTransfer, try XCTUnwrap(UploadWire.Frame.offer(offer).encoded()), on: viewer)
            send(.ping, Data([3]), on: viewer)
            XCTAssertEqual(try message(viewer).0, .pong)
        }
    }
}
