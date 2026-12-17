import Foundation
import Network
import CryptoKit
import UIKit
import StreamProtocol

// Remote access on the device (docs/remote-access-plan.md §7): pairing, saved Macs, remote dials,
// the session gate (a remote session is connected at its first window list), kinds 18, 20 and 22,
// the reconnect order after a loss, and appshare://pair links. Main thread unless a function says
// otherwise; the stored state lives in StreamClient.swift.

/// Pairing as the Add a Mac card and the overlay show it.
enum PairingPhase: Equatable {
    case idle
    /// "Pairing with Mac mini…", "Pairing with 100.101.102.103…".
    case working(String)
    /// Shown inline, under the field it belongs to.
    case failed(PairingProblem)
    /// The Mac is saved ("Paired with Mac mini."); a session follows, except from the overlay.
    case paired(String)
}

/// The comparison's six digits as the cards show them. Codes Match (`accepted`) goes to the Mac on
/// the pairing connection; the Mac grants, and kind 20 says `compared`, only once its own person
/// accepted too. Nothing is saved here before that.
struct PairingComparison: Equatable {
    /// "482913".
    let code: String
    /// The Mac as the card names it.
    let mac: String
    var accepted = false
}

/// The pairing connection whose six digits show: `accept` sends this person's Codes Match on it
/// (PairCompareAnswer), `close` ends it (Don't Match, Cancel).
struct ComparisonLine {
    let accept: () -> Void
    let close: () -> Void
}

enum ConnectionLinkPrompt {
    case error(String)
    case switchMac(ConnectionLink.Target, name: String, owner: NWConnection)

    var title: String {
        switch self {
        case .error: return "Can’t Open Connection Link"
        case .switchMac(_, let name, _): return "Connect to \(name)?"
        }
    }

    var message: String {
        switch self {
        case .error(let words): return words
        case .switchMac: return "AppShare will disconnect from the Mac you’re using now."
        }
    }
}

/// Why a pairing did not happen, in the words of §7.8.
enum PairingProblem: Equatable {
    enum Field { case address, code, card }

    case address
    case zone
    case codeLength
    case wrongCode(triesLeft: Int)
    case notPairing(String)
    case stopped(String)
    case expired
    case proofFailed(String)
    case nothingAnswered(String)
    case notSill(String)
    case localNetwork(String)
    case notALink
    case noKey(String)
    /// At home (docs/home-pairing-plan.md §7.7, DiscoveryPolicy.homeRefusal): the Mac stopped its
    /// window after five wrong codes; the code expired; the code no longer works (the Mac's Cancel,
    /// or another device used it); the Mac could not prove it knows the code; the row did not
    /// answer the proof.
    case homeStopped(String)
    case homeExpired(String)
    case homeClosed(String)
    case homeProofFailed(String)
    case homeNoAnswer(String)
    /// Pair This iPad… over a stream at home, where there is no row to tap: the Mac could not prove
    /// it knows the code; nothing answered the pairing connection.
    case proofFailedOverStream(String)
    case noAnswerOverStream(String)
    /// The Mac refused for a reason this build does not know, and said why in its own words
    /// (PairResult.unknownReasonMessage): shown as they are.
    case macSaid(String)
    /// This device's person said the six digits differ from the Mac's (Don't Match).
    case comparisonDeclined(String)
    /// The Mac granted a typed code without the six-digit comparison (an older Mac): nothing saved.
    case comparisonMissing(String)

    var field: Field {
        switch self {
        case .address, .zone, .nothingAnswered, .notSill, .localNetwork: return .address
        case .codeLength, .wrongCode, .expired, .stopped, .homeStopped, .homeExpired, .homeClosed: return .code
        case .notPairing, .proofFailed, .notALink, .noKey, .homeProofFailed, .homeNoAnswer, .proofFailedOverStream, .noAnswerOverStream,
             .macSaid, .comparisonDeclined, .comparisonMissing:
            return .card
        }
    }

    var text: String {
        switch self {
        case .address: return "That doesn’t look like an address. Try 100.101.102.103 or mac.example.net."
        case .zone: return "Remove the part after %: it only works on this network."
        case .codeLength: return "A code has 6 digits."
        case .wrongCode(let left):
            // A no-break space keeps the count with its word when the line wraps ("4 / tries left").
            return "That code didn’t work. Check the code on your Mac. \(left)\u{00A0}tr\(left == 1 ? "y" : "ies") left."
        case .notPairing(let mac): return "\(mac) isn’t pairing right now. On your Mac, choose Pair Device… first."
        case .stopped(let mac):
            return "\(mac) stopped pairing after too many wrong codes. Choose Pair Device… on your Mac for a new code."
        case .expired: return "This code expired. Choose Pair Device… on your Mac for a new one."
        case .proofFailed(let host):
            return "Pairing didn’t finish: the Mac at \(host) couldn’t show it knows the code. Pair from the same network as your Mac, or scan the code instead."
        case .nothingAnswered(let host): return "Nothing answered at \(host). Check the address, and that AppShare is open on your Mac."
        case .notSill(let host): return "Something answered at \(host), but it couldn’t pair with AppShare. Check the address and the version on your Mac."
        case .localNetwork(let host): return "To reach \(host), allow Local Network for AppShare in Settings."
        case .notALink: return "That’s not an AppShare code."
        case .noKey(let reason): return "This \(StreamClient.deviceWord) couldn’t make its key (\(reason))."
        case .homeStopped(let mac): return DiscoveryPolicy.HomeCopy.stopped(mac: mac)
        case .homeExpired(let mac): return DiscoveryPolicy.HomeCopy.expired(mac: mac)
        case .homeClosed(let mac): return DiscoveryPolicy.HomeCopy.closed(mac: mac)
        case .homeProofFailed(let mac): return DiscoveryPolicy.HomeCopy.proofFailed(mac: mac)
        case .homeNoAnswer(let mac): return DiscoveryPolicy.HomeCopy.noAnswer(mac: mac)
        case .proofFailedOverStream(let mac): return DiscoveryPolicy.HomeCopy.proofFailedOverStream(mac: mac)
        case .noAnswerOverStream(let mac): return DiscoveryPolicy.HomeCopy.noAnswerOverStream(mac: mac)
        case .macSaid(let words): return words
        case .comparisonDeclined(let mac):
            return "Not paired: the codes didn’t match. If you pair with \(mac) again and they still differ, something between this \(StreamClient.deviceWord) and your Mac may be listening."
        case .comparisonMissing(let mac):
            return "Not paired: \(mac) didn’t compare the six digits. Update AppShare on your Mac, or scan its QR code instead."
        }
    }
}

/// Why a local address typed onto a saved Mac's record was not added (AddressCard shows it under
/// the field; StreamClient.addTypedAddress says which).
enum AddressProblem: Equatable {
    case address
    case zone
    /// Link-local, zone-scoped or (in Release) loopback: never saved.
    case notKeepable
    /// External, public, VPN or standalone Tailscale address: outside AppShare's LAN-only policy.
    case notLocal
    /// The record already dials that destination on the local network.
    case alreadyDialed(String)
    /// The record already has `SavedMacs.typedCap` typed addresses.
    case full(String)
    /// The record is revoked, awaiting key replacement, or bound to AppShare Network's peer ID.
    case ineligible(String)
    /// Another pairing or link confirmation is in progress.
    case pendingPairing
    /// No record with that Mac ID (Forgotten or replaced while the card was up).
    case missing(String)

    var text: String {
        switch self {
        case .address:
            return "That doesn’t look like a local address. Try 192.168.1.20 or mac-mini.local."
        case .zone:
            return "Remove the part after %: it only works on this network."
        case .notKeepable:
            return "That address can’t be saved. Try a private local IP address or .local name."
        case .notLocal:
            return "Use a local network address (private IP or .local name). For away connections, use AppShare Network."
        case .alreadyDialed(let mac):
            return "\(mac) already tries that local address."
        case .full(let mac):
            return "\(mac) already has \(SavedMacs.typedCap) local addresses you added."
        case .ineligible(let mac):
            return "\(mac) isn’t eligible for a local address right now. Pair it again or use AppShare Network."
        case .pendingPairing:
            return "Finish or cancel pairing before adding a local address."
        case .missing(let mac):
            return "\(mac) was forgotten. Pair with it again to add a local address."
        }
    }
}

extension StreamClient {
    /// "iPhone" or "iPad", for copy about this device.
    static var deviceWord: String { UIDevice.current.userInterfaceIdiom == .phone ? "iPhone" : "iPad" }

    /// DEBUG builds keep 127.0.0.1 for the simulator's tests against a host on this Mac.
    static var keepsLoopback: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    // MARK: Saved Macs

    func savedMac(_ macID: String) -> SavedMac? { savedMacs.first { $0.macID == macID } }

    /// True while a pairing exchange is in flight or just completed and waiting to connect.
    var isPairingActive: Bool {
        switch pairing {
        case .working, .paired: return true
        case .idle, .failed: return false
        }
    }

    /// The exact pairing for Add a Local Address… (a pending home ask is cancelled at opening).
    func localAddressPairing(for macID: String) -> SavedMacPairing? {
        guard pendingLink == nil, !isPairingActive, let mac = savedMac(macID),
              SavedMacs.canAddTypedLocalAddress(mac) else { return nil }
        return SavedMacPairing(mac)
    }

    /// A local fallback address typed onto a saved Mac's record (Add a Local Address… on its row
    /// or tile): appended to `typedAddresses` without a code or pairing, and dialed in its own
    /// group after the Mac's eligible local addresses (`RemoteDialPolicy.localCandidates`). Every
    /// dial stays pinned to the record's existing key alone. Nil: added; else why it was refused.
    @MainActor
    func addTypedAddress(_ text: String, for pairing: SavedMacPairing, fallbackName: String) -> AddressProblem? {
        guard pendingLink == nil, homeAsk == nil, !isPairingActive else { return .pendingPairing }
        let records = savedMacs
        let macID = pairing.macID
        guard let existing = records.first(where: { $0.macID == macID }) else { return .missing(fallbackName) }
        let name = displayName(macID)
        guard SavedMacs.canAddTypedLocalAddress(existing) else { return .ineligible(name) }
        guard SavedMacs.activeTypedLocalTarget(pairing, in: records, pendingPairing: false) != nil else {
            return .missing(fallbackName)
        }
        let parsed: ParsedAddress
        switch AddressParser.parse(text) {
        case .success(let a): parsed = a
        case .failure(.zone): return .zone
        case .failure: return .address
        }
        let address = RemoteDialPolicy.address(for: parsed)
        switch SavedMacs.addingTyped(address, to: macID, in: records, allowLoopback: Self.keepsLoopback,
                                     canDial: Self.localDialAddress) {
        case .added(let list):
            savedMacs = list
            #if DEBUG
            // The layout harness's mock: in memory only. The record it holds is made up, and writing
            // it would replace this device's own saved Macs (and prune their pictures and groups).
            if !mockDiscovery { persistSavedMacs() }
            print("remote: typed local address added to \(name) (\(macID)): \(parsed.text)")
            #else
            persistSavedMacs()
            #endif
            return nil
        case .alreadyDialed: return .alreadyDialed(name)
        case .full: return .full(name)
        case .notKeepable: return .notKeepable
        case .notLocal: return .notLocal
        case .ineligible: return .ineligible(name)
        case .missing: return .missing(name)
        }
    }

    /// A Remove action carries the card's pairing and the port in effect when the row was shown.
    @MainActor
    func removeTypedAddress(_ address: MacAddress, displayedPort: Int, for pairing: SavedMacPairing) -> Bool {
        let pendingPairing = pendingLink != nil || homeAsk != nil || isPairingActive
        guard let updated = SavedMacs.removingTyped(address, displayedPort: displayedPort, for: pairing,
                                                   in: savedMacs, pendingPairing: pendingPairing) else { return false }
        savedMacs = updated
        #if DEBUG
        if !mockDiscovery { persistSavedMacs() }
        #else
        persistSavedMacs()
        #endif
        return true
    }

