import Foundation
import Network
import CoreImage
import UniformTypeIdentifiers

// A synthetic one-pixel backing for the extension's real ImageIO encoder.
struct UIImage {
    enum Orientation { case up, down, left, right, upMirrored, downMirrored, leftMirrored, rightMirrored }
    let cgImage: CGImage?
    let ciImage: CIImage? = nil
    let imageOrientation = Orientation.up
    let size = CGSize(width: 1, height: 1)
    let scale: CGFloat = 1
}

class UIScene: NSObject {
    static let didEnterBackgroundNotification = Notification.Name("fixture.scene.background")
    static let didDisconnectNotification = Notification.Name("fixture.scene.disconnect")
    static let didActivateNotification = Notification.Name("fixture.scene.activate")
}
final class UIWindowScene: UIScene {
    enum Activation { case background, unattached, foregroundActive, foregroundInactive }
    var activationState = Activation.foregroundActive
}

final class SceneLink {
    var events: [(NWConnection, String)] = []
    var relayed = [Data]()
    var sent = [UploadWire.Frame]()
    func sendOnCurrent(_ bytes: Data, connection: NWConnection) -> Bool {
        let header = StreamMessage.parseHeader(Data(bytes.prefix(StreamMessage.headerLength)))
        if header?.kind == .clipboard { relayed.append(bytes); return true }
        guard header?.kind == .fileTransfer,
              let frame = UploadWire.Frame.parse(Data(bytes.dropFirst(StreamMessage.headerLength)), fromDevice: true) else { return false }
        sent.append(frame)
        return true
    }
    func sendControl(_ bytes: Data, on owner: NWConnection) {
        guard StreamMessage.parseHeader(Data(bytes.prefix(StreamMessage.headerLength)))?.kind == .goodbye,
              let goodbye = Wire.decode(Goodbye.self, from: Data(bytes.dropFirst(StreamMessage.headerLength))) else {
            fatalError("unexpected scene control")
        }
        events.append((owner, goodbye.reason))
    }
}

// Only the pasteboard and network handoff are synthetic. The fixture compiles the
// production Copy Path, receipt, paste scheduler and key chords in production-seams.py.
final class UIPasteboard {
    enum OptionsKey: Hashable { case localOnly, expirationDate }
    static let general = UIPasteboard()
    var text: String?
    var changeCount = 0
    func setItems(_ items: [[String: String]], options: [OptionsKey: Any]) {
        require(options[.localOnly] as? Bool == true, "local copy must stay local")
        text = items.first?[UTType.utf8PlainText.identifier]
        changeCount += 1
    }
}

// Evaluate the real devicePart view builder with row labels and no UIKit session.
struct Rows {
    var labels: [String] = []
    func disabled(_ value: Bool) -> Self { self }
}
extension Rows {
    init(_ content: () -> AppIconPicker) { self.init() }
}
struct AppIconPicker {
    static let offered = true
    static let unsupported = ""
}
struct ViewerAppearancePicker {
    enum Edge { case horizontal }

    func padding(_ edge: Edge, _ length: CGFloat) -> Rows { Rows() }
}
@resultBuilder enum RowBuilder {
    static func buildBlock(_ rows: Rows...) -> Rows { Rows(labels: rows.flatMap(\.labels)) }
    static func buildOptional(_ rows: Rows?) -> Rows { rows ?? Rows() }
    static func buildEither(first rows: Rows) -> Rows { rows }
    static func buildEither(second rows: Rows) -> Rows { rows }
}
struct SettingsRows {
    struct Client {
        var hostScopedWindow: Bool
        var hostFileReceiveOffered: Bool
        var hostClipboard: Int?
        var fileSender: Self { self }
        func pick() {}
    }
    let client: Client
    func close() {}
    let recordingRows = Rows()
    let deviceAudio = Rows(), displaySettings = Rows(), inputSettings = Rows(), versionLine = Rows(), tour = Rows()
    var deviceClipboard: Rows { Rows(labels: ClipboardPolicy.hostTakes(client.hostClipboard) ? ["Clipboard"] : []) }
    let tourAvailable = false
    func settingsHeading(_ text: String) -> Rows { Rows(labels: [text]) }
    func Footnote(text: String) -> Rows { Rows(labels: [text]) }
    func Button(_ text: String, action: () -> Void) -> Rows { Rows(labels: [text]) }
}

