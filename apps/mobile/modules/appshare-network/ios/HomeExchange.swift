import Foundation
import Network

// All protocol events run on the same writer as Network. The UI can revoke
// the request synchronously even while the writer is staging a file.
final class HomeExchange: @unchecked Sendable {
    private let queue = PairedMacs.store.boundary
    private let lifetime: LANRouteLifetime
    private let lease: LANEnrollmentLease
    private let owner: LANPairing.Owner
    private let prompt: @MainActor (LANPairing.Prompt) -> Void
    private let completion: @MainActor ([String: String]) -> Void
    private var before: HomePairingStore.Snapshot?
    private var session: LANAuthenticatedSession?
    private var dial: Task<Void, Never>?
    private var alarm: DispatchWorkItem?
    private var transaction: LANPairing?
    private var failure = "wrong-code"
    private var bound: LANBoundRoute?

    init(lifetime: LANRouteLifetime, lease: LANEnrollmentLease,
         prompt: @escaping @MainActor (LANPairing.Prompt) -> Void,
         completion: @escaping @MainActor ([String: String]) -> Void) {
        self.lifetime = lifetime
        self.lease = lease
        owner = .init(attempt: UUID(), observation: lease.id, tag: lease.hit.tag)
        self.prompt = prompt
        self.completion = completion
    }

    private var current: Bool { lifetime.isCurrent && lease.isCurrent && bound?.isCurrent == true }

    func start(qr: Data) {
        start { owner, ports, accepted in
            LANPairing(owner: owner, qr: qr, ports: ports, start: accepted)
        }
    }

    /// The typed 6-digit code: same Mac, then the code, then the six-digit
    /// comparison, then Trust on the Mac. The Mac's key is learned from TLS
    /// and bound by the PAKE, so there is no pin to dial with.
    func start(code: String) {
        start { owner, ports, accepted in
            LANPairing(owner: owner, code: code, ports: ports, start: accepted)
        }
    }

    private func start(make: @escaping (LANPairing.Owner, LANPairing.Ports, UInt64) -> LANPairing?) {
        let accepted = PairingClock.now()
        queue.async { [self] in
            guard lifetime.isCurrent, lease.isCurrent, LANRoute.isPairingInterface(lease.interface.type),
                  let route = LANBoundRoute(lease) else { return finish(.cancelled) }
            bound = route
            let ports = LANPairing.Ports(now: PairingClock.now, alarm: { [weak self] _, until in
                self?.schedule(until)
            }, current: { [weak self] source in
                self?.owner == source && self?.current == true
            }, preflight: { [weak self] _, id, deadline in
                self?.prepare(id, deadline: deadline)
            }, preflightCode: { [weak self] _, deadline in
                self?.prepareCode(deadline: deadline)
            }, admitCode: { [weak self] _, id, pin, deadline in
                self?.admitCode(id, pin: pin, deadline: deadline) ?? false
            }, channel: { [weak self] _, command in
                self?.channel(command)
            }, prompt: { [weak self] _, event in
                DispatchQueue.main.async { self?.prompt(event) }
            }, enqueueCommit: { [weak self] _ in
                self?.enqueue(.commitReady)
            }, commit: { [weak self] _, record, deadline in
                guard let self, let before = self.before else { return false }
                return HomePairingStore.shared.save(record, from: before) {
                    self.current && PairingClock.now() < deadline
                }
            }, release: { [weak self] _, result in self?.finish(result) })
            guard let exchange = make(owner, ports, accepted) else { return finish(.failed) }
            transaction = exchange
            exchange.start()
        }
    }

    func enqueue(_ event: LANPairing.Event) {
        queue.async { [self] in transaction?.receive(event, from: owner) }
    }

    private func schedule(_ until: UInt64?) {
        alarm?.cancel()
        alarm = nil
        guard let until else { return }
        let item = DispatchWorkItem { [weak self] in self?.enqueue(.alarm) }
        alarm = item
        queue.asyncAfter(deadline: DispatchTime(uptimeNanoseconds: until), execute: item)
    }