    /// "Mac mini", or "Mac mini (2)" for the second of that name.
    func displayName(_ macID: String) -> String {
        SavedMacs.displayNames(savedMacs)[macID] ?? savedMac(macID)?.name ?? "Mac"
    }

    /// Writes the list, except in a DEBUG run seeded with `-Sill.savedMacs` (for that run alone), and
    /// shows it.
    func persistSavedMacs() {
        storeSavedMacs()
        recomputeMacs()
        updateDiscovery()
    }

    /// Writes the list only (`recomputeMacs` itself writes what it learns of a Mac's door).
    func storeSavedMacs() {
        pruneMacTerminalSessions()
        pruneSavedPreviews()
        guard !savedMacsSeeded else { return }
        let kept = Set(savedMacs.map(\.macID))
        for macID in macGroups.keys where !kept.contains(macID) { setGroup(nil, for: macID) }
    }

    /// Forget: the record only. The Mac lists this device until it is removed there, and the
    /// status line says so.
    func forget(_ macID: String) {
        let name = savedMac(macID) != nil ? displayName(macID) : (macs.first { $0.macID == macID }?.name ?? "the Mac")
        if pendingConnectionLink?.macID == macID { pendingConnectionLink = nil }
        if savedDialTarget?.macID == macID { cancelRemoteDial() }
        if !connected, session?.connectionLink?.macID == macID { finishDisconnect() }
        if reconnect?.macID == macID { reconnect = nil }
        if windowSelectionMacID == macID {
            EmbeddedNetwork.shared.suppressAutomaticSelection()
            finishDisconnect()
        }
        if let peerID = savedMac(macID)?.embeddedPeerID {
            EmbeddedNetwork.shared.suppressAutomaticSelection()
            if remoteDial?.embeddedPeer?.id == peerID { cancelRemoteDial() }
            if session?.embeddedPeerID == peerID { finishDisconnect() }
        }
        savedMacs.removeAll { $0.macID == macID }
        savedSightings.since[macID] = nil
        savedSightings.leftAt[macID] = nil
        setGroup(nil, for: macID)
        removePreview(for: macID)
        persistSavedMacs()
        status = "Forgot \(name). It still lists this \(Self.deviceWord) until you remove it in AppShare’s Settings on the Mac."
    }

    // MARK: Connection groups and preview pictures (ConnectionList)

    func setGroup(_ group: String?, for macID: String) {
        storeGroups(ConnectionList.settingGroup(group, for: macID, in: macGroups))
    }

    /// A record retired for a newer one of the same Mac (SavedMacs.superseding, a re-pairing that
    /// replaced a record whose Mac has a new key) gives its group to that one; before the list is
    /// stored, which drops the groups of records no longer saved.
    func carryGroup(from old: String, to new: String) {
        storeGroups(ConnectionList.carryingGroup(from: old, to: new, in: macGroups))
    }

    private func storeGroups(_ next: [String: String]) {
        guard next != macGroups else { return }
        macGroups = next
        if !macGroupsSeeded {
            UserDefaults.standard.set(ConnectionList.encodeGroups(macGroups), forKey: ConnectionList.groupsKey)
        }
    }

    /// The connect screen's arrangement (`Sill.connectionStyle`, which ConnectScreen's switch and a saved
    /// Mac's menu set): pictures are taken
    /// only with tiles (ConnectionList.takesPreview), and shown only with tiles (`syncPreviews`).
    var connectionStyle: ConnectionList.Style {
        Self.chooserStyle(UserDefaults.standard.string(forKey: ConnectionList.styleKey))
    }

    static func chooserStyle(_ stored: String?) -> ConnectionList.Style {
        if UIDevice.current.userInterfaceIdiom == .phone {
            return stored.flatMap(ConnectionList.Style.init(rawValue:)) ?? .list
        }
        return ConnectionList.storedStyle(stored)
    }

