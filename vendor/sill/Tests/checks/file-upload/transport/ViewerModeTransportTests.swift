import CoreGraphics
import Foundation
import Network
import StreamProtocol
import XCTest
@testable import SillHostCore

extension FileUploadTransportTests {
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
        server.onViewerMode = { request, modes, _, lock, foreground, done in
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
        XCTAssertTrue(automatic.begin(.init(generation: autoOffer.generation, mode: .mirror),
                                      at: gate.snapshot.revision)?.control == true)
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
            try withPeer(reverseFiles: false, server: server, viewerModeVersion: 1, credit: false) { _, host, viewer in
                try pong(viewer)
                let modes = try XCTUnwrap(negotiated)
                let lock = server.lockGate.snapshot
                let screen = UUID().uuidString.lowercased()
                let availability = ViewerMirrorState(displays: [.init(id: screen, name: "Test display")], display: screen, canControl: true)
                let offer = modes.offer([.mirror], at: lock.revision, mirror: availability)
                XCTAssertNil(modes.begin(.init(generation: offer.generation, mode: .mirror,
                                              display: UUID().uuidString.lowercased(), control: true), at: lock.revision))
                let selection = try XCTUnwrap(modes.begin(.init(generation: offer.generation, mode: .mirror,
                                                               display: screen, control: true), at: lock.revision))
                XCTAssertTrue(selection.control)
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
                XCTAssertEqual(paused.generation, published.generation)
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
                let viewOnly = modes.offer([.mirror], at: lock.revision, mirror: availability)
                let start = ViewerModeRequest(generation: viewOnly.generation, mode: .mirror, display: screen, control: true)
                XCTAssertTrue(modes.regrantMirrorControl(start, at: lock.revision))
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
