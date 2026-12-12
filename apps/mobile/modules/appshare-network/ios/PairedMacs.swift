import Foundation

// Minimal paired-Mac store for the 0.7.0 Apple bridge. It keeps only the
// public pin (base64url SHA-256 of the Mac's SPKI), the stable peer ID, the
// derived Mac ID, the recognition key and the display label: never the device
// key, the dial/close tokens or the raw QR secret. A record is persisted only
// after the Mac's kind-20 proof verifies on the pinned session and the
// comparison lifecycle accepts; an unverified peer is rejected and a failed or
// denied pairing resets any staged secret without writing.
//
// The 318 list is a read-only Home overlay. Never copy it to the embedded
// Network store or infer a Network peer from a pin, name or Bonjour row.
//
// Pure (Foundation only) so the offline proof calls this exact code.

/// One verified pairing: the stable embedded-network peer, the Mac ID derived
/// from its pin, the pin itself, the recognition key and the chooser label.
/// Public so the cross-pod session seam can carry the saved list; every field
/// is stable IDs, the public pin or a label — never secrets.
public struct PairedMac: Codable, Equatable {
    /// Empty for Home-only rows. An empty string is never a Network peer.
    public var peer: String
    var legacyPairedAt: Date?
    /// `MacID.make(fingerprint)`: keyed by the pin, never by name.
    public var macID: String
    /// base64url SHA-256 of the Mac's SPKI (the pin). Canonical: no padding.
    public var fingerprint: String
    /// base64url of 32 bytes that resolve the Mac's Bonjour TXT tag. Checked
    /// at save; sent nowhere else.
    public var recognitionKey: String
    /// Display label only; never authorization.
    public var name: String

    public init(peer: String, macID: String, fingerprint: String, recognitionKey: String, name: String) {
        self.peer = peer; self.macID = macID; self.fingerprint = fingerprint
        self.recognitionKey = recognitionKey; self.name = name
    }
}

/// What a pairing attempt found. `saved` is the only path that writes.
enum PairingSaveDecision: Equatable {
    /// Host proof verified and accepted: persist `mac`.
    case saved(PairedMac)
    /// Refuse: peer mismatch, pin mismatch, unverified proof, denial, or a
    /// saved conflict. Nothing is written.
    case rejected(String)
}

enum PairedMacs {
    static let storageKey = "AppShare.networkPairedMacs"
    static let cap = 16
    static let retiredKey = "AppShare.retiredHomeMacIDs"

    struct SavedMac318: Decodable {
        struct Address: Decodable {
            let host, kind, via: String
            let port: Int?
        }
        let macID, fingerprint, name, recognitionKey, method: String
        let remotePort: Int
        let addresses: [Address]
        let infoIssuedAt: Double
        let pairedAt: Date
        let embeddedPeerID: String?
        let revoked, newKey: Bool?

        static func read(_ text: String?) -> [Self] {
            guard let text else { return [] }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            guard let rows = try? decoder.decode([Self].self, from: Data(text.utf8)),
                  rows.count <= cap else { return [] }
            return rows
        }

        var home: PairedMac? {
            guard revoked != true, newKey != true, ["qr", "code", "cable"].contains(method),
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            var mac = PairedMac(peer: "", macID: macID, fingerprint: fingerprint,
                                recognitionKey: recognitionKey, name: name)
            mac.legacyPairedAt = pairedAt
            return isValid(mac) ? mac : nil
        }
    }

    final class Authorization: @unchecked Sendable {
        let record: PairedMac
        fileprivate let lifetime = LANRouteLifetime()

        fileprivate init(_ record: PairedMac) { self.record = record }
        var isCurrent: Bool { lifetime.isCurrent }

        func observeRevocation(_ close: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? {
            lifetime.observe(close)
        }
    }

    final class Publication: @unchecked Sendable {
        private struct CaptureRetirement {
            let owner: Thread
            let completed = DispatchGroup()
            let callbacks: [@Sendable () -> Void]