func checkPicker() {
    for files in [true, false] {
        for clipboard: Int? in [nil, 0, 1] {
            for scoped in [true, false] {
                let view = SettingsRows(client: .init(hostScopedWindow: scoped, hostFileReceiveOffered: files, hostClipboard: clipboard))
                require(view.devicePart.labels.contains("Send File to Mac…") == (files && !scoped), "picker eligibility")
            }
        }
    }
    print("PASS whole-Mac picker depends on Files alone across all 12 scope/clipboard/Files combinations")
}

func checkAppleStaging(_ root: URL) throws {
    let file = root.appendingPathComponent("fixture-input")
    try Data(repeating: 42, count: 3 * 65536).write(to: file)
    let out = root.appendingPathComponent("fixture-output")
    let cancel = FixtureStaging.CancelController()
    var calls = 0
    let size = FixtureStaging.copyFile(file, to: out, budget: .init(), cancelled: {
        calls += 1
        if calls == 4 { cancel.cancel() }
        return cancel.isCancelled
    })
    let partial = try Data(contentsOf: out)
    require(size == nil && partial.count == 65536, "cancelled writer continued past a chunk")
    let sink = try FileHandle(forWritingTo: out)
    let pngCancel = FixtureStaging.CancelController()
    let png = FixtureStaging.PNGOutput(sink, .init(), pngCancel)
    Data([42]).withUnsafeBytes { bytes in
        require(png.append(bytes.baseAddress!, count: 1) == 1, "PNG consumer refused bytes")
        pngCancel.cancel()
        require(png.append(bytes.baseAddress!, count: 1) == 0 && png.count == 1, "PNG consumer ignored cancel")
    }
    try sink.close()
    let capped = root.appendingPathComponent("too-large")
    require(FixtureStaging.copyFile(file, to: capped, budget: .init(), cancelled: { false }, limit: 100) == nil
            && !FileManager.default.fileExists(atPath: capped.path), "materialized oversized data fallback")

    let batch = FixtureStaging.CancelController(), serial = DispatchQueue(label: "fixture.fallback")
    let first = DispatchSemaphore(value: 0), second = DispatchSemaphore(value: 0)
    var finish: (() -> Void)?
    serial.async {
        FixtureStaging.runFallback(cancel: batch, timedOut: { fatalError("unexpected timeout") }) { callback in
            finish = callback
            first.signal()
            return Progress(totalUnitCount: 1)
        }
    }
    require(first.wait(timeout: .now() + 2) == .success, "provider never started")
    serial.async {
        FixtureStaging.runFallback(cancel: batch, timedOut: { fatalError("unexpected timeout") }) { callback in
            second.signal()
            callback()
            return Progress(totalUnitCount: 1)
        }
    }
    require(second.wait(timeout: .now() + 0.03) == .timedOut, "overlapping fallback loads")
    finish?()
    require(second.wait(timeout: .now() + 2) == .success, "fallback failed to release")
    let stalled = Progress(totalUnitCount: 1)
    var timedOut = false
    FixtureStaging.runFallback(cancel: batch, timedOut: { timedOut = true }, timeout: 0.02) { _ in stalled }
    require(timedOut && batch.isCancelled && stalled.isCancelled, "stalled provider survived deadline")
    batch.loadProvider { _ in fatalError("admitted after timeout") }
    let between = FixtureStaging.CancelController(), lateProgress = Progress(totalUnitCount: 1)
    between.loadProvider { _ in between.cancel(); return lateProgress }
    require(lateProgress.isCancelled, "lost cancellation before provider returned Progress")
    print("PASS file/PNG cancellation, pre-read size limit, one asynchronous fallback, deadline and Progress cancellation")
}


