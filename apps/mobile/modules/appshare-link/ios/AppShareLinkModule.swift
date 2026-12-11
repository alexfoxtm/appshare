import ExpoModulesCore
import Foundation

/// Session bookkeeping for the AppShare link transport. Requests and
/// subscriptions are multiplexed by an integer id over one framed TLS
/// connection.
private final class LinkSessions {
    private struct Session {
        let transport: LinkTransport
        var subscriptions: [Int: String] = [:]
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "dev.appshare.link")
    private var sessions: [String: Session] = [:]
    private var pending: [String: [Int: Promise]] = [:]
    private var nextId = 0
    private let emit: (String, [String: Any]) -> Void

    init(emit: @escaping (String, [String: Any]) -> Void) {
        self.emit = emit
    }

    func open(_ request: String, promise: Promise) {
        guard let data = request.data(using: .utf8),
              let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let peer = body["peer"] as? String,
              let port = body["port"] as? Int, port > 0, port <= 65_535,
              let handle = body["handle"] as? String,
              let proofValues = body["proof"] as? [Int], proofValues.count == 32,
              proofValues.allSatisfy({ $0 >= 0 && $0 <= 255 }),
              let appId = body["appId"] as? String,
              let macKey = body["macKey"] as? String
        else {
            promise.resolve(envelope(ok: false, error: "invalid-request"))
            return
        }
        guard let record = LinkPairings.load(appId: appId), record.peer == peer else {
            promise.resolve(envelope(ok: false, error: "not-paired"))
            return
        }
        guard LinkConstantTime.equal(record.fingerprint, macKey) else {
            promise.resolve(envelope(ok: false, error: "identity-mismatch"))
            return
        }
        let proof = ProofToken(Data(proofValues.map { UInt8($0) }))
        let sessionId = UUID().uuidString
        Task {
            do {
                let transport = try await LinkTransport.open(
                    port: UInt16(port),
                    proof: proof,
                    expectedFingerprint: record.fingerprint,
                    identity: record.identity,
                    queue: queue,
                    onFrame: { [weak self] frame in self?.receive(session: sessionId, frame: frame) },
                    onEnd: { [weak self] in self?.end(session: sessionId) }
                )
                lock.lock()
                sessions[sessionId] = Session(transport: transport)
                pending[sessionId] = [:]
                lock.unlock()
                promise.resolve(envelope(ok: true, extra: [
                    "session": sessionId,
                    "macKey": record.fingerprint,
                    "port": port,
                    "handle": handle,
                ]))
                // Published first, so an immediate EOF reaches this handle.
                transport.start()
            } catch LinkError.alpnRefused {
                promise.resolve(envelope(ok: false, error: "alpn-refused"))
            } catch LinkError.identityMismatch {
                promise.resolve(envelope(ok: false, error: "identity-mismatch"))
            } catch LinkError.identityUnverified {
                promise.resolve(envelope(ok: false, error: "identity-unverified"))
            } catch LinkError.timeout {
                promise.resolve(envelope(ok: false, error: "timeout"))
            } catch LinkError.bridgeRefused {
                promise.resolve(envelope(ok: false, error: "bridge-refused"))
            } catch {
                promise.resolve(envelope(ok: false, error: "tls-failed"))
            }
        }
    }

    func request(session: String, request: String, promise: Promise) {
        guard let body = requestBody(request) else {
            promise.resolve(envelope(ok: false, error: "invalid-request"))
            return
        }
        lock.lock()
        guard sessions[session] != nil else {
            lock.unlock()
            promise.resolve(envelope(ok: false, error: "session-closed"))
            return
        }
        nextId += 1
        let id = nextId
        pending[session]?[id] = promise
        lock.unlock()
        do {
            try sendFrame(session: session, object: ["id": id, "method": body["method"] ?? "", "payload": body["payload"] ?? NSNull()])
        } catch {
            lock.lock()
            pending[session]?.removeValue(forKey: id)
            lock.unlock()
            promise.resolve(envelope(ok: false, error: "session-closed"))
        }
    }

    func subscribe(session: String, subscription: String, request: String) {
        guard let body = requestBody(request) else { return }
        lock.lock()
        guard sessions[session] != nil else {
            lock.unlock()
            emit("onEvent", [
                "session": session,
                "subscription": subscription,
                "event": "{\"ok\":false,\"error\":\"session-closed\",\"end\":true}",
            ])
            return
        }
        nextId += 1
        let id = nextId
        sessions[session]?.subscriptions[id] = subscription
        lock.unlock()
        var object: [String: Any] = ["id": id, "method": body["method"] ?? "", "payload": body["payload"] ?? NSNull(), "stream": true]
        do {
            try sendFrame(session: session, object: object)
        } catch {
            lock.lock()
            sessions[session]?.subscriptions.removeValue(forKey: id)
            lock.unlock()
        }
        object.removeAll()
    }

