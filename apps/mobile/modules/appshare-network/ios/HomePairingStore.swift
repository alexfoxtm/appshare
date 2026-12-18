import Foundation
import Darwin

enum HomePolicy {
    static func flag(_ key: String) -> Bool {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? NSNumber else { return false }
        return CFGetTypeID(value) == CFBooleanGetTypeID() && value.boolValue
    }

    static func accepts(bundleIdentifier: String?, group: String?) -> Bool {
        bundleIdentifier == "dev.appshare.ipad" &&
            group?.range(of: "^[A-Z0-9]{10}\\.dev\\.appshare\\.ipad$", options: .regularExpression) != nil
    }

    static var eligible: Bool {
        guard accepts(bundleIdentifier: Bundle.main.bundleIdentifier,
                      group: Bundle.main.object(forInfoDictionaryKey: "AppShareDefaultKeychainGroup") as? String)
        else { return false }
        return flag("AppSharePairingEnabled") || flag("AppShareMirrorLiveEnabled") || enabled
    }

    static var enabled: Bool { flag("AppShareHomePairingEnabled") }

    static func clean(_ input: String) -> String {
        let name = input.components(separatedBy: .controlCharacters.union(.newlines))
            .joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name.utf16.count > 64 ? "Mac" : name
    }
}

struct HomeRecord: Equatable {
    let macID, name, source: String
    let pin, recognition: Data
    let digest: Data?
    let version: UUID?
    let overlay: PairedMac?
    let blocked: Bool
}

final class HomeAuthorization: @unchecked Sendable {
    let record: HomeRecord
    let revision = UUID().uuidString
    let lifetime = LANRouteLifetime()
    init(_ record: HomeRecord) { self.record = record }
    var isCurrent: Bool { lifetime.isCurrent && !record.blocked }
    func observeRevocation(_ close: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? {
        lifetime.observe(close)
    }

    func identity() -> RemoteIdentity? {
        guard isCurrent, case .present(let identity) = DeviceIdentity.state(),
              identity.fingerprint == record.digest, isCurrent else { return nil }
        return identity
    }
}

// The protected file is the only source of local grants. Network and legacy
// records are projected in memory and never copied into it.
struct HomeFile: Codable, Equatable {
    struct Row: Codable, Equatable {
        let macID, name: String
        let pin, recognition, digest: Data
        let version: UUID
    }
    var schema = 1
    var rows: [Row] = []
    var retired: [String] = []
    var blocked: [String] = []

    func bytes() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> Self {
        let file = try JSONDecoder().decode(Self.self, from: data)
        guard file.schema == 1, file.rows.count <= 16,
              Set(file.rows.map(\.macID)).count == file.rows.count,
              Set(file.rows.map(\.version)).count == file.rows.count,
              file.rows.allSatisfy({ $0.pin.count == 32 && $0.recognition.count == 32 && $0.digest.count == 32 &&
                  MacID.make(fingerprint: $0.pin) == $0.macID && HomePolicy.clean($0.name) == $0.name }),
              file.retired.allSatisfy({ $0 == "*" || MacID.isWellFormed($0) }),
              file.blocked.allSatisfy(MacID.isWellFormed),
              try file.bytes() == data else { throw HomePairingStore.Fault.unreadable }
        return file
    }

    /// The protected file. The app uses the default; the offline proof points
    /// it at a disposable directory so the atomic write can be exercised.
    static var url = URL.applicationSupportDirectory.appending(path: "appshare-home/paired-macs-v1.json")

    static func read() throws -> Self {
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= 262144 else { throw HomePairingStore.Fault.unreadable }
            return try decode(data)
        } catch CocoaError.fileReadNoSuchFile { return Self() }
        catch CocoaError.fileReadNoPermission { throw HomePairingStore.Fault.locked }
    }