            init(_ callbacks: [@Sendable () -> Void]) {
                self.owner = Thread.current
                self.callbacks = callbacks
                completed.enter()
            }
        }

        private let lock = NSLock()
        private var revision: UInt64 = 0
        private var text: String?
        private var records: [PairedMac] = []
        private var authorizations: [Authorization] = []
        private var captureRetirements: [UUID: CaptureRetirement] = [:]

        func capture(legacy: (String?) -> [PairedMac] = { _ in [] }, persistedText: () -> String?) -> [Authorization] {
            while true {
                let before = lock.withLock { revision }
                let persisted = persistedText()
                let home = legacy(persisted)
                let result: ([Authorization], (UUID, CaptureRetirement)?)? = lock.withLock {
                    guard revision == before else { return nil }
                    revision &+= 1
                    if let text, persisted == text, records.filter({ $0.legacyPairedAt != nil }) == home {
                        let prior = authorizations
                        authorizations = records.map { record in
                            prior.first { $0.record == record } ?? Authorization(record)
                        }
                        return (authorizations, nil)
                    }
                    // During the write gap, an exact row found in both
                    // versions keeps its previous authorization.
                    let present = PairedMacs.decode(persisted) + home
                    let removed = authorizations.filter { !present.contains($0.record) }
                    authorizations.removeAll { !present.contains($0.record) }
                    let callbacks = removed.flatMap { $0.lifetime.invalidate() }
                    guard !callbacks.isEmpty else { return (authorizations, nil) }
                    let id = UUID()
                    let retirement = CaptureRetirement(callbacks)
                    captureRetirements[id] = retirement
                    return (authorizations, (id, retirement))
                }
                guard let (captured, pending) = result else { continue }
                if let (id, retirement) = pending {
                    retirement.callbacks.forEach { $0() }
                    lock.withLock { _ = captureRetirements.removeValue(forKey: id) }
                    retirement.completed.leave()
                }
                return captured
            }
        }

        func publish(_ records: [PairedMac], text: String) {
            let (callbacks, joins) = lock.withLock {
                revision &+= 1
                let prior = authorizations
                authorizations = prior.filter { records.contains($0.record) }
                self.records = records
                self.text = text
                let callbacks = prior.filter { !records.contains($0.record) }
                    .flatMap { $0.lifetime.invalidate() }
                // A closer that reenters publication cannot wait for its
                // own capture. The production closers never write the store.
                let reentrant = captureRetirements.values.contains { $0.owner === Thread.current }
                let joins = reentrant ? [] : captureRetirements.values.map(\.completed)
                return (callbacks, joins)
            }
            callbacks.forEach { $0() }
            joins.forEach { $0.wait() }
        }
    }

    enum HomeOwner: Sendable {
        case saved(Authorization)
        case unavailable
        case identityUnavailable
    }

    /// All native modules share one store. A mutation always reads the latest
    /// persisted list while holding this boundary.
    final class Store: @unchecked Sendable {
        let boundary = DispatchQueue(label: "dev.appshare.network-boundary")
        private let read: @Sendable () -> String?
        private let write: @Sendable (String) -> Void
        private let publication = Publication()
        private let readLegacy: @Sendable () -> String?
        private let retired: @Sendable () -> Set<String>
        private let retire: @Sendable (Set<String>) -> Void
        private var didReconcileRestore = false
        var protectsHome = false

        init(read: @escaping @Sendable () -> String?, write: @escaping @Sendable (String) -> Void,
             readLegacy: @escaping @Sendable () -> String? = { nil },
             retired: @escaping @Sendable () -> Set<String> = { [] },
             retire: @escaping @Sendable (Set<String>) -> Void = { _ in }) {
            self.read = read
            self.write = write
            self.readLegacy = readLegacy
            self.retired = retired
            self.retire = retire
        }

