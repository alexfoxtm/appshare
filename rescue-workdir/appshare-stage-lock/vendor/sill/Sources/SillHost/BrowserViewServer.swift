import Foundation
import Network
import StreamProtocol

/// A view-only look at the live selected window from a browser on the Mac's local network.
///
/// Off unless `APPSHARE_BROWSER_VIEW` is set (BrowserViewWire.port(fromSetting:)), or the defaults
/// key `BrowserViewPort` holds a port. It plays the HEVC stream StreamServer already sends to
/// devices, taken in `StreamServer.broadcast` after the lock gate and only when no scoped share
/// restricts the picture to one device, so the browser sees what an unrestricted device would and
/// nothing the lock withholds. It shows the stream only while a device is watching and the Mac
/// encodes. The browser sends nothing back: requests other than the page and its stream are refused,
/// and bytes after the request are read only to notice the browser leaving.
///
/// Access is a 64-hex-digit token in the URL, written with the URL to a file only this user can read
/// (`urlFile`), and only local-network peers are served (BrowserViewWire.isLocalPeer). The page is plain
/// HTTP: anyone who can watch the LAN traffic can read the token and the picture.
final class BrowserViewServer {
    private static let lock = NSLock()
    private static var instance: BrowserViewServer?

    /// The running server, nil while the setting is off. Thread-safe.
    static var shared: BrowserViewServer? {
        lock.lock(); defer { lock.unlock() }
        return instance
    }

    /// Starts the one server of this process when the setting is on (later calls only update how it
    /// asks for a keyframe: StreamServer's `onKeyframeNeeded`, on StreamServer's queue). Thread-safe.
    static func startIfEnabled(requestKeyframe: @escaping () -> Void) {
        lock.lock(); defer { lock.unlock() }
        if let instance { instance.setKeyframeRequest(requestKeyframe); return }
        let env = ProcessInfo.processInfo.environment["APPSHARE_BROWSER_VIEW"]
        let stored = UserDefaults.standard.object(forKey: "BrowserViewPort").map { "\($0)" }
        guard let port = BrowserViewWire.port(fromSetting: env ?? stored) else { return }
        let server = BrowserViewServer(port: port, token: BrowserViewWire.makeToken(), requestKeyframe: requestKeyframe)
        guard server.start() else { return }
        instance = server
    }

    /// Whether a picture of StreamServer's broadcast is one the browser may show: the selected window,
    /// or the placeholder that replaces it while the Mac is locked. Never a display, a mirror or a
    /// verified surface.
    static func admits(_ picture: LockPolicy.Picture?) -> Bool {
        switch picture {
        case nil, .window?, .placeholder?: return true
        case .display?, .verifiedSurface?, .mirror?: return false
        }
    }

    private final class Viewer {
        let connection: NWConnection
        var timeline = BrowserViewWire.Timeline()
        var pacing = BrowserViewWire.Pacing()
        var unsent = 0
        var initSent: Data?
        var lastSentAt = Date.distantPast
        var received = 0
        init(connection: NWConnection) { self.connection = connection }
    }

    private let queue = DispatchQueue(label: "appshare.browser-view")
    private let port: UInt16
    private let token: String
    private var listener: NWListener?
    private var requestKeyframe: () -> Void
    private var viewers: [ObjectIdentifier: Viewer] = [:]
    private var pending: Set<ObjectIdentifier> = []
    private var latest: (codec: String, segment: Data, nalLength: Int)?
    private var lastKeyframeRequest = 0.0
    private var keepalive: DispatchSourceTimer?

    private init(port: UInt16, token: String, requestKeyframe: @escaping () -> Void) {
        self.port = port
        self.token = token
        self.requestKeyframe = requestKeyframe
    }

    private func setKeyframeRequest(_ request: @escaping () -> Void) {
        queue.async { self.requestKeyframe = request }
    }