    func replace(admit: () throws -> Bool) throws {
        let target = Self.url
        var directory = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        var stage = directory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: stage) }
        let data = try bytes()
        guard data.count <= 262144, try Self.decode(data) == self else { throw HomePairingStore.Fault.unreadable }
        try data.write(to: stage, options: [.withoutOverwriting, .completeFileProtection])
        try stage.setResourceValues(values)
        let handle = try FileHandle(forWritingTo: stage)
        try handle.synchronize()
        try handle.close()
        guard try admit(), rename(stage.path, target.path) == 0 else { throw HomePairingStore.Fault.unreadable }
        guard try Data(contentsOf: target) == data, try Self.read() == self,
              try target.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true,
              try FileManager.default.attributesOfItem(atPath: target.path)[.protectionKey] as? FileProtectionType == .complete
        else { throw HomePairingStore.Fault.unreadable }
    }
}

final class HomePairingStore: @unchecked Sendable {
    static let shared = HomePairingStore()
    enum Fault: Error { case unreadable, locked, duplicate, unavailable, continuity }

    struct Snapshot: Equatable {
        var file: HomeFile
        let network: [PairedMac]
        let legacy: [PairedMac]
        let retired: Set<String>
        let legacyText: String?
        var empty: Bool { file.rows.isEmpty && network.isEmpty && legacy.isEmpty }
    }

    private var owners = [HomeAuthorization]()
    private var quarantined = Set<String>()
    private init() {}

    private func retire(_ id: String? = nil) {
        let old = owners.filter { id == nil || $0.record.macID == id }
        owners.removeAll { id == nil || $0.record.macID == id }
        old.forEach { $0.lifetime.revoke() }
    }

    private func snapshot() throws -> Snapshot {
        dispatchPrecondition(condition: .onQueue(PairedMacs.store.boundary))
        guard HomePolicy.eligible else { throw Fault.unavailable }
        let file = try HomeFile.read()
        let defaults = UserDefaults.standard
        func text(_ key: String) throws -> String? {
            guard let object = defaults.object(forKey: key) else { return nil }
            guard let value = object as? String else { throw Fault.unreadable }
            return value
        }
        let raw = try text(PairedMacs.storageKey) ?? "[]"
        let network = try JSONDecoder().decode([PairedMac].self, from: Data(raw.utf8))
        guard network.count <= 16, network == PairedMacs.decode(raw), raw == PairedMacs.encode(network),
              Set(network.map(\.peer)).count == network.count else { throw Fault.unreadable }
        let previous = defaults.object(forKey: PairedMacs.retiredKey) ?? [String]()
        guard let ids = previous as? [String] else { throw Fault.unreadable }
        let retired = Set(ids).union(file.retired)
        let legacyText = try text("Sill.savedMacs")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let old = try decoder.decode([PairedMacs.SavedMac318].self, from: Data((legacyText ?? "[]").utf8))
        guard old.count <= 16 else { throw Fault.unreadable }
        var legacy = [PairedMac]()
        for row in old where !retired.contains("*") && !retired.contains(row.macID) {
            guard let mac = row.home else { continue }
            guard old.filter({ $0.macID == mac.macID }).count == 1 else { throw Fault.unreadable }
            if let shadow = network.first(where: { $0.macID == mac.macID || $0.peer == row.embeddedPeerID }) {
                guard shadow.macID != mac.macID || shadow.fingerprint == mac.fingerprint else { throw Fault.unreadable }
                continue
            }
            legacy.append(mac)
        }
        let all = network + legacy
        let names = all.map(\.macID) + file.rows.map(\.macID)
        let keys = all.compactMap { Base64URL.decode($0.recognitionKey) } + file.rows.map(\.recognition)
        guard Set(names).count == names.count, Set(keys).count == names.count else { throw Fault.unreadable }
        return Snapshot(file: file, network: network, legacy: legacy, retired: retired, legacyText: legacyText)
    }

    func matchingOwners() async -> [HomeAuthorization] {
        await withCheckedContinuation { continuation in
            PairedMacs.store.boundary.async { continuation.resume(returning: self.owners.filter(\.isCurrent)) }
        }
    }

    func checkCreation() throws {
        guard try snapshot().empty else { throw Fault.continuity }
    }