@MainActor
func checkPictureDrop(_ root: URL, socket: NWConnection, gate: LockGate, foreground: UploadForeground) async throws {
    let viewer = StreamClient(), scene = UIWindowScene()
    viewer.connection = socket
    viewer.attachFileScene(scene)
    let sender = viewer.fileSender
    require(viewer.uploadOwner() != nil && !sender.canDrop(in: scene),
            "an older host enabled picture drops or lost ordinary uploads")

    let server = StreamServer(gate: gate), settings = FolderFixture()
    let routing = ConsentFixture(server: server, fileReceiver: HostFileReceiver(server: server, gate: gate))
    let id = ObjectIdentifier(socket), fm = FileManager.default
    let original = root.appendingPathComponent("drop-before"), replacement = root.appendingPathComponent("drop-after")
    for folder in [original, replacement] { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
    routing.remote = settings
    routing.connections = [id: socket]
    routing.fileSendHellos = [id: (socket, true)]
    routing.scopedWindowMode = false
    routing.connectFiles()
    require(settings.setFileFolder(original.path) == nil, "original drop destination")
    guard let route = server.onUpload, let grant = server.uploadGrant(id),
          let list = server.lastList.flatMap({ Wire.decode(WindowList.self, from: $0.payload) }),
          list.hostFileReceive == UploadWire.generation, list.uploadGrant == grant.uuidString
    else { fatalError("supported viewer did not get its host upload grant") }
    let update = viewer.readUploadGrant(list.uploadGrant, offered: true, on: socket)
    viewer.applyFileWireList(on: socket, fileRevision: viewer.fileWireRevision, upload: update)

    func dispatch(_ frame: UploadWire.Frame, admitting grant: UUID) async {
        await withCheckedContinuation { done in
            route(frame, socket, grant, gate.snapshot, foreground) { done.resume() }
        }
    }

    let source = root.appendingPathComponent("picture-drop-provider.txt")
    let bytes = Data("picture drop".utf8)
    try bytes.write(to: source)

    let tmp = fm.temporaryDirectory
    let abandoned = tmp.appendingPathComponent("appshare-drop-\(UUID().uuidString)", isDirectory: true)
    let dropLink = tmp.appendingPathComponent("appshare-drop-\(UUID().uuidString)")
    try fm.createDirectory(at: abandoned, withIntermediateDirectories: false)
    defer {
        try? fm.removeItem(at: abandoned)
        try? fm.removeItem(at: dropLink)
    }
    try bytes.write(to: abandoned.appendingPathComponent("abandoned.txt"))
    try fm.createSymbolicLink(at: dropLink, withDestinationURL: root)

    func delayedProvider(_ type: UTType = .plainText) -> (NSItemProvider, DispatchSemaphore, DispatchSemaphore) {
        let provider = NSItemProvider()
        provider.suggestedName = "from-picture.txt"
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { complete in
            started.signal()
            DispatchQueue.global().async {
                precondition(release.wait(timeout: .now() + 6) == .success)
                complete(source, false, nil)
            }
            return Progress(totalUnitCount: 1)
        }
        return (provider, started, release)
    }

    let (provider, started, release) = delayedProvider(.data)
    let owner = viewer.uploadOwner()!
    require(!sender.canDrop(in: UIWindowScene()), "drop accepted by a foreign scene")
    require(AppleFileSender.dropType(for: provider) == .data, "generic file representation was ignored")
    sender.drop(provider, type: .data, in: scene)
    try await until("drop provider requested") { started.wait(timeout: .now()) == .success }
    require(sender.busy && !sender.needsConfirmation && viewer.sent.isEmpty, "drop failed to reserve the sender while loading")
    scene.activationState = .foregroundInactive
    release.signal()
    try await until("drop confirmation") { sender.needsConfirmation }
    require(!fm.fileExists(atPath: abandoned.path) && fm.fileExists(atPath: source.path)
            && fm.fileExists(atPath: dropLink.path), "drop sweep missed an orphan or followed a symlink")
    sender.confirm()
    require(sender.needsConfirmation && viewer.sent.isEmpty, "drop sent before the original scene was active")
    scene.activationState = .foregroundActive
    require(viewer.canUpload(owner), "fixture changed the original owner")
    sender.confirm()
    try await until("drop offer") { !viewer.sent.isEmpty }
    guard case .offer(let offer) = viewer.sent[0], offer.name == "from-picture.txt", offer.sha256 == digest(bytes),
          offer.uploadGrant == grant
    else { fatalError("drop did not offer the staged file through the Apple sender") }
    await dispatch(viewer.sent[0], admitting: grant)
    guard case .accept(let accept) = server.replies.last, accept.id == offer.id
    else { fatalError("host refused the exact upload grant") }
    sender.receive(.accept(accept), on: socket)
    try await until("bound drop bytes") { viewer.sent.count == 2 }
    await dispatch(viewer.sent[1], admitting: grant)
    guard case .complete(let receipt) = server.replies.last, receipt.savedFolder == original.path,
          try Data(contentsOf: original.appendingPathComponent(offer.name)) == bytes
    else { fatalError("exact grant did not save the original bytes") }
    sender.receive(.complete(receipt), on: socket)
    sender.clear()
    let savedDrop = routing.fileReceiver.status
    guard case .saved = savedDrop else { fatalError("the picture drop left no saved row") }
    print("PASS negotiated picture drop reclaims abandoned staging and saves the original bytes after active confirmation")

    let link = NSItemProvider()
    for type in [UTType.url, .plainText, .data] {
        link.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { _ in
            fatalError("an unsupported web link asked the provider for data")
        }
    }
    require(AppleFileSender.dropType(for: link) == nil, "web link accepted as a file")

    let offerCount = viewer.sent.count
    let (invalidName, invalidStarted, invalidRelease) = delayedProvider(.data)
    invalidName.suggestedName = "../outside.txt"
    sender.drop(invalidName, type: .data, in: scene)
    try await until("invalid-name drop requested") { invalidStarted.wait(timeout: .now()) == .success }
    invalidRelease.signal()
    try await until("invalid-name drop rejected") { !sender.busy }
    require(sender.status == FileTransferIO.PrepareError.invalidName.userMessage
            && !sender.needsConfirmation && viewer.sent.count == offerCount,
            "generic representation with an invalid filename reached confirmation")
    sender.clear()
    print("PASS generic file drop rejects a path instead of a filename")

    let (stale, staleStarted, staleRelease) = delayedProvider()
    sender.drop(stale, type: AppleFileSender.dropType(for: stale)!, in: scene)
    try await until("stale drop provider requested") { staleStarted.wait(timeout: .now()) == .success }
    routing.scopedWindowMode = true    // The picker requests publication, but the fixture holds the list.
    let publishedCount = server.lists.count
    require(settings.setFileFolder(replacement.path) == nil, "idle bound destination change was refused")
    guard let nextGrant = server.uploadGrant(id), nextGrant != grant, server.lists.count == publishedCount,
          routing.pickers == [id], viewer.canUpload(owner)
    else { fatalError("folder replacement did not rotate host admission ahead of list publication") }
    staleRelease.signal()
    try await until("old list still permits confirmation") { sender.needsConfirmation }
    sender.confirm()
    try await until("stale offer on the wire") { viewer.sent.count == offerCount + 1 }
    guard let staleFrame = viewer.sent.last, case .offer(let staleOffer) = staleFrame, staleOffer.uploadGrant == grant
    else { fatalError("drop lost the token it captured before resolving the provider") }
    let replyCount = server.replies.count
    await dispatch(staleFrame, admitting: nextGrant)    // The old frame's header arrived after host rotation.
    let files = try fm.contentsOfDirectory(atPath: replacement.path)
    require(server.replies.count == replyCount && routing.fileReceiver.status == savedDrop && files.isEmpty,
            "stale offer reached the replacement folder")

    let delayedList = routing.listMessages(for: socket).plain
    let advertised = Wire.decode(WindowList.self, from: delayedList.payload)?.uploadGrant
    require(advertised == nextGrant.uuidString, "delayed list did not carry the new grant")
    let changed = viewer.readUploadGrant(advertised, offered: true, on: socket)
    require(!viewer.canUpload(owner) && viewer.uploadOwner() == nil, "old grant survived the new list on the read queue")
    viewer.applyFileWireList(on: socket, fileRevision: viewer.fileWireRevision, upload: changed)
    require(!sender.busy && sender.status == nil && viewer.uploadOwner()?.hostGrant == nextGrant,
            "published replacement retained work from the old drop")
    print("PASS real folder replacement rejects a stale drop before the delayed list and retires it when the list arrives")

    // The host receives the last advertised token after a coalesced lock/unlock, before
    // any coordinator refresh or new list. Exercise the actual main-actor callback.
    gate.set(.screenLocked)
    gate.set(.unlocked)
    let preLockOffer = FileTransfer.Offer(id: UUID().uuidString.lowercased(), name: "pre-lock.txt", size: 1,
                                         sha256: String(repeating: "a", count: 64), uploadGrant: nextGrant)
    await dispatch(.offer(preLockOffer), admitting: nextGrant)
    require(server.replies.count == replyCount && routing.fileReceiver.status == savedDrop && viewer.uploadOwner()?.hostGrant == nextGrant,
            "main admitted the last advertised grant in a different lock epoch")
    print("PASS coalesced lock rejects the old drop at main admission before any host or viewer refresh")
}

@MainActor
final class ConsentFixture {
    struct Route { let fingerprint: Data; let encrypted = true }
    enum KeyStrokes { typealias Device = ObjectIdentifier }
    typealias DepartedInput = (connection: NWConnection, handoff: (connection: NWConnection, key: Data, lock: LockGate.Snapshot)?)
    final class Injector {
        var owner: ObjectIdentifier?
        func transferButtons(from: ObjectIdentifier, to: ObjectIdentifier) { if owner == from { owner = to } }
        func releaseKeys(of device: ObjectIdentifier, revoked: Bool) { if revoked && owner == device { owner = nil } }
    }
    let injector = Injector()
    var revoked = Set<ObjectIdentifier>()
    var inputHellos = Set<ObjectIdentifier>()
    var lockReading: LockPolicy.Reading { lockGate.reading }
    func sessionPaired(_ id: ObjectIdentifier) -> Bool { true }
    let server: StreamServer
    let fileReceiver: HostFileReceiver
    var connections: [ObjectIdentifier: NWConnection] = [:]
    var fileSendHellos: [ObjectIdentifier: (connection: NWConnection, bindsGrant: Bool)] = [:]
    var fileLinks: [ObjectIdentifier: (connection: NWConnection, route: Route, pairedAt: Double)] = [:]
    var routes: [ObjectIdentifier: Route] = [:]
    var scopedWindowMode = true
    var pickers: [ObjectIdentifier] = []
    init(server: StreamServer, fileReceiver: HostFileReceiver) { self.server = server; self.fileReceiver = fileReceiver }
    func publishPicker(_ id: ObjectIdentifier) { pickers.append(id) }

    // The rest of the coordinator `cutOff` reads; the files loop is what these tests watch.
    typealias ClientRoute = Route
    struct BackgroundHold { let route: Route }
    var pickerHandoffRoute: (key: Data, route: Route, controls: Int?)?
    var backgroundHold: BackgroundHold?
    func cancelBackgroundHold() { backgroundHold = nil }
    var endedFileLinks = [NWConnection]()
    func endFileLink(_ connection: NWConnection) { endedFileLinks.append(connection) }
    func markRevoked(_ id: ObjectIdentifier) { revoked.insert(id) }
    var revokedPickerKeys = Set<Data>()
    func revokePickerKeys(_ keys: Set<Data>) { revokedPickerKeys.formUnion(keys) }
    var remote: FolderFixture?
    func uploadFolder(_ connection: NWConnection) -> String? { remote?.fileFolder }
    var lockGate: LockGate { server.lockGate }
    func listMessages(for connection: NWConnection) -> (view: StreamMessage?, plain: StreamMessage, grant: UUID?, lock: LockGate.Snapshot) {
        let lock = lockGate.snapshot
        var list = WindowList(macName: "Fixture Mac", windows: [], active: .none)
        let grant = advertiseUpload(connection, at: lock, in: &list)
        return (nil, StreamMessage(kind: .windowList, timestamp: 0, isKeyframe: false, payload: Wire.encode(list)), grant, lock)
    }
}
