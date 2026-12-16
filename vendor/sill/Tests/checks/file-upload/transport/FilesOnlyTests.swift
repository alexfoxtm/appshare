import CryptoKit
import Foundation
import IOKit.pwr_mgt
import Network
import XCTest
import StreamProtocol
@testable import SillHostCore

private let identity = #""appVersion":"0.7.0","build":"1","protocol":1,"device":"Fixture""#
private let uploads = #""fileSend":1,"uploadGrantBinding":1"#
private let files = "{\(identity),\(uploads),\"filesOnly\":1}"

/// What macOS itself says this process holds: the receiver's own reference would not show a leak.
private func idleSleepHolds() -> Int {
    var all: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsByProcess(&all) == kIOReturnSuccess,
          let mine = (all?.takeRetainedValue() as? [NSNumber: [[String: Any]]])?[NSNumber(value: getpid())] else { return 0 }
    return mine.filter { $0[kIOPMAssertionNameKey] as? String == "Receiving a file" }.count
}

extension FileUploadTransportTests {
    func testFilesOnlyRawProfile() throws {
        let legacy = Data("{\(identity),\(uploads)}".utf8)
        XCTAssertNil(try XCTUnwrap(Wire.decode(Hello.self, from: legacy)).filesOnly)
        XCTAssertEqual(TerminalHello.judge(legacy), .absent)
        XCTAssertEqual(TerminalHello.judge(Data(files.utf8)), .absent)
        for suffix in ["null", "true", "1.0", "1e0", "2", "1,\"audio\":[]", "1,\"viewerModes\":1",
                       "1,\"singleWindow\":null", "1,\"fileReceive\":1", "1,\"future\":1",
                       #"1,"files\u004fnly":1"#] {
            let mixed = "{\(identity),\(uploads),\"filesOnly\":\(suffix)}"
            XCTAssertEqual(TerminalHello.judge(Data(mixed.utf8)), .invalid, mixed)
        }
        XCTAssertEqual(TerminalHello.judge(Data("{\(identity),\"fileSend\":1,\"filesOnly\":1}".utf8)), .invalid)
        XCTAssertEqual(UploadWire.Status(locked: true, grant: UUID()), .init(locked: true, grant: nil))
    }

    func testFilesOnlyDepartureNeverExtendsLockWait() {
        var state = PrivacyPolicy.State(on: true, onlyAway: true)
        state.joined(away: true)
        _ = state.filesLeft(at: 1)
        XCTAssertEqual(state.waitingSince, 1)
        _ = state.filesLeft(at: 2)
        XCTAssertEqual(state.waitingSince, 1)
        _ = state.sessions(1, at: 3)
        _ = state.filesLeft(at: 4)
        XCTAssertNil(state.waitingSince)
        _ = state.sessions(0, at: 5)
        _ = state.filesLeft(at: 6)
        XCTAssertEqual(state.waitingSince, 5)
    }

    func testFilesOnlyGateRefusesMixedAndPreservesViewer() throws {
        let server = try StreamServer(advertise: false)
        server.onClientConnected = { _, _, _, _ in XCTFail("mixed link published") }
        let mixed = files.dropLast() + ",\"viewerCredit\":1}"
        try withPeer(reverseFiles: false, server: server, wireHello: Data(mixed.utf8)) { _, _, peer in
            XCTAssertEqual(try message(peer).0, .goodbye)
        }
        let legacy = Data("{\(identity),\(uploads)}".utf8)
        let viewer = try StreamServer(advertise: false)
        let list = Wire.encode(WindowList(macName: "Fixture", windows: [], active: .desktop))
        viewer.onClientHello = { [weak viewer] conn, hello, _ in
            XCTAssertNil(hello.filesOnly)
            viewer?.send(StreamMessage(kind: .windowList, timestamp: 0, isKeyframe: false, payload: list), to: conn)
        }
        try withPeer(reverseFiles: false, server: viewer, wireHello: legacy) { _, _, peer in
            XCTAssertEqual(try message(peer).1, list)
        }
    }