        private func legacyHome(_ network: [PairedMac]) -> [PairedMac] {
            let ignored = retired()
            guard !ignored.contains("*") else { return [] }
            let rows = SavedMac318.read(readLegacy())
            return rows.compactMap { row in
                guard !ignored.contains(row.macID),
                      rows.filter({ $0.macID == row.macID }).count == 1,
                      !network.contains(where: { $0.macID == row.macID || $0.peer == row.embeddedPeerID })
                else { return nil }
                return row.home
            }
        }

        func loadLocked(identityKnownMissing: () -> Bool) -> [PairedMac] {
            dispatchPrecondition(condition: .onQueue(boundary))
            let records = PairedMacs.decode(read())
            guard !protectsHome, !didReconcileRestore else { return records }
            didReconcileRestore = true
            if (!records.isEmpty || readLegacy() != nil) && identityKnownMissing() {
                resetLocked()
                return []
            }
            return records
        }

        func chooserLocked(identityKnownMissing: () -> Bool, hasIdentity: () -> Bool) -> [PairedMac] {
            let network = loadLocked(identityKnownMissing: identityKnownMissing)
            let home = legacyHome(network)
            return !home.isEmpty && hasIdentity() ? network + home : network
        }

        func beforeIdentityCreationLocked() {
            dispatchPrecondition(condition: .onQueue(boundary))
            if !PairedMacs.decode(read()).isEmpty || !legacyHome([]).isEmpty { resetLocked() }
        }

        func resetLocked() {
            dispatchPrecondition(condition: .onQueue(boundary))
            publication.publish([], text: "[]")
            retire(["*"])
            write("[]")
        }

        func persistLocked(_ records: [PairedMac], forgetting peer: String? = nil) {
            dispatchPrecondition(condition: .onQueue(boundary))
            let persisted = PairedMacs.encode(records)
            let network = PairedMacs.decode(persisted)
            // Shadowed 318 pairings must stay retired after Forget, replacement or eviction.
            let previous = PairedMacs.decode(read())
            let shadowed = SavedMac318.read(readLegacy()).filter { row in
                (peer != nil && row.embeddedPeerID == peer) ||
                (previous + network).contains { $0.macID == row.macID || $0.peer == row.embeddedPeerID }
            }
            let ids = Set(shadowed.map(\.macID))
            let home = legacyHome(network).filter { !ids.contains($0.macID) }
            publication.publish(network + home, text: persisted)
            if !ids.isEmpty { retire(retired().union(ids)) }
            write(persisted)
        }

        func captureAuthorizations() -> [Authorization] {
            publication.capture(legacy: { self.legacyHome(PairedMacs.decode($0)) },
                                persistedText: { self.read() ?? "[]" })
        }

        func homeOwner(macId: String, identityKnownMissing: @escaping @Sendable () -> Bool) async -> HomeOwner {
            await withCheckedContinuation { continuation in
                boundary.async { [self] in
                    let persisted = read() ?? "[]"
                    let network = PairedMacs.decode(persisted)
                    let records = network + legacyHome(network)
                    guard records.filter({ $0.macID == macId }).count == 1 else {
                        continuation.resume(returning: .unavailable)
                        return
                    }
                    guard !identityKnownMissing() else {
                        continuation.resume(returning: .identityUnavailable)
                        return
                    }
                    // Publish the filtered records against the exact stored bytes.
                    // This does not repair the store or create a key.
                    publication.publish(records, text: persisted)
                    let captured = captureAuthorizations().filter { $0.record.macID == macId && $0.isCurrent }
                    let owner: HomeOwner = captured.count == 1 ? .saved(captured[0]) : .unavailable
                    continuation.resume(returning: owner)
                }
            }
        }
    }

    static let store: Store = {
        let store = Store(
        read: { UserDefaults.standard.string(forKey: storageKey) },
        write: { UserDefaults.standard.set($0, forKey: storageKey) },
        readLegacy: {
            guard Bundle.main.object(forInfoDictionaryKey: "AppShareMirrorLiveEnabled") as? Bool == true
            else { return nil }
            return UserDefaults.standard.string(forKey: "Sill.savedMacs")
        },
        retired: { Set(UserDefaults.standard.stringArray(forKey: retiredKey) ?? []) },
        retire: { UserDefaults.standard.set(Array($0), forKey: retiredKey) })
        store.protectsHome = true
        return store
    }()