    func unsubscribe(session: String, subscription: String) {
        lock.lock()
        let id = sessions[session]?.subscriptions.first(where: { $0.value == subscription })?.key
        if let id { sessions[session]?.subscriptions.removeValue(forKey: id) }
        lock.unlock()
        guard let id else { return }
        try? sendFrame(session: session, object: ["id": id, "cancel": true])
    }

    func close(_ session: String, promise: Promise) {
        lock.lock()
        let entry = sessions.removeValue(forKey: session)
        let waiting = pending.removeValue(forKey: session) ?? [:]
        lock.unlock()
        entry?.transport.close()
        for promise in waiting.values {
            promise.resolve(envelope(ok: false, error: "session-closed"))
        }
        promise.resolve(envelope(ok: true))
    }

    private func requestBody(_ request: String) -> [String: Any]? {
        guard let data = request.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func sendFrame(session: String, object: [String: Any]) throws {
        lock.lock()
        let transport = sessions[session]?.transport
        lock.unlock()
        guard let transport,
              let data = try? JSONSerialization.data(withJSONObject: object)
        else { throw LinkError.closed }
        try transport.send(data)
    }

    private func receive(session: String, frame: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
              let id = object["id"] as? Int
        else { return }
        lock.lock()
        let subscription = sessions[session]?.subscriptions[id]
        let promise = pending[session]?.removeValue(forKey: id)
        if object["end"] as? Bool == true {
            sessions[session]?.subscriptions.removeValue(forKey: id)
        }
        lock.unlock()
        let isEnd = object["end"] as? Bool == true
        var reply: [String: Any] = ["ok": object["ok"] as? Bool ?? isEnd]
        if let value = object["reply"] { reply["reply"] = value }
        if let error = object["error"] { reply["error"] = error }
        if isEnd { reply["end"] = true }
        let encoded = (try? JSONSerialization.data(withJSONObject: reply))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{\"ok\":false,\"error\":\"invalid-reply\"}"
        if let promise {
            promise.resolve(encoded)
        } else if let subscription {
            emit("onEvent", ["session": session, "subscription": subscription, "event": encoded])
        }
    }

    private func end(session: String) {
        lock.lock()
        let entry = sessions.removeValue(forKey: session)
        let waiting = pending.removeValue(forKey: session) ?? [:]
        lock.unlock()
        entry?.transport.close()
        for promise in waiting.values {
            promise.resolve(envelope(ok: false, error: "session-closed"))
        }
        let subscriptions = entry.map { Array($0.subscriptions.values) } ?? []
        for subscription in subscriptions {
            emit("onEvent", [
                "session": session,
                "subscription": subscription,
                "event": "{\"ok\":false,\"error\":\"session-closed\",\"end\":true}",
            ])
        }
        // Session-level terminal signal, even with no subscription.
        emit("onEvent", [
            "session": session,
            "subscription": "",
            "event": "{\"ok\":false,\"error\":\"session-closed\",\"end\":true}",
        ])
    }

    private func envelope(ok: Bool, error: String? = nil, extra: [String: Any] = [:]) -> String {
        var object: [String: Any] = ["ok": ok]
        if let error { object["error"] = error }
        for (key, value) in extra { object[key] = value }
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{\"ok\":false}".utf8)
        return String(data: data, encoding: .utf8) ?? "{\"ok\":false}"
    }
}

public final class AppShareLinkModule: Module {
    private lazy var sessions = LinkSessions { [weak self] event, payload in
        self?.sendEvent(event, payload)
    }

    public func definition() -> ModuleDefinition {
        Name("AppShareLink")
        Events("onEvent")

        AsyncFunction("open") { (request: String, promise: Promise) in
            sessions.open(request, promise: promise)
        }
        AsyncFunction("request") { (session: String, request: String, promise: Promise) in
            sessions.request(session: session, request: request, promise: promise)
        }
        Function("subscribe") { (session: String, subscription: String, request: String) in
            sessions.subscribe(session: session, subscription: subscription, request: request)
        }
        Function("unsubscribe") { (session: String, subscription: String) in
            sessions.unsubscribe(session: session, subscription: subscription)
        }
        AsyncFunction("close") { (session: String, promise: Promise) in
            sessions.close(session, promise: promise)
        }
    }
}
