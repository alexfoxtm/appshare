import CoreGraphics
import Foundation
import Network
import StreamProtocol
import XCTest
@testable import SillHostCore

extension FileUploadTransportTests {
    func testSingleWindowCaptureDenialIsAnEmptyTerminalAnswer() throws {
        let modes = HostViewerModeSession(singleWindow: 2)
        let offer = modes.offer([.mirror, .windows], at: 9)
        _ = try XCTUnwrap(modes.begin(.init(generation: offer.generation, mode: .windows, singleWindow: 2), at: 9))
        let pending = modes.offer([.windows], at: 9)
        XCTAssertFalse(modes.publishChoices([], captureDenied: true))
        modes.sentPending(pending)
        XCTAssertTrue(modes.publishChoices([], captureDenied: true))
        let refused = modes.offer([.windows], at: 9)
        let list = try XCTUnwrap(HostViewerModeSession.singleWindowList(refused, macName: "Fixture",
                                                                       launchID: UUID().uuidString, info: nil))
        XCTAssertEqual(Wire.decode(WindowList.self, from: Wire.encode(list))?.viewerModes?.note, "permission:screenRecording")
        XCTAssertEqual(refused.singleWindow?.choices, [])
        XCTAssertNil(modes.selected)
        XCTAssertTrue(modes.publishes(refused))
        XCTAssertFalse(modes.publishes(pending))
        XCTAssertFalse(modes.publishChoices([]))
        modes.reset()
        XCTAssertFalse(modes.publishes(refused))
    }

    func testMirrorPermissionNotesRequireALiveOfferAndNeverRejectTheInitialGrant() throws {
        let modes = HostViewerModeSession(mirrorControlConsent: true)
        modes.reset(note: HostViewerModeSession.recordingDenied)
        XCTAssertNil(modes.offer([], at: 9).note)
        modes.reset(note: HostViewerModeSession.recordingDenied)
        let offer = modes.offer([.mirror], at: 9)
        XCTAssertEqual(offer.note, "permission:screenRecording")
        let selected = try XCTUnwrap(modes.begin(.init(generation: offer.generation, mode: .mirror), at: 9))
        XCTAssertTrue(modes.activate(selected))
        let id = UUID().uuidString.lowercased()
        func refresh(paused: Bool = false, missing: Bool = true) -> ViewerModeState {
            let picture = ViewerMirrorState(displays: [.init(id: id, name: "Fixture")], display: id,
                                            canControl: !missing, inputPaused: paused ? true : nil,
                                            pictureScope: selected.id.uuidString.lowercased())
            return modes.offer([.mirror], at: 9, mirror: picture, accessibilityMissing: missing)
        }
        let grant = refresh()
        XCTAssertNil(grant.note)
        modes.sentPictureOffer(grant)
        let denied = refresh()
        XCTAssertEqual(denied.note, "permission:accessibility")
        XCTAssertTrue(modes.publishes(denied))
        XCTAssertEqual(denied.mirror, grant.mirror)
        XCTAssertNil(refresh(paused: true).note)
        XCTAssertFalse(modes.publishes(denied))
        XCTAssertNotNil(refresh().note)
        XCTAssertNil(refresh(missing: false).note)
    }