    /// A paired device that says nothing first, or something else, is served as before with no byte
    /// lost; only a hello that comes later and claims files is turned away.
    func testPairedDeviceWithoutAFirstHelloIsStillServed() throws {
        for silent in [true, false] {
            let server = try StreamServer(advertise: false)
            let served = expectation(description: "served as a viewer"), heard = expectation(description: "first message kept")
            let refused = expectation(description: "late files hello turned away")
            server.onClientDisconnected = { _ in refused.fulfill() }
            server.onClientConnected = { _, _, _, _ in served.fulfill() }
            server.onFilesConnected = { _, _, _ in XCTFail("an unnamed link became a files link") }
            server.onMessage = { message, _, _ in
                XCTAssertEqual(message.kind, .selectSource)
                XCTAssertEqual(message.payload, Data([4, 2]))
                heard.fulfill()
            }
            try withPeer(reverseFiles: false, server: server, classify: true) { _, _, peer in
                if silent { wait(for: [served], timeout: 4) }
                send(.selectSource, Data([4, 2]), on: peer)
                if !silent { wait(for: [served], timeout: 1) }
                wait(for: [heard], timeout: 4)
                send(.hello, Data(files.utf8), on: peer)
                wait(for: [refused], timeout: 4)
                // Closed with a goodbye, not a bare EOF: the phone can say why and dial again.
                let (kind, payload) = try message(peer)
                XCTAssertEqual(kind, .goodbye)
                XCTAssertEqual(Wire.decode(Goodbye.self, from: payload)?.reason, Goodbye.busy)
            }
        }
    }

    /// One phone may watch on one connection and send on another: neither takes from the other.
    func testFilesLinkBesideAViewer() throws {
        let server = try StreamServer(advertise: false)
        var counts = [Int]()
        server.onClientCountChanged = { counts.append($0) }
        let legacy = Data("{\(identity),\(uploads)}".utf8)
        try withPeer(reverseFiles: false, server: server, wireHello: legacy) { _, viewerHost, viewer in
            let viewerID = ObjectIdentifier(viewerHost)
            send(.ping, Data([1]), on: viewer)
            XCTAssertEqual(try message(viewer).0, .pong)
            let lock = server.lockGate.snapshot
            let viewing = try XCTUnwrap(server.issueUploadGrant(for: viewerID, at: lock, bindsGrant: true)).grant
            let filesEnded = expectation(description: "the files link ended")
            server.onFilesEnded = { _ in filesEnded.fulfill() }
            try withPeer(reverseFiles: false, server: server, wireHello: Data(files.utf8)) { _, filesHost, peer in
                send(.ping, Data([2]), on: peer)
                XCTAssertEqual(try message(peer).0, .pong)
                let sending = try XCTUnwrap(server.issueUploadGrant(for: ObjectIdentifier(filesHost), at: lock, bindsGrant: true)).grant
                XCTAssertNotEqual(viewing, sending)
                XCTAssertEqual(server.holdNewSessions(false), 2)
                server.broadcast(StreamMessage(kind: .windowPicker, timestamp: 0, isKeyframe: false, payload: Data([42])))
                XCTAssertEqual(try message(viewer).1, Data([42]))
                server.sendFilesStatus(to: filesHost, at: lock, grant: sending.id)
                XCTAssertEqual(Wire.decode(UploadWire.Status.self, from: try message(peer).1), .init(locked: false, grant: sending.id))
                server.sendFilesStatus(to: viewerHost, at: lock, grant: viewing.id)
            }
            wait(for: [filesEnded], timeout: 4)
            XCTAssertEqual(server.holdNewSessions(false), 1)
            XCTAssertEqual(server.uploadGrant(for: viewerID, at: lock), viewing)
            send(.ping, Data([3]), on: viewer)
            XCTAssertEqual(try message(viewer).0, .pong, "a files status reached a viewer")
            XCTAssertEqual(server.queue.sync { counts }, [1])
        }
    }