    static func captureAuthorizations() -> [Authorization] {
        store.captureAuthorizations()
    }

    // MARK: - List codec

    static func decode(_ text: String?) -> [PairedMac] {
        guard let text, let data = text.data(using: .utf8) else { return [] }
        let decoder = JSONDecoder()
        guard let list = try? decoder.decode([PairedMac].self, from: data) else { return [] }
        return list.filter { $0.legacyPairedAt == nil && isValid($0) }
    }

    /// A record is valid only when its Mac ID is its pin's, its pin is 32
    /// bytes and its recognition key is 32 bytes. A forged or damaged record
    /// (right name, wrong key) is dropped, never pinned.
    static func isValid(_ mac: PairedMac) -> Bool {
        guard mac.peer.isEmpty == (mac.legacyPairedAt != nil), MacID.isWellFormed(mac.macID) else { return false }
        guard let pin = Base64URL.decode(mac.fingerprint), pin.count == 32,
              let recognition = Base64URL.decode(mac.recognitionKey), recognition.count == 32 else { return false }
        return mac.macID == MacID.make(fingerprint: pin)
    }

    static func encode(_ list: [PairedMac]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(list) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Verified save

    /// Whether a saved record for `peer` already pins a different key. A
    /// re-pairing over a Mac that was set up again is refused until the
    /// person forgets that Mac: silently replacing the pin would trust a
    /// stranger's Mac under a familiar name.
    static func conflicts(peer: String, fingerprint: Data, in list: [PairedMac]) -> Bool {
        guard let saved = list.first(where: { $0.peer == peer }),
              let savedPin = Base64URL.decode(saved.fingerprint) else { return false }
        return savedPin != fingerprint
    }

    /// The only writer. Call it after the Mac's proof verifies on the pinned
    /// session and the comparison lifecycle accepts. It replaces any record
    /// for `peer`, keeps the cap, and returns the new list. It never writes
    /// on the reject paths: callers must route every unverified outcome
    /// through `reject` instead.
    static func saving(_ mac: PairedMac, in list: [PairedMac]) -> [PairedMac] {
        var next = list.filter { $0.peer != mac.peer }
        next.append(mac)
        if next.count > cap { next.removeFirst(next.count - cap) }
        return next
    }

    /// Rejects an unverified peer without writing. `reason` is a safe
    /// error code (`wrong-mac`, `identity-mismatch`, `proof-rejected`,
    /// `denied`); the staged secret is wiped by the caller in `defer`.
    static func reject(reason: String) -> PairingSaveDecision {
        .rejected(reason)
    }

    /// The public chooser list: stable IDs and labels only. No pin, key,
    /// recognition key, token, secret or handle.
    static func publicList(_ list: [PairedMac]) -> [[String: String]] {
        list.map { ["peer": $0.peer, "macId": $0.macID, "name": $0.name] }
    }

    /// Removes every record (Forget / reset). Secrets are never stored, so
    /// there is nothing else to wipe.
    static func reset() -> [PairedMac] { [] }
}

final class LANRouteLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var revoked = false
    private var closers: [UUID: @Sendable () -> Void] = [:]

    var isCurrent: Bool { lock.withLock { !revoked } }

    func observe(_ close: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? {
        let id = UUID()
        guard lock.withLock({
            guard !revoked else { return false }
            closers[id] = close
            return true
        }) else { return nil }
        return { [weak self] in self?.remove(id) }
    }

    private func remove(_ id: UUID) {
        lock.withLock { _ = closers.removeValue(forKey: id) }
    }

    func invalidate() -> [@Sendable () -> Void] {
        lock.withLock {
            revoked = true
            let callbacks = Array(closers.values)
            closers.removeAll()
            return callbacks
        }
    }

    func revoke() { invalidate().forEach { $0() } }
}
