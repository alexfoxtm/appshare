import CoreGraphics
import CryptoKit
import Foundation
import Network
import os

func require(_ ok: @autoclosure () -> Bool, _ why: String) {
    if !ok() { fatalError(why) }
}
func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

enum UIAccessibility {
    enum Notification { case announcement }
    static let isVoiceOverRunning = true
    static func post(notification: Notification, argument: Any?) {}
}

final class StreamClient {
    let hostName = "Fixture Mac"
    lazy var fileSender = AppleFileSender(self)
    var fileSceneInBackground = true
    var fileSceneLifetime = UUID()
    weak var fileViewerScene: UIWindowScene?
    var fileSceneObservers: [NSObjectProtocol] = []
    weak var backgroundUploadSocket: NWConnection?
    var connection: NWConnection? {
        didSet {
            guard connection !== oldValue else { return }
            fileWireOwner = connection.map(ObjectIdentifier.init)
            uploadWireOwner = fileWireOwner
            uploadWireGrant = nil
            uploadWireRevision &+= 1
            fileWireRevision &+= 1
            fileWireEnded = nil
        }
    }
    var owningViewerScene: UIWindowScene? { fileViewerScene }
    let recordedViewerSceneActive = false, appInBackground = false
    let freshPictureWait: Bool? = nil, goodbye: Bool? = nil
    let lockWhy: Bool? = nil, lockShade: Bool? = nil, macSignIn: Bool? = nil
    let currentMacTerminalPairing: MacTerminalSessionStore.Pairing? = .init(macID: "fixture",
        fingerprint: Data(repeating: 7, count: 32).base64EncodedString(), pairedAt: Date())
    var sessionHost: String? = "one"
    let fileWireLock = NSLock()
    var fileWireOwner: ObjectIdentifier?
    var fileWireEnded: ObjectIdentifier?
    var fileWireRevision: UInt64 = 0
    var uploadWireOwner: ObjectIdentifier?
    var uploadWireRevision: UInt64 = 0
    var uploadWireGrant: UUID?
    var pairedMacIsCurrent = true
    var hostFileReceiveOffered = true
    let link = SceneLink()
    var sent: [UploadWire.Frame] { link.sent }
    let queue = DispatchQueue(label: "fixture.input")
    var copied: String? { UIPasteboard.general.text }
    var relayed: [Data] { link.relayed }
    var clipboardReceipt: ClipboardReceipt?
    var clipboardPasteWork: DispatchWorkItem?
    var clipboardReceiptExpiry: DispatchWorkItem?
    var clipboardHandled: Int?
    var clipboardSent: ClipboardPolicy.Sent?
    var hostClipboard: Int? = 1
    var hostScopedWindow = false
    let connected = true
    static let clipboardOn = true, pasteRightAwayOn = true
    static let pasteDelay = 0.01
    var chordsSubmitted = 0
    func lookAtClipboard(why: String) {}
    func showClipboardNote(_ text: String, spoken: String, warning: Bool) {}
    func hideClipboardChip() {}
    func pastesNow(late: Bool) -> Bool { !late }
    func receiptNoted(pasted: Bool) {}
    func sendFromKeyRow(_ event: InputEvent) { chordsSubmitted += 1; queue.async {} }
}

@MainActor
final class StreamServer {
    let queue = DispatchQueue(label: "fixture.host")
    let lockGate: LockGate
    var replies = [UploadWire.Frame]()
    let uploadGrants = OSAllocatedUnfairLock(initialState: Optional([ObjectIdentifier: UploadGrant]()))
    var onUpload: ((UploadWire.Frame, NWConnection, UUID, LockGate.Snapshot, UploadForeground, @escaping () -> Void) -> Void)?
    var lists: [ObjectIdentifier] = []
    var lastList: StreamMessage?
    init(gate: LockGate) { lockGate = gate }
    func uploadGrant(_ id: ObjectIdentifier) -> UUID? { uploadGrant(for: id, at: lockGate.snapshot)?.id }
    func sendList(view: StreamMessage, plain: StreamMessage, to connection: NWConnection) { send(plain, to: connection) }
    func sendFilesStatus(to connection: NWConnection, at lock: LockGate.Snapshot, grant: UUID?) {
        send(StreamMessage(kind: .windowList, timestamp: 0, isKeyframe: false,
                           payload: Wire.encode(UploadWire.Status(locked: lock.reading.locked, grant: grant))), to: connection)
    }
    func sendUploadList(_ message: StreamMessage, to connection: NWConnection, grant: UUID, at lock: LockGate.Snapshot) {
        _ = whileUploadAuthorized(grant, for: ObjectIdentifier(connection), at: lock) { send(message, to: connection) }
    }
    func send(_ plain: StreamMessage, to connection: NWConnection) {
        lists.append(ObjectIdentifier(connection))
        lastList = plain
    }
    func replyUpload(_ frame: UploadWire.Frame, to: NWConnection, grant: UUID, lock: LockGate.Snapshot, foreground: UploadForeground, remaining: UInt64 = 0) {
        if foreground.current { replies.append(frame) }
    }
}