    /// The typed code's first step: the phone's key, with no Mac known yet.
    /// The full admission (`prepare`) runs after TLS proves the Mac's pin.
    func identityForPairing(current: () -> Bool) throws -> RemoteIdentity {
        let snapshot = try snapshot()
        guard current() else { throw Fault.unavailable }
        if case .locked = DeviceIdentity.state() { throw Fault.locked }
        let identity = try DeviceIdentity.loadOrCreate {
            try self.checkCreation()
            guard current() else { throw Fault.unavailable }
        }
        guard current(), snapshot.file.rows.allSatisfy({ $0.digest == identity.fingerprint }) else {
            throw Fault.continuity
        }
        return identity
    }

    func prepare(_ id: String, current: () -> Bool) throws -> (Snapshot, RemoteIdentity) {
        let snapshot = try snapshot()
        guard !snapshot.file.rows.contains(where: { $0.macID == id }),
              !(snapshot.network + snapshot.legacy).contains(where: { $0.macID == id }),
              snapshot.file.rows.count < 16 else { throw Fault.duplicate }
        guard current() else { throw Fault.unavailable }
        if case .locked = DeviceIdentity.state() { throw Fault.locked }
        let identity = try DeviceIdentity.loadOrCreate {
            try self.checkCreation()
            guard current() else { throw Fault.unavailable }
        }
        guard current(), DeviceIdentity.existing()?.fingerprint == identity.fingerprint,
              snapshot.file.rows.allSatisfy({ $0.digest == identity.fingerprint }) else { throw Fault.continuity }
        return (snapshot, identity)
    }

    /// Preflight for Network pairing, before the Mac is contacted: the refusal
    /// that `networkWrite` would give only after the Mac trusted this device.
    /// Read-only: never repairs the store and never mints a key.
    func saved(pin: Data, peer: String) -> Fault? {
        dispatchPrecondition(condition: .onQueue(PairedMacs.store.boundary))
        guard HomePolicy.eligible, let snapshot = try? snapshot() else { return nil }
        return Self.saved(pin: pin, peer: peer, file: snapshot.file, network: snapshot.network,
                          legacy: snapshot.legacy, digest: DeviceIdentity.existing()?.fingerprint,
                          quarantined: quarantined)
    }

    /// A Network record for the same `peer` is no refusal: pairing again
    /// replaces it, and is how a blocked Mac gets trusted again.
    static func saved(pin: Data, peer: String, file: HomeFile, network: [PairedMac], legacy: [PairedMac],
                      digest: Data?, quarantined: Set<String> = []) -> Fault? {
        let id = MacID.make(fingerprint: pin)
        let text = Base64URL.encode(pin)
        let row = file.rows.first { $0.macID == id }
        let overlay = (network.filter { $0.peer != peer } + legacy).first { $0.macID == id }
        guard row != nil || overlay != nil else { return nil }
        let old = digest == nil || file.blocked.contains(id) || quarantined.contains(id) ||
            row.map { $0.digest != digest || $0.pin != pin } == true ||
            overlay.map { $0.fingerprint != text } == true
        return old ? .continuity : .duplicate
    }

    private func replace(_ file: HomeFile, from before: Snapshot, current: () -> Bool) throws {
        do {
            try file.replace { try self.snapshot() == before && current() }
        } catch {
            retire()
            throw error
        }
    }

    func save(_ record: LANPairing.Record, from before: Snapshot, current: () -> Bool) -> Bool {
        do {
            guard current(), try snapshot() == before, !before.file.rows.contains(where: {
                $0.macID == record.macID || $0.recognition == record.recognitionKey
            }), !(before.network + before.legacy).contains(where: {
                $0.macID == record.macID || Base64URL.decode($0.recognitionKey) == record.recognitionKey
            }) else { return false }
            var file = before.file
            file.rows.append(.init(macID: record.macID, name: HomePolicy.clean(record.name), pin: record.pin,
                                   recognition: record.recognitionKey, digest: record.deviceDigest, version: UUID()))
            file.blocked.removeAll { $0 == record.macID }
            try replace(file, from: before) {
                DeviceIdentity.existing()?.fingerprint == record.deviceDigest && current()
            }
            quarantined.remove(record.macID)
            let live = try refresh()
            return current() && live.contains { $0.record.macID == record.macID && $0.isCurrent }
        } catch { retire(); return false }
    }

