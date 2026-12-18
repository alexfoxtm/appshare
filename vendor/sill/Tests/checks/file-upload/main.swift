import CoreGraphics
import CryptoKit
import Foundation
import Network
import os

func require(_ ok: @autoclosure () -> Bool, _ why: String) {
    if !ok() { fatalError(why) }
}
func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

/// An extended attribute's bytes, or nil when it is missing.
func xattr(_ path: String, _ name: String) -> Data? {
    let size = getxattr(path, name, nil, 0, 0, 0)
    guard size > 0 else { return nil }
    var data = Data(count: size)
    let read = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, 0) }
    return read == size ? data : nil
}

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

/// A disposable FAT32 volume mounted under `root`, or nil when this machine cannot mount one.
/// FAT32 (like exFAT) gives an empty file a sentinel inode that becomes its cluster id once bytes
/// are written, which APFS never does.
func mountedFAT(_ root: URL) -> (path: String, detach: () -> Void)? {
    let fm = FileManager.default
    let mount = root.appendingPathComponent("fat-volume")
    func tool(_ launch: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launch)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
    guard (try? fm.createDirectory(at: mount, withIntermediateDirectories: false)) != nil,
          tool("/usr/bin/hdiutil", ["create", "-size", "3g", "-type", "SPARSE", "-fs", "MS-DOS",
                                    "-volname", "AppShareCheck", "-quiet", "-o", root.appendingPathComponent("fat").path]),
          let image = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil))?
              .first(where: { $0.lastPathComponent.hasSuffix(".sparseimage") }),
          tool("/usr/bin/hdiutil", ["attach", "-nobrowse", "-quiet", "-mountpoint", mount.path, image.path])
    else { return nil }
    return (mount.path, { _ = tool("/usr/bin/hdiutil", ["detach", "-quiet", mount.path]) })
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
    require(receiver.fileActivity() == .init(), "no file received yet: nothing holds the lock")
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
    require(receiver.fileActivity().sending, "a file being received holds the lock")
    await send(.cancel(.init(id: offer.id, reason: "cancelled")), from: b)
    let first = UploadWire.Frame.chunk(.init(id: offer.id, offset: 0, data: Data(bytes.prefix(FileTransfer.chunkSize))))
    await send(first, from: b)
    await send(first, from: a)
    guard case .ack(let ack) = wire.replies.last, ack.received == FileTransfer.chunkSize else { fatalError("owner lost its transfer") }
    await send(.chunk(.init(id: offer.id, offset: ack.received, data: Data(bytes.dropFirst(FileTransfer.chunkSize)))), from: a)
    guard case .complete(let receipt) = wire.replies.last, let path = receipt.path else { fatalError("no verified receipt") }
    let ended = receiver.fileActivity()
    require(!ended.sending && ended.endedAgo != nil && ended.endedAgo! < PrivacyPolicy.fileTurnaround,
            "a file just ended: the sender's next queued file may come, so the lock still waits")
    let placed = try Data(contentsOf: URL(fileURLWithPath: path))
    let previous = try Data(contentsOf: dest.appendingPathComponent(name))
    require(placed == content && previous == old && path != dest.appendingPathComponent(name).path, "exclusive save")
    // The quarantine a browser download gets: the download flag set, AppShare as the agent, a
    // hex time and a UUID, plus where it came from and the ordinary 0644 mode.
    let quarantine = xattr(path, "com.apple.quarantine").map { String(decoding: $0, as: UTF8.self) }
    let fields = quarantine?.split(separator: ";", omittingEmptySubsequences: false) ?? []
    require(fields.count == 4 && (Int(fields[0], radix: 16) ?? 0) & 0x1 == 0x1 && Int(fields[1], radix: 16) != nil
            && fields[2] == "AppShare" && UUID(uuidString: String(fields[3])) != nil,
            "quarantine is not a download's mark from AppShare: \(quarantine ?? "missing")")
    let whereFroms = xattr(path, "com.apple.metadata:kMDItemWhereFroms")
        .flatMap { try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) as? [String] }
    require(whereFroms == ["Received through AppShare"], "where-froms does not say AppShare")
    var savedMode = stat()
    require(stat(path, &savedMode) == 0 && savedMode.st_mode & 0o777 == 0o644, "saved file mode")
    // A saved row is the Mac's receipt, not the sender's session: a later disconnect, lock or
    // revoke keeps it (hidden while locked), and only Dismiss clears it. The outgoing side
    // keeps its failed result the same way.
    guard case .saved(let savedToken, let savedURL) = receiver.status else { fatalError("no saved row") }
    receiver.interrupt(ObjectIdentifier(a))
    require(receiver.status == .saved(savedToken, savedURL), "a disconnect cleared the saved row")
    receiver.interrupt()
    require(receiver.status == .saved(savedToken, savedURL), "a lock cleared the saved row")
    receiver.interrupt(ObjectIdentifier(b), reason: "unconsented")
    require(receiver.status == .saved(savedToken, savedURL), "another device's revoke cleared the saved row")
    receiver.dismiss(savedToken)
    require(receiver.status == .idle, "dismiss did not clear the saved row")
    print("PASS a saved row outlives its sender's disconnect, a lock and a revoke, and Dismiss clears it")
    let next = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "next.bin", size: 1, sha256: digest(Data([9])))
    await send(.offer(next), from: a)
    require(receiver.fileActivity().sending, "the next queued file on the same link: still sending")
    receiver.interrupt()
    require(receiver.fileActivity().endedAgo != nil, "interrupted: the file ended, its link still here")
    // A corrupt or timed-out upload is a Mac-side failure too: it leaves a dismissable row with
    // words, not silence (the phone still gets its cancel with the wire reason).
    let corrupt = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "corrupt.bin", size: 1, sha256: digest(Data([9])))
    await send(.offer(corrupt), from: a)
    guard case .accept = wire.replies.last else { fatalError("corrupt offer was not accepted") }
    await send(.chunk(.init(id: corrupt.id, offset: 0, data: Data([1]))), from: a)
    guard case .cancel(let corruptCancel) = wire.replies.last, corruptCancel.reason == "hashMismatch" else { fatalError("corrupt upload was not cancelled") }
    guard case .failed(let corruptToken, let corruptWords) = receiver.status, !corruptWords.isEmpty else { fatalError("corrupt upload left no row") }
    receiver.dismiss(corruptToken)
    require(receiver.status == .idle, "corrupt row was not dismissable")
    let slow = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "slow.bin", size: 2, sha256: digest(Data([1, 2])))
    await send(.offer(slow), from: a)
    guard case .accept = wire.replies.last else { fatalError("slow offer was not accepted") }
    receiver.interrupt(reason: "timeout")
    guard case .cancel(let slowCancel) = wire.replies.last, slowCancel.reason == "timeout" else { fatalError("timeout was not sent") }
    guard case .failed(let slowToken, let slowWords) = receiver.status, !slowWords.isEmpty else { fatalError("timed-out upload left no row") }
    receiver.dismiss(slowToken)
    require(receiver.status == .idle, "timeout row was not dismissable")
    print("PASS a corrupt and a timed-out upload leave a dismissable row with words")
    // Sizes: the wire bound is exact, a zero-byte file saves through the same path, and a chunk
    // bigger than what was promised, or at the wrong offset, is refused.
    let maxOffer = FileTransfer.Offer(id: offer.id, name: name, size: UploadWire.maxFileSize, sha256: offer.sha256)
    require(UploadWire.Frame.offer(maxOffer).encoded() != nil, "the exact upload size bound was refused")
    let atBound = UploadWire.Frame.chunk(.init(id: offer.id, offset: UploadWire.maxFileSize - UInt64(FileTransfer.chunkSize),
                                               data: Data(repeating: 1, count: FileTransfer.chunkSize)))
    require(atBound.encoded() != nil, "a chunk ending at the size bound was refused")
    let pastBound = UploadWire.Frame.chunk(.init(id: offer.id, offset: UploadWire.maxFileSize - UInt64(FileTransfer.chunkSize) + 1,
                                                 data: Data(repeating: 1, count: FileTransfer.chunkSize)))
    require(pastBound.encoded() == nil, "a chunk past the size bound was admitted")
    let empty = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "empty.txt", size: 0, sha256: FileTransfer.emptySHA256)
    await send(.offer(empty), from: a)
    guard case .complete(let emptyReceipt) = wire.replies.last, let emptyPath = emptyReceipt.path,
          try Data(contentsOf: URL(fileURLWithPath: emptyPath)).isEmpty else { fatalError("zero-byte upload did not save") }
    guard case .saved(let emptyToken, _) = receiver.status else { fatalError("zero-byte upload left no row") }
    receiver.dismiss(emptyToken)
    let emptyBad = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "empty-bad.txt", size: 0, sha256: digest(Data([1])))
    await send(.offer(emptyBad), from: a)
    guard case .cancel(let emptyCancel) = wire.replies.last, emptyCancel.reason == "hashMismatch" else { fatalError("a bad zero-byte digest was saved") }
    require(!fm.fileExists(atPath: dest.appendingPathComponent("empty-bad.txt").path), "a bad zero-byte file was placed")
    if case .failed(let emptyBadToken, _) = receiver.status { receiver.dismiss(emptyBadToken) }
    let tiny = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "tiny.bin", size: 1, sha256: digest(Data([1])))
    await send(.offer(tiny), from: a)
    await send(.chunk(.init(id: tiny.id, offset: 0, data: Data([1, 2]))), from: a)
    guard case .cancel(let over) = wire.replies.last, over.reason == "invalid" else { fatalError("an oversized chunk was written") }
    await send(.offer(tiny), from: a)
    await send(.chunk(.init(id: tiny.id, offset: 1, data: Data([1]))), from: a)
    guard case .cancel(let misaligned) = wire.replies.last, misaligned.reason == "invalid" else { fatalError("a misaligned chunk was written") }
    require(!fm.fileExists(atPath: dest.appendingPathComponent("tiny.bin").path), "a refused chunk was placed")
    // One transfer at a time: a second phone's offer is told busy, not admitted.
    let second = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "second.bin", size: 1, sha256: digest(Data([1])))
    await send(.offer(offer), from: a)
    await send(.offer(second), from: b)
    guard case .cancel(let busy) = wire.replies.last, busy.reason == "busy", busy.id == second.id else { fatalError("a second phone was not told busy") }
    receiver.interrupt()
    require(receiver.status == .idle, "the busy fixture left a row")
    // A folder moved away mid-transfer takes no file: the commit notices the path changed.
    let moved = root.appendingPathComponent("chosen-moved")
    let two = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "moved.bin", size: 2, sha256: digest(Data([1, 2])))
    await send(.offer(two), from: a)
    guard case .accept = wire.replies.last else { fatalError("moved-folder offer was not accepted") }
    await send(.chunk(.init(id: two.id, offset: 0, data: Data([1]))), from: a)
    try fm.moveItem(at: dest, to: moved)
    await send(.chunk(.init(id: two.id, offset: 1, data: Data([2]))), from: a)
    guard case .cancel(let movedCancel) = wire.replies.last, movedCancel.reason == "cantSave" else { fatalError("a moved folder saved") }
    require(!fm.fileExists(atPath: moved.appendingPathComponent("moved.bin").path), "placed in a moved folder")
    let movedLeftovers = try fm.contentsOfDirectory(atPath: moved.appendingPathComponent(HostFileStore.staging).path)
    require(movedLeftovers.isEmpty, "a moved folder kept its part")
    try fm.moveItem(at: moved, to: dest)
    if case .failed(let movedToken, _) = receiver.status { receiver.dismiss(movedToken) }
    // The folder's own answer decides case and accent clashes; the incumbent is never overwritten.
    let newer = Data([9, 8, 7])
    let caseIncumbent = dest.appendingPathComponent("Case.TXT")
    try old.write(to: caseIncumbent)
    let caseOffer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "case.txt", size: UInt64(newer.count), sha256: digest(newer))
    await send(.offer(caseOffer), from: a)
    await send(.chunk(.init(id: caseOffer.id, offset: 0, data: newer)), from: a)
    guard case .complete(let caseReceipt) = wire.replies.last, let casePath = caseReceipt.path else { fatalError("case clash did not save") }
    let caseKept = try Data(contentsOf: caseIncumbent), caseSaved = try Data(contentsOf: URL(fileURLWithPath: casePath))
    require(caseKept == old && caseSaved == newer, "a case-only clash overwrote the incumbent or lost the new bytes")
    let accentIncumbent = dest.appendingPathComponent("cafe\u{301}.txt")
    try old.write(to: accentIncumbent)
    let accentOffer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "caf\u{00E9}.txt", size: UInt64(newer.count), sha256: digest(newer))
    await send(.offer(accentOffer), from: a)
    await send(.chunk(.init(id: accentOffer.id, offset: 0, data: newer)), from: a)
    guard case .complete(let accentReceipt) = wire.replies.last, let accentPath = accentReceipt.path else { fatalError("accent clash did not save") }
    let accentKept = try Data(contentsOf: accentIncumbent), accentSaved = try Data(contentsOf: URL(fileURLWithPath: accentPath))
    require(accentKept == old && accentSaved == newer, "an accent-only clash overwrote the incumbent or lost the new bytes")
    print("PASS sizes are exact, zero bytes save, bad chunks are refused, one transfer at a time, a moved folder takes nothing, and case/accent clashes keep both files")
    require(UploadPaths.shellFormatPaths(["/x^", "/y=z", "/a'\u{301}"]) == "'/x^' '/y=z' '/a'\\''\u{301}'", "scalar quoting")
    require(UploadWire.Frame.parse(first.encoded()!, fromDevice: false) == nil, "wrong direction")
    for bad in ["../name", ".hidden", "a:b", "a\\b", "", "a\u{202E}b", "a\u{200B}b", "a\u{2066}b", "a\u{FEFF}b",
                String(repeating: "a", count: 256)] {
        require(!UploadWire.validName(bad), "name policy admitted \(bad.debugDescription)")
    }
    require(UploadWire.validName(String(repeating: "a", count: 255)), "a 255-byte name was refused")
    require(UploadNames.clean(".hidden") == "File.hidden" && UploadNames.clean(" ... ") == "File",
            "a leading dot is not prefixed or a dots-only name is not the fallback")
    require(UploadNames.clean("a\u{202E}b\u{200B}.txt") == "ab.txt", "format characters survive cleaning")
    let emoji = UploadNames.clean(String(repeating: "📁", count: 200))
    require(emoji.utf8.count <= 255 && UploadNames.clean(emoji) == emoji, "an emoji name is not cut idempotently on a character boundary")
    let keptExtension = UploadNames.clean(String(repeating: "a", count: 300) + ".png")
    require(keptExtension.hasSuffix(".png") && keptExtension.utf8.count <= 255, "the extension was not kept whole")
    let long = String(repeating: "a", count: 250) + ".png"
    let collision = UploadNames.unique(long) { $0 == long }
    require(collision?.hasSuffix(" (2).png") == true && collision!.utf8.count <= 255, "255-byte collision")
    let link = root.appendingPathComponent("link")
    try fm.createSymbolicLink(at: link, withDestinationURL: dest)
    require(!HostFileStore.validate(link.path) && !HostFileStore.validate("/Applications"), "destination validation")
    // The folder check tries a real rename: a folder that cannot take a file is refused when chosen.
    let frozen = root.appendingPathComponent("frozen")
    try fm.createDirectory(at: frozen, withIntermediateDirectories: false)
    require(HostFileStore.validate(frozen.path), "a writable folder failed validation")
    require(chflags(frozen.path, UInt32(UF_IMMUTABLE)) == 0, "could not freeze the fixture folder")
    require(!HostFileStore.validate(frozen.path), "a folder that cannot take a file passed validation")
    require(chflags(frozen.path, 0) == 0, "could not thaw the fixture folder")
    // exFAT and FAT32 have no RENAME_EXCL. The save claims the name with an exclusive create and
    // writes the bytes into it: cleaned name, a numbered second file, and an existing file never
    // replaced.
    let exfat = root.appendingPathComponent("exfat-like")
    try fm.createDirectory(at: exfat, withIntermediateDirectories: false)
    func save(in folder: URL, _ fileName: String, _ bytes: Data,
              _ placing: ((HostFileStore.Placement, () -> Int32) -> Int32)? = nil) throws -> String {
        let exfatOffer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: fileName,
                                           size: UInt64(bytes.count), sha256: digest(bytes))
        let exfatStore = try HostFileStore(folder: folder.path, offer: exfatOffer)
        try exfatStore.write(.init(id: exfatOffer.id, offset: 0, data: bytes))
        try exfatStore.verify()
        return try exfatStore.commit(placing: placing ?? { placement, operation in
            // Every exclusive rename is refused, as on these volumes; the claim and the write go through.
            placement == .exclusive ? ENOTSUP : operation()
        }).savedName
    }
    let exfatPayload = Data(repeating: 0x5A, count: 64)
    let exfatFirst = try save(in: exfat, "taken.txt", exfatPayload)
    require(exfatFirst == "taken.txt", "a volume without RENAME_EXCL did not save under the cleaned name")
    let exfatKept = try Data(contentsOf: exfat.appendingPathComponent("taken.txt"))
    require(exfatKept == exfatPayload, "the saved bytes changed")
    let exfatSecond = try save(in: exfat, "taken.txt", Data([1, 2, 3]))
    require(exfatSecond == "taken (2).txt", "a second file with the same name was not numbered")
    let exfatStillKept = try Data(contentsOf: exfat.appendingPathComponent("taken.txt"))
    require(exfatStillKept == exfatPayload, "a volume without RENAME_EXCL replaced an existing file")
    let exfatNumbered = try Data(contentsOf: exfat.appendingPathComponent("taken (2).txt"))
    require(exfatNumbered == Data([1, 2, 3]), "the numbered file has the wrong bytes")
    // The copy is bounded: a save larger than one piece makes several placement steps, with the
    // destination growing between them, so no lock is held across the whole copy.
    let longPayload = Data(repeating: 0x31, count: (1 << 20) + 4096)
    var fillSizes = [Int]()
    let longName = try save(in: exfat, "long.bin", longPayload) { placement, operation in
        if placement == .fill {
            fillSizes.append((try? fm.attributesOfItem(atPath: exfat.appendingPathComponent("long.bin").path)[.size] as? Int) ?? 0)
        }
        return placement == .exclusive ? ENOTSUP : operation()
    }
    let longSaved = try Data(contentsOf: exfat.appendingPathComponent(longName))
    require(longName == "long.bin" && longSaved == longPayload, "a bounded copy changed the saved bytes")
    require(fillSizes.first == 0 && fillSizes.dropFirst().contains { $0 > 0 && $0 < longPayload.count },
            "the copy was not split across placement steps: \(fillSizes)")
    // A file that takes the claimed name before the bytes are written stays intact: the save is
    // reported under the next name, never over the newcomer.
    let newcomer = Data("someone else's file".utf8)
    let arriving = Data(repeating: 0x42, count: 48)
    let swapOffer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "swap.bin",
                                      size: UInt64(arriving.count), sha256: digest(arriving))
    let swapStore = try HostFileStore(folder: exfat.path, offer: swapOffer)
    try swapStore.write(.init(id: swapOffer.id, offset: 0, data: arriving))
    try swapStore.verify()
    let swapPath = exfat.appendingPathComponent("swap.bin")
    var swapped = false
    let swapSaved = try swapStore.commit { placement, operation in
        if placement == .exclusive { return ENOTSUP }
        if placement == .fill && !swapped {
            swapped = true
            // The claim exists, and another process replaces it before the received bytes land.
            try! fm.removeItem(at: swapPath)
            try! newcomer.write(to: swapPath)
        }
        return operation()
    }.savedName
    let swapKept = try Data(contentsOf: swapPath)
    let swapReceived = try Data(contentsOf: exfat.appendingPathComponent("swap (2).bin"))
    require(swapSaved == "swap (2).bin", "a swapped claimed name was reported as saved")
    require(swapKept == newcomer, "a file that took the claimed name was replaced")
    require(swapReceived == arriving, "the received bytes were lost instead of saved under the next name")
    // Cleaning up a cancelled claim unlinks only while the name is still ours: a newcomer that
    // took it in that window is never removed.
    let cancelledOffer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "cancelled.bin",
                                            size: UInt64(arriving.count), sha256: digest(arriving))
    let cancelledStore = try HostFileStore(folder: exfat.path, offer: cancelledOffer)
    try cancelledStore.write(.init(id: cancelledOffer.id, offset: 0, data: arriving))
    try cancelledStore.verify()
    let cancelledPath = exfat.appendingPathComponent("cancelled.bin")
    var cancelledSave = false
    do {
        _ = try cancelledStore.commit { placement, operation in
            if placement == .exclusive { return ENOTSUP }
            if placement == .claim {
                // The claim exists, then another process replaces it before the cancel lands.
                _ = operation()
                try! fm.removeItem(at: cancelledPath)
                try! newcomer.write(to: cancelledPath)
                return nil
            }
            return operation()
        }
    } catch { cancelledSave = true }
    let cancelledKept = try Data(contentsOf: cancelledPath)
    require(cancelledSave, "a cancelled claim reported a save")
    require(cancelledKept == newcomer, "a cancelled claim removed a name that was no longer its own")
    print("PASS a volume without RENAME_EXCL saves, numbers a second file, keeps an incumbent, copies in bounded steps, and never replaces or removes a name swapped in after the claim")
    // A real FAT volume gives an empty file a sentinel inode that becomes the cluster id once
    // bytes are written, exactly as exFAT does: a save there must not call its own file a collision.
    if let fat = mountedFAT(root) {
        defer { fat.detach() }
        let fatPayload = Data(repeating: 0x6B, count: 4096)
        let fatName = try save(in: URL(fileURLWithPath: fat.path), "fat.txt", fatPayload) { _, operation in operation() }
        let fatSaved = try Data(contentsOf: URL(fileURLWithPath: fat.path).appendingPathComponent(fatName))
        require(fatName == "fat.txt" && fatSaved == fatPayload, "a real volume with a changing inode did not save")
        print("PASS a real FAT volume's sentinel inode becomes its cluster id and the save still lands under its name")
        // A file that took the name after the empty-name check is never replaced, and the file
        // moved aside is recovered in the folder instead of being stranded in staging.
        let fatFolder = URL(fileURLWithPath: fat.path)
        let staged = fatFolder.appendingPathComponent(HostFileStore.staging)
        let raceOffer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "raced.txt", size: 4, sha256: digest(Data([1, 2, 3, 4])))
        let raceStore = try HostFileStore(folder: fat.path, offer: raceOffer)
        let aside = UUID().uuidString.lowercased() + ".remove"
        let movedBytes = Data("moved aside".utf8), incumbent = Data("took the name".utf8)
        try movedBytes.write(to: staged.appendingPathComponent(aside))
        let raced = fatFolder.appendingPathComponent("raced.txt")
        try incumbent.write(to: raced)
        raceStore.restore(aside, to: "raced.txt")
        let racedBytes = try Data(contentsOf: raced)
        let recovered = try fm.contentsOfDirectory(atPath: fat.path).filter { $0.hasPrefix("raced.txt (recovered") }
        let recoveredBytes = recovered.count == 1 ? try Data(contentsOf: fatFolder.appendingPathComponent(recovered[0])) : Data()
        require(racedBytes == incumbent, "restore replaced the file that took the name")
        require(!fm.fileExists(atPath: staged.appendingPathComponent(aside).path), "restore left the moved file in staging")
        require(recovered.count == 1 && recoveredBytes == movedBytes, "restore did not recover the moved file in the folder")
        print("PASS a real FAT volume never replaces a name taken during restore and recovers the moved file into the folder")
        // Renaming an empty file on this volume changes its inode too: a cancelled save that wrote
        // no bytes must still remove its own empty file instead of restoring it at the cleaned name.
        let emptyOffer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "empty-cancel.bin", size: 0, sha256: FileTransfer.emptySHA256)
        let emptyStore = try HostFileStore(folder: fat.path, offer: emptyOffer)
        var emptyCancelled = false
        do {
            _ = try emptyStore.commit { placement, operation in
                if placement == .claim { _ = operation(); return nil }
                return operation()
            }
        } catch { emptyCancelled = true }
        require(emptyCancelled, "a cancelled empty claim reported a save")
        let emptyLeftovers = try fm.contentsOfDirectory(atPath: fat.path).filter { $0.hasPrefix("empty-cancel.bin") }
        require(emptyLeftovers.isEmpty, "a cancelled empty claim left its empty file: \(emptyLeftovers)")
    } else {
        print("SKIP a real FAT volume could not be mounted here")
    }
    // AppShare makes its own default folder again when it is gone, but never a folder the person chose.
    let defaultParent = root.appendingPathComponent("Downloads")
    try fm.createDirectory(at: defaultParent, withIntermediateDirectories: true)
    let madeDefault = defaultParent.appendingPathComponent("AppShare").path
    require(HostFileStore.validate(madeDefault, defaultPath: madeDefault), "the default folder was not made")
    require(fm.fileExists(atPath: madeDefault), "the default folder is missing after the look")
    let chosenGone = root.appendingPathComponent("chosen-gone").path
    require(!HostFileStore.validate(chosenGone, defaultPath: madeDefault) && !fm.fileExists(atPath: chosenGone),
            "a chosen folder that is gone was accepted or made")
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
    a.cancel(); b.cancel()
    try await until("the file links gone") { a.state == .cancelled && b.state == .cancelled }
    require(receiver.fileActivity() == .init(), "a link that left: no file hold")
    print("PASS paired upload fixture: HMAC handoff, deduplication, two-socket ownership, chunk ACK, exclusive placement, quarantine and receipt")
    print("PASS rejection fixture: bad proof, wrong direction, names, symlink, digest, revoked consent, lock and partial cleanup")
    withExtendedLifetime((object, inbox)) {}
}

Task { @MainActor in
    do { try await run(); exit(0) } catch { print("Fixture failed: \(error)"); exit(1) }
}
RunLoop.main.run()