    /// Where the page's URL is written: the user's own temporary folder, mode 0600.
    static var urlFile: URL { FileManager.default.temporaryDirectory.appendingPathComponent("appshare-browser-view.url") }

    private func start() -> Bool {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let nwPort = NWEndpoint.Port(rawValue: port), let l = try? NWListener(using: params, on: nwPort) else {
            print("Browser view: port \(port) unavailable; off.")
            return false
        }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.stateUpdateHandler = { [port] state in
            if case .failed(let e) = state { print("Browser view: listener on port \(port) failed (\(e)).") }
        }
        listener = l
        l.start(queue: queue)
        let host = ProcessInfo.processInfo.hostName
        let url = "http://\(host):\(port)/\(token)/\n"
        let file = Self.urlFile
        FileManager.default.createFile(atPath: file.path, contents: Data(url.utf8), attributes: [.posixPermissions: 0o600])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        print("Browser view: listening on port \(port); the page's address is in \(file.path).")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in self?.sweep() }
        timer.resume()
        keepalive = timer
        return true
    }

    /// Thread-safe. A `.parameterSets` or `.frame` message StreamServer let through its gates.
    /// `release` runs a frame's sends only while those gates still admit it when it leaves this queue
    /// (BrowserViewWire.releaseFrame), and returns whether it did; the lock or a scoped share may have
    /// begun while the frame waited here.
    func offer(_ message: StreamMessage, release: @escaping (_ send: () -> Void) -> Bool) {
        queue.async { [self] in
            switch message.kind {
            case .parameterSets:
                guard let ps = ParameterSets(encoded: message.payload), let made = BrowserViewWire.initSegment(ps) else { return }
                if latest?.segment != made.segment { latest = (made.codec, made.segment, ps.nalUnitHeaderLength) }
            case .frame:
                guard !viewers.isEmpty, let latest,
                      let sample = BrowserViewWire.normalizedSample(message.payload, nalLength: latest.nalLength) else { return }
                var wantKeyframe = false
                // This queue is held until release returns, so the viewers are touched by nothing else.
                let sent = release {
                    for viewer in viewers.values {
                        if viewer.initSent != latest.segment {
                            send(BrowserViewWire.initRecord(codec: latest.codec, segment: latest.segment), to: viewer)
                            viewer.initSent = latest.segment
                            viewer.pacing.waitingForKeyframe = true
                        }
                        guard viewer.pacing.admit(keyframe: message.isKeyframe, unsent: viewer.unsent) else {
                            if viewer.pacing.waitingForKeyframe { wantKeyframe = true }
                            continue
                        }
                        let t = viewer.timeline.next(timestamp: message.timestamp)
                        let segment = BrowserViewWire.mediaSegment(sequence: t.sequence, decodeTime: t.decode, duration: t.duration,
                                                                   keyframe: message.isKeyframe, sample: sample)
                        send(BrowserViewWire.record(BrowserViewWire.recordMedia, segment), to: viewer)
                    }
                }
                guard sent else {
                    // Dropped: the frames after it cannot be decoded without it.
                    for viewer in viewers.values { viewer.pacing.waitingForKeyframe = true }
                    return
                }
                if wantKeyframe { askKeyframe() }
            default:
                return
            }
        }
    }

    /// On `queue`: at most one keyframe request a second.
    private func askKeyframe() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastKeyframeRequest >= 1 else { return }
        lastKeyframeRequest = now
        requestKeyframe()
    }

    // MARK: Connections (on `queue`)

    private func accept(_ c: NWConnection) {
        guard Self.isLocal(c.endpoint), pending.count < 16 else { c.cancel(); return }
        let id = ObjectIdentifier(c)
        pending.insert(id)
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.forget(c)
            default: break
            }
        }
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.pending.contains(id) else { return }
            c.cancel()
        }
        readHead(c, buffer: Data())
    }

    private static func isLocal(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let a): return BrowserViewWire.isLocalPeer([UInt8](a.rawValue))
        case .ipv6(let a): return BrowserViewWire.isLocalPeer([UInt8](a.rawValue))
        default: return false
        }
    }

    private func readHead(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: BrowserViewWire.maxRequestHead) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.pending.remove(ObjectIdentifier(c))
                self.answer(c, head: buffer[buffer.startIndex..<end.upperBound])
            } else if error != nil || done || buffer.count >= BrowserViewWire.maxRequestHead {
                c.cancel()
            } else {
                self.readHead(c, buffer: buffer)
            }
        }
    }

    private func answer(_ c: NWConnection, head: Data) {
        switch BrowserViewWire.route(head: head, token: token) {
        case .page:
            let body = Data(BrowserViewPage.html.utf8)
            finish(c, BrowserViewWire.responseHead(status: "200 OK", contentType: "text/html; charset=utf-8",
                                                   contentLength: body.count,
                                                   extra: [BrowserViewWire.pageSecurityPolicy]) + body)
        case .stream:
            guard viewers.count < BrowserViewWire.maxViewers else {
                finish(c, BrowserViewWire.responseHead(status: "503 Service Unavailable", contentType: nil, contentLength: 0))
                return
            }
            let viewer = Viewer(connection: c)
            viewers[ObjectIdentifier(c)] = viewer
            send(BrowserViewWire.responseHead(status: "200 OK", contentType: "application/octet-stream", contentLength: nil), to: viewer)
            if let latest {
                send(BrowserViewWire.initRecord(codec: latest.codec, segment: latest.segment), to: viewer)
                viewer.initSent = latest.segment
            }
            send(BrowserViewWire.statusRecord("Waiting for the Mac to share a window…"), to: viewer)
            lastKeyframeRequest = 0
            askKeyframe()
            drain(viewer)
            print("Browser view: a browser started watching (\(viewers.count) now).")
        case .badMethod:
            finish(c, BrowserViewWire.responseHead(status: "405 Method Not Allowed", contentType: nil, contentLength: 0, extra: ["Allow: GET"]))
        case .notFound:
            finish(c, BrowserViewWire.responseHead(status: "404 Not Found", contentType: nil, contentLength: 0))
        case .badRequest:
            finish(c, BrowserViewWire.responseHead(status: "400 Bad Request", contentType: nil, contentLength: 0))
        }
    }

    /// Reads and discards what a watching browser sends, only to notice it leave; more than 64 KB ends it.
    private func drain(_ viewer: Viewer) {
        viewer.connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self, weak viewer] data, _, done, error in
            guard let self, let viewer else { return }
            viewer.received += data?.count ?? 0
            if error != nil || done || viewer.received > 64 << 10 { viewer.connection.cancel(); return }
            self.drain(viewer)
        }
    }

    private func finish(_ c: NWConnection, _ data: Data) {
        c.send(content: data, completion: .contentProcessed { _ in c.cancel() })
    }

    private func send(_ data: Data, to viewer: Viewer) {
        viewer.unsent += data.count
        viewer.lastSentAt = Date()
        viewer.connection.send(content: data, completion: .contentProcessed { [weak self, weak viewer] error in
            guard let self, let viewer else { return }
            self.queue.async {
                viewer.unsent -= data.count
                if error != nil { viewer.connection.cancel() }
            }
        })
    }

    private func forget(_ c: NWConnection) {
        let id = ObjectIdentifier(c)
        pending.remove(id)
        if viewers.removeValue(forKey: id) != nil {
            print("Browser view: a browser stopped watching (\(viewers.count) now).")
        }
    }

    /// Every 5 s: a status record to a browser sent nothing for that long, so a peer that went away
    /// without closing is noticed when its send fails.
    private func sweep() {
        let now = Date()
        for viewer in viewers.values where now.timeIntervalSince(viewer.lastSentAt) >= 5 {
            send(BrowserViewWire.statusRecord(latest == nil ? "Waiting for the Mac to share a window…"
                                                            : "The window has not changed."), to: viewer)
        }
    }
}