@MainActor
func until(_ stage: String, _ condition: () -> Bool) async throws {
    let start = ProcessInfo.processInfo.systemUptime
    while !condition() {
        if ProcessInfo.processInfo.systemUptime - start > 6 { throw NSError(domain: "Fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Timed out waiting for " + stage]) }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
}

@MainActor
func checkQueuedFolder(_ root: URL, socket: NWConnection, gate: LockGate, foreground: UploadForeground) async throws {
    let original = root.appendingPathComponent("before"), selected = root.appendingPathComponent("after")
    let fm = FileManager.default
    for folder in [original, selected] { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
    let server = StreamServer(gate: gate), settings = FolderFixture()
    let routing = ConsentFixture(server: server, fileReceiver: HostFileReceiver(server: server, gate: gate))
    let id = ObjectIdentifier(socket)
    routing.remote = settings
    routing.connections = [id: socket]
    routing.fileSendHellos = routing.connections.mapValues { ($0, false) }
    routing.scopedWindowMode = false
    routing.connectFiles()
    require(settings.setFileFolder(original.path) == nil, "original destination")
    let legacyList = server.lastList.flatMap { Wire.decode(WindowList.self, from: $0.payload) }
    require(legacyList?.hostFileReceive == UploadWire.generation && legacyList?.uploadGrant == nil,
            "legacy viewer did not get an unbound upload advertisement")
    guard let grant = server.uploadGrant(id), let route = server.onUpload else { fatalError("no Files grant") }
    let bytes = Data([42])
    let offer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "queued.txt", size: 1, sha256: digest(bytes))
    var answered = false
    // Queue the production main-actor delivery, then change the folder before yielding the actor.
    route(.offer(offer), socket, grant, gate.snapshot, foreground) { answered = true }
    require(settings.setFileFolder(selected.path) == nil, "idle folder change was refused")
    try await until("queued offer delivery") { answered }
    guard case .accept(let accept) = server.replies.last, accept.id == offer.id, server.uploadGrant(id) == grant
    else { fatalError("queued offer lost its grant or reply across the valid idle folder change") }
    require(settings.setFileFolder(original.path) != nil, "active receive allowed a folder change")
    await withCheckedContinuation { done in
        route(.chunk(.init(id: offer.id, offset: 0, data: bytes)), socket, grant, gate.snapshot, foreground) { done.resume() }
    }
    guard case .complete(let receipt) = server.replies.last, receipt.id == offer.id,
          receipt.savedFolder == selected.path, receipt.savedName == offer.name,
          try Data(contentsOf: selected.appendingPathComponent(offer.name)) == bytes,
          !fm.fileExists(atPath: original.appendingPathComponent(offer.name).path) else { fatalError("wrong queued offer destination") }
    print("PASS queued offer retained its paired grant, received accept, and verified the saved file in the newly selected folder")
}

@MainActor
func checkDisconnectedHandoff(_ root: URL, socket: NWConnection) throws {
    let viewer = StreamClient(), scene = UIWindowScene(), successor = UIWindowScene()
    viewer.connection = socket
    viewer.attachFileScene(scene)
    scene.activationState = .background
    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: scene)
    let fm = FileManager.default
    func stage(_ name: String) throws -> SharedInboxServer.ReceivedFile {
        let directory = root.appendingPathComponent(name)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        let url = directory.appendingPathComponent("share.txt")
        try Data([42]).write(to: url)
        return .init(url: url, name: "share.txt", type: "public.text")
    }
    let first = try stage("old-batch"), next = try stage("next-batch")
    let sender = viewer.fileSender
    require(sender.take([first], immediately: true) && sender.needsConfirmation, "background handoff did not queue")
    viewer.attachFileScene(nil)
    require(sender.needsConfirmation && fm.fileExists(atPath: first.url.path), "temporary detach lost staged handoff")
    scene.activationState = .unattached
    NotificationCenter.default.post(name: UIScene.didDisconnectNotification, object: scene)
    viewer.attachFileScene(scene)
    require(!sender.busy && sender.status == nil && !fm.fileExists(atPath: first.url.deletingLastPathComponent().path),
            "disconnect of background scene retained confirmation or staged files")
    require(!sender.take([next], immediately: false), "disconnected viewer accepted a handoff")
    viewer.attachFileScene(successor)
    require(sender.take([next], immediately: false) && sender.needsConfirmation, "replacement rejected handoff")
    NotificationCenter.default.post(name: UIScene.didDisconnectNotification, object: scene)
    require(sender.needsConfirmation && fm.fileExists(atPath: next.url.path) && viewer.link.events.map(\.1) == ["background", "foreground"],
            "late disconnect affected the replacement")
    sender.clear()
    print("PASS already-backgrounded scene disconnect removed its staged batch, rejected handoffs until attachment and preserved the successor")
}