    private func prepare(_ id: String, deadline: UInt64) {
        do {
            let (snapshot, identity) = try HomePairingStore.shared.prepare(id) {
                self.current && PairingClock.now() < deadline
            }
            before = snapshot
            enqueue(.prepared(deviceDigest: identity.fingerprint))
            return
        } catch HomePairingStore.Fault.duplicate { failure = "duplicate" }
        catch HomePairingStore.Fault.continuity { failure = "re-pair-required" }
        catch HomePairingStore.Fault.locked { failure = "locked" }
        catch { failure = "unavailable" }
        enqueue(.failed)
    }

    /// The typed code's first step: this phone's key, before the Mac is known.
    private func prepareCode(deadline: UInt64) {
        do {
            let identity = try HomePairingStore.shared.identityForPairing {
                self.current && PairingClock.now() < deadline
            }
            enqueue(.prepared(deviceDigest: identity.fingerprint))
        } catch HomePairingStore.Fault.continuity { failure = "re-pair-required"; enqueue(.failed) }
        catch HomePairingStore.Fault.locked { failure = "locked"; enqueue(.failed) }
        catch { failure = "unavailable"; enqueue(.failed) }
    }

    /// After TLS proved the Mac: run the store's admission for this exact pin.
    private func admitCode(_ id: String, pin: Data, deadline: UInt64) -> Bool {
        do {
            let (snapshot, _) = try HomePairingStore.shared.prepare(id) {
                self.current && PairingClock.now() < deadline
            }
            before = snapshot
            return true
        } catch HomePairingStore.Fault.duplicate { failure = "duplicate" }
        catch HomePairingStore.Fault.continuity { failure = "re-pair-required" }
        catch HomePairingStore.Fault.locked { failure = "locked" }
        catch { failure = "unavailable" }
        return false
    }

    private func channel(_ command: LANPairing.Channel) {
        switch command {
        case let .dial(pin, device, sni, alpn, until):
            guard sni == PairingWire.serverName, alpn == PairingWire.pairingALPN else { return enqueue(.failed) }
            dial = Task { [weak self, lease, lifetime] in
                do {
                    let ready = try await LANSessionOpener.pair(lease: lease, pin: pin, digest: device, until: until) {
                        lifetime.isCurrent && lease.isCurrent
                    }
                    guard let self else { ready.close(); return }
                    self.queue.async {
                        guard self.transaction != nil, self.current, ready.connectionIfCurrent() != nil,
                              let tls = ready.pairingTLS else { ready.close(); self.enqueue(.failed); return }
                        self.session = ready
                        self.transaction?.receive(.ready(tls), from: self.owner)
                    }
                } catch { self?.enqueue(.failed) }
            }
        case .sendProof(let frame), .sendAnswer(let frame):
            guard current, let connection = session?.connectionIfCurrent() else { return enqueue(.failed) }
            let event: LANPairing.Event
            if case .sendProof = command { event = .proofSent } else { event = .answerSent }
            connection.send(content: frame, completion: .contentProcessed { [weak self] error in
                self?.enqueue(error == nil ? event : .failed)
            })
        case .readExactly(let count):
            guard (1...4096).contains(count), current, let connection = session?.connectionIfCurrent()
            else { return enqueue(.failed) }
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, end, error in
                guard error == nil, let data, data.count == count else { self?.enqueue(.failed); return }
                self?.enqueue(.received(data))
                if end { self?.enqueue(.eof) }
            }
        case .close:
            dial?.cancel()
            dial = nil
            session?.close()
            session = nil
        }
    }

    private func finish(_ result: LANPairing.Outcome) {
        transaction = nil
        before = nil
        bound = nil
        let reply: [String: String]
        switch result {
        case .saved(let id): reply = ["status": "saved", "macId": id]
        case .cancelled: reply = lifetime.isCurrent ? ["status": "failed", "code": "route-lost"] : ["status": "cancelled"]
        case .declined: reply = ["status": "failed", "code": "declined"]
        case .expired: reply = ["status": "failed", "code": "expired"]
        case .unconfirmed: reply = ["status": "failed", "code": "unconfirmed"]
        case .failed: reply = ["status": "failed", "code": failure]
        }
        DispatchQueue.main.async { [completion] in completion(reply) }
    }

    deinit { session?.close(); dial?.cancel(); alarm?.cancel() }
}