    private func refresh() throws -> [HomeAuthorization] {
        do {
            let before = try snapshot()
            let digest: Data?
            switch DeviceIdentity.state() {
            case .present(let identity): digest = identity.fingerprint
            case .absent: digest = nil
            case .locked: throw Fault.locked
            case .unavailable: throw Fault.unavailable
            }
            var blocked = Set(before.file.blocked).union(quarantined)
            for row in before.file.rows where row.digest != digest { blocked.insert(row.macID) }
            let overlay = before.network + before.legacy
            for mac in overlay where digest == nil || owners.contains(where: {
                $0.record.macID == mac.macID && $0.record.digest != digest
            }) { blocked.insert(mac.macID) }
            if blocked != Set(before.file.blocked) {
                quarantined.formUnion(blocked)
                var file = before.file
                file.blocked = blocked.sorted()
                try replace(file, from: before) { true }
            }
            var records = before.file.rows.map {
                HomeRecord(macID: $0.macID, name: $0.name, source: "wifi", pin: $0.pin, recognition: $0.recognition,
                           digest: $0.digest, version: $0.version, overlay: nil, blocked: blocked.contains($0.macID))
            }
            for mac in overlay {
                guard let pin = Base64URL.decode(mac.fingerprint), let recognition = Base64URL.decode(mac.recognitionKey)
                else { throw Fault.unreadable }
                records.append(HomeRecord(macID: mac.macID, name: HomePolicy.clean(mac.name),
                    source: mac.legacyPairedAt == nil ? "network" : "legacy", pin: pin, recognition: recognition,
                    digest: digest, version: nil, overlay: mac, blocked: blocked.contains(mac.macID)))
            }
            for owner in owners where !records.contains(owner.record) { owner.lifetime.revoke() }
            owners = records.map { record in
                owners.first { $0.record == record && $0.lifetime.isCurrent } ?? HomeAuthorization(record)
            }
            return owners
        } catch { retire(); throw error }
    }

    func networkChooser() -> [PairedMac] {
        guard let snapshot = try? snapshot() else { return [] }
        guard HomePolicy.flag("AppShareMirrorLiveEnabled"), DeviceIdentity.existing() != nil else { return snapshot.network }
        return snapshot.network + snapshot.legacy.filter {
            !snapshot.file.blocked.contains($0.macID) && !quarantined.contains($0.macID)
        }
    }

    func list() -> [String: Any] {
        do {
            let rows = try refresh().map { owner -> [String: Any] in
                var row: [String: Any] = [
                    "macId": owner.record.macID, "name": owner.record.name, "source": owner.record.source,
                    "state": owner.isCurrent ? "saved" : "re-pair-required", "revision": owner.revision,
                ]
                // The saved record's own Network peer, so one row can join live
                // presence by exact ID. A Home-only or legacy record has no peer
                // and exposes none; a name is never an identity.
                // JS refuses a whole list over one malformed field, so send only an ID it accepts.
                if owner.record.source == "network", let peer = owner.record.overlay?.peer,
                   peer.range(of: #"\A[A-Za-z0-9_-]{1,128}\z"#, options: .regularExpression) != nil {
                    row["peer"] = peer
                }
                return row
            }
            return ["status": "ready", "rows": rows]
        } catch Fault.locked { return ["status": "locked"] }
        catch Fault.unavailable { return ["status": "unavailable"] }
        catch { return ["status": "unreadable"] }
    }

    func capture(_ id: String, _ revision: String) async throws -> HomeAuthorization {
        try await withCheckedThrowingContinuation { continuation in
            PairedMacs.store.boundary.async {
                do {
                    guard let owner = try self.refresh().first(where: {
                        $0.record.macID == id && $0.revision == revision
                    }) else { throw HomeMirrorRouteError.unavailable }
                    guard owner.isCurrent else { throw HomeMirrorRouteError.identityUnavailable }
                    continuation.resume(returning: owner)
                } catch Fault.locked { continuation.resume(throwing: HomeMirrorRouteError.identityUnavailable) }
                catch Fault.unavailable { continuation.resume(throwing: HomeMirrorRouteError.identityUnavailable) }
                catch { continuation.resume(throwing: error as? HomeMirrorRouteError ?? .unavailable) }
            }
        }
    }