    func testExactIconAskRequiresThePublishedGenerationAndDoesNotConsumeChoose() throws {
        let session = HostViewerModeSession(singleWindow: 2)
        let offer = session.offer([.windows], at: 4).generation
        let viewer = ObjectIdentifier(session)
        XCTAssertNotNil(session.begin(.init(generation: offer, mode: .windows, singleWindow: 2), at: 4))
        let loading = session.offer([.windows], at: 4)
        session.sentPending(loading)
        let choice = ViewerSingleWindow.Choice(id: UUID().uuidString.lowercased(), app: "A", title: "One")
        XCTAssertTrue(session.publishChoices([choice]))
        let list = session.offer([.windows], at: 4)
        let ask = """
        {"action":"artwork","kind":"icon","offer":"\(offer)","generation":"\(list.generation)"}
        """
        let payload = Data(ask.utf8)
        func oldRoute(_ body: Data) -> VirtualDesktopMode.PickerRoute {
            VirtualDesktopMode.scopedPickerRoute(.init(
                windowPicker: true, viewport: false, pinned: true, locked: false, hasModes: true,
                hasCallback: true, hasWitness: true, hasSelection: true, lockMatches: true,
                windowsMode: false, permits: WindowPickerMessage.parseExactChoice(body) != nil))
        }
        XCTAssertEqual(oldRoute(payload), .drop)
        let choose = Data(#"{"action":"choose","offer":"\#(offer)","id":"\#(choice.id)"}"#.utf8)
        XCTAssertEqual(oldRoute(choose), .scoped(selection: true, witness: true))
        XCTAssertNil(WindowPickerMessage.parse(payload))
        for invalid in [ask.replacingOccurrences(of: "icon", with: "still"),
                        ask.replacingOccurrences(of: "icon", with: "icon\",\"kind\":\"icon"),
                        ask.replacingOccurrences(of: "icon", with: "icon\",\"extra\":\"x"),
                        ask.replacingOccurrences(of: offer, with: list.generation),
                        ask.replacingOccurrences(of: offer, with: "00000000-0000-0000-0000-000000000000")] {
            XCTAssertNil(WindowPickerMessage.parseExactIcons(Data(invalid.utf8)))
        }
        let parsed = try XCTUnwrap(WindowPickerMessage.parseExactIcons(payload))
        func request(_ generation: String, foreground: Bool = true) -> [ViewerSingleWindow.Choice]? {
            session.requestIcons(offer: parsed.offer, generation: generation, viewer: viewer, at: 4,
                                 foreground: foreground)
        }
        XCTAssertNil(request(parsed.generation))
        session.sentPending(list)
        XCTAssertNil(request(loading.generation))
        XCTAssertNil(request(parsed.generation, foreground: false))
        XCTAssertNil(session.requestIcons(offer: loading.generation, generation: parsed.generation,
                                          viewer: viewer, at: 4, foreground: true))
        XCTAssertEqual(request(parsed.generation), [choice])
        XCTAssertNil(request(parsed.generation))
        XCTAssertEqual(session.chooseWindow(choice.id, offer: offer, at: 4, foreground: true), choice)
    }

    func testExactIconReachesOnlyItsPairedSocketAndNeverAfterRevocation() throws {
        let server = try StreamServer(advertise: false)
        server.scopedPublication = ScopedPublication()
        var negotiated: HostViewerModeSession?
        server.onClientHello = { _, _, modes in if let modes { negotiated = modes } }
        server.onViewerMode = { request, modes, _, lock, _, _, done in
            _ = modes.begin(request, at: lock.revision)
            done()
        }
        var arrivals = 0, asks: [(offer: String, generation: String)] = [], witness: (@Sendable () -> Bool)?
        server.onScopedPicker = { message, _, _, _, foreground in
            arrivals += 1
            if let ask = WindowPickerMessage.parseExactIcons(message.payload) { asks.append(ask); witness = foreground }
        }
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10, 1])
        try withPeer(reverseFiles: false, server: server, viewerModeVersion: 1, mirrorControlConsent: true,
                     singleWindow: 2, credit: false) { _, host, viewer in
            try pong(viewer)
            let modes = try XCTUnwrap(negotiated), lock = server.lockGate.snapshot
            func publish() throws -> ViewerModeState {
                let state = modes.offer([.windows], at: lock.revision)
                let list = try XCTUnwrap(HostViewerModeSession.singleWindowList(
                    state, macName: "Fixture", launchID: UUID().uuidString, info: nil))
                server.sendScoped(.init(kind: .windowList, timestamp: 0, isKeyframe: false, payload: Wire.encode(list)),
                                  to: host, generation: nil, listLock: lock, modeState: state)
                let received = try message(viewer)
                XCTAssertEqual(received.0, .windowList)
                return try XCTUnwrap(Wire.decode(WindowList.self, from: received.1)?.viewerModes)
            }
            let offer = try publish().generation
            send(.viewerMode, Wire.encode(ViewerModeRequest(generation: offer, mode: .windows, singleWindow: 2)), on: viewer)
            try pong(viewer)
            _ = try publish()
            let choices = ["A", "B"].map {
                ViewerSingleWindow.Choice(id: UUID().uuidString.lowercased(), app: $0, title: "One")
            }
            XCTAssertTrue(modes.publishChoices(choices))
            let generation = try publish().generation
            for kind in ["still", "icon"] {
                send(.windowPicker, Data(#"{"action":"artwork","kind":"\#(kind)","offer":"\#(offer)","generation":"\#(generation)"}"#.utf8), on: viewer)
            }
            try pong(viewer)
            XCTAssertEqual(arrivals, 1, "An artwork ask that is neither a complete icon nor still is dropped without an answer")
            let ask = try XCTUnwrap(asks.first), foreground = try XCTUnwrap(witness)
            XCTAssertEqual(modes.requestIcons(offer: ask.offer, generation: ask.generation, viewer: ObjectIdentifier(host),
                                              at: lock.revision, foreground: foreground()), choices)
            func write(_ choice: Int, pin: UInt8 = 7, session: HostViewerModeSession? = nil) {
                let written = expectation(description: "icon writer returned")
                Task {
                    await server.sendWindowIcon(png, choice: choices[choice].id, to: host, pin: Data(repeating: pin, count: 32),
                                                session: session ?? modes, lock: lock, foreground: foreground)
                    written.fulfill()
                }
                wait(for: [written], timeout: 4)
            }
            write(0, pin: 8)
            write(0, session: HostViewerModeSession(singleWindow: 2))
            try pong(viewer)
            write(0)
            let icon = try message(viewer)
            XCTAssertEqual(icon.0, .pickerPreview)
            XCTAssertEqual(icon.1, Data((offer + choices[0].id).utf8) + png)
            try pong(viewer)
            // Past the pacing interval, so only the revocation can stop the second icon.
            Thread.sleep(forTimeInterval: 0.3)
            server.closeSessions("revoked", matching: { _ in true })
            write(1)
            XCTAssertEqual(try message(viewer).0, .goodbye)
            let end = expectation(description: "the link ends")
            var late: Data?
            viewer.receive(minimumIncompleteLength: 1, maximumLength: 1024) { data, _, _, _ in late = data; end.fulfill() }
            wait(for: [end], timeout: 4)
            XCTAssertNil(late, "No icon follows the revocation")
        }
    }

    func testExactStillReachesItsPairedSocketThroughTheFinalWriter() throws {
        let server = try StreamServer(advertise: false)
        server.scopedPublication = ScopedPublication()
        var negotiated: HostViewerModeSession?
        server.onClientHello = { _, _, modes in if let modes { negotiated = modes } }
        server.onViewerMode = { request, modes, _, lock, _, _, done in
            _ = modes.begin(request, at: lock.revision)
            done()
        }
        var asks: [(offer: String, generation: String, choice: String)] = [], witness: (@Sendable () -> Bool)?
        server.onScopedPicker = { message, _, _, _, foreground in
            if let ask = WindowPickerMessage.parseExactStill(message.payload) { asks.append(ask); witness = foreground }
        }
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        try withPeer(reverseFiles: false, server: server, viewerModeVersion: 1, mirrorControlConsent: true,
                     singleWindow: 2, credit: false) { _, host, viewer in
            try pong(viewer)
            let modes = try XCTUnwrap(negotiated), lock = server.lockGate.snapshot
            func publish() throws -> ViewerModeState {
                let state = modes.offer([.windows], at: lock.revision)
                let list = try XCTUnwrap(HostViewerModeSession.singleWindowList(
                    state, macName: "Fixture", launchID: UUID().uuidString, info: nil))
                server.sendScoped(.init(kind: .windowList, timestamp: 0, isKeyframe: false, payload: Wire.encode(list)),
                                  to: host, generation: nil, listLock: lock, modeState: state)
                let received = try message(viewer)
                XCTAssertEqual(received.0, .windowList)
                return try XCTUnwrap(Wire.decode(WindowList.self, from: received.1)?.viewerModes)
            }
            let offer = try publish().generation
            send(.viewerMode, Wire.encode(ViewerModeRequest(generation: offer, mode: .windows, singleWindow: 2)), on: viewer)
            try pong(viewer)
            _ = try publish()
            let choices = ["A", "B"].map {
                ViewerSingleWindow.Choice(id: UUID().uuidString.lowercased(), app: $0, title: "One")
            }
            XCTAssertTrue(modes.publishChoices(choices))
            let generation = try publish().generation
            send(.windowPicker, Data(#"{"action":"artwork","kind":"still","offer":"\#(offer)","generation":"\#(generation)","choice":"\#(choices[0].id)"}"#.utf8), on: viewer)
            try pong(viewer)
            let ask = try XCTUnwrap(asks.first), foreground = try XCTUnwrap(witness)
            let id = ObjectIdentifier(host)
            XCTAssertTrue(modes.requestStill(offer: ask.offer, generation: ask.generation, choice: ask.choice,
                                             viewer: id, at: lock.revision, foreground: foreground()))
            XCTAssertEqual(modes.nextStill(offer: ask.offer, generation: ask.generation, viewer: id,
                                           at: lock.revision, foreground: foreground()), choices[0].id)
            let written = expectation(description: "still writer returned")
            Task {
                await server.sendWindowStill(jpeg, choice: choices[0].id, to: host, pin: Data(repeating: 7, count: 32),
                                             session: modes, lock: lock, foreground: foreground)
                written.fulfill()
            }
            wait(for: [written], timeout: 4)
            let still = try message(viewer)
            XCTAssertEqual(still.0, .pickerPreview)
            XCTAssertEqual(still.1, Data((offer + choices[0].id).utf8) + jpeg)
        }
    }

    func testConfirmedWindowCloseFencesFramesUntilTheWatchRetiresThatSelection() throws {
        let modes = HostViewerModeSession(singleWindow: 1)
        let offer = modes.offer([.windows], at: 9)
        let selected = try XCTUnwrap(modes.begin(.init(generation: offer.generation, mode: .windows, singleWindow: 1), at: 9))
        modes.sentPending(modes.offer([.windows], at: 9))
        XCTAssertTrue(modes.approve(selected, windowID: 71, at: 9, sourceCurrent: { .windowClosed }))
        XCTAssertEqual(modes.sourceStillLive(for: selected.id), .windowClosed)
        XCTAssertFalse(modes.admitsWindow(71, generation: selected.id, at: 9))
        XCTAssertTrue(modes.windowClosed(for: selected.id))
        XCTAssertFalse(modes.windowClosed(for: UUID()))
        modes.reset()
        XCTAssertFalse(modes.windowClosed(for: selected.id))
    }

    func testSingleWindowPublishesOnlyTheApprovedPictureAfterPending() throws {
        let launch = "F0000000-0000-4000-8000-000000000007"
        let hello = try XCTUnwrap(Wire.decode(Hello.self, from: Data(#"{"viewerModes":1,"singleWindow":1}"#.utf8)))
        let a = HostViewerModeSession(singleWindow: hello.singleWindow)
        let b = HostViewerModeSession(singleWindow: 1)
        let offer = a.offer([.mirror, .windows], at: 3)
        _ = b.offer([.mirror, .windows], at: 3)
        let request = ViewerModeRequest(generation: offer.generation, mode: .windows, singleWindow: 1)
        XCTAssertEqual(ViewerModeRequest.parse(Wire.encode(request)), request)
        XCTAssertNil(b.begin(request, at: 3))
        let selected = try XCTUnwrap(a.begin(request, at: 3))
        XCTAssertFalse(a.activate(selected))
        let pending = a.offer([.windows], at: 3)
        XCTAssertNil(pending.active)
        XCTAssertEqual(pending.singleWindow?.request, offer.generation)
        XCTAssertFalse(a.approve(selected, windowID: 71, at: 3, sourceCurrent: { .live }))
        a.sentPending(pending)
        XCTAssertTrue(a.approve(selected, windowID: 71, at: 3, sourceCurrent: { .live }))
        let granted = a.offer([.windows], at: 3)
        let scope = selected.id.uuidString.lowercased()
        XCTAssertEqual(granted.singleWindow, .init(phase: .granted, request: offer.generation, windowId: 71, pictureScope: scope))
        XCTAssertFalse(b.publishes(granted))
        XCTAssertFalse(a.permitsPicker(.choose, under: selected))
        let local = [UInt32(71), 72].map {
            WindowInfo(id: $0, title: $0 == 71 ? "Approved sample" : "Sibling sample", appName: "Fixture",
                       bundleID: "example.fixture", width: 640, height: 480)
        }
        XCTAssertNil(HostViewerModeSession.singleWindowList(granted, macName: "Fixture Mac", launchID: launch, info: local[1]))
        var packets: [String: Any] = [:]
        for (key, state) in [("offer", offer), ("waiting", pending), ("approved", granted)] {
            let info = key == "approved" ? local[0] : nil
            let list = try XCTUnwrap(HostViewerModeSession.singleWindowList(state, macName: "Fixture Mac",
                                                                          launchID: launch, info: info))
            let data = Wire.encode(list)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            packets[key] = json
            XCTAssertEqual(Set(json.keys), ["macName", "protocol", "windows", "active", "launchID", "scopedWindow", "viewerModes"])
            XCTAssertEqual(list.launchID, launch.lowercased())
            XCTAssertEqual(list.windows, info.map { [$0] } ?? [])
            XCTAssertEqual(Wire.decode(WindowList.self, from: data)?.viewerModes, state)
            if info != nil {
                XCTAssertEqual(json["active"] as? [String: [String: Int]], ["window": ["_0": 71]])
            } else {
                XCTAssertEqual(list.active, .none)
            }
        }
        if let output = ProcessInfo.processInfo.environment["APPSHARE_WINDOW_FIXTURE_OUTPUT"] {
            packets["request"] = try JSONSerialization.jsonObject(with: Wire.encode(request))
            packets["hello"] = try JSONSerialization.jsonObject(with: Wire.encode(hello))
            try JSONSerialization.data(withJSONObject: packets, options: [.sortedKeys, .prettyPrinted])
                .write(to: URL(fileURLWithPath: output), options: .withoutOverwriting)
        }
        let owner = NSObject(), other = NSObject(), publication = ScopedPublication(), epoch = UUID()
        let grant = ScopedPublication.Grant(generation: selected.id, recipient: ObjectIdentifier(owner),
                                            clipboard: false, microphone: false, singleWindowID: 71)
        publication.prepare(grant)
        XCTAssertTrue(publication.bindCapture(epoch, generation: selected.id))
        XCTAssertTrue(publication.activateCapture(epoch, generation: selected.id))
        XCTAssertTrue(publication.allows(.frame, to: ObjectIdentifier(owner), generation: selected.id))
        XCTAssertFalse(publication.allows(.frame, to: ObjectIdentifier(other), generation: selected.id))
        XCTAssertFalse(grant.permits(.input, from: ObjectIdentifier(owner)))
        XCTAssertFalse(grant.permits(.sessionThumbnailPreference, from: ObjectIdentifier(owner)))
        XCTAssertFalse(publication.allows(.macMenu, to: ObjectIdentifier(owner), generation: selected.id))
        XCTAssertTrue(publication.endCapture(epoch, generation: selected.id, recoverable: true))
        // A recoverable loss keeps the exact window's grant for one retry of the same window.
        XCTAssertFalse(publication.allows(.frame, to: ObjectIdentifier(owner), generation: selected.id))
        let retry = UUID()
        XCTAssertTrue(publication.bindCapture(retry, generation: selected.id))
        XCTAssertTrue(publication.activateCapture(retry, generation: selected.id))
        XCTAssertTrue(publication.allows(.frame, to: ObjectIdentifier(owner), generation: selected.id))
        // A confirmed close or refusal drops it for good.
        XCTAssertTrue(publication.endCapture(retry, generation: selected.id, recoverable: false))
        XCTAssertFalse(publication.bindCapture(UUID(), generation: selected.id))
        XCTAssertFalse(publication.allows(.frame, to: ObjectIdentifier(owner), generation: selected.id))
        withExtendedLifetime((owner, other)) {}
    }

    func testSingleWindowV2PublishesExactChoicesAndTakesOneSelection() throws {
        var hello = Hello(appVersion: "1.0", build: "1", protocol: SillProtocol.current, device: "iPad")
        hello.viewerModes = ViewerModeState.version
        hello.singleWindow = 2
        hello.mirrorControlConsent = MirrorControl.generation
        XCTAssertTrue(hello.isExactMirrorControlHomeV2)
        hello.singleWindow = 1
        XCTAssertFalse(hello.isExactMirrorControlHomeV2, "Generation 2 is exactly the 2 marker")

        let modes = HostViewerModeSession(singleWindow: 2)
        let offer = modes.offer([.mirror, .windows], at: 4)
        XCTAssertEqual(offer.singleWindow?.version, 2)
        let request = ViewerModeRequest(generation: offer.generation, mode: .windows, singleWindow: 2)
        XCTAssertEqual(ViewerModeRequest.parse(Wire.encode(request)), request)
        let selected = try XCTUnwrap(modes.begin(request, at: 4))
        let loading = modes.offer([.windows], at: 4)
        XCTAssertNil(loading.singleWindow?.choices)
        modes.sentPending(loading)
        XCTAssertTrue(modes.singleWindowPendingPublished)
        let choice = ViewerSingleWindow.Choice(id: UUID().uuidString.lowercased(), app: "Fixture",
                                               title: "Sample window")
        XCTAssertTrue(modes.publishChoices([choice]))
        XCTAssertFalse(modes.publishChoices([choice]), "A published list is frozen")
        let listed = modes.offer([.windows], at: 4)
        modes.sentPending(listed)
        XCTAssertEqual(listed.singleWindow?.choices, [choice])
        XCTAssertFalse(modes.approve(selected, windowID: 71, at: 4, control: true, sourceCurrent: { .live }))
        XCTAssertNil(modes.chooseWindow(choice.id, offer: request.generation, at: 4, foreground: false))
        XCTAssertNotNil(modes.chooseWindow(choice.id, offer: request.generation, at: 4, foreground: true))
        XCTAssertNil(modes.chooseWindow(choice.id, offer: request.generation, at: 4, foreground: true),
                     "One list takes one choose")
        XCTAssertTrue(modes.approve(selected, windowID: 71, at: 4, control: true, sourceCurrent: { .live }))
        let granted = modes.offer([.windows], at: 4)
        XCTAssertEqual(granted.singleWindow?.version, 2)
        XCTAssertEqual(granted.singleWindow?.control, true)
        XCTAssertNil(granted.singleWindow?.choices)
        XCTAssertEqual(granted.singleWindow?.pictureScope, choice.id)
        XCTAssertEqual(modes.windowInputScope(71, generation: selected.id, at: 4), choice.id)
        XCTAssertNil(modes.windowInputScope(72, generation: selected.id, at: 4))
    }

    func testSingleWindowSourceWaitKeepsTheGrantAndOnlyAnEndClearsIt() throws {
        /// The source check is captured at approval: the test moves it between states.
        final class Source: @unchecked Sendable {
            private let lock = NSLock()
            private var value = HostViewerModeSession.SourceState.live
            var state: HostViewerModeSession.SourceState {
                get { lock.withLock { value } }
                set { lock.withLock { value = newValue } }
            }
        }
        let source = Source()
        let modes = HostViewerModeSession(singleWindow: 2)
        let offer = modes.offer([.mirror, .windows], at: 4)
        let request = ViewerModeRequest(generation: offer.generation, mode: .windows, singleWindow: 2)
        let selected = try XCTUnwrap(modes.begin(request, at: 4))
        modes.sentPending(modes.offer([.windows], at: 4))
        let choice = ViewerSingleWindow.Choice(id: UUID().uuidString.lowercased(), app: "Fixture",
                                               title: "Sample window")
        XCTAssertTrue(modes.publishChoices([choice]))
        modes.sentPending(modes.offer([.windows], at: 4))
        XCTAssertNotNil(modes.chooseWindow(choice.id, offer: request.generation, at: 4, foreground: true))
        XCTAssertTrue(modes.approve(selected, windowID: 71, at: 4, control: true, sourceCurrent: { source.state }))
        let granted = modes.offer([.windows], at: 4)
        XCTAssertTrue(modes.publishes(granted))
        XCTAssertTrue(modes.admitsWindow(71, generation: selected.id, at: 4))
        XCTAssertEqual(modes.windowInputScope(71, generation: selected.id, at: 4), choice.id)

        // Waiting is temporary: no picture passes, but the grant and the selection stay.
        source.state = .waiting
        XCTAssertEqual(modes.sourceStillLive(for: selected.id), .waiting)
        XCTAssertTrue(modes.publishes(granted))
        XCTAssertTrue(modes.admitsWindow(71, generation: selected.id, at: 4))
        XCTAssertEqual(modes.windowInputScope(71, generation: selected.id, at: 4), choice.id)

        // A confirmed end clears them, and only then.
        source.state = .ended
        XCTAssertEqual(modes.sourceStillLive(for: selected.id), .ended)
        XCTAssertFalse(modes.publishes(granted))
        XCTAssertFalse(modes.admitsWindow(71, generation: selected.id, at: 4))
        XCTAssertNil(modes.windowInputScope(71, generation: selected.id, at: 4))
    }

    func testSingleWindowExitFencesReplayAndPreservesOrdinaryMirror() throws {
        let modes = HostViewerModeSession(singleWindow: 1)
        let offer = modes.offer([.mirror, .windows], at: 9)
        let request = ViewerModeRequest(generation: offer.generation, mode: .windows, singleWindow: 1)
        XCTAssertNil(modes.begin(.init(generation: offer.generation, mode: .windows), at: 9))
        XCTAssertNil(ViewerModeRequest.parse(Data("""
        {"mode":"windows","generation":"\(offer.generation)","singleWindow":1,"control":null}
        """.utf8)))
        let selected = try XCTUnwrap(modes.begin(request, at: 9))
        modes.sentPending(modes.offer([.windows], at: 9))
        XCTAssertFalse(modes.approve(selected, windowID: 71, at: 10, sourceCurrent: { .live }))
        XCTAssertTrue(modes.approve(selected, windowID: 71, at: 9, sourceCurrent: { .live }))
        let old = modes.offer([.windows], at: 9)
        XCTAssertTrue(modes.admitsWindow(71, generation: selected.id, at: 9))
        XCTAssertFalse(modes.admitsWindow(72, generation: selected.id, at: 9))
        XCTAssertFalse(modes.admitsWindow(71, generation: selected.id, at: 10))
        modes.reset()
        XCTAssertEqual(modes.sourceStillLive(for: selected.id), .ended)
        XCTAssertFalse(modes.publishes(old))
        XCTAssertFalse(modes.admitsWindow(71, generation: selected.id, at: 9))
        let fresh = HostViewerModeSession(singleWindow: 1)
        let next = fresh.offer([.mirror, .windows], at: 9)
        XCTAssertNil(fresh.begin(request, at: 9))
        XCTAssertFalse(fresh.publishes(old))
        XCTAssertFalse(fresh.admitsWindow(71, generation: selected.id, at: 9))
        XCTAssertFalse(fresh.approve(selected, windowID: 71, at: 9, sourceCurrent: { .live }))
        let screen = try XCTUnwrap(fresh.begin(.init(generation: next.generation, mode: .mirror), at: 9))
        XCTAssertTrue(fresh.activate(screen))
        let ordinary = fresh.offer([.mirror, .windows], at: 9)
        XCTAssertNil(ordinary.singleWindow)
        XCTAssertTrue(fresh.admitsMirror(generation: screen.id, at: 9))
        let launch = "F0000000-0000-4000-8000-000000000007"
        var legacy = WindowList(macName: "Fixture Mac", windows: [], active: .desktop, launchID: launch)
        legacy.pointerTilt = 1
        legacy.scopedViewport = 1
        legacy.viewerModes = ordinary
        XCTAssertNil(HostViewerModeSession.singleWindowList(ordinary, macName: legacy.macName, launchID: launch, info: nil))
        let unchanged = try XCTUnwrap(Wire.decode(WindowList.self, from: Wire.encode(legacy)))
        XCTAssertEqual(unchanged.launchID, launch)
        XCTAssertEqual(unchanged.pointerTilt, 1)
        XCTAssertEqual(unchanged.scopedViewport, 1)
        XCTAssertNil(HostViewerModeSession().offer([.windows], at: 9).singleWindow)
    }

    func testMirrorWorkspaceCatalogAndSelectionRoundTrip() throws {
        let first = UUID().uuidString.lowercased(), second = UUID().uuidString.lowercased()
        let revision = UUID().uuidString.lowercased()
        let catalog = ViewerMirrorState.Workspaces(revision: revision, displays: [
            .init(display: first, current: "10", ids: ["10", "11"]),
            .init(display: second, current: "20", ids: ["20"]),
        ])
        let mirror = ViewerMirrorState(displays: [.init(id: first, name: "Fixture A"), .init(id: second, name: "Fixture B")],
                                       display: first, canControl: true, workspaces: catalog)
        XCTAssertTrue(catalog.valid)
        XCTAssertTrue(mirror.valid)
        XCTAssertEqual(Wire.decode(ViewerMirrorState.self, from: Wire.encode(mirror)), mirror)
        let gesture = TrackpadGesture(gesture: TrackpadGesture.selectWorkspace, space: "20",
                                      spaceRevision: revision, workspaceDisplay: second)
        XCTAssertEqual(Wire.decode(TrackpadGesture.self, from: Wire.encode(gesture)), gesture)
        let legacy = ViewerMirrorState(displays: mirror.displays, display: first, canControl: true)
        let decodedLegacy = try XCTUnwrap(Wire.decode(ViewerMirrorState.self, from: Wire.encode(legacy)))
        XCTAssertNil(decodedLegacy.workspaces)
    }

    func testMirrorWorkspaceCatalogRefusesUnboundOrAmbiguousTopology() {
        let display = UUID().uuidString.lowercased(), other = UUID().uuidString.lowercased()
        let revision = UUID().uuidString.lowercased()
        let duplicate = ViewerMirrorState.Workspaces(revision: revision, displays: [
            .init(display: display, current: "1", ids: ["1", "2"]),
            .init(display: other, current: "2", ids: ["2"]),
        ])
        XCTAssertFalse(duplicate.valid)
        let missingCurrent = ViewerMirrorState.Workspaces(revision: revision,
            displays: [.init(display: display, current: "3", ids: ["1", "2"])])
        XCTAssertFalse(missingCurrent.valid)
        let foreign = ViewerMirrorState.Workspaces(revision: revision,
            displays: [.init(display: other, current: "1", ids: ["1"])])
        XCTAssertFalse(ViewerMirrorState(displays: [.init(id: display, name: "Fixture")], display: display,
                                         canControl: true, workspaces: foreign).valid)
        XCTAssertFalse(ViewerMirrorState.Workspaces(revision: "stale", displays: foreign.displays).valid)
    }

    @MainActor
    func testMirrorWindowGeometryAcceptsOnlyAPIsRounding() {
        let live = CGRect(x: 10, y: 20, width: 700, height: 500)
        XCTAssertTrue(WindowSizer.mirrorFramesMatch(live, live))
        XCTAssertTrue(WindowSizer.mirrorFramesMatch(live, CGRect(x: 10.5, y: 19.5, width: 700.5, height: 499.5)))
    }

    @MainActor
    func testMirrorWindowGeometryRefusesMovedOrInvalidFrames() {
        let live = CGRect(x: 10, y: 20, width: 700, height: 500)
        XCTAssertFalse(WindowSizer.mirrorFramesMatch(live, live.offsetBy(dx: 2, dy: 0)))
        XCTAssertFalse(WindowSizer.mirrorFramesMatch(live, CGRect(x: 10, y: 20, width: 702, height: 500)))
        XCTAssertFalse(WindowSizer.mirrorFramesMatch(live, .null))
        XCTAssertFalse(WindowSizer.mirrorFramesMatch(live, .infinite))
        XCTAssertFalse(WindowSizer.mirrorFramesMatch(live, .zero))
        let sibling = live.offsetBy(dx: 1.5, dy: 0)
        let roundedSiblingAX = live.offsetBy(dx: 1, dy: 0)
        XCTAssertFalse(WindowSizer.mirrorFramesMatch(live, sibling))
        let reciprocalIDs: [UInt32] = [(UInt32(101), live), (UInt32(102), sibling)].compactMap { id, frame in
            WindowSizer.mirrorFramesMatch(roundedSiblingAX, frame) ? id : nil
        }
        XCTAssertEqual(HeadlessWindowPolicy.geometryWindowPick(selected: 101, onScreen: true,
                                                               allSpacesIDs: reciprocalIDs, axCount: 1), .ambiguous)
    }

    func testViewerModesDeliverOnlyToCurrentSocketAndRequireExplicitTerminalOpen() throws {
        let server = try StreamServer(advertise: false)
        let publication = ScopedPublication()
        server.scopedPublication = publication
        var negotiated: HostViewerModeSession?
        server.onClientHello = { _, _, modes in if let modes { negotiated = modes } }
        server.onViewerMode = { request, modes, _, lock, _, foreground, done in
            defer { done() }
            guard foreground(), let selection = modes.begin(request, at: lock.revision) else { return }
            if selection.mode != .mirror { modes.activate(selection) }
        }
        var pickerActions: [WindowPickerMessage.Action] = []
        server.onScopedPicker = { message, _, _, _, foreground in
            if foreground?() == true, let request = WindowPickerMessage.parse(message.payload) {
                pickerActions.append(request.action)
            }
        }
        var opens = 0
        server.onMacTerminalFrame = { frame, _, _, live, done in
            if live(), case .open = frame.command { opens += 1 }
            done()
        }
        try withPeer(reverseFiles: false, server: server, credit: false) { _, _, other in
            try withPeer(reverseFiles: false, server: server, viewerModeVersion: 1, credit: false) { _, host, viewer in
                try pong(viewer)
                let modes = try XCTUnwrap(negotiated), lock = server.lockGate.snapshot
                let offer = modes.offer([.mirror, .windows, .terminal], at: lock.revision)
                XCTAssertNil(offer.active)
                XCTAssertNil(publication.grant)
                let open = try XCTUnwrap(MacTerminal.Frame(id: UUID(), command: .open(columns: 80, rows: 24)).encoded())
                send(.terminalSession, open, on: viewer)
                let choose = Wire.encode(ViewerModeRequest(generation: offer.generation, mode: .mirror))
                send(.viewerMode, choose, on: other)
                try pong(other)
                XCTAssertNil(modes.selected)
                send(.viewerMode, choose, on: viewer)
                try pong(viewer)
                let mirror = try XCTUnwrap(modes.selected)
                XCTAssertEqual(mirror.mode, .mirror)
                XCTAssertNil(modes.activeMode)
                XCTAssertEqual(opens, 0)

                // The display identifier is the only CoreGraphics read. Every media byte below is a fixture.
                let display = CGMainDisplayID(), epoch = UUID(), id = ObjectIdentifier(host)
                publication.prepare(.init(generation: mirror.id, recipient: id, clipboard: false, microphone: false,
                                          mirrorDisplay: display))
                XCTAssertTrue(publication.bindCapture(epoch, generation: mirror.id))
                XCTAssertTrue(publication.activateCapture(epoch, generation: mirror.id))
                XCTAssertTrue(modes.activate(mirror))
                let beforeFocus = modes.offer([.mirror, .windows, .terminal], at: lock.revision)
                XCTAssertTrue(modes.mirrorFocusNote("That window is no longer available.", under: mirror))
                let afterFocus = modes.offer([.mirror, .windows, .terminal], at: lock.revision)
                XCTAssertEqual(afterFocus.note,
                               "That window is no longer available.")
                XCTAssertEqual(afterFocus.generation, beforeFocus.generation)
                XCTAssertEqual(modes.selected, mirror)
                XCTAssertFalse(modes.mirrorFocusNote("stale", under: .init(mode: .mirror, lockRevision: lock.revision)))
                XCTAssertTrue(modes.mirrorFocusNote(nil, under: mirror))
                server.resetForNewStream(scopedCaptureEpoch: epoch)
                let catalog = StreamMessage(kind: .windowList, timestamp: 0, isKeyframe: false, payload: Data([1]))
                server.sendScoped(catalog, to: host, generation: mirror.id, listLock: lock)
                XCTAssertEqual(try message(viewer).0, .windowList)
                let frame = StreamMessage(kind: .frame, timestamp: Date().timeIntervalSince1970, isKeyframe: true, payload: Data([2]))
                server.broadcast(frame, picture: .display, scopedGeneration: mirror.id, captureEpoch: epoch)
                server.broadcast(frame, picture: .mirror(display: display), scopedGeneration: mirror.id, captureEpoch: UUID())
                server.broadcast(frame, picture: .mirror(display: display), scopedGeneration: UUID(), captureEpoch: epoch)
                let sets = StreamMessage(kind: .parameterSets, timestamp: frame.timestamp, isKeyframe: true, payload: Data([3]))
                server.broadcast(sets, picture: .mirror(display: display), scopedGeneration: mirror.id, captureEpoch: epoch)
                server.broadcast(frame, picture: .mirror(display: display), scopedGeneration: mirror.id, captureEpoch: epoch)
                XCTAssertEqual(try message(viewer).0, .parameterSets)
                // The creditless home path repeats the format immediately before its first keyframe.
                XCTAssertEqual(try message(viewer).0, .parameterSets)
                let picture = try message(viewer)
                XCTAssertEqual(picture.0, .frame)
                XCTAssertEqual(picture.1, frame.payload)
                try pong(viewer)
                try pong(other)

                let galleryID = UUID(), gallery = galleryID.uuidString.lowercased()
                publication.setOffers([id: galleryID])
                let preview = StreamMessage(kind: .pickerPreview, timestamp: 0, isKeyframe: false, payload: Data([4]))
                func sendPreview() {
                    server.sendScoped(preview, to: host, generation: nil, offer: galleryID, listLock: lock, viewerForeground: { true })
                }
                sendPreview()
                XCTAssertEqual(try message(viewer).0, .pickerPreview)
                let choice = WindowPickerMessage(action: .choose, offer: gallery, id: UUID().uuidString.lowercased())
                for action in [WindowPickerMessage(action: .request, previews: true), .init(action: .request, offer: gallery, page: 1),
                               .init(action: .request, offer: gallery, query: "Fixture"), .init(action: .cancelPreviews), choice] {
                    send(.windowPicker, Wire.encode(action), on: viewer)
                }
                try pong(viewer)
                XCTAssertEqual(pickerActions, [.request, .request, .request, .cancelPreviews])
                XCTAssertEqual(modes.selected, mirror)
                let switchOffer = modes.offer([.mirror, .windows, .terminal], at: lock.revision)
                send(.viewerMode, Wire.encode(ViewerModeRequest(generation: switchOffer.generation, mode: .windows)), on: viewer)
                try pong(viewer)
                let windows = try XCTUnwrap(modes.selected)
                XCTAssertEqual(modes.activeMode, .windows)
                sendPreview()
                server.broadcast(frame, picture: .mirror(display: display), scopedGeneration: mirror.id, captureEpoch: epoch)
                try pong(viewer)
                XCTAssertTrue(publication.revoke(mirror.id))
                let windowChoice = WindowPickerMessage(action: .choose, offer: UUID().uuidString.lowercased(), id: UUID().uuidString.lowercased())
                send(.windowPicker, Wire.encode(windowChoice), on: viewer)
                try pong(viewer)
                XCTAssertEqual(pickerActions.last, .choose)
                send(.viewerMode, choose, on: viewer)
                try pong(viewer)
                XCTAssertEqual(modes.selected, windows)
                let fresh = modes.offer([.mirror, .windows, .terminal], at: lock.revision)
                send(.viewerMode, Wire.encode(ViewerModeRequest(generation: fresh.generation, mode: .terminal)), on: viewer)
                try pong(viewer)
                XCTAssertEqual(modes.activeMode, .terminal)
                XCTAssertEqual(opens, 0)
                send(.terminalSession, open, on: viewer)
                try pong(viewer)
                XCTAssertEqual(opens, 1)
            }
        }
    }

    func testMirrorDisplayReplacementWithholdsOnlyInterimCatalogs() throws {
        try checkDisplayReplacement(HostViewerModeSession(automaticMirrorControl: true))
        try checkDisplayReplacement(HostViewerModeSession(singleWindow: 1))
    }

    private func checkDisplayReplacement(_ session: HostViewerModeSession) throws {
        let a = UUID().uuidString.lowercased(), b = UUID().uuidString.lowercased()
        let displays = [ViewerMirrorState.Display(id: a, name: "A"), .init(id: b, name: "B")]
        func catalog(_ mirror: ViewerMirrorState? = nil) -> ViewerModeState {
            session.offer([.mirror, .windows], at: 1, mirror: mirror)
        }
        let offer = catalog()
        XCTAssertEqual(offer.singleWindow != nil, session.supportsSingleWindow)
        let first = try XCTUnwrap(session.begin(.init(generation: offer.generation, mode: .mirror,
                                                      control: false), at: 1))
        XCTAssertTrue(session.publishes(catalog()))
        XCTAssertTrue(session.activate(first))
        let running = catalog(.init(displays: displays, display: a, canControl: true,
                                    pictureScope: first.id.uuidString.lowercased()))
        XCTAssertTrue(session.publishes(running))
        let next = try XCTUnwrap(session.begin(.init(generation: running.generation, mode: .mirror,
                                                     display: b, control: false), at: 1))
        XCTAssertFalse(next.control)
        XCTAssertFalse(session.admitsMirror(generation: first.id, at: 1))
        XCTAssertFalse(session.publishes(running))
        let interim = catalog()
        XCTAssertFalse(session.publishes(interim))
        XCTAssertFalse(session.publishes(catalog()))
        XCTAssertTrue(session.activate(next))
        let replacement = catalog(.init(displays: displays, display: b, canControl: true,
                                        pictureScope: next.id.uuidString.lowercased()))
        XCTAssertTrue(session.publishes(replacement))
        XCTAssertFalse(session.publishes(interim))

        let back = try XCTUnwrap(session.begin(.init(generation: replacement.generation, mode: .mirror,
                                                     display: a, control: false), at: 1))
        XCTAssertFalse(session.publishes(catalog()))
        session.reset(note: "Display unavailable")
        XCTAssertFalse(session.activate(back))
        let failure = catalog()
        XCTAssertEqual(failure.note, "Display unavailable")
        XCTAssertNil(failure.singleWindow)
        XCTAssertTrue(session.publishes(failure))
    }

    func testViewerModesFenceStaleOffersCaptureAndPreviewsAcrossLockAndRevocation() throws {
        for (version, encrypted, paired, local) in [(0, true, true, true), (1, false, true, true),
                                                    (1, true, false, true), (1, true, true, false)] {
            XCTAssertFalse(HostViewerModeSession.negotiates(version: version, encrypted: encrypted, paired: paired, local: local))
        }
        let one = NSObject(), two = NSObject(), id = ObjectIdentifier(one), other = ObjectIdentifier(two)
        let modes = HostViewerModeSession(), peer = HostViewerModeSession(), gate = LockGate()
        let automatic = HostViewerModeSession(automaticMirrorControl: true)
        let publication = ScopedPublication(), epoch = UUID(), picker = UUID()
        let offer = modes.offer([.mirror, .windows], at: gate.snapshot.revision)
        let autoOffer = automatic.offer([.mirror, .windows], at: gate.snapshot.revision)
        XCTAssertFalse(automatic.begin(.init(generation: autoOffer.generation, mode: .mirror),
                                       at: gate.snapshot.revision)?.control == true,
                       "An automatic hello default never mints input")
        let viewOnlyOffer = automatic.offer([.mirror, .windows], at: gate.snapshot.revision)
        XCTAssertTrue(automatic.begin(.init(generation: viewOnlyOffer.generation, mode: .mirror, control: false),
                                      at: gate.snapshot.revision)?.control == false)
        _ = peer.offer([.mirror, .windows], at: gate.snapshot.revision)
        let request = ViewerModeRequest(generation: offer.generation, mode: .mirror)
        XCTAssertNil(peer.begin(request, at: gate.snapshot.revision))
        XCTAssertNil(modes.begin(.init(generation: offer.generation, mode: .terminal), at: gate.snapshot.revision))
        let selected = try XCTUnwrap(modes.begin(request, at: gate.snapshot.revision))
        let grant = ScopedPublication.Grant(generation: selected.id, recipient: id, clipboard: false, microphone: false, mirrorDisplay: 4)
        XCTAssertFalse(grant.permits(.input, from: id))
        XCTAssertFalse(grant.permits(.clipboard, from: id))
        XCTAssertFalse(grant.permits(.microphone, from: id))
        publication.prepare(grant)
        XCTAssertFalse(publication.activate(selected.id))
        XCTAssertTrue(publication.bindCapture(epoch, generation: selected.id))
        XCTAssertTrue(publication.activateCapture(epoch, generation: selected.id))
        XCTAssertTrue(modes.activate(selected))
        publication.setOffers([id: picker, other: picker])
        XCTAssertTrue(publication.allowsPickerPreview(picker, to: id, mirrorGeneration: selected.id))
        XCTAssertFalse(publication.allowsPickerPreview(picker, to: other, mirrorGeneration: selected.id))
        XCTAssertFalse(publication.allowsMirror(display: 5, generation: selected.id, epoch: epoch, to: id))
        XCTAssertFalse(publication.allowsMirror(display: 4, generation: selected.id, epoch: epoch, to: other))
        gate.set(.offConsole)
        XCTAssertTrue(LockPolicy.withheld(.frame, picture: .mirror(display: 4), reading: .offConsole, offConsoleView: true))
        XCTAssertTrue(LockPolicy.withheld(.parameterSets, picture: .mirror(display: 4), reading: .screenLocked))
        gate.set(.unlocked)
        XCTAssertFalse(modes.admitsMirror(generation: selected.id, at: gate.snapshot.revision))
        publication.revokeCurrent()
        modes.reset()
        XCTAssertFalse(publication.allowsPickerPreview(picker, to: id, mirrorGeneration: selected.id))
        XCTAssertFalse(publication.activateCapture(epoch, generation: selected.id))
        XCTAssertFalse(modes.activate(selected))
        XCTAssertNil(modes.begin(request, at: gate.snapshot.revision))
        XCTAssertNotEqual(modes.offer([.mirror, .windows], at: gate.snapshot.revision).generation, offer.generation)
    }

    func testMirrorControlRequiresTheCurrentDisplayGrantAndForegroundOwner() throws {
        let server = try StreamServer(advertise: false)
        let publication = ScopedPublication()
        server.scopedPublication = publication
        var negotiated: HostViewerModeSession?
        server.onClientHello = { _, _, modes in if let modes { negotiated = modes } }
        var received: [UUID] = []
        server.onMirrorMessage = { _, _, _, generation, foreground in
            if foreground?() == true { received.append(generation) }
        }
        try withPeer(reverseFiles: false, server: server, credit: false) { _, _, other in
            try withPeer(reverseFiles: false, server: server, viewerModeVersion: 1, mirrorControlConsent: true, credit: false) { _, host, viewer in
                try pong(viewer)
                let modes = try XCTUnwrap(negotiated)
                let lock = server.lockGate.snapshot
                let screen = UUID().uuidString.lowercased()
                let availability = ViewerMirrorState(displays: [.init(id: screen, name: "Test display")], display: screen, canControl: true)
                let offer = modes.offer([.mirror], at: lock.revision, mirror: availability)
                XCTAssertNil(modes.begin(.init(generation: offer.generation, mode: .mirror,
                                              display: UUID().uuidString.lowercased(), control: true), at: lock.revision))
                let selection = try XCTUnwrap(modes.begin(.init(generation: offer.generation, mode: .mirror,
                                                               display: screen, control: false), at: lock.revision))
                XCTAssertFalse(selection.control, "A selection never grants input: only the Mac's consent does")
                XCTAssertEqual(selection.display, screen)
                let epoch = UUID()
                let owner = ObjectIdentifier(host)
                let grant = ScopedPublication.Grant(generation: selection.id, recipient: owner, clipboard: false,
                                                    microphone: false, mirrorDisplay: CGMainDisplayID())
                publication.prepare(grant)
                XCTAssertTrue(publication.bindCapture(epoch, generation: selection.id))
                XCTAssertTrue(publication.activateCapture(epoch, generation: selection.id))
                XCTAssertTrue(modes.activate(selection))
                XCTAssertTrue(publication.setMirrorInput(true, generation: selection.id, epoch: epoch))
                let scope = try XCTUnwrap(publication.mirrorInputScope(for: owner, generation: selection.id))
                let published = modes.offer([.mirror], at: lock.revision,
                    mirror: .init(displays: availability.displays, display: screen, canControl: true, controlScope: scope))
                let paused = modes.offer([.mirror], at: lock.revision,
                    mirror: .init(displays: availability.displays, display: screen, canControl: true, controlScope: scope,
                                  inputPaused: true))
                XCTAssertNotEqual(paused.generation, published.generation,
                                  "A pause invalidates the offer before its input hold")
                XCTAssertFalse(modes.publishes(published), "A pending older list must not clear a newer input hold")
                let raw = Wire.encode(InputEvent.pointer(.move, x: 0.3, y: 0.4))
                let input = ScopedWindowSwitch.encode(raw, scope: scope)
                send(.input, input, on: viewer)
                try pong(viewer)
                XCTAssertTrue(received.isEmpty, "Input waits until the display list reaches the viewer")
                let list = StreamMessage(kind: .windowList, timestamp: 0, isKeyframe: false, payload: Data([1]))
                server.sendScoped(list, to: host, generation: selection.id, listLock: lock)
                XCTAssertEqual(try message(viewer).0, .windowList)
                let focusHint = ScopedFieldFocus(scope: scope, seq: 1, state: .text)
                server.sendScoped(.init(kind: .scopedFieldFocus, timestamp: 0, isKeyframe: false,
                                        payload: Wire.encode(focusHint)), to: host, generation: selection.id)
                let focused = try message(viewer)
                XCTAssertEqual(focused.0, .scopedFieldFocus)
                XCTAssertEqual(ScopedFieldFocus.decode(focused.1), focusHint)
                send(.input, input, on: other)
                try pong(other)
                send(.input, ScopedWindowSwitch.encode(raw, scope: offer.generation), on: viewer)
                send(.input, input, on: viewer)
                try pong(viewer)
                XCTAssertEqual(received, [selection.id])

                let stop = ViewerModeRequest(generation: paused.generation, mode: .mirror, display: screen, control: false)
                XCTAssertTrue(modes.regrantMirrorControl(stop, at: lock.revision))
                XCTAssertFalse(modes.regrantMirrorControl(stop, at: lock.revision))
                XCTAssertTrue(publication.setMirrorInput(false, generation: selection.id, epoch: epoch))
                // The Mac can ask now: its offered consent is the state the marked ask answers.
                let offered = ViewerMirrorState(displays: availability.displays, display: screen, canControl: true,
                                                controlConsent: .init(phase: .offered))
                let viewOnly = modes.offer([.mirror], at: lock.revision, mirror: offered)
                let start = ViewerModeRequest(generation: viewOnly.generation, mode: .mirror, display: screen, control: true)
                XCTAssertFalse(modes.regrantMirrorControl(start, at: lock.revision),
                               "A legacy true without the Mac's consent is declined")
                let ask = ViewerModeRequest(generation: viewOnly.generation, mode: .mirror, display: screen,
                                            control: false, mirrorControlConsent: MirrorControl.generation)
                XCTAssertNotNil(modes.beginMirrorControl(ask, at: lock.revision))
                XCTAssertNil(modes.beginMirrorControl(ask, at: lock.revision), "One ask per offer")
                let pendingMirror = ViewerMirrorState(displays: availability.displays, display: screen, canControl: true,
                                                      controlConsent: .init(phase: .pending, request: ask.generation))
                modes.sentMirrorControlPending(modes.offer([.mirror], at: lock.revision, mirror: pendingMirror))
                XCTAssertTrue(modes.awaitingMirrorControlConsent(request: ask.generation))
                let grantedGeneration = try XCTUnwrap(modes.approveMirrorControl(ask.generation, at: lock.revision))
                XCTAssertTrue(modes.mirrorControlGranted)
                let reassert = ViewerModeRequest(generation: grantedGeneration, mode: .mirror, display: screen, control: true)
                XCTAssertFalse(modes.regrantMirrorControl(reassert, at: lock.revision),
                               "A direct true never decides control")
                XCTAssertTrue(modes.mirrorControlGranted, "A refused true leaves the live grant alone")
                XCTAssertEqual(modes.offerGeneration, grantedGeneration, "A refused true does not rotate the offer")
                XCTAssertFalse(publication.setMirrorInput(true, generation: selection.id, epoch: UUID()))
                XCTAssertTrue(publication.setMirrorInput(true, generation: selection.id, epoch: epoch))
                let nextScope = try XCTUnwrap(publication.mirrorInputScope(for: owner, generation: selection.id))
                XCTAssertNotEqual(nextScope, scope)
                let nextHint = ScopedFieldFocus(scope: nextScope, seq: 2, state: .text)
                server.sendScoped(.init(kind: .scopedFieldFocus, timestamp: 0, isKeyframe: false,
                                        payload: Wire.encode(focusHint)), to: host, generation: selection.id)
                server.sendScoped(.init(kind: .scopedFieldFocus, timestamp: 0, isKeyframe: false,
                                        payload: Wire.encode(nextHint)), to: host, generation: selection.id)
                let refreshed = try message(viewer)
                XCTAssertEqual(refreshed.0, .scopedFieldFocus)
                XCTAssertEqual(ScopedFieldFocus.decode(refreshed.1), nextHint,
                               "A queued hint from the retired Control scope must be dropped")
                XCTAssertEqual(modes.selected, selection)
                XCTAssertEqual(publication.grant, grant)
                XCTAssertTrue(publication.allowsMirror(display: CGMainDisplayID(), generation: selection.id, epoch: epoch, to: owner))
                let nextInput = ScopedWindowSwitch.encode(raw, scope: nextScope)
                send(.input, input, on: viewer)
                try pong(viewer)
                XCTAssertEqual(received, [selection.id])
                send(.input, nextInput, on: viewer)
                try pong(viewer)
                XCTAssertEqual(received, [selection.id, selection.id])

                send(.goodbye, Wire.encode(Goodbye(reason: "background")), on: viewer)
                send(.input, nextInput, on: viewer)
                try pong(viewer)
                XCTAssertEqual(received, [selection.id, selection.id])
                XCTAssertNil(publication.mirrorInputScope(for: owner, generation: selection.id))
            }
        }
    }

    private func pong(_ connection: NWConnection) throws {
        let marker = Data([0x42])
        send(.ping, marker, on: connection)
        let reply = try message(connection)
        XCTAssertEqual(reply.0, .pong)
        XCTAssertEqual(reply.1, marker)
    }
}