@MainActor
func run() async throws {
    // HostFileStore accepts a folder only when its path is the kernel path. URL
    // resolution leaves /var in place; realpath matches that path.
    guard let resolved = realpath(CommandLine.arguments[1], nil) else { fatalError("fixture root") }
    defer { free(resolved) }
    let root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    let dest = root.appendingPathComponent("chosen")
    let fm = FileManager.default
    try fm.createDirectory(at: dest, withIntermediateDirectories: false)
    let content = Data(repeating: 0x29, count: FileTransfer.chunkSize + 7)
    let name = "a b'\u{301}^=.png"
    let offer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: name, size: UInt64(content.count), sha256: digest(content))
    let legacy = try JSONDecoder().decode(PairedDevice.self, from: Data(#"{"fingerprint":"test","name":"Fixture","pairedAt":1,"method":"code"}"#.utf8))
    require(legacy.allowFileReceive != true, "legacy pairing implicitly granted uploads")
    let store = MemoryIdentityStore()
    var enabled = legacy
    enabled.allowFileReceive = true
    let replacement = try PairedDevice.savingReplacement(legacy, in: [enabled], store: store)
    require(replacement.first?.allowFileReceive != true, "replacement inherited file consent")
    let large = FileTransfer.Offer(id: offer.id, name: name, size: FileTransfer.maxFileSize + 1, sha256: offer.sha256)
    require(!large.isValid && UploadWire.Frame.offer(large).encoded() != nil, "upload size must not widen old downloads")
    let oversized = FileTransfer.Offer(id: offer.id, name: name, size: UploadWire.maxFileSize + 1, sha256: offer.sha256)
    require(UploadWire.Frame.offer(oversized).encoded() == nil, "upload size bound")
    let old = Data([7])
    try old.write(to: dest.appendingPathComponent(name))
    let local = root.appendingPathComponent("source.png")
    try content.write(to: local)
    var endpoint: SharedInbox.EndpointInfo?
    let inbox = SharedInboxServer(outboxRoot: root.appendingPathComponent("outbox")) { value in DispatchQueue.main.async { endpoint = value } }
    let object = NSObject()
    var handoffs = [[SharedInboxServer.ReceivedFile]]()
    inbox.registerTarget(.init(object: object, isSceneVisible: { true }, takesImmediately: { true }, lastUsedUptime: { 1 },
                              deliver: { files, immediate in require(immediate, "one visible recipient"); handoffs.append(files); return true }))
    inbox.ensureListening()
    try await until("handoff endpoint") { endpoint != nil }
    let batch = UUID().uuidString
    func handoff(_ endpoint: SharedInbox.EndpointInfo) async -> SharedInboxClient.SendOutcome {
        await withCheckedContinuation { continuation in
            _ = SharedInboxClient.sendBatch([.init(url: local, name: name, size: offer.size, type: "public.png")], batchID: batch,
                                            to: endpoint, queue: DispatchQueue(label: "fixture.share")) { continuation.resume(returning: $0) }
        }
    }
    var wrong = endpoint!
    wrong.secretHex = SharedInbox.randomSecretHex()
    let refused = await handoff(wrong)
    require(refused != .received && handoffs.isEmpty, "incorrect handoff proof must not deliver")
    let accepted = await handoff(endpoint!)
    require(accepted == .received && handoffs.count == 1, "handoff did not reach one current viewer")
    let bytes = try Data(contentsOf: handoffs[0][0].url)
    require(bytes == content, "handoff changed bytes")
    let replay = await handoff(endpoint!)
    require(replay == .received && handoffs.count == 1, "duplicate batch duplicated a file")

    // Two real loopback sockets give the production receiver distinct connection identities.
    let port = NWEndpoint.Port(rawValue: endpoint!.port)!
    let queue = DispatchQueue(label: "fixture.sockets")
    let a = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
    let b = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
    let c = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
    a.stateUpdateHandler = { _ in }
    b.stateUpdateHandler = { _ in }
    c.stateUpdateHandler = { _ in }
    a.start(queue: queue); b.start(queue: queue); c.start(queue: queue)
    defer { a.cancel(); b.cancel(); c.cancel() }
    do { try await until("three live fixture connections") { a.state == .ready && b.state == .ready && c.state == .ready } }
    catch { print("Fixture socket states: \(a.state), \(b.state), \(c.state)"); throw error }
    let gate = LockGate(), wire = StreamServer(gate: gate)
    let receiver = HostFileReceiver(server: wire, gate: gate)
    do {
        let fixture = ConsentFixture(server: wire, fileReceiver: receiver)
        let key = Data([7]), id = ObjectIdentifier(b), terminal = ObjectIdentifier(c), owner = ObjectIdentifier(a)
        fixture.routes[id] = .init(fingerprint: key)
        fixture.connections[id] = b
        fixture.injector.owner = owner
        fixture.finishDepartedInput((a, (b, key, gate.snapshot)))
        require(fixture.injector.owner == nil, "pre-Hello successor inherited a held drag")
        // A single-window viewer is an input link again: the Hello notes it, as onClientHello does.
        fixture.noteInputHello(id, modes: HostViewerModeSession(singleWindow: 1))
        fixture.injector.owner = owner
        fixture.finishDepartedInput((a, (b, key, gate.snapshot)))
        require(fixture.injector.owner == id, "single-window viewer lost a held drag")
        // The dedicated Terminal link carries no pointer input: beside the viewer it must not make
        // the successor ambiguous.
        fixture.routes[terminal] = .init(fingerprint: key)
        fixture.connections[terminal] = c
        fixture.noteInputHello(terminal, modes: HostViewerModeSession(terminalConsent: ViewerTerminalConsent.version))
        fixture.injector.owner = owner
        fixture.finishDepartedInput((a, (b, key, gate.snapshot)))
        require(fixture.injector.owner == id, "a Terminal link made the successor ambiguous")
        // A files link never reaches onClientHello; beside the viewer the handoff is still the viewer's.
        fixture.fileLinks[terminal] = (c, .init(fingerprint: key), 1)
        fixture.fileSendHellos[terminal] = (c, true)
        fixture.injector.owner = owner
        fixture.finishDepartedInput((a, (b, key, gate.snapshot)))
        require(fixture.injector.owner == id, "a files link took or blocked the held drag")
        fixture.fileLinks[terminal] = nil
        fixture.fileSendHellos[terminal] = nil
        // A files link alone, with no viewer Hello, inherits no held drag.
        fixture.connections.removeAll()
        fixture.routes.removeAll()
        fixture.inputHellos.removeAll()
        fixture.fileLinks[id] = (b, .init(fingerprint: key), 1)
        fixture.fileSendHellos[id] = (b, true)
        fixture.injector.owner = owner
        fixture.finishDepartedInput((a, (b, key, gate.snapshot)))
        require(fixture.injector.owner == nil, "files successor inherited a held drag")
        fixture.refreshFilesConsent(for: key)
        require(fixture.pickers.isEmpty && wire.lastList.flatMap { Wire.decode(UploadWire.Status.self, from: $0.payload) }
            == .init(locked: false, grant: nil), "disabled upload published a picker or lost status")
        wire.lists.removeAll()
        print("PASS surviving drag released for pre-Hello and Files, transferred to a single-window viewer over a Terminal link; disabled Files status only")
    }
    let grant = UUID()
    // Give both sockets the same synthetic token so the receiver must compare socket identity.
    let authority = StreamServer.UploadGrant(id: grant, issuance: nil)
    wire.uploadGrants.withLock { $0 = [ObjectIdentifier(a): authority, ObjectIdentifier(b): authority] }
    let foreground = OSAllocatedUnfairLock(initialState: Optional(UUID()))
    var consent = true
    func send(_ frame: UploadWire.Frame, from c: NWConnection) async {
        guard let encoded = frame.encoded(), let decoded = UploadWire.Frame.parse(encoded, fromDevice: true) else { fatalError("bad fixture wire") }
        let token = wire.issueUploadGrant(for: ObjectIdentifier(c), at: gate.snapshot, bindsGrant: false)?.grant.id ?? grant
        await withCheckedContinuation { done in
            receiver.receive(decoded, connection: c, grant: token, folder: dest.path, lock: gate.snapshot, foreground: UploadForeground(foreground)!,
                             authorized: { consent }, done: { done.resume() })
        }
    }
    await send(.offer(offer), from: a)
    guard case .accept = wire.replies.last else { fatalError("offer was not accepted") }
    await send(.cancel(.init(id: offer.id, reason: "cancelled")), from: b)
    let first = UploadWire.Frame.chunk(.init(id: offer.id, offset: 0, data: Data(bytes.prefix(FileTransfer.chunkSize))))
    await send(first, from: b)
    await send(first, from: a)
    guard case .ack(let ack) = wire.replies.last, ack.received == FileTransfer.chunkSize else { fatalError("owner lost its transfer") }
    await send(.chunk(.init(id: offer.id, offset: ack.received, data: Data(bytes.dropFirst(FileTransfer.chunkSize)))), from: a)
    guard case .complete(let receipt) = wire.replies.last, let path = receipt.path else { fatalError("no verified receipt") }
    let placed = try Data(contentsOf: URL(fileURLWithPath: path))
    let previous = try Data(contentsOf: dest.appendingPathComponent(name))
    require(placed == content && previous == old && path != dest.appendingPathComponent(name).path, "exclusive save")
    require(getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) > 0, "missing quarantine")
    require(UploadPaths.shellFormatPaths(["/x^", "/y=z", "/a'\u{301}"]) == "'/x^' '/y=z' '/a'\\''\u{301}'", "scalar quoting")
    require(UploadWire.Frame.parse(first.encoded()!, fromDevice: false) == nil, "wrong direction")
    require(!UploadWire.validName("../name") && !UploadWire.validName(".hidden") && !UploadWire.validName("a:b"), "filename policy")
    let long = String(repeating: "a", count: 250) + ".png"
    let collision = UploadNames.unique(long) { $0 == long }
    require(collision?.hasSuffix(" (2).png") == true && collision!.utf8.count <= 255, "255-byte collision")
    let link = root.appendingPathComponent("link")
    try fm.createSymbolicLink(at: link, withDestinationURL: dest)
    require(!HostFileStore.validate(link.path) && !HostFileStore.validate("/Applications"), "destination validation")
    let saveWords = FileTransfer.CancelReason.pathFailureSentence("cantSave")
    let roomWords = FileTransfer.CancelReason.pathFailureSentence("noRoom")
    require(saveWords != nil && roomWords != nil && FileTransfer.CancelReason.pathFailureSentence("hashMismatch") == nil,
            "only folder failures gain a sentence")
    await withCheckedContinuation { done in
        receiver.receive(.offer(offer), connection: a, grant: grant, folder: "/Applications", lock: gate.snapshot,
                         foreground: UploadForeground(foreground)!, authorized: { true }, done: { done.resume() })
    }
    guard case .cancel(let blocked) = wire.replies.last, blocked.reason == "cantSave",
          case .failed(_, let told) = receiver.status, told == saveWords else {
        fatalError("a refused folder stayed a token")
    }
    if case .failed(let token, _) = receiver.status { receiver.dismiss(token) }
    require(receiver.status == .idle, "dismissed folder failure")
    let invalid = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "wrong", size: 1, sha256: digest(Data([2])))
    await send(.offer(invalid), from: a)
    await send(.chunk(.init(id: invalid.id, offset: 0, data: Data([1]))), from: a)
    guard case .cancel(let cancel) = wire.replies.last, cancel.reason == "hashMismatch" else { fatalError("digest mismatch") }
    await send(.offer(invalid), from: a)
    consent = false
    await send(.chunk(.init(id: invalid.id, offset: 0, data: Data([2]))), from: a)
    require(!fm.fileExists(atPath: dest.appendingPathComponent("wrong").path), "commit after consent ended")
    receiver.interrupt()
    consent = true
    await send(.offer(invalid), from: a)
    // End the original lifetime after the receiver's dispatch check but before placement.
    // A newly foregrounded viewer on the very same socket must not authorize that rename.
    var authorizationChecks = 0
    await withCheckedContinuation { done in
        receiver.interrupt()
        receiver.receive(.offer(invalid), connection: a, grant: grant, folder: dest.path, lock: gate.snapshot,
                         foreground: UploadForeground(foreground)!, authorized: {
            authorizationChecks += 1
            if authorizationChecks == 2 { foreground.withLock { $0 = UUID() } }
            return true
        }, done: { done.resume() })
    }
    await send(.chunk(.init(id: invalid.id, offset: 0, data: Data([2]))), from: a)
    require(authorizationChecks == 2 && receiver.status == .idle, "old foreground authorized final placement")
    require(!fm.fileExists(atPath: dest.appendingPathComponent("wrong").path), "placed in a different foreground")
    print("PASS original foreground invalidated between verification and exclusive rename")
    let routing = ConsentFixture(server: wire, fileReceiver: receiver)
    let aID = ObjectIdentifier(a), bID = ObjectIdentifier(b)
    routing.connections = [aID: a, bID: b]
    routing.fileSendHellos = routing.connections.mapValues { ($0, false) }
    let aKey = Data([1]), bKey = Data([2])
    routing.routes = [aID: .init(fingerprint: aKey), bID: .init(fingerprint: bKey)]
    await send(.offer(invalid), from: a)
    routing.refreshFilesConsent(for: bKey)
    require(routing.pickers == [bID] && wire.uploadGrant(aID) == grant, "wrong consent recipient")
    guard case .receiving = receiver.status else { fatalError("unrelated grant change cancelled owner") }
    routing.refreshFilesConsent(for: aKey)
    require(routing.pickers == [bID, aID] && receiver.status == .idle && receiver.idleAssertion == nil,
            "re-pair left owner, idle assertion or picker live")
    let leftovers = try fm.contentsOfDirectory(atPath: dest.appendingPathComponent(HostFileStore.staging).path)
    require(leftovers.isEmpty, "re-pair retained a partial file")
    await send(.offer(invalid), from: b)
    guard case .receiving = receiver.status else { fatalError("second viewer could not acquire released slot") }
    routing.scopedWindowMode = false
    routing.refreshFilesConsent(for: nil)
    require(Set(wire.lists) == [aID, bID] && receiver.status == .idle, "whole-Mac folder change missed viewer")
    print("PASS per-fingerprint picker publication, old-pair cancellation, slot reuse and whole-Mac publication")
    await send(.offer(invalid), from: a)
    gate.set(.screenLocked)
    await send(.chunk(.init(id: invalid.id, offset: 0, data: Data([2]))), from: a)
    receiver.interrupt()
    let parts = try fm.contentsOfDirectory(atPath: dest.appendingPathComponent(HostFileStore.staging).path)
    require(parts.isEmpty, "partial file survived cancellation")
    require(!fm.fileExists(atPath: dest.appendingPathComponent("wrong").path), "commit after lock")
    gate.set(.unlocked)
    try await checkQueuedFolder(root, socket: a, gate: gate, foreground: UploadForeground(foreground)!)
    try checkDisconnectedHandoff(root, socket: a)
    let viewer = StreamClient()
    let scene = UIWindowScene()
    viewer.connection = a
    viewer.attachFileScene(scene)
    let sender = viewer.fileSender
    require(sender.take(handoffs[0], immediately: false), "viewer rejected handoff")
    require(sender.needsConfirmation && viewer.sent.isEmpty, "ambiguous handoff started before confirmation")
    sender.confirm()
    try await until("Apple upload offer") { !viewer.sent.isEmpty }
    guard case .offer(let outgoing) = viewer.sent.last, outgoing.sha256 == offer.sha256 else { fatalError("Apple sender omitted digest") }
    await send(.offer(outgoing), from: a)
    sender.receive(wire.replies.last!, on: a)
    try await until("Apple first chunk") { viewer.sent.count == 2 }
    guard case .chunk(let c1) = viewer.sent.last else { fatalError("missing Apple chunk") }
    require(c1.data == content.prefix(FileTransfer.chunkSize), "wrong Apple bytes")
    await send(.chunk(c1), from: a)
    sender.receive(wire.replies.last!, on: a)
    try await until("Apple final chunk") { viewer.sent.count == 3 }
    guard case .chunk(let c2) = viewer.sent.last, c2.data == content.suffix(7) else { fatalError("Apple tail") }
    scene.activationState = .foregroundInactive
    await send(.chunk(c2), from: a)
    guard case .complete(let actual) = wire.replies.last, actual.id == outgoing.id, let actualPath = actual.path,
          try Data(contentsOf: URL(fileURLWithPath: actualPath)) == content else { fatalError("Mac did not save the upload") }
    let saved = UploadWire.Frame.complete(actual)
    sender.receive(saved, on: b)
    require(!sender.saved, "foreign receipt produced a saved path")
    sender.receive(saved, on: a)
    require(sender.saved, "Mac saved verified bytes but the original inactive viewer discarded its completion")
    sender.copy()
    sender.dismiss()
    require(sender.saved && viewer.copied == nil && viewer.relayed.isEmpty && viewer.uploadOwner() == nil,
            "verified Mac save during temporary inactivity lost the receipt or allowed Copy Path")
    scene.activationState = .foregroundActive
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
    let nonce = Data([9])
    viewer.clipboardReceipt = ClipboardReceipt(nonce: nonce, changeCount: 1)
    sender.copy()
    require(sender.saved && viewer.copied == nil && viewer.relayed.isEmpty, "Copy Path wrote during live receipt")
    viewer.queue.suspend()
    viewer.clipboardReceiptCame(nonce)
    sender.copy()
    require(sender.saved && viewer.copied == nil && viewer.relayed.isEmpty, "Copy Path wrote during delayed paste")
    try await until("paste chord enqueued") { viewer.chordsSubmitted == KeyChord.paste.count }
    sender.copy()
    require(sender.saved && viewer.copied == nil && viewer.relayed.isEmpty, "Copy Path overtook queued paste input")
    viewer.queue.resume()
    try await until("paste chord handed off") { viewer.clipboardPasteWork == nil }
    require(viewer.copied == nil && viewer.relayed.isEmpty, "retry must remain explicit")
    sender.copy()
    require(viewer.relayed.count == 1, "Copy Path did not relay once")
    try await checkPictureDrop(root, socket: a, gate: gate, foreground: UploadForeground(foreground)!)
    try checkAppleStaging(root)
    checkPicker()
    print("PASS Copy Path preserved both clipboards during receipt, delayed paste and queued input")
    require(viewer.copied == UploadPaths.shellFormatPaths([actualPath]) && sender.status == nil, "explicit Copy Path")
    print("PASS verified Mac save and receipt during foregroundInactive, both clipboards held until active Copy Path")
    let provider = root.appendingPathComponent("provider")
    try fm.createDirectory(at: provider, withIntermediateDirectories: false)
    let names = FixtureStaging.NameLedger()
    let bitmap = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let image = UIImage(cgImage: bitmap.makeImage())
    guard let png = FixtureStaging.stagePNG(image, suggested: "photo.jpg", into: provider, names: names, cancel: .init())
    else { fatalError("synthetic image fallback failed") }
    let pngBytes = try Data(contentsOf: png.url)
    require(png.name == "photo.png" && png.type == "public.png" && pngBytes.starts(with: [137,80,78,71,13,10,26,10]),
            "converted provider type, name or bytes differ")
    require(names.reservePNG(suggested: "photo.heic") == "photo (2).png", "provider collision used old extension")
    let original = provider.appendingPathComponent(names.reserve(base: "photo.jpg", ext: "jpeg"))
    try Data([0xff, 0xd8, 0xff, 0xd9]).write(to: original)
    guard case .success(let jpeg) = FileTransferIO.prepare(url: original, maximum: UploadWire.maxFileSize, followSymlinks: false, isCancelled: { false })
    else { fatalError("original preparation") }
    require(jpeg.name == "photo.jpg" && jpeg.mimeType == "image/jpeg", "original provider representation changed")
    let pngHandoff = await withCheckedContinuation { continuation in
        _ = SharedInboxClient.sendBatch([png], batchID: UUID().uuidString, to: endpoint!, queue: queue) {
            continuation.resume(returning: $0)
        }
    }
    require(pngHandoff == .received && handoffs.count == 2, "PNG handoff")
    gate.set(.unlocked)
    let takenName = dest.appendingPathComponent("photo.png")
    try old.write(to: takenName)
    viewer.link.sent.removeAll()
    require(sender.take(handoffs[1], immediately: true), "PNG sender admission")
    try await until("converted offer") { !viewer.sent.isEmpty }
    guard case .offer(let pngOffer) = viewer.sent[0], pngOffer.name == png.name, pngOffer.mimeType == "image/png",
          pngOffer.sha256 == digest(pngBytes) else { fatalError("incorrect converted offer") }
    await send(viewer.sent[0], from: a)
    scene.activationState = .foregroundInactive
    sender.receive(wire.replies.last!, on: a)
    try await until("converted chunk") { viewer.sent.count == 2 }
    await send(viewer.sent[1], from: a)
    guard case .complete(let placedPNG) = wire.replies.last, placedPNG.savedName == "photo (2).png",
          let pngPath = placedPNG.path else { fatalError("converted file receipt") }
    let savedBytes = try Data(contentsOf: URL(fileURLWithPath: pngPath))
    let incumbentBytes = try Data(contentsOf: takenName)
    require(savedBytes == pngBytes && incumbentBytes == old, "converted file placement")
    sender.receive(.complete(placedPNG), on: a)
    require(sender.saved, "viewer discarded correct PNG receipt")
    scene.activationState = .foregroundActive
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
    let receiptOwner = viewer.uploadOwner()!
    print("PASS converted photo.jpg through ImageIO PNG, HMAC handoff, image/png offer, exclusive save and photo (2).png receipt")

    let otherViewer = StreamClient()
    otherViewer.connection = b
    let otherScene = UIWindowScene()
    otherViewer.attachFileScene(otherScene)
    otherViewer.fileSender.pick()
    viewer.attachFileScene(nil)
    scene.activationState = .foregroundInactive
    viewer.attachFileScene(scene)
    require(sender.saved && viewer.link.events.isEmpty, "local picker/detach retired foreground scene")
    scene.activationState = .background
    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: scene)
    viewer.attachFileScene(scene)
    require(!sender.saved && otherViewer.fileSender.picking && otherViewer.link.events.isEmpty, "cross-scene retirement")
    viewer.hostFileReceiveOffered = false
    scene.activationState = .foregroundActive
    NotificationCenter.default.post(name: UIScene.didActivateNotification, object: scene)
    viewer.attachFileScene(scene)
    viewer.hostFileReceiveOffered = true
    require(!viewer.canUpload(receiptOwner), "reactivation revived the previous foreground lifetime")
    let beforeGrantChange = viewer.uploadOwner()!
    viewer.uploadWireRevision &+= 1
    require(!viewer.canUpload(beforeGrantChange) && viewer.uploadOwner() != nil, "old grant survived renegotiation")
    sender.copy()
    require(viewer.relayed.count == 1 && viewer.link.events.map(\.1) == ["background", "foreground"]
            && viewer.link.events.allSatisfy { $0.0 === a }, "old Copy Path or wrong scene socket")
    sender.pick()
    sender.picked(.success(local), generation: sender.generation)
    try await until("upload before background") { viewer.sent.count == 3 }
    viewer.attachFileScene(nil)
    scene.activationState = .unattached
    NotificationCenter.default.post(name: UIScene.didDisconnectNotification, object: scene)
    guard case .cancel = viewer.sent.last, !sender.busy else { fatalError("scene retained outgoing transfer") }
    viewer.connection = b
    viewer.syncWholeMacFileScene()
    let successor = UIWindowScene()
    viewer.attachFileScene(successor)
    NotificationCenter.default.post(name: UIScene.didDisconnectNotification, object: scene)
    viewer.attachFileScene(nil)
    require(!viewer.fileSceneInBackground && viewer.link.events.suffix(2).map(\.1) == ["background", "foreground"]
            && viewer.link.events.suffix(2).allSatisfy { $0.0 === b }, "replacement socket lost scene state")
    viewer.hostScopedWindow = true
    NotificationCenter.default.post(name: UIScene.didEnterBackgroundNotification, object: successor)
    require(viewer.link.events.count == 5, "whole-Mac handler interfered with scoped hold")
    let pathViewer = StreamClient()
    let pathScene = UIWindowScene()
    pathScene.activationState = .foregroundActive
    pathViewer.connection = a
    pathViewer.attachFileScene(pathScene)
    let pathSender = pathViewer.fileSender
    pathSender.pick()
    pathSender.picked(.success(local), generation: pathSender.generation)
    try await until("path failure offer") { pathViewer.sent.contains { if case .offer = $0 { return true }; return false } }
    guard case .offer(let pathOffer) = pathViewer.sent.last else { fatalError("path offer") }
    pathSender.receive(.cancel(.init(id: pathOffer.id, reason: "cantSave")), on: a)
    require(pathSender.status == FileTransfer.CancelReason.pathFailureSentence("cantSave"), "Apple viewer showed the folder token")
    let sentBefore = pathViewer.sent.count
    pathSender.pick()
    pathSender.picked(.success(local), generation: pathSender.generation)
    try await until("other failure offer") {
        guard pathViewer.sent.count > sentBefore, let last = pathViewer.sent.last else { return false }
        if case .offer = last { return true }
        return false
    }
    guard case .offer(let otherOffer) = pathViewer.sent.last else { fatalError("other offer") }
    pathSender.receive(.cancel(.init(id: otherOffer.id, reason: "timeout")), on: a)
    require(pathSender.status == "The Mac stopped this transfer (timeout).", "a non-folder failure kept its words")
    // The files loops of a removal and of a lock, through the coordinator's own code.
    do {
        let fixture = ConsentFixture(server: wire, fileReceiver: receiver)
        let keptKey = Data([8]), cutKey = Data([9])
        let keptID = ObjectIdentifier(b), cutID = ObjectIdentifier(c)
        fixture.fileLinks[keptID] = (b, .init(fingerprint: keptKey), 1)
        fixture.fileLinks[cutID] = (c, .init(fingerprint: cutKey), 1)
        fixture.cutOff { $0.fingerprint == cutKey }
        require(fixture.endedFileLinks.count == 1 && fixture.endedFileLinks[0] === c,
                "cutOff did not end exactly the matching files link")
        print("PASS a removed device ends its files link and leaves another's")

        fixture.fileLinks = [keptID: (b, .init(fingerprint: keptKey), 1)]
        fixture.fileSendHellos[keptID] = (b, true)
        let lockOffer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "lock.bin", size: 4,
                                          sha256: digest(Data([1, 2, 3, 4])))
        await withCheckedContinuation { done in
            receiver.receive(.offer(lockOffer), connection: b, grant: UUID(), folder: dest.path, lock: gate.snapshot,
                             foreground: UploadForeground(foreground)!, authorized: { true }, done: { done.resume() })
        }
        guard case .receiving = receiver.status else { fatalError("lock fixture could not start") }
        fixture.filesLockChanged(.screenLocked, changedToLocked: false)
        require(receiver.status == .idle, "a lock left a files transfer running")
        let coalesced = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "coalesced.bin", size: 4,
                                          sha256: digest(Data([5, 6, 7, 8])))
        await withCheckedContinuation { done in
            receiver.receive(.offer(coalesced), connection: b, grant: UUID(), folder: dest.path, lock: gate.snapshot,
                             foreground: UploadForeground(foreground)!, authorized: { true }, done: { done.resume() })
        }
        guard case .receiving = receiver.status else { fatalError("coalesced lock fixture could not start") }
        // A lock and an unlock coalesced: the reading is unlocked, the change says it went locked.
        fixture.filesLockChanged(.unlocked, changedToLocked: true)
        require(receiver.status == .idle, "a coalesced lock left a files transfer running")
        print("PASS a lock reading, and a coalesced lock change, cut a files transfer")
    }
    print("PASS exact scene background retires transfer and saved path, preserves second scene, deduplicates reattachment and syncs a replacement socket")
    print("PASS paired upload fixture: HMAC handoff, deduplication, two-socket ownership, chunk ACK, exclusive placement, quarantine and receipt")
    print("PASS rejection fixture: bad proof, wrong direction, names, symlink, digest, revoked consent, lock and partial cleanup")
    withExtendedLifetime((object, inbox)) {}
}

Task { @MainActor in
    do { try await run(); exit(0) } catch { print("Fixture failed: \(error)"); exit(1) }
}
RunLoop.main.run()