    func forget(_ id: String, _ revision: String, cancel: () -> Void) -> String {
        do {
            guard let owner = try refresh().first(where: { $0.record.macID == id && $0.revision == revision })
            else { return "stale" }
            guard owner.record.source != "network" else { return "managed-elsewhere" }
            let before = try snapshot()
            cancel()
            retire(id)
            var file = before.file
            file.rows.removeAll { $0.macID == id }
            file.blocked.removeAll { $0 == id }
            file.retired = before.retired.union([id]).sorted()
            try replace(file, from: before) { true }
            quarantined.remove(id)
            return try refresh().contains { $0.record.macID == id } ? "storage-failure" : "forgotten"
        } catch { retire(); return "storage-failure" }
    }

    func removed(_ owner: HomeAuthorization) {
        PairedMacs.store.boundary.async {
            guard self.owners.contains(where: { $0 === owner }), owner.isCurrent else { return }
            self.quarantined.insert(owner.record.macID)
            self.retire(owner.record.macID)
            _ = try? self.refresh()
        }
    }

    func networkWrite(_ records: [PairedMac], peer: String?, verified: VerifiedPairing? = nil) -> Bool {
        do {
            let before = try snapshot()
            guard Set(records.map(\.macID)).count == records.count, records.allSatisfy(PairedMacs.isValid),
                  !records.contains(where: { candidate in before.file.rows.contains {
                      $0.macID == candidate.macID || $0.recognition == Base64URL.decode(candidate.recognitionKey)
                  } }) else { return false }
            if let pairing = verified {
                let verified = pairing.mac
                guard DeviceIdentity.existing()?.fingerprint == pairing.deviceDigest,
                      !before.legacy.contains(where: { $0.macID == verified.macID ||
                          $0.recognitionKey == verified.recognitionKey }),
                      !before.network.contains(where: { $0.peer != verified.peer &&
                          ($0.macID == verified.macID || $0.recognitionKey == verified.recognitionKey) })
                else { return false }
            }
            let shadows = PairedMacs.SavedMac318.read(before.legacyText).filter { old in
                (peer != nil && old.embeddedPeerID == peer) ||
                (before.network + records).contains { $0.macID == old.macID || $0.peer == old.embeddedPeerID }
            }
            var file = before.file
            file.retired = before.retired.union(shadows.map(\.macID)).sorted()
            let removed = before.network.filter { !records.contains($0) }.map(\.macID)
            for id in removed { retire(id) }
            if let verified { retire(verified.mac.macID) }
            if file != before.file { try replace(file, from: before) { true } }
            PairedMacs.store.persistLocked(records, forgetting: peer)
            guard try snapshot().network == records else { throw Fault.unreadable }
            if let verified = verified?.mac, file.blocked.contains(verified.macID) {
                file.blocked.removeAll { $0 == verified.macID }
                try replace(file, from: snapshot()) { true }
                quarantined.remove(verified.macID)
            }
            let published = try refresh()
            if let verified {
                guard published.contains(where: {
                    $0.isCurrent && $0.record.overlay == verified.mac && $0.record.digest == verified.deviceDigest
                }) else { return false }
            }
            return true
        } catch { retire(); return false }
    }

    func reset() -> Bool {
        do {
            let before = try snapshot()
            guard before.empty, case .present = DeviceIdentity.state() else { return false }
            var file = before.file
            file.retired = before.retired.union(["*"]).sorted()
            try replace(file, from: before) { true }
            retire()
            PairedMacs.store.resetLocked()
            guard try snapshot().empty, UserDefaults.standard.string(forKey: PairedMacs.storageKey) == "[]" else { return false }
            DeviceIdentity.forget()
            return DeviceIdentity.knownMissing()
        } catch { retire(); return false }
    }
}