    func testFilesOnlyIsolationAndSave() async throws {
        try await Task.detached { [self] in
            let key = Data(repeating: 7, count: 32)
            let home = ClientRoute.home(.loopback, peer: .init(fingerprint: key, name: "Fixture", cableDevice: nil))
            let network = ClientRoute.tailscale(ingress: UUID(), fingerprint: key, name: "Fixture")
            for route in [home, network] {
                for scoped in [false, true] {
                    let server = try StreamServer(advertise: false)
                    if scoped { server.scopedPublication = ScopedPublication() }
                    server.onClientConnected = { _, _, _, _ in XCTFail("published as a recipient") }
                    server.onClientCountChanged = { _ in XCTFail("changed viewer count") }
                    server.onClientHello = { _, _, _ in XCTFail("entered picker/held-share restoration") }
                    server.onClientDisconnected = { _ in XCTFail("entered viewer teardown") }
                    server.onClientRevoked = { _ in XCTFail("entered viewer revocation") }
                    server.onMessage = { _, _, _ in XCTFail("viewer input") }
                    server.onClientStats = { _, _ in XCTFail("viewer stats") }
                    server.onFilesConnected = { conn, admitted, pairedAt in
                        XCTAssertEqual(admitted, route)
                        XCTAssertEqual(pairedAt, 1)
                        server.sendFilesStatus(to: conn, at: server.lockGate.snapshot, grant: nil)
                    }
                    defer { server.queue.sync { server.onFilesConnected = nil; server.onUpload = nil } }
                    try withPeer(reverseFiles: false, server: server, wireHello: Data(files.utf8), route: route) { _, host, peer in
                        let folder = try fixtureFolder()
                        defer { try? FileManager.default.removeItem(at: folder) }
                        let receiver = DispatchQueue.main.sync { HostFileReceiver(server: server, gate: server.lockGate) }
                        func status(locked: Bool, grant: UUID?) throws {
                            let (kind, payload) = try message(peer)
                            XCTAssertEqual(kind, .windowList)
                            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? NSDictionary)
                            var expected: [String: Any] = ["filesOnly": 1, "locked": locked]
                            if let grant { expected["hostFileReceive"] = 1; expected["uploadGrant"] = grant.uuidString }
                            XCTAssertEqual(object, expected as NSDictionary)
                        }
                        try status(locked: false, grant: nil)
                        XCTAssertEqual(server.holdNewSessions(false), 1)
                        server.lockGate.set(.screenLocked)
                        server.sendFilesStatus(to: host, at: server.lockGate.snapshot, grant: nil)
                        try status(locked: true, grant: nil)
                        server.lockGate.set(.unlocked)
                        let id = ObjectIdentifier(host), lock = server.lockGate.snapshot
                        let grant = try XCTUnwrap(server.issueUploadGrant(for: id, at: lock, bindsGrant: true)).grant.id
                        server.queue.sync {
                            server.onUpload = { frame, owner, token, snapshot, foreground, done in
                                DispatchQueue.main.async {
                                    receiver.receive(frame, connection: owner, grant: token, folder: folder.path,
                                                     lock: snapshot, foreground: foreground,
                                                     authorized: { server.uploadGrant(for: id, at: snapshot)?.id == token },
                                                     done: done)
                                }
                            }
                        }
                        server.sendFilesStatus(to: host, at: lock, grant: grant)
                        try status(locked: false, grant: grant)
                        for kind in [StreamMessageKind.windowList, .pickerPreview, .sessionThumbnail, .frame,
                                     .cursorShape, .clipboard, .audio, .windowPicker, .macDock, .macInfo] {
                            let secret = StreamMessage(kind: kind, timestamp: 0, isKeyframe: false, payload: Data([42]))
                            server.broadcast(secret)
                            server.send(secret, to: host)
                        }
                        for raw in UInt8.min...UInt8.max {
                            guard let kind = StreamMessageKind(rawValue: raw), kind != .ping, kind != .goodbye else { continue }
                            XCTAssertFalse(UploadWire.admitsFilesOnly(kind, payload: Data()))
                            send(kind, Data(), on: peer)
                        }
                        for op in UInt8.min...UInt8.max {
                            XCTAssertEqual(UploadWire.admitsFilesOnly(.fileTransfer, payload: Data([op])), [13, 15, 18].contains(op))
                        }
                        send(.ping, Data([7]), on: peer)
                        XCTAssertEqual(try message(peer).0, .pong)
                        let bytes = Data([7, 12, 33])
                        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                        let offer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "test.bin", size: 3,
                                                       sha256: digest, uploadGrant: grant)
                        send(.fileTransfer, try XCTUnwrap(UploadWire.Frame.offer(offer).encoded()), on: peer)
                        guard case .accept? = UploadWire.Frame.parse(try message(peer).1, fromDevice: false)
                            else { return XCTFail("offer refused") }
                        XCTAssertEqual(DispatchQueue.main.sync { idleSleepHolds() }, 1)
                        let chunk = UploadWire.Frame.chunk(.init(id: offer.id, offset: 0, data: bytes))
                        send(.fileTransfer, try XCTUnwrap(chunk.encoded()), on: peer)
                        guard case .complete(let receipt)? = UploadWire.Frame.parse(try message(peer).1, fromDevice: false)
                            else { return XCTFail("missing receipt") }
                        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(receipt.savedName)), bytes)
                        XCTAssertEqual(DispatchQueue.main.sync { idleSleepHolds() }, 0)
                        server.closeSessions(Goodbye.removed, matching: { $0 == route }, done: { _ in
                            XCTAssertNil(server.uploadGrant(for: id, at: lock), "a removed device kept its grant")
                        })
                        XCTAssertEqual(try message(peer).0, .goodbye)
                    }
                }
            }
        }.value
    }
}