    /// Caches: never in a backup, and iOS may empty it, which costs a tile its picture until the next
    /// session ends.
    private static var previewsDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("SillPreviews", isDirectory: true)
    }

    /// At launch, and whenever the connect screen's style may have changed (its switch, a saved Mac's
    /// menu, another Sill window: ConnectScreen): with tiles each saved Mac's kept picture shows, read
    /// from its file; with the list none shows and every file stays, so switching back to tiles shows them
    /// at once (ConnectionList.previewPlan). The files of Macs no longer saved go either way. Nothing when
    /// `style` is the one the shown pictures already follow, so a connect screen that comes back keeps
    /// pictures that landed meanwhile (and the harness's mock keeps its own).
    func syncPreviews(to style: ConnectionList.Style) {
        guard style != previewStyle else { return }
        previewStyle = style
        let dir = Self.previewsDirectory
        let files = dir.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []
        let plan = ConnectionList.previewPlan(style: style, files: files, savedMacIDs: Set(savedMacs.map(\.macID)))
        if !savedMacsSeeded, let dir {
            for stale in plan.delete { try? FileManager.default.removeItem(at: dir.appendingPathComponent(stale)) }
        }
        var shown: [String: UIImage] = [:]
        if let dir {
            for macID in plan.show {
                guard let name = ConnectionList.previewFileName(for: macID),
                      let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
                      let image = UIImage(data: data) else { continue }
                shown[macID] = image
            }
        }
        if !(shown.isEmpty && macPreviews.isEmpty) { macPreviews = shown }
        #if DEBUG
        print("tiles: \(style): \(shown.count) picture\(shown.count == 1 ? "" : "s") shown, \(files.filter { $0.hasSuffix(".jpg") }.count - plan.delete.count) kept"
              + (plan.delete.isEmpty ? "" : ", \(plan.delete.count) of Macs no longer saved deleted"))
        #endif
    }

    /// A session's end with tiles on, once its last keyframe is decoded (`tearDown`, `takePreview`): the
    /// tile shows it at once (`macPreviews`, published, so a connect screen already showing picks it
    /// up) and its JPEG is written. The file has complete protection: unreadable while the device is
    /// locked. Sill reads it only at launch and when tiles come back, and writes it only for a session
    /// that ended in a window in front, a second at most later, so all happen while the device is unlocked.
    func savePreview(_ image: UIImage, for macID: String) {
        guard let name = ConnectionList.previewFileName(for: macID) else { return }
        macPreviews[macID] = image
        guard !savedMacsSeeded, let dir = Self.previewsDirectory,
              let data = image.jpegData(compressionQuality: 0.72) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: FileProtectionType.complete])
        let file = dir.appendingPathComponent(name)
        try? data.write(to: file, options: [.atomic, .completeFileProtection])
        #if DEBUG
        let protection = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.protectionKey] as? FileProtectionType
        print("tiles: kept the picture of \(macID), \(data.count / 1024) KB, protection \(protection?.rawValue ?? "not reported")")
        #endif
    }

    func removePreview(for macID: String) {
        macPreviews.removeValue(forKey: macID)
        guard let dir = Self.previewsDirectory, let name = ConnectionList.previewFileName(for: macID) else { return }
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
    }

    func pruneSavedPreviews() {
        let kept = Set(savedMacs.map(\.macID))
        if macPreviews.keys.contains(where: { !kept.contains($0) }) { macPreviews = macPreviews.filter { kept.contains($0.key) } }
        guard !savedMacsSeeded, let dir = Self.previewsDirectory,
              let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for stale in ConnectionList.stalePreviewFiles(in: files, keepingMacIDs: kept) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(stale))
        }
    }

    /// The card's Cancel while a pairing dial runs: it stops, nothing is saved. The home card's too:
    /// the ask, or the proof at the home door, stops, and the card folds (`homeAsk`).
    func cancelPairing() {
        pairingAttempt += 1          // a "busy" retry still waiting stays cancelled
        endComparison(closing: true)
        embeddedPairingID = nil
        pairingDial?.cancel()
        pairingDial = nil
        cancelHomeAsk()
        // Only a change publishes: Cancel's shortcut runs inside a view update, where a needless
        // publish draws SwiftUI's "Publishing changes from within view updates" warning.
        if pairing != .idle { pairing = .idle }
    }

    func stopEmbeddedConnections() {
        if embeddedPairingID != nil { cancelPairing() }
        let dialing = remoteDial?.embeddedPeer != nil
        let hasSession = session?.embeddedPeerID != nil
        if dialing || hasSession || windowHandoffUsesEmbeddedRoute {
            afterPairingWatch?.cancel()
            afterPairingWatch = nil
            if case .paired = pairing { pairing = .idle }
            finishDisconnect(status: "Disconnected from Tailscale.")
        } else if reconnect?.embeddedPeerID != nil {
            reconnect = nil
            reconnectCheck?.cancel()
            reconnectCheck = nil
            status = "Disconnected from Tailscale."
        }
    }

    /// A Tailscale label helps people select a Mac. Only the app pairing record authorizes a dial.
    func embeddedSavedMac(_ peerID: String) -> SavedMac? {
        savedMacs.first { $0.embeddedPeerID == peerID }
    }

    func connectEmbedded(_ peer: EmbeddedNetwork.Peer, macID: String) {
        pendingConnectionLink = nil
        EmbeddedNetwork.shared.prefer(peer.id)
        reconnect = nil
        cancelPairing()
        dialSaved(macID, why: .tap, embeddedPeer: peer)
    }

    func connectEmbeddedAutomatically(_ peer: EmbeddedNetwork.Peer) {
        guard pendingConnectionLink == nil else { return }
        guard !connected, !reconnectingWindow, connection == nil, remoteDial == nil, reconnect == nil, homeAsk == nil,
              pairing == .idle, pendingLink == nil, let saved = embeddedSavedMac(peer.id),
              EmbeddedNetwork.shared.takeAutomaticSelection() else { return }
        dialSaved(saved.macID, why: .tap, embeddedPeer: peer)
    }

    var embeddedConnecting: Bool {
        !connected && (remoteDial?.embeddedPeer != nil || session?.embeddedPeerID != nil || reconnect?.embeddedPeerID != nil)
    }

    func cancelEmbeddedConnection() {
        EmbeddedNetwork.shared.suppressAutomaticSelection()
        stopEmbeddedConnections()
    }

    func pairEmbedded(_ peer: EmbeddedNetwork.Peer, code codeText: String) {
        let code: String
        switch PairingCode.check(codeText) {
        case .failure(.length): pairing = .failed(.codeLength); return
        case .success(let valid): code = valid
        }
        let saved = embeddedSavedMac(peer.id)
        let pin = saved?.fingerprintData
        guard saved == nil || pin != nil else {
            pairing = .failed(.macSaid("Forget this Mac in AppShare and pair it again."))
            return
        }
        pairEmbedded(peer, pin: pin, method: PairRequest.code, key: { _ in nil }, code: code)
    }

    func pairEmbedded(_ peer: EmbeddedNetwork.Peer, link: EmbeddedPairLink) {
        guard link.node == peer.id else {
            pairing = .failed(.macSaid("This QR code belongs to a different Mac. Choose that Mac in AppShare or scan the code for \(peer.label)."))
            return
        }
        if let saved = embeddedSavedMac(peer.id), saved.fingerprintData != link.fingerprint {
            pairing = .failed(.macSaid(Self.embeddedFailure(.wrongMac, mac: peer.label, pairing: true)))
            return
        }
        pairEmbedded(peer, pin: link.fingerprint, method: PairRequest.qr, key: { _ in PairingProof.qrKey(secret: link.secret) })
    }

    private func pairEmbedded(_ peer: EmbeddedNetwork.Peer, pin: Data?, method: String,
                              key: @escaping (Data) -> SymmetricKey?, code: String? = nil) {
        guard !connected, EmbeddedNetwork.shared.snapshot.state == .running,
              EmbeddedNetwork.shared.snapshot.peers.contains(where: { $0.id == peer.id && $0.online }) else {
            pairing = .failed(.macSaid(Self.embeddedFailure(.noAnswer, mac: peer.label, pairing: true)))
            return
        }
        reconnect = nil
        cancelRemoteDial()
        if connection != nil { finishDisconnect() }
        startPairing(candidates: [], pin: pin, key: key, method: method,
                     macName: peer.label, port: 47952, addresses: [], typed: nil,
                     overlay: false, scannedSecret: nil, busyRetried: false, embeddedPeer: peer, code: code)
    }

    private static func embeddedFailure(_ failure: RemoteDialPolicy.Failure, mac: String, pairing: Bool = false) -> String {
        switch failure {
        case .wrongMac:
            return "\(mac) presented a different key. If AppShare was reset on that Mac, forget it here and pair again."
        case .revoked where !pairing:
            return "\(mac) no longer accepts this iPad. Open Pair Device in AppShare on the Mac and pair again."
        case .revoked where pairing, .refused where pairing:
            return "Open Pair Device in AppShare on \(mac), then try again."
        case .busy:
            return "\(mac) is busy. Try again shortly."
        default:
            return "\(mac) didn’t connect through Tailscale. Check AppShare’s Tailscale connection on the Mac and try again."
        }
    }

    /// At launch: saved Macs without this device's key (a restore from a backup: the key is
    /// ThisDeviceOnly) are useless, and cleared, but only when the Keychain says the key is not
    /// there (DeviceIdentity.knownMissing). DEBUG: `-SillForgetMacs 1` clears them and the key;
    /// `-SillForgetHomeTLS 1` clears what this device learned of their home doors (`homeTLS`), so it
    /// dials an older Sill.app plainly again (docs/home-pairing-plan.md §3.4); `-SillPairURL`,
    /// `-SillPairCode` with `-SillPairAddress`, and `-SillDialSaved 1` start a pairing or a remote
    /// dial as Add a Mac… and a Remote row would, without the link's confirmation: `-SillPairURL`
    /// pairs at the link's own addresses only, where a confirmed link tries the home rows first
    /// (`confirmPendingLink`); `-SillDialSaved remotely` dials the first saved Mac as Connect
    /// Remotely does (a session that never moves home).
    func startRemote() {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "SillForgetMacs") {
            savedMacs = []
            DeviceIdentity.forget()
            persistSavedMacs()
            print("remote: saved Macs and the device key forgotten")
        }
        if UserDefaults.standard.bool(forKey: "SillForgetHomeTLS") {
            savedMacs = SavedMacs.forgettingHomeTLS(savedMacs)
            persistSavedMacs()
            print("home: homeTLS forgotten on every saved Mac")
        }
        #endif
        if !savedMacs.isEmpty, DeviceIdentity.knownMissing() {
            savedMacs = []
            persistSavedMacs()
        }
        #if DEBUG
        let d = UserDefaults.standard
        if let url = d.string(forKey: "SillPairURL") {
            if case .success(let link) = PairLink.parse(url) { pair(link: link, overlay: false) } else { pairing = .failed(.notALink) }
        } else if let code = d.string(forKey: "SillPairCode"), let address = d.string(forKey: "SillPairAddress") {
            pairTyped(code: code, address: address, overlay: false)
        } else if d.string(forKey: "SillDialSaved") == "remotely", let first = savedMacs.first {
            // As Connect Remotely dials it: a session that never moves home (S5).
            dialSaved(first.macID, why: .connectRemotely)
        } else if d.bool(forKey: "SillDialSaved"), let first = savedMacs.first {
            dialSaved(first.macID, why: .launchArgument)
        }
        #endif
    }

    // MARK: This device's path

    /// Watches the device's path, to tell "the Mac blinked" from "this device left home" after a
    /// loss (DiscoveryPolicy.remoteDialDue).
    func startPathMonitor() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let signature = Self.signature(of: path)
            DispatchQueue.main.async {
                guard let self, signature != self.pathSignature else { return }
                self.pathSignature = signature
                if self.reconnect != nil { self.reconnectIfListed() }
            }
        }
        monitor.start(queue: queue)
        pathMonitor = monitor
    }

    static func signature(of path: NWPath) -> String {
        let interfaces = path.availableInterfaces.map { "\($0.name):\($0.type)" }.sorted().joined(separator: ",")
        return "\(path.status)|\(interfaces)|\(path.isExpensive)"
    }

    /// This device's IPv4 networks (address and prefix), for the dial order's "a subnet this device
    /// shares".
    static func localIPv4Networks() -> [(address: [UInt8], prefix: Int)] {
        var out: [(address: [UInt8], prefix: Int)] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = entry.pointee
            guard let addr = i.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET), let mask = i.ifa_netmask,
                  i.ifa_flags & UInt32(IFF_UP) != 0, i.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let a = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let m = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let bytes = withUnsafeBytes(of: a) { Array($0) }
            out.append((bytes, UInt32(bigEndian: m).nonzeroBitCount))
        }
        return out
    }

    // MARK: Remote dials

    static func localDialAddress(_ address: MacAddress) -> Bool {
        RemoteDialPolicy.canDialOnLAN(address, allowLoopback: keepsLoopback)
    }

    /// Dials a saved Mac at its saved addresses (§7.5). A tap on its Remote row, Connect Remotely
    /// on its network row, the session after a pairing, the automatic reconnect, `-SillDialSaved`.
    func dialSaved(_ macID: String, why: DialReason, embeddedPeer: EmbeddedNetwork.Peer? = nil,
                   handoffCandidate: RemoteDialPolicy.Candidate? = nil, linkTarget: ConnectionLink.Target? = nil,
                   allowLinkAddressFallback: Bool = true) {
        guard let mac = savedMac(macID), let origin = SavedMacPairing(mac) else { return }
        let pin = origin.pin
        if let linkTarget {
            guard linkTarget.matches(mac), embeddedPeer == nil else { return }
        } else if why == .connectionLink {
            return
        }
        let bonjour = linkTarget.map { linkBonjour(for: $0.macID) } ?? []
        let name = displayName(macID)
        let localCandidates = embeddedPeer != nil || !allowLinkAddressFallback ? [] : RemoteDialPolicy.localCandidates(
            for: mac, allowLoopback: Self.keepsLoopback, localIPv4: Self.localIPv4Networks(), connectionLink: linkTarget != nil)
        if let peer = embeddedPeer {
            guard mac.embeddedPeerID == peer.id, mac.revoked != true, mac.newKey != true else { return }
            guard EmbeddedNetwork.shared.snapshot.state == .running else {
                status = "Sign in to Tailscale in AppShare to connect to \(name)."
                return
            }
        } else if mac.embeddedPeerID != nil || (localCandidates.isEmpty && bonjour.isEmpty && (linkTarget == nil || handoffCandidate == nil)) {
            if why != .automatic { status = "Choose \(name) in AppShare Network or connect on the same local network." }
            return
        }
        guard let identity = DeviceIdentity.existing() else {
            status = "This \(Self.deviceWord) has no key for \(name). Pair it again."
            return
        }
        cancelRemoteDial()
        if let old = connection, !connected {      // a home connection still coming up
            connection = nil
            old.cancel()
        }
        hostName = name
        let via = embeddedPeer == nil ? "on the local network" : "through Tailscale"
        status = why == .automatic ? "Reconnecting to \(name) \(via)…" : "Connecting to \(name) \(via)…"
        // The embedded route carries no OS address candidates. The old address route is LAN-only:
        // eligible advertised local addresses first, then typed local fallbacks in their own group
        // (`Candidate.typed`), pinned strictly to this record's key.
        let candidates = handoffCandidate.map { [$0] } ?? localCandidates
        #if DEBUG
        print("remote: dialing \(name) (\(macID)) \(why): \(candidates.map { "\($0.key)\($0.remembered ? " (remembered)" : $0.typed ? " (typed)" : "")" })")
        #endif
        // A Mac set up again (a new key) that this device paired again: at an address that names
        // one machine, its newer record's key may answer for this one, and a handshake completed
        // with it retires this record (RemoteDialPolicy.successors, SavedMacs.superseding).
        var successors: [String: [SavedMacPairing]] = [:]
        for c in candidates where handoffCandidate == nil && linkTarget == nil {
            let keys = RemoteDialPolicy.successors(of: mac, at: c, in: savedMacs, allowLoopback: Self.keepsLoopback)
                .compactMap(SavedMacPairing.init)
            if !keys.isEmpty { successors[c.key] = keys }
        }
        let connector = RemoteConnector(candidates: candidates, mode: .session(pin: pin), identity: identity, queue: queue,
                                        successors: successors.mapValues { $0.map(\.pin) }, embeddedPeer: embeddedPeer,
                                        bonjour: bonjour, authorize: pairingAuthorization(origin), strictLAN: linkTarget != nil,
                                        interfaces: pathMonitor?.currentPath.availableInterfaces ?? [])
        remoteDial = connector
        savedDialTarget = origin
        connector.onWinner = { [weak self, weak connector] winner in
            DispatchQueue.main.async {
                guard let self, let connector, self.remoteDial === connector else { winner.connection.cancel(); return }
                self.remoteDial = nil
                self.savedDialTarget = nil
                guard let currentSource = self.savedMac(macID), origin.matches(currentSource),
                      winner.connection.state == .ready else {
                    winner.connection.cancel()
                    self.status = ConnectionLink.Failure.needsPairing.message
                    return
                }
                if let linkTarget {
                    guard linkTarget.matches(self.savedMac(macID)), !winner.usedTunnel,
                          winner.fingerprint == linkTarget.pin, winner.connection.state == .ready,
                          RemoteConnector.matchesCheckedPath(winner.connection, endpoint: winner.connection.endpoint) else {
                        winner.connection.cancel()
                        self.status = ConnectionLink.Failure.needsPairing.message
                        return
                    }
                }
                var admitted = origin
                var macID = macID
                if winner.fingerprint != pin,
                   let successor = successors[winner.candidate.key]?.first(where: { $0.pin == winner.fingerprint }),
                   let newer = self.savedMac(successor.macID), successor.matches(newer),
                   RemoteDialPolicy.successors(of: currentSource, at: winner.candidate, in: self.savedMacs,
                                               allowLoopback: Self.keepsLoopback).contains(where: { $0.macID == newer.macID }) {
                    #if DEBUG
                    print("remote: \(winner.candidate.key) answered with the key of \(newer.macID), saved after \(macID): \(macID) superseded")
                    #endif
                    self.savedMacs = SavedMacs.superseding(old: macID, by: newer.macID, proof: winner.candidate.key, in: self.savedMacs)
                    if self.savedMac(macID) == nil { self.carryGroup(from: macID, to: newer.macID) }
                    self.persistSavedMacs()
                    if self.reconnect?.macID == macID {
                        self.reconnect?.macID = newer.macID
                        self.reconnect?.dialPairing = successor
                    }
                    macID = newer.macID
                    admitted = successor
                    self.hostName = self.displayName(macID)
                    self.status = why == .automatic ? "Reconnecting to \(self.hostName) remotely…" : "Connecting to \(self.hostName) remotely…"
                } else if winner.fingerprint != pin {
                    winner.connection.cancel()           // cannot happen: the verify block took no other key
                    self.remoteDialFailed(macID: macID, why: why, failure: .wrongMac, candidate: winner.candidate, embedded: embeddedPeer != nil)
                    return
                }
                self.remoteWinner(winner, macID: macID, why: why, embeddedPeerID: embeddedPeer?.id, connectionLink: linkTarget, pairing: admitted)
            }
        }
        connector.onFailed = { [weak self, weak connector] failed in
            DispatchQueue.main.async {
                guard let self, let connector, self.remoteDial === connector else { return }
                self.remoteDial = nil
                self.savedDialTarget = nil
                self.remoteDialFailed(macID: macID, why: why, failure: failed.failure, candidate: failed.candidate, embedded: embeddedPeer != nil, origin: origin)
            }
        }
        connector.start()
    }

    #if DEBUG
    /// `-SillRemoteRoute vpn|internet`: a remote session to a test host on loopback counts as one
    /// through Tailscale or over the internet, so the simulator can check the 60 fps request and
    /// the slow-link callout (S8).
    static var testRoute: RemoteRoute? {
        switch UserDefaults.standard.string(forKey: "SillRemoteRoute") {
        case "vpn": return .vpn("Tailscale")
        case "internet": return .internet
        default: return nil
        }
    }
    #else
    static var testRoute: RemoteRoute? { nil }
    #endif

    func cancelRemoteDial() {
        remoteDial?.cancel()
        remoteDial = nil
        savedDialTarget = nil
    }

    /// The first attempt to reach `.ready`: the session connection, not yet `connected`: with TLS
    /// 1.3 the device is ready before the Mac has judged its key, so its first window list decides.
    private func remoteWinner(_ w: RemoteConnector.Winner, macID: String, why: DialReason, embeddedPeerID: String?,
                              connectionLink: ConnectionLink.Target?, pairing: SavedMacPairing) {
        // Through a tunnel: the address's VPN service name when it has one ("Tailscale"), else "your
        // VPN" (a LAN address reached through a VPN into the home network, an unnamed tunnel).
        let c0 = w.candidate
        let service = c0.kind == MacAddress.vpn && !c0.via.isEmpty && !c0.via.hasPrefix("VPN (") ? c0.via : nil
        let route: RemoteRoute = embeddedPeerID != nil ? .embeddedTailscale
            : (Self.testRoute ?? (w.usedTunnel ? .vpn(service) : (c0.kind == MacAddress.internet ? .internet : .address)))
        #if DEBUG
        print("remote: \(w.candidate.key) is ready (\(route.phrase)); waiting for the window list")
        #endif
        let c = w.connection
        if let home = w.bonjour, let target = connectionLink {
            adopt(c, session: Session(route: home.direct ? .direct : .network, macID: macID,
                                      bonjourName: home.name, candidate: w.candidate, why: why,
                                      home: .saved(pin: target.pin), remotePin: w.fingerprint,
                                      endpoint: c.endpoint, connectionLink: target, dialPairing: pairing))
            awaitFirstList(c)
            return
        }
        adopt(c, session: Session(route: .remote(route), macID: macID, bonjourName: nil, candidate: w.candidate, why: why,
                                  remotePin: w.fingerprint, embeddedPeerID: embeddedPeerID, embeddedBridge: w.bridge,
                                  connectionLink: connectionLink, dialPairing: pairing))
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.connection === c, !self.connected else { return }
            self.connectionLost(c, end: .noWindowList)
            c.cancel()
        }
        firstListDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + RemoteDialPolicy.firstListDeadline, execute: deadline)
    }

    /// A remote session's first window list: now it is connected (the Mac admitted this device).
    func remoteSessionReady() {
        guard let s = session, case .remote(let r) = s.route, !connected else { return }
        firstListDeadline?.cancel()
        firstListDeadline = nil
        afterPairingWatch?.cancel()
        afterPairingWatch = nil
        // The automatic reconnect's remote dial goes on with the last session's tour decision.
        sessionConnected(reconnected: s.why == .automatic)
        reconnect = nil
        cancelHomeAsk(idleStatus: false)      // as at home (markConnected): no ask is left for the connect screen
        connected = true
        remoteRoute = r
        askedNearby = false
        connectedAt = Date()
        status = "Connected to \(hostName)"
        if case .paired = pairing { pairing = .idle }
        resetLiveness()
        if let id = s.macID, let i = savedMacs.firstIndex(where: { $0.macID == id }) {
            if s.embeddedPeerID == nil { savedMacs[i].lastWorked = s.candidate?.key ?? savedMacs[i].lastWorked }
            savedMacs[i].lastConnectedAt = Date()
            savedMacs[i].lastRoute = r.saved
            persistSavedMacs()
        }
        #if DEBUG
        print("remote: connected to \(hostName) \(r.phrase)")
        #endif
        updateDiscovery()
    }

    /// Every attempt failed, or the winner failed before its window list. An automatic dial tries
    /// again (2, 4, 8, then every 10 s) unless the Mac answered for good; anything else says why.
    func remoteDialFailed(macID: String, why: DialReason, failure: RemoteDialPolicy.Failure, candidate: RemoteDialPolicy.Candidate?, embedded: Bool = false, origin: SavedMacPairing? = nil) {
        if let origin, !origin.matches(savedMac(macID)) {
            reconnect = nil
            if reconnectingWindow { failWindowSelection() }
            status = ConnectionLink.Failure.needsPairing.message
            return
        }
        let name = displayName(macID)
        let words = embedded ? Self.embeddedFailure(failure, mac: name)
            : RemoteCopy.dialFailure(failure, mac: name, candidate: candidate, vpnName: nil, device: Self.deviceWord)
        if embedded, [.revoked, .wrongMac, .remoteOff].contains(failure) {
            EmbeddedNetwork.shared.suppressAutomaticSelection()
        }
        if embedded, failure == .revoked, let origin,
           let next = SavedMacs.revoking(origin, in: savedMacs) {
            savedMacs = next
            persistSavedMacs()
        }
        if reconnectingWindow {
            switch failure {
            case .wrongMac, .revoked, .remoteOff, .notSill:
                failWindowSelection()
            default:
                retryWindowSelection()
            }
            return
        }
        #if DEBUG
        print("remote: dial of \(name) failed: \(failure)\(candidate.map { " (\($0.key)\($0.remembered ? ", remembered" : $0.typed ? ", typed" : ""))" } ?? ""): “\(words)”")
        #endif
        switch why {
        case .automatic:
            guard var r = reconnect, r.macID == macID else { return }
            switch failure {
            case .revoked, .wrongMac, .remoteOff:
                r.remoteAllowed = false          // the Mac answered for good; its rows still count
                status = words
                if embedded { reconnect = nil; discoveryChanged(); return }
            default:
                r.remoteFailures += 1
                r.nextRemoteAt = ProcessInfo.processInfo.systemUptime + DiscoveryPolicy.remoteRetryDelay(
                    afterFailures: r.remoteFailures, jitter: .random(in: -1...1))
                status = embedded ? "Reconnecting to \(name) through Tailscale…" : "Reconnecting to \(name) remotely…"
            }
            reconnect = r
            reconnectIfListed()
        case .afterPairing:
            afterPairingWatch?.cancel()
            afterPairingWatch = nil
            pairing = .idle
            status = failure == .remoteOff ? words : "\(name) is saved. Tap it to connect."
        case .tap, .connectRemotely, .launchArgument, .connectionLink:
            status = words
        }
        discoveryChanged()
    }

    /// The connection ended (StreamClient.connectionLost). The Mac's own words first: a notice
    /// (GoodbyePolicy: a reason this build does not know) ends any session, a remote dial's winner
    /// before its window list included, with those words and a reconnect only when the Mac asks for
    /// one. Otherwise a remote dial whose winner never delivered its window list failed as a dial;
    /// a session that ran goes back to the connect screen with the words its end deserves, and a
    /// reconnect: the network row, the Direct row, then (a saved Mac) its saved addresses (§7.4).
    func sessionEnded(error: NWError?, end: RemoteDialPolicy.End?, waitsForForeground: Bool, backgroundSource: ReconnectSource?) {
        let s = session
        let goodbye = self.goodbye
        firstListDeadline?.cancel()
        firstListDeadline = nil
        let saved = s?.macID.flatMap { savedMac($0) }
        let name = saved.map { displayName($0.macID) } ?? hostName
        if let pairing = s?.dialPairing, !pairing.matches(saved) {
            reconnect = nil
            tearDown(status: ConnectionLink.Failure.needsPairing.message)
            return
        }
        if let goodbye, GoodbyePolicy.isNotice(goodbye) {
            endWithNotice(goodbye, session: s, saved: saved, name: name, waitsForForeground: waitsForForeground)
            return
        }
        if let s, s.route.isRemote, !connected, let id = s.macID {
            if let target = s.connectionLink, !target.matches(saved) {
                tearDown(status: ConnectionLink.Failure.needsPairing.message)
                return
            }
            let how: RemoteDialPolicy.End = end ?? goodbye.map { .goodbye($0.reason) } ?? error.map { e in
                if case .tls(let st) = e { return .tlsAfterReady(st) }
                return RemoteConnector.end(of: e)
            } ?? .posix(ECONNRESET)
            let failure = s.candidate.flatMap { RemoteDialPolicy.classify(how, candidate: $0, usedTunnel: nil) } ?? .noAnswer
            if failure == .revoked, let linkTarget = s.connectionLink,
               s.remotePin == linkTarget.pin, let next = SavedMacs.revoking(id, in: savedMacs) {
                savedMacs = next
                persistSavedMacs()
            }
            tearDown(status: status, restartSearch: false)
            remoteDialFailed(macID: id, why: s.why ?? .tap, failure: failure, candidate: s.candidate, embedded: s.embeddedPeerID != nil, origin: s.dialPairing)
            return
        }
        // At home over TLS: removed, pairing now required, or another key as the saved Mac
        // (StreamClient+Home). Every other end goes on below.
        if homeSessionEnded(s, error: error, goodbye: goodbye?.reason) { return }
        // The automatic reconnect's own dial of a row ended before it connected, without a goodbye
        // (it waited 5 s, failed, or brought no window list): one dial of the listing that did not
        // connect, not a session's end. The reconnect keeps what it was (its loss, its remote dials'
        // timing, its count of dials and its line) and looks again when DiscoveryPolicy.redialRow
        // says (issue #69). Before, it began afresh: "‹Mac› disconnected…", a new loss, and a dial at
        // once, every 5 s for good to a row whose dial only waits.
        if !connected, goodbye == nil, reconnect != nil, let s, !s.route.isRemote {
            #if DEBUG
            print("reconnect: the dial of \(hostName) did not connect (\(error.map { "\($0)" } ?? end.map { "\($0)" } ?? "closed"))")
            #endif
            tearDown(status: status, restartSearch: false)
            reconnectIfListed()
            return
        }
        let outcome = GoodbyePolicy.outcome(goodbye, mac: name, device: Self.deviceWord, saved: saved != nil)
        let shouldReconnect = outcome.reconnect && (s?.embeddedPeerID == nil || outcome.remoteAllowed)
        if s?.embeddedPeerID != nil, !outcome.remoteAllowed || !outcome.reconnect {
            EmbeddedNetwork.shared.suppressAutomaticSelection()
        }
        if goodbye?.reason == Goodbye.removed, let mac = saved,
           s?.connectionLink.map({ $0.matches(mac) && s?.remotePin == $0.pin }) ?? true,
           DiscoveryPolicy.removalRevokes(remote: s?.route.isRemote == true, trust: s?.home, savedKey: mac.fingerprintData),
           let next = SavedMacs.revoking(mac.macID, in: savedMacs) {
            // One trust list on the Mac: removed away is removed at home too. The row reads Not
            // paired, and a tap asks (docs/home-pairing-plan.md §7.6). Only a remote session's
            // goodbye gets here with a key (a TLS one at home ends in homeSessionEnded), and a
            // plain session's revokes nothing: it has no key, so anyone could have sent it.
            savedMacs = next
            persistSavedMacs()
        }
        tearDown(status: outcome.text)
        reconnect = shouldReconnect ? lostReconnect(session: s, saved: saved, name: name, remoteAllowed: outcome.remoteAllowed,
                                                      waitsForForeground: waitsForForeground, afterQuit: goodbye?.reason == Goodbye.quit) : nil
        reconnect?.backgroundSource = backgroundSource
        updateDiscovery()
        if shouldReconnect, !waitsForForeground {
            scheduleReconnectRetry()
            reconnectIfListed()
        }
    }

    /// A session ended by a notice (GoodbyePolicy): the Mac's words as the status line, spoken like
    /// every ended session's line (ConnectScreen), and no reconnect unless the Mac asked for one:
    /// nothing dials that Mac again until the person taps its row. A remote session refused before
    /// its first window list never left the connect screen, so its Remote rows stay (the search is
    /// not restarted), and an after-pairing dial's watch ends with its card going idle; the remote
    /// dial's failure rules, which would say "isn’t accepting remote connections" and redial, are
    /// not asked.
    private func endWithNotice(_ goodbye: Goodbye, session s: Session?, saved: SavedMac?, name: String, waitsForForeground: Bool) {
        let outcome = GoodbyePolicy.outcome(goodbye, mac: name, device: Self.deviceWord, saved: saved != nil)
        let shouldReconnect = outcome.reconnect && (s?.embeddedPeerID == nil || outcome.remoteAllowed)
        if s?.embeddedPeerID != nil, !outcome.remoteAllowed || !outcome.reconnect {
            EmbeddedNetwork.shared.suppressAutomaticSelection()
        }
        tearDown(status: outcome.text, restartSearch: connected)
        notice = Notice(text: outcome.text, storeLink: outcome.storeLink)
        if s?.why == .afterPairing {
            afterPairingWatch?.cancel()
            afterPairingWatch = nil
            pairing = .idle
        }
        reconnect = shouldReconnect ? lostReconnect(session: s, saved: saved, name: name, remoteAllowed: outcome.remoteAllowed,
                                                      waitsForForeground: waitsForForeground) : nil
        #if DEBUG
        print("session: the Mac said goodbye (\(goodbye.reason.isEmpty ? "unreadable" : goodbye.reason)): “\(outcome.text)”; \(outcome.reconnect ? "reconnecting" : "not reconnecting")")
        #endif
        discoveryChanged()
        if shouldReconnect, !waitsForForeground { scheduleReconnectRetry() }
    }

    /// The automatic reconnect after a session with this Mac ended on its own (§7.4). `afterQuit`:
    /// the session ended with goodbye `quit`, so the Mac's row that is going is left alone for
    /// DiscoveryPolicy.quitWait (`reconnectIfListed`); never for a notice. An open door's session
    /// leaves the key it saw, which the reconnect's dials pin (DiscoveryPolicy.reconnectKey); one that
    /// saw none (a tap's dial that ended before its handshake) the key the last session under its
    /// name saw (`openKeys`, the review of #255).
    private func lostReconnect(session s: Session?, saved: SavedMac?, name: String, remoteAllowed: Bool, waitsForForeground: Bool,
                               afterQuit: Bool = false) -> Reconnect {
        let bonjour = s?.bonjourName ?? saved?.bonjourName
        let earlier = bonjour.flatMap { openKeys[$0] }
        let openKey = DiscoveryPolicy.reconnectKey(lost: s?.home, earlier: earlier)
        #if DEBUG
        if openKey != nil, DiscoveryPolicy.reconnectKey(lost: s?.home) == nil {
            print("reconnect: the dial of \(name) saw no key; the reconnect pins the key the last session under its name saw")
        }
        #endif
        return Reconnect(macID: saved?.macID, bonjourName: bonjour, name: name,
                         lostAt: ProcessInfo.processInfo.systemUptime, pathAtLoss: pathSignature,
                         remoteAllowed: remoteAllowed,
                         rememberedDirect: bonjour.map { directWirelessMacs.contains($0) } ?? false,
                         afterQuit: afterQuit, openKey: openKey, embeddedPeerID: s?.embeddedPeerID,
                         waitsForForeground: waitsForForeground, connectionLink: s?.connectionLink, dialPairing: s?.dialPairing)
    }

    /// The automatic reconnect's look, at every browser change, path change and due time
    /// (§7.4): the Mac's network row at once (over its cable first when it says "Wired": `dial`);
    /// its Direct row only once that has stayed Direct for `directWait` and the network last listed
    /// the Mac `networkGrace` ago or more (DiscoveryPolicy.reconnectRow: its row blinks off while its
    /// listener is replaced, and a Mac back at home can show on awdl0 first); then, for a saved
    /// Mac, a remote dial when DiscoveryPolicy.remoteDialDue says so, again after 2, 4, 8, then
    /// every 10 s, and none 120 s after the loss. A row that appears while an automatic remote dial
    /// has no window list yet takes over from it; an established remote session is never moved.
    /// Unsaved Macs keep the old rule, by exact Bonjour name: two Macs can share a computer name
    /// ("MacBook Pro" and "MacBook Pro (2)"), and stripping the suffix would rejoin the wrong one.
    /// Never while a move is under way (`moveUnderWay`): a session at home whose connection went is
    /// carried on by one (StreamClient.rescue) and stays connected until it takes over, or until it
    /// fails and the session's end brings the reconnect here. After goodbye `quit`, a row listed
    /// since before the loss is the registration that is going (it outlives the goodbye by about a
    /// second): it is left alone for DiscoveryPolicy.quitWait, and the words "‹Mac› quit Sill…"
    /// stay meanwhile; the row listed again (Sill is back), or still listed after that, is taken as
    /// above.
    @discardableResult
    func reconnectIfListed() -> Bool {
        reconnectCheck?.cancel()
        reconnectCheck = nil
        guard !connected, !moveUnderWay, var r = reconnect, !r.waitsForForeground else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        let dialingAutomatically = remoteDial != nil || session?.why == .automatic
        guard connection == nil || dialingAutomatically else { return false }
        if let pairing = r.dialPairing, !pairing.matches(savedMac(pairing.macID)) {
            reconnect = nil
            status = ConnectionLink.Failure.needsPairing.message
            return false
        }
        if let target = r.connectionLink {
            guard target.matches(savedMac(target.macID)), now < r.lostAt + DiscoveryPolicy.redialWindow else {
                reconnect = nil
                status = "Stopped trying to reach \(r.name). Tap it to try again."
                return false
            }
            guard appInForeground, connection == nil, remoteDial == nil, now >= r.nextRemoteAt,
                  !r.afterQuit || now >= r.lostAt + DiscoveryPolicy.quitWait else { return false }
            r.nextRemoteAt = now + RemoteDialPolicy.wholeDial
            reconnect = r
            dialSaved(target.macID, why: .automatic, linkTarget: target, allowLinkAddressFallback: r.remoteAllowed)
            return remoteDial != nil
        }
        if let peerID = r.embeddedPeerID {
            guard !dialingAutomatically else { return false }
            guard r.remoteAllowed, let id = r.macID, let mac = savedMac(id), mac.embeddedPeerID == peerID,
                  mac.revoked != true, mac.newKey != true, EmbeddedNetwork.shared.enabled,
                  now < r.lostAt + DiscoveryPolicy.redialWindow else {
                reconnect = nil
                status = "Stopped trying to reach \(r.name). Tap it to try again."
                return false
            }
            guard appInForeground, now >= r.nextRemoteAt,
                  let peer = EmbeddedNetwork.shared.snapshot.peers.first(where: { $0.id == peerID && $0.online }) else { return false }
            dialSaved(id, why: .automatic, embeddedPeer: peer)
            return true
        }
        func matches(_ m: FoundMac) -> Bool {
            // A row whose key was another's when the reconnect took it by name: never again (§7.6).
            if pinRefusedRows.contains(m.id) { return false }
            // By its tag; else by name, never a row whose tag names another Mac (DiscoveryPolicy.rowMac).
            return DiscoveryPolicy.reconnectMatches(savedID: r.macID, bonjourName: r.bonjourName, rowMacID: m.macID,
                                                    rowName: m.name, rowCarriesTag: m.carriesTag)
        }
        let network = macs.first { $0.route == .network && matches($0) }
        let direct = macs.first { $0.route == .direct && matches($0) }
        // The network's sightings are by the name it lists: the Direct row's, else the name last
        // used with the Mac.
        let listedName = direct?.name ?? r.bonjourName
        let choice = DiscoveryPolicy.reconnectRow(network: network, networkSince: network.flatMap { sightings.since[$0.name] },
                                                  direct: direct, directSince: direct.flatMap { directSince[$0.name] },
                                                  networkLeftAt: listedName.flatMap { sightings.leftAt[$0] },
                                                  quitAt: r.afterQuit ? r.lostAt : nil, now: now)
        if let mac = choice.take, mac.endpoint != nil {
            // The row's door decides whether the reconnect dials it at all (DiscoveryPolicy.homeDial,
            // never an ask): a Mac that removed this device, or an unsaved one that requires
            // pairing, waits for a tap, and one whose Sill is too old for this build is not dialed.
            // An unsaved one on an open door is dialed pinned to the key its lost session saw
            // (DiscoveryPolicy.reconnectTrust): another key ends the reconnect (homeSessionEnded); a
            // plain door after that session is not dialed (a DEBUG build's), and the reconnect looks on.
            let id = mac.macID ?? r.macID
            let decision = homeDecision(mac, macID: id, tap: false)
            if DiscoveryPolicy.reconnectTrust(decision, savedPin: id.flatMap { savedMac($0)?.fingerprintData }, seen: r.openKey) != nil {
                // When (issue #69): the first dial of a listing at once, then 5, 10, 20 and every 30 s
                // while its dials do not connect (a Mac a sleep proxy answers for, one stopped), 12 at
                // most, in the foreground only (DiscoveryPolicy.redialRow). A listing seen afresh
                // starts again: the Mac's record renewed is the best sign it is back.
                let listing = mac.direct ? directSince[mac.name] : sightings.since[mac.name]
                if r.rowListing != listing {
                    r.rowListing = listing
                    r.rowDials = 0
                    r.lastRowDialAt = nil
                }
                let line = DiscoveryPolicy.reconnectLine(mac: r.name, failed: r.rowDials, direct: mac.direct)
                let due = DiscoveryPolicy.redialRow(failed: r.rowDials, lastDialAt: r.lastRowDialAt, foreground: appInForeground, now: now,
                                                    jitter: r.rowRetryJitter)
                guard due.dial else {
                    // Listed, and not dialled now: the line for the dials so far ("…may be asleep…",
                    // "Stopped trying…"), and the next look. No remote dial while a row lists the Mac.
                    reconnect = r
                    if status != line { status = line }
                    #if DEBUG
                    let note = "\(r.rowDials) \(due.recheckAt ?? -1) \(appInForeground)"
                    if lastRedialNote != note {
                        lastRedialNote = note
                        let next = due.recheckAt.map { String(format: "the next in %.1f s", $0 - now) }
                            ?? (appInForeground ? "no more of this listing" : "the next once back in the foreground")
                        print("reconnect: \(mac.name) is listed; \(r.rowDials) dial\(r.rowDials == 1 ? "" : "s") of it did not connect; \(next)")
                    }
                    #endif
                    if let at = due.recheckAt {
                        let work = DispatchWorkItem { [weak self] in self?.reconnectIfListed() }
                        reconnectCheck = work
                        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, at - now), execute: work)
                    }
                    return false
                }
                if dialingAutomatically, let c = connection { connection = nil; c.cancel(); tearDown(status: status, restartSearch: false) }
                cancelRemoteDial()
                r.rowDials += 1
                r.lastRowDialAt = now
                r.rowRetryJitter = .random(in: -1...1)
                reconnect = r        // kept until the row's connection is ready (a TLS one's: its first window list)
                #if DEBUG
                lastRedialNote = nil
                let pinnedToSeen = decision == .anyKey && r.openKey != nil
                print("reconnect: dialing \(mac.name) (dial \(r.rowDials) of this listing)"
                      + (pinnedToSeen ? ", pinned to the key its last session saw" : ""))
                #endif
                // False only when a TLS dial finds no key and none can be made: the status says why.
                guard dial(mac, macID: id, tap: false, seen: r.openKey) else { return false }
                status = line
                return true
            }
            if decision == .updateSill { status = DiscoveryPolicy.updateSillStatus(mac: mac.name) }
            #if DEBUG
            // A plain door under the name after a session that saw a key over TLS: never dialed by the
            // reconnect (DiscoveryPolicy.reconnectTrust, the review of #255), which looks on; a tap dials it.
            if decision == .plain, r.openKey != nil, lastRedialNote != "plain \(mac.name)" {
                lastRedialNote = "plain \(mac.name)"
                print("reconnect: \(mac.name) is a plain door now, and its last session saw a key over TLS: not dialed (a tap dials it)")
            }
            #endif
            // A row that waits for a tap (an unsaved Mac that now asks devices to pair, a saved one
            // that removed this device): the reconnect never asks, so it ends here, with the words
            // a goodbye would have brought, rather than "…reconnects when it's back" for ever.
            let savedRow = id.flatMap { savedMac($0) }
            if let end = DiscoveryPolicy.reconnectEnd(decision, saved: savedRow != nil, newKey: savedRow?.newKey == true) {
                reconnect = nil
                if dialingAutomatically, let c = connection { connection = nil; c.cancel(); tearDown(status: status, restartSearch: false) }
                cancelRemoteDial()
                switch end {
                case .removed: status = DiscoveryPolicy.HomeCopy.removed(mac: r.name, device: Self.deviceWord)
                case .newKey: status = DiscoveryPolicy.HomeCopy.newKey(mac: r.name, device: Self.deviceWord)
                case .pairingRequired: status = DiscoveryPolicy.HomeCopy.pairingRequired(mac: r.name, device: Self.deviceWord)
                }
                #if DEBUG
                print("reconnect: \(mac.name) waits for a tap (\(end)); the reconnect ends")
                #endif
                return false
            }
        }
        var wake = choice.recheckAt
        if let id = r.macID, r.remoteAllowed, let mac = savedMac(id), mac.embeddedPeerID == nil,
           mac.allAddresses.contains(where: Self.localDialAddress), !dialingAutomatically {
            if now >= r.lostAt + DiscoveryPolicy.redialWindow {
                r.remoteAllowed = false
                reconnect = r
                status = "Stopped trying to reach \(r.name). Tap it to try again."
            } else {
                let due = DiscoveryPolicy.remoteDialDue(listed: network != nil || direct != nil, lostAt: r.lostAt,
                                                        networkLeftAt: savedSightings.leftAt[id], rememberedDirect: r.rememberedDirect,
                                                        pathChangedSinceLoss: pathSignature != r.pathAtLoss, now: now)
                if due.dial, now >= r.nextRemoteAt {
                    dialSaved(id, why: .automatic)
                    return true
                }
                let next = due.dial ? r.nextRemoteAt : due.recheckAt
                wake = [wake, next, r.lostAt + DiscoveryPolicy.redialWindow].compactMap { $0 }.min()
            }
        }
        if let at = wake {
            let work = DispatchWorkItem { [weak self] in self?.reconnectIfListed() }
            reconnectCheck = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, at - now), execute: work)
        }
        return false
    }

    /// A tap on a saved Mac's network row menu: Connect Remotely, a remote dial at home, to test
    /// the VPN path.
    func connectRemotely(_ macID: String) {
        pendingConnectionLink = nil
        reconnect = nil
        dialSaved(macID, why: .connectRemotely)
    }

    // MARK: Kind 18

    /// Who this connection's Mac is. Signed by the key this connection showed in its handshake
    /// (`connectionKey`, DiscoveryPolicy.macInfoNamesSession) and matching a saved pin, it
    /// refreshes that Mac (name, port, addresses, only when newer) and names the session's Mac;
    /// otherwise (unsigned, signed by another key, or on a plain connection, which has none) it is
    /// shown in the panel's Away from home group and never saved: a Mac's kind 18 replayed on
    /// another Mac's connection names nothing, renames nothing, and makes nothing "Paired".
    func receiveMacInfo(_ signed: SignedMacInfo, endpoint: NWEndpoint?, connectionKey: Data?) {
        if let pairing = session?.dialPairing, !pairing.matches(savedMac(pairing.macID)) { return }
        if macInfoAt == nil { macInfoAt = Date() }
        guard let (info, fingerprint) = signed.verified(),
              DiscoveryPolicy.macInfoNamesSession(signer: fingerprint, connectionKey: connectionKey) else {
            macInfo = signed.unverifiedInfo()
            macInfoVerified = nil
            macInfoSaved = false
            return
        }
        macInfo = info
        macInfoVerified = (info, fingerprint)
        guard let i = savedMacs.firstIndex(where: { $0.macID == info.macID && $0.fingerprintData == fingerprint }) else {
            macInfoSaved = false
            return
        }
        macInfoSaved = true
        session?.macID = info.macID
        // The embedded route is defined only by its stable node ID. Its signed info cannot add
        // OS-network fallback addresses or trigger a move home.
        if session?.embeddedPeerID != nil { return }
        // A remote session's newest verified kind 18: the move home's must be at least as new as it
        // was when the move started (DiscoveryPolicy.HomeMoveInfo). The first one lets the move home
        // start (a Mac the network lists already moves 2 s after).
        if session?.route.isRemote == true {
            let first = homeInfo.latest == nil
            homeInfo.remote(info.issuedAt)
            if first { moveHomeIfListed() }
        }
        // A list that lacks a VPN address the last one had keeps it remembered (SavedMacs.remembering).
        var mac = SavedMacs.refreshed(savedMacs[i], info: info, fingerprint: fingerprint, allowLoopback: Self.keepsLoopback,
                                      now: Date().timeIntervalSince1970) ?? savedMacs[i]
        // The Bonjour name of a network or Direct connection to it: how a host without the tag is
        // still recognised.
        if case .service(let name, _, _, _)? = endpoint { mac.bonjourName = name }
        #if DEBUG
        if mac.rememberedAddresses != savedMacs[i].rememberedAddresses {
            let now = Date().timeIntervalSince1970
            let kept = (mac.rememberedAddresses ?? []).map { "\($0.address.host) (\($0.address.via), last listed \(Int(now - $0.listedAt)) s ago)" }
            print("remote: \(displayName(mac.macID)) lists \(mac.addresses.map(\.host)); VPN addresses remembered: \(kept.isEmpty ? "none" : kept.joined(separator: ", "))")
        }
        #endif
        if mac != savedMacs[i] {
            savedMacs[i] = mac
            persistSavedMacs()
        }
    }

    // MARK: Pairing

    /// "Pair This iPad…": asks the Mac this device is connected to at home to show its code. Over a
    /// session at home that speaks TLS, by the ask on a pairing connection of its own, whose answer
    /// the overlay then says (StreamClient+Home's `askOverStream`); over a plain one, kind 21, for
    /// which a plain door always opens a window. `mac`: what the overlay calls the Mac.
    func requestPairingCode(mac: String? = nil) {
        if let t = sessionPairingTarget {
            askOverStream(t, mac: mac ?? (macName.isEmpty ? hostName : macName))
            return
        }
        send(.pairingWanted, payload: Data())
    }

    /// The overlay's typed path: the address of this connection's Mac, from its kind 18, preferring
    /// a LAN address in a subnet this device shares (it is at home), with the Mac's remote port.
    func overlayAddress() -> String? {
        guard let info = macInfo, !info.addresses.isEmpty else { return nil }
        let order = RemoteDialPolicy.order(info.addresses.filter(Self.localDialAddress), remotePort: info.remotePort, lastWorked: nil,
                                           localIPv4: Self.localIPv4Networks())
        let local = Self.localIPv4Networks()
        let shared = order.first { c in
            RemoteDialPolicy.IPv4.parse(c.host).map { a in local.contains { RemoteDialPolicy.IPv4.sameNetwork(a, $0.address, prefix: $0.prefix) } } ?? false
        }
        guard let pick = shared ?? order.first else { return nil }
        return ParsedAddress(host: pick.host, port: pick.port, kind: pick.isIPv6 ? .ipv6 : (pick.isName ? .name : .ipv4)).text
    }

    func handleOpenURL(_ url: URL) {
        guard url.scheme?.lowercased() == "appshare" else { return }
        if url.host?.lowercased() == "connect" {
            openConnectionLink(url)
            return
        }
        guard url.host?.lowercased() == "pair" else { return }
        switch PairLink.parse(url.absoluteString) {
        case .success(let link):
            pendingConnectionLink = nil
            connectionLinkPrompt = nil
            pendingLink = link
            #if DEBUG
            print("remote: a link to pair with \(link.name) is waiting for the confirmation")
            #endif
        case .failure:
            pairing = .failed(.notALink)
        }
    }

    private var pairingBlocksConnectionLink: Bool {
        if case .working = pairing { return true }
        return pendingLink != nil || homeAsk != nil
    }

    private func openConnectionLink(_ url: URL) {
        pendingConnectionLink = nil
        connectionLinkPrompt = nil
        guard let link = ConnectionLink.parse(url) else {
            connectionLinkPrompt = .error(ConnectionLink.Failure.malformed.message)
            return
        }
        switch link.target(in: savedMacs, allowLoopback: Self.keepsLoopback) {
        case .failure(let failure): connectionLinkPrompt = .error(failure.message)
        case .success(let target):
            if connected, let owner = connection {
                guard session?.macID != target.macID else { return }
                connectionLinkPrompt = .switchMac(target, name: displayName(target.macID), owner: owner)
            } else {
                connectFromLink(target)
            }
        }
    }

    func connectFromLink(_ target: ConnectionLink.Target, replacing owner: NWConnection? = nil) {
        if let owner {
            guard connected, connection === owner, session?.macID != target.macID else { return }
        } else if connected {
            return
        }
        guard !pairingBlocksConnectionLink else {
            connectionLinkPrompt = .error("Finish pairing before opening a connection link.")
            return
        }
        guard target.matches(savedMac(target.macID)) else {
            connectionLinkPrompt = .error(ConnectionLink.Failure.needsPairing.message)
            return
        }
        if connected || connection != nil || remoteDial != nil || reconnectingWindow { finishDisconnect() }
        reconnect = nil
        EmbeddedNetwork.shared.skipAutomaticSelection()
        pendingConnectionLink = target
        status = "Looking for \(displayName(target.macID))…"
        startBrowsing()
        continueConnectionLink()
    }

    func continueConnectionLink() {
        guard let target = pendingConnectionLink, !connected, appInForeground, connection == nil, remoteDial == nil else { return }
        let id = target.macID
        if pairingBlocksConnectionLink || !target.matches(savedMac(id)) {
            pendingConnectionLink = nil
            status = pairingBlocksConnectionLink ? "Finish pairing before opening a connection link."
                : ConnectionLink.Failure.needsPairing.message
            return
        }
        if !linkBonjour(for: id).isEmpty || localNetworkDenied
            || ProcessInfo.processInfo.systemUptime >= searchingSince + DiscoveryPolicy.networkFirst {
            pendingConnectionLink = nil
            dialSaved(id, why: .connectionLink, linkTarget: target)
        }
    }

    private func linkBonjour(for id: String) -> [RemoteConnector.BonjourRoute] {
        var seen = Set<String>()
        var routes: [RemoteConnector.BonjourRoute] = []
        for row in macs where row.savedID == id && row.route != .remote && row.door != .plain
            && !pinRefusedRows.contains(row.id) {
            guard case .service(let name, let type, let domain, let bound)? = row.endpoint else { continue }
            let endpoint = NWEndpoint.service(name: name, type: type, domain: domain, interface: nil)
            let interfaces = [bound, row.linkInterface, row.wired, row.wifi].compactMap { $0 }
            routes += RemoteConnector.BonjourRoute.advertised(endpoint, interfaces: interfaces, direct: row.direct)
                .filter { seen.insert($0.key).inserted }
        }
        return routes
    }

    func invalidateStaleConnectionLinks() {
        if let target = pendingConnectionLink, !target.matches(savedMac(target.macID)) {
            pendingConnectionLink = nil
            status = ConnectionLink.Failure.needsPairing.message
        }
        if let target = savedDialTarget, !target.matches(savedMac(target.macID)) {
            cancelRemoteDial()
            reconnect = nil
            if reconnectingWindow { failWindowSelection() }
            status = ConnectionLink.Failure.needsPairing.message
        }
        if let target = session?.dialPairing, !target.matches(savedMac(target.macID)) {
            finishDisconnect(status: ConnectionLink.Failure.needsPairing.message)
        }
    }

    /// Confirmed: to the row the ask reached when it names that key, else the home rows pinned to
    /// its key, then its addresses, as before (StreamClient+Home's `pairLinkAtHome`).
    func confirmPendingLink() {
        guard let link = pendingLink else { return }
        pendingLink = nil
        pairLinkAtHome(link, overlay: connected, scanned: false)
    }

    func cancelPendingLink() { pendingLink = nil }

    /// The typed path: the address and the code as typed, checked here first (a typo never uses up
    /// one of the Mac's five tries, and nothing is sent).
    func pairTyped(code codeText: String, address addressText: String, overlay: Bool) {
        let address: ParsedAddress
        switch AddressParser.parse(addressText) {
        case .success(let a): address = a
        case .failure(.pairingLink):
            if case .success(let link) = PairLink.parse(addressText) { pair(link: link, overlay: overlay) } else { pairing = .failed(.notALink) }
            return
        case .failure(.zone): pairing = .failed(.zone); return
        case .failure: pairing = .failed(.address); return
        }
        switch PairingCode.check(codeText) {
        case .failure(.length): pairing = .failed(.codeLength)
        case .success(let code): pair(code: code, address: address, overlay: overlay)
        }
    }

    /// A code the scanner read, in the card or the overlay, found or tapped: a pairing starts only
    /// when RemoteDialPolicy.scanStartsPairing says so (never over one that runs; after a failure,
    /// the same code only from a tap).
    func scanned(_ link: PairLink, tapped: Bool, overlay: Bool) {
        var busy = false, failed = false
        switch pairing {
        case .working, .paired: busy = true
        case .failed: failed = true
        case .idle: break
        }
        guard RemoteDialPolicy.scanStartsPairing(busy: busy, failed: failed, secret: link.secret,
                                                 lastScanned: lastScannedSecret, tapped: tapped) else { return }
        // The home card's scanner, and Pair This iPad…'s over a session at home that speaks TLS: the
        // code goes to the home door (the row the ask reached, else the home rows pinned to its key),
        // never through kind 18's addresses. Add a Mac… pairs from afar, as before.
        if homeAsk?.phase == .shown || (overlay && sessionPairingTarget != nil) {
            pairLinkAtHome(link, overlay: overlay, scanned: true)
            return
        }
        pair(link: link, overlay: overlay, scanned: true)
    }

    /// After a failed scan, the scanner's caption says a tap on the code tries again.
    var scanRetryNeedsTap: Bool {
        if case .failed = pairing { return lastScannedSecret != nil }
        return false
    }

    /// The QR path: the link's addresses one at a time, pinned to its key.
    func pair(link: PairLink, overlay: Bool, scanned: Bool = false) {
        let addresses = link.addresses.map(RemoteDialPolicy.address(for:)).filter(Self.localDialAddress)
        if addresses.isEmpty {
            pairing = .failed(.macSaid("Use a local address or choose this Mac in AppShare Network."))
            return
        }
        let candidates = RemoteDialPolicy.order(addresses, remotePort: link.port, lastWorked: nil, localIPv4: Self.localIPv4Networks())
        startPairing(candidates: candidates, pin: link.fingerprint, key: { _ in PairingProof.qrKey(secret: link.secret) },
                     method: PairRequest.qr, macName: link.name, port: link.port, addresses: addresses, typed: nil,
                     overlay: overlay, scannedSecret: scanned ? link.secret : nil, busyRetried: false)
    }

    /// The typed path: one address, any P-256 key, bound into the proof with K from the code.
    func pair(code: String, address: ParsedAddress, overlay: Bool) {
        let a = RemoteDialPolicy.address(for: address)
        guard Self.localDialAddress(a) else {
            pairing = .failed(.macSaid("Use a local address or choose this Mac in AppShare Network."))
            return
        }
        let port = address.port ?? HostConfigDefaults.remotePort
        let candidates = [RemoteDialPolicy.Candidate(host: a.host, port: port, kind: a.kind, via: a.via)]
        startPairing(candidates: candidates, pin: nil, key: { _ in nil }, method: PairRequest.code, macName: nil, port: port,
                     addresses: [], typed: a, overlay: overlay, scannedSecret: nil, busyRetried: false, code: code)
    }

    // swiftlint-free by hand: the steps of one pairing, kept together. `scannedSecret`: the code's
    // secret when the scanner started it (see `scanned`), nil for a typed code or a confirmed link.
    private func startPairing(candidates: [RemoteDialPolicy.Candidate], pin: Data?, key: @escaping (Data) -> SymmetricKey?,
                              method: String, macName: String?, port: Int, addresses: [MacAddress], typed: MacAddress?,
                              overlay: Bool, scannedSecret: Data?, busyRetried: Bool, embeddedPeer: EmbeddedNetwork.Peer? = nil,
                              code: String? = nil) {
        embeddedPairingID = embeddedPeer?.id
        lastScannedSecret = scannedSecret
        pairingAttempt += 1
        let attempt = pairingAttempt
        let identity: RemoteIdentity
        do { identity = try DeviceIdentity.loadOrCreate() } catch {
            pairing = .failed(.noKey("\(error)"))
            return
        }
        pairingDial?.cancel()
        let shown = macName ?? candidates.first?.display ?? "your Mac"
        pairing = .working("Pairing with \(shown)…")
        #if DEBUG
        print("remote: pairing with \(shown) (\(method)) at \(candidates.map(\.key))")
        #endif
        let connector = RemoteConnector(candidates: candidates, mode: .pairing(pin: pin), identity: identity, queue: queue,
                                        embeddedPeer: embeddedPeer)
        pairingDial = connector
        let retry: (Double) -> Void = { [weak self] after in
            DispatchQueue.main.asyncAfter(deadline: .now() + after) {
                guard let self, self.pairingAttempt == attempt else { return }   // cancelled, or another pairing began
                self.startPairing(candidates: candidates, pin: pin, key: key, method: method, macName: macName, port: port,
                                  addresses: addresses, typed: typed, overlay: overlay, scannedSecret: scannedSecret,
                                  busyRetried: true, embeddedPeer: embeddedPeer, code: code)
            }
        }
        // On `queue`: the exchange runs there; its outcome hops to the main thread.
        connector.onWinner = { [weak self, weak connector] w in
            guard let self, let connector else { w.connection.cancel(); return }
            let compare: (String, ComparisonLine) -> Void = { code, line in
                DispatchQueue.main.async {
                    guard self.pairingDial === connector else { line.close(); return }
                    self.showComparison(code: code, mac: macName ?? w.candidate.display, line: line)
                }
            }
            self.exchange(w, identity: identity, method: method, code: code, key: key, compare: compare) { outcome in
                DispatchQueue.main.async {
                    guard self.pairingDial === connector else { return }
                    self.pairingDial = nil
                    if case .saved = outcome {} else { self.endComparison(closing: false) }
                    switch outcome {
                    case .saved(let result, let keyUsed):
                        self.embeddedPairingID = nil
                        self.afterComparison(result, method: method) {
                            self.paired(result, key: keyUsed, winner: w, identity: identity, method: method, linkName: macName, port: port,
                                        addresses: addresses, typed: typed, overlay: overlay, embeddedPeer: embeddedPeer)
                        }
                    case .refused(let r):
                        if r.reason == PairResult.busy, !busyRetried {
                            retry(max(0.2, min(r.retryAfter ?? 1, 10)))      // once, silently
                            return
                        }
                        self.pairing = .failed(Self.problem(for: r, mac: macName ?? w.candidate.display))
                    case .notPairing:
                        self.pairing = embeddedPeer == nil ? .failed(.notPairing(macName ?? "The Mac at \(w.candidate.display)"))
                            : .failed(.macSaid(Self.embeddedFailure(.refused, mac: shown, pairing: true)))
                    case .noProof:
                        self.pairing = embeddedPeer == nil ? .failed(.proofFailed(w.candidate.display))
                            : .failed(.macSaid("\(shown) couldn’t prove it knows this pairing code. Check the code on your Mac and try again."))
                    }
                }
            }
        }
        connector.onFailed = { [weak self, weak connector] failed in
            DispatchQueue.main.async {
                guard let self, let connector, self.pairingDial === connector else { return }
                self.pairingDial = nil
                let host = failed.candidate?.display ?? shown
                if embeddedPeer != nil {
                    self.pairing = .failed(.macSaid(Self.embeddedFailure(failed.failure, mac: shown, pairing: true)))
                    return
                }
                switch failed.failure {
                case .refused, .revoked:
                    // Nothing listening (Remote Access off and no pairing window), or a door that
                    // turned the pairing away in its handshake.
                    self.pairing = .failed(.notPairing(macName ?? "The Mac at \(host)"))
                case .notSill, .wrongMac: self.pairing = .failed(.notSill(host))
                case .localNetwork: self.pairing = .failed(.localNetwork(host))
                default: self.pairing = .failed(.nothingAnswered(host))
                }
            }
        }
        connector.start()
    }

    private enum ExchangeOutcome {
        case saved(PairResult, SymmetricKey?)
        case refused(PairResult)
        case notPairing
        case noProof
    }

    /// One pairing connection's exchange, on `queue`. A QR runs one proof: kind 19 with proof_D and
    /// `compare`, kind 20 back within 75 s, proof_M checked against the key and both fingerprints
    /// of this TLS session. A typed code runs the PAKE: kind 19 with Ya, the Mac's Yb back (the
    /// middle answer), the six digits, then proof_D in a PairCompareAnswer, then the final kind 20
    /// with proof_M checked against the one this device worked out. Closes it. `compare` gets the
    /// six digits with the connection's line: Codes Match's answer frame, or its close (Don't Match).
    private func exchange(_ w: RemoteConnector.Winner, identity: RemoteIdentity, method: String, code: String? = nil,
                          key makeKey: @escaping (Data) -> SymmetricKey?, compare: @escaping (String, ComparisonLine) -> Void,
                          done: @escaping (ExchangeOutcome) -> Void) {
        let c = w.connection
        let fpMac = w.fingerprint, fpDevice = identity.fingerprint
        var finished = false
        let queue = self.queue
        func finish(_ outcome: ExchangeOutcome) {
            guard !finished else { return }
            finished = true
            c.cancel()
            w.bridge?.close()
            done(outcome)
        }
        c.stateUpdateHandler = { state in
            if case .failed(let e) = state { queue.async { finish(RemoteDialPolicy.isPeerRefusal(e) ? .notPairing : .noProof) } }
        }
        queue.asyncAfter(deadline: .now() + RemoteDialPolicy.comparisonReplyDeadline) { finish(.noProof) }
        func send(_ payload: Data) {
            let message = StreamMessage(kind: .pairRequest, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                        payload: payload)
            c.send(content: message.serialized(), completion: .contentProcessed { _ in })
        }
        // One kind 20 from the Mac: the middle answer, or the final one.
        func readResult(_ then: @escaping (PairResult) -> Void) {
            c.receive(minimumIncompleteLength: StreamMessage.headerLength, maximumLength: StreamMessage.headerLength) { data, _, _, error in
                guard let data, let header = StreamMessage.parseHeader(data), header.kind == .pairResult,
                      header.payloadLength > 0, header.payloadLength <= StreamMessage.maxPairingPayload else {
                    finish(error.map { RemoteDialPolicy.isPeerRefusal($0) } == true ? .notPairing : .noProof)
                    return
                }
                c.receive(minimumIncompleteLength: header.payloadLength, maximumLength: header.payloadLength) { data, _, _, error in
                    guard let data, let result = Wire.decode(PairResult.self, from: data) else {
                        finish(error.map { RemoteDialPolicy.isPeerRefusal($0) } == true ? .notPairing : .noProof)
                        return
                    }
                    then(result)
                }
            }
        }
        if let code {
            // The typed code's PAKE. Nothing here derives a key from the code: it only
            // picks the generator, so a transcript cannot be ground against a guess.
            let context = PairingPAKE.Context(deviceFingerprint: fpDevice, macFingerprint: fpMac)
            guard !finished, c.state == .ready, let start = PairingPAKE.deviceStart(code: code, context: context) else {
                finish(.noProof)
                return
            }
            send(Wire.encode(PairRequest(method: method, proof: "", name: UIDevice.current.name,
                                        model: ClientStatsReporter.hardwareIdentifier, compare: true,
                                        pake: Base64URL.encode(start.message))))
            readResult { middle in
                guard !middle.ok, middle.reason == PairResult.pake,
                      let yb = middle.pake.flatMap(Base64URL.decode),
                      let device = PairingPAKE.deviceFinish(start, macMessage: yb) else {
                    finish(.refused(middle))
                    return
                }
                compare(device.compareCode,
                        ComparisonLine(accept: { queue.async {
                            guard !finished else { return }
                            send(Wire.encode(PairCompareAnswer(accepted: true, proof: Base64URL.encode(device.deviceProof))))
                        } }, close: { queue.async { finish(.noProof) } }))
                readResult { final in
                    guard final.ok else { finish(.refused(final)); return }
                    // Nothing is saved unless the Mac proved the same exchange, for the keys of
                    // this very session, and names itself by that key.
                    guard let proofM = final.proof.flatMap(Base64URL.decode),
                          PairingPAKE.isValidDeviceProof(proofM, expected: device.macProof),
                          final.macID == MacID.make(fingerprint: fpMac),
                          final.recognitionKey.flatMap(Base64URL.decode)?.count == 32 else {
                        finish(.noProof)
                        return
                    }
                    finish(.saved(final, nil))
                }
            }
            return
        }
        // The QR: a single proof. Its key is made off the network queue, which may be carrying a
        // home session's frames at the same time (the overlay).
        DispatchQueue.global(qos: .userInitiated).async {
            guard let key = makeKey(fpMac) else { queue.async { finish(.noProof) }; return }
            queue.async {
                guard !finished, c.state == .ready else { return }
                let proof = PairingProof.deviceProof(key: key, deviceFingerprint: fpDevice, macFingerprint: fpMac)
                send(Wire.encode(PairRequest(method: method, proof: Base64URL.encode(proof), name: UIDevice.current.name,
                                            model: ClientStatsReporter.hardwareIdentifier, compare: true)))
                let expected = PairingProof.macProof(key: key, macFingerprint: fpMac, deviceFingerprint: fpDevice)
                compare(PairingCompareCode.code(macProof: expected),
                        ComparisonLine(accept: { queue.async { guard !finished else { return }; StreamClient.sendCompareAnswer(on: c) } },
                                       close: { queue.async { finish(.noProof) } }))
                readResult { result in
                    guard result.ok else { finish(.refused(result)); return }
                    guard let proofM = result.proof.flatMap(Base64URL.decode),
                          PairingProof.isValidMacProof(proofM, key: key, macFingerprint: fpMac, deviceFingerprint: fpDevice),
                          result.macID == MacID.make(fingerprint: fpMac),
                          result.recognitionKey.flatMap(Base64URL.decode)?.count == 32 else {
                        finish(.noProof)
                        return
                    }
                    finish(.saved(result, key))
                }
            }
        }
    }

    // MARK: The comparison

    /// Kind 19 went out with `compare`: the card shows the six digits in place of "Pairing with…",
    /// with Codes Match and Don't Match, on that connection's `line`.
    func showComparison(code: String, mac: String, line: ComparisonLine) {
        comparisonLine?.close()
        comparisonLine = line
        pairingCompare = PairingComparison(code: code, mac: mac)
    }

    /// Codes Match's answer on the pairing connection (kind 19, PairCompareAnswer). On `queue`.
    static func sendCompareAnswer(on c: NWConnection) {
        let message = StreamMessage(kind: .pairRequest, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                    payload: Wire.encode(PairCompareAnswer(accepted: true)))
        c.send(content: message.serialized(), completion: .contentProcessed { _ in })
    }

    /// Kind 20 ok with proof_M checked. A Mac that compared (`compared`) granted only after both
    /// people accepted, so this device saves it when its own person did; a `compared` this person
    /// never accepted saves nothing. A typed code saves nothing without `compared`
    /// (PairingCompareCode.deviceMaySave): six digits can be ground from an intercepted proof. A
    /// QR pairing that did not compare (an older Mac) is saved at once, as before.
    func afterComparison(_ r: PairResult, method: String, save: @escaping () -> Void) {
        let comparison = pairingCompare
        endComparison(closing: false)
        guard PairingCompareCode.deviceMaySave(method: method, compared: r.compared) else {
            pairing = .failed(.comparisonMissing(comparison?.mac ?? r.name ?? "your Mac"))
            return
        }
        guard r.compared == true else { save(); return }
        guard let comparison, comparison.accepted else {
            pairing = .failed(.comparisonDeclined(comparison?.mac ?? r.name ?? "your Mac"))
            return
        }
        save()
    }

    /// Codes Match: sent to the Mac, which saves once its own person chose Trust too.
    func acceptComparison() {
        guard var c = pairingCompare, !c.accepted else { return }
        c.accepted = true
        pairingCompare = c
        comparisonLine?.accept()
    }

    /// Don't Match: nothing is saved, the pairing connection closes (so the Mac's kind 20, if it
    /// still waits, goes nowhere), and the card says why.
    func declineComparison() {
        guard let c = pairingCompare else { return }
        pairingAttempt += 1
        endComparison(closing: true)
        pairingDial?.cancel()
        pairingDial = nil
        homeDialer?.cancel()
        homeDialer = nil
        pairing = .failed(.comparisonDeclined(c.mac))
    }

    /// The six digits leave the card; `closing` also ends the pairing connection they belong to.
    func endComparison(closing: Bool) {
        let line = comparisonLine
        comparisonLine = nil
        if pairingCompare != nil { pairingCompare = nil }
        if closing { line?.close() }
    }

    /// A refused pairing's words, as the remote path says them; also Pair This iPad…'s over a
    /// stream at home (StreamClient+Home's `homeProblem`), which has no row to tap.
    static func problem(for r: PairResult, mac: String) -> PairingProblem {
        // A reason this build does not know, with the Mac's own words for it: those, not a guess.
        if let words = r.unknownReasonMessage { return .macSaid(words) }
        switch r.reason {
        case PairResult.code?: return .wrongCode(triesLeft: max(0, r.triesLeft ?? 0))
        case PairResult.expired?: return .expired
        case PairResult.stopped?: return .stopped(mac)
        case PairResult.busy?: return .notPairing(mac)
        default: return .notPairing(mac)       // "closed", or a reason this build does not know
        }
    }

    /// Kind 20 ok and proof_M checked: the Mac is saved, then a session is dialed (except from the
    /// overlay, where the home session simply goes on).
    private func paired(_ r: PairResult, key: SymmetricKey?, winner w: RemoteConnector.Winner, identity: RemoteIdentity, method: String,
                        linkName: String?, port: Int, addresses: [MacAddress], typed: MacAddress?, overlay: Bool,
                        embeddedPeer: EmbeddedNetwork.Peer?) {
        guard let macID = r.macID, let recognition = r.recognitionKey else { return }
        let name = SafeText.label(r.name ?? linkName ?? "Mac").isEmpty ? "Mac" : SafeText.label(r.name ?? linkName ?? "Mac")
        var mac = SavedMac(macID: macID, fingerprint: Base64URL.encode(w.fingerprint), name: name, recognitionKey: recognition,
                           remotePort: port, addresses: SavedMacs.filtered(addresses, allowLoopback: Self.keepsLoopback),
                           typedAddresses: typed.map { SavedMacs.filtered([$0], allowLoopback: Self.keepsLoopback) },
                           infoIssuedAt: 0, bonjourName: nil, lastWorked: embeddedPeer == nil ? w.candidate.key : nil, pairedAt: Date(), method: method,
                           lastConnectedAt: nil, lastRoute: nil, embeddedPeerID: embeddedPeer?.id)
        // Paired over a session at home (the overlay): that session's Mac is the one just paired
        // only when its kind 18 is signed by the key just paired. Then the session is with a saved
        // Mac, the record learns its Bonjour name, and it takes that kind 18's addresses: the typed
        // path knew only the address it dialed, and the Mac sends no new kind 18 for a pairing.
        // Another Mac's code or link, paired over this stream, is saved as the card saves it:
        // naming this session after that Mac made its end read as that Mac's, and the reconnect
        // went to that Mac.
        var sameMac = false
        if overlay, let s = session, !s.route.isRemote, let v = macInfoVerified, v.fingerprint == w.fingerprint, v.info.macID == macID {
            sameMac = true
            mac.bonjourName = s.bonjourName
            mac = SavedMacs.refreshed(mac, info: v.info, fingerprint: v.fingerprint, allowLoopback: Self.keepsLoopback,
                                      now: Date().timeIntervalSince1970) ?? mac
            session?.macID = macID
        }
        savedMacs = SavedMacs.adding(mac, to: savedMacs)
        persistSavedMacs()
        if let embeddedPeer { EmbeddedNetwork.shared.prefer(embeddedPeer.id) }
        pairing = .paired(displayName(macID))
        #if DEBUG
        print("remote: paired with \(name) (\(macID)), proof_M checked, pin saved\(overlay ? (sameMac ? "; this session's Mac" : "; not this session's Mac") : "")")
        #endif
        if overlay {
            if sameMac { macInfoSaved = true }
            return
        }
        dialSaved(macID, why: .afterPairing, embeddedPeer: embeddedPeer)
        let watch = DispatchWorkItem { [weak self] in
            guard let self, !self.connected else { return }
            self.cancelRemoteDial()
            if let c = self.connection { self.connection = nil; c.cancel(); self.tearDown(status: self.status, restartSearch: false) }
            self.pairing = .idle
            self.status = "\(self.displayName(macID)) is saved. Tap it to connect."
            self.discoveryChanged()
        }
        afterPairingWatch?.cancel()
        afterPairingWatch = watch
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: watch)
    }
}

/// The remote port devices assume when a typed address has none (the host's HostConfig is not
/// visible here).
enum HostConfigDefaults {
    static let remotePort = 7455
}

extension RemoteDialPolicy {
    /// The Mac turned this device's key away in the handshake: -9825 (it does not know the key)
    /// or -9829 (no certificate). On a pairing connection it means no pairing window is open.
    static func isPeerRefusal(_ error: NWError) -> Bool {
        if case .tls(let s) = error { return s == -9825 || s == -9829 }
        return false
    }
}
