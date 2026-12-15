// A local address typed onto a saved Mac's record without pairing again (Add a Local Address… on
// its row or tile; adapted from Saffsanity/sill#446 head db16c867 to AppShare's LAN-only direct
// policy): what SavedMacs.addingTyped and activeTypedLocalTarget accept and refuse, LAN-only route
// enforcement (RemoteDialPolicy.canDialOnLAN / localCandidates), embedded peer-ID separation,
// typed provenance for both newly added and pre-existing typedAddresses, cert-pin-only / no
// successor keys / untrusted failure classification, effective-port and case-folded duplicates,
// cap, stale modal / Forget / revocation / key replacement / pending pairing, and kind 18 refresh.
// A function main.swift calls.
import Foundation
#if canImport(Darwin)
import Darwin
#endif

func typedAdd() {
    let day = 86_400.0
    let t0 = 1_794_000_000.0
    let fp = Data((0..<32).map { UInt8($0 &+ 41) })
    let id = MacID.make(fingerprint: fp)
    let wifi = MacAddress(host: "192.168.1.20", kind: MacAddress.lan, via: "Wi\u{2011}Fi")
    let tsName = MacAddress(host: "mac-mini.tail1234.ts.net", kind: MacAddress.vpn, via: "Tailscale")
    let localFallback = MacAddress(host: "192.168.1.35", port: 7456, kind: MacAddress.lan, via: "")
    let homeNet: [(address: [UInt8], prefix: Int)] = [([192, 168, 1, 77], 24)]
    let otherNet: [(address: [UInt8], prefix: Int)] = [([10, 0, 5, 2], 24)]

    func lanOnly(_ allowLoopback: Bool) -> (MacAddress) -> Bool {
        { R.canDialOnLAN($0, allowLoopback: allowLoopback) }
    }
    func record(_ addresses: [MacAddress] = [tsName, wifi], typed: [MacAddress]? = nil,
                remembered: [RememberedAddress]? = nil, embeddedPeerID: String? = nil,
                revoked: Bool? = nil, newKey: Bool? = nil, lastWorked: String? = nil) -> SavedMac {
        SavedMac(macID: id, fingerprint: Base64URL.encode(fp), name: "Mac mini",
                 recognitionKey: Base64URL.encode(Data(repeating: 9, count: 32)), remotePort: 7455,
                 addresses: addresses, typedAddresses: typed, infoIssuedAt: 0, bonjourName: nil,
                 lastWorked: lastWorked, pairedAt: Date(timeIntervalSince1970: t0), method: "qr",
                 lastConnectedAt: nil, lastRoute: nil, homeTLS: nil, revoked: revoked, newKey: newKey,
                 addressesListedAt: t0, rememberedAddresses: remembered, embeddedPeerID: embeddedPeerID)
    }
    func info(_ list: [MacAddress], issued: Double) -> MacInfo {
        MacInfo(macID: id, name: "Mac mini", issuedAt: issued, remoteAccess: true, remotePort: 7455,
                internet: false, addresses: list)
    }
    func keys(_ cs: [R.Candidate]) -> [String] { cs.map(\.key) }
    func key(_ host: String, _ port: Int? = nil) -> String { "\(host.lowercased())|\(port ?? 7455)" }

    // MARK: Added (private LAN literals and .local names)

    var list = [record()]
    var add = SavedMacs.addingTyped(localFallback, to: id, in: list, allowLoopback: false, canDial: lanOnly(false))
    guard case .added(let added) = add else { print("FAIL typed add: a new local address is added"); fails += 1; return }
    check("typed add: one typed local address, last in the record, existing routes preserved",
          added[0].typedAddresses == [localFallback] && added[0].addresses == [tsName, wifi])
    check("typed add: the record's list is what changed, in place",
          added.count == 1 && added[0].macID == id)
    check("typed add: the record decodes with it",
          SavedMacs.decode(SavedMacs.encode(added)) == added)
    let firstDial = R.localCandidates(for: added[0], allowLoopback: false, localIPv4: otherNet)
    check("typed add: localCandidates dials eligible advertised LAN first, then typed local fallback at its own port",
          keys(firstDial) == [key("192.168.1.20"), key("192.168.1.35", 7456)]
          && firstDial.map(\.typed) == [false, true])
    list = added

    let second = MacAddress(host: "10.0.5.9", kind: MacAddress.lan, via: "")
    add = SavedMacs.addingTyped(second, to: id, in: list, allowLoopback: false, canDial: lanOnly(false))
    check("typed add: a second local address goes after the first",
          { if case .added(let l) = add { return l[0].typedAddresses == [localFallback, second] }; return false }())

    let ula = MacAddress(host: "fd12::1", kind: MacAddress.lan, via: "")
    let dotLocal = R.address(for: try! AddressParser.parse("studio.local").get())
    let dotLocalTrailing = R.address(for: try! AddressParser.parse("studio.local.").get())
    check("typed add: .local and .local. classify as lan and are accepted",
          dotLocal.kind == MacAddress.lan && dotLocalTrailing.kind == MacAddress.lan
          && { if case .added = SavedMacs.addingTyped(ula, to: id, in: list, allowLoopback: false, canDial: lanOnly(false)) { return true }; return false }()
          && { if case .added = SavedMacs.addingTyped(dotLocal, to: id, in: list, allowLoopback: false, canDial: lanOnly(false)) { return true }; return false }())

    // MARK: LAN-only route policy (no external, public, port-forward, VPN, or standalone Tailscale)

    for (label, raw) in [
        ("public IPv4", "203.0.113.9"),
        ("public IPv4 outside 172.16/12", "172.32.0.1"),
        ("public IPv6", "2001:db8::20"),
        ("public domain / port-forward", "mac.example.net:7456"),
        ("standalone Tailscale IPv4", "100.101.102.103"),
        ("standalone Tailscale IPv6", "fd7a:115c:a1e0::1"),
        ("standalone Tailscale MagicDNS", "mac-mini.tail1234.ts.net"),
    ] {
        let parsed = try! AddressParser.parse(raw).get()
        let addr = R.address(for: parsed)
        check("typed add: refuses \(label) as notLocal",
              SavedMacs.addingTyped(addr, to: id, in: list, allowLoopback: false, canDial: lanOnly(false)) == .notLocal)
    }
    check("typed add: refuses VPN-kind private IP as notLocal",
          SavedMacs.addingTyped(MacAddress(host: "10.2.0.1", kind: MacAddress.vpn, via: "WireGuard"),
                                to: id, in: list, allowLoopback: false, canDial: lanOnly(false)) == .notLocal)

    // MARK: Dial order, pre-existing typed provenance, cert-pin-only, and failure safety

    // Even when a pre-existing saved typedAddress is on the device's shared subnet AND was
    // lastWorked, eligible advertised LAN routes still dial first and every typed candidate is
    // marked Candidate.typed == true. Non-LAN advertised/typed and remembered VPN entries stay out.
    let preExisting = record(
        [tsName, MacAddress(host: "203.0.113.9", kind: MacAddress.internet, via: "Router"), wifi],
        typed: [MacAddress(host: "10.0.5.9", kind: MacAddress.lan, via: ""),
                MacAddress(host: "100.101.102.103", kind: MacAddress.vpn, via: "Tailscale"),
                MacAddress(host: "mac.example.net", kind: MacAddress.internet, via: "")],
        remembered: [RememberedAddress(address: tsName, listedAt: t0)],
        lastWorked: "10.0.5.9|7455"
    )
    let preDial = R.localCandidates(for: preExisting, allowLoopback: false, localIPv4: otherNet)
    check("typed add: pre-existing saved typed addresses stay marked typed, after eligible advertised LAN, with VPN/public/remembered excluded",
          keys(preDial) == [key("192.168.1.20"), key("10.0.5.9")]
          && preDial.map(\.typed) == [false, true]
          && preDial.allSatisfy { !$0.remembered })

    // Even in generic RemoteDialPolicy.order, a typed VPN name stays in the typed group after the
    // Mac's own list (Copilot review finding from upstream #446).
    let genericOrder = R.order(
        [MacAddress(host: "203.0.113.9", kind: MacAddress.internet, via: "Router"), wifi],
        typed: [MacAddress(host: "mac-mini.tail9999.ts.net", kind: MacAddress.vpn, via: "Tailscale"),
                MacAddress(host: "192.168.1.35", kind: MacAddress.lan, via: "")],
        remotePort: 7455, lastWorked: "mac-mini.tail9999.ts.net|7455", localIPv4: homeNet)
    check("typed add: RemoteDialPolicy.order keeps typed group after the Mac's own list",
          keys(genericOrder) == [key("192.168.1.20"), key("203.0.113.9"),
                                 key("mac-mini.tail9999.ts.net"), key("192.168.1.35")]
          && genericOrder.map(\.typed) == [false, false, true, true])

    var typedCandidate = R.Candidate(host: "192.168.1.35", port: 7456, kind: MacAddress.lan, via: "")
    typedCandidate.typed = true
    var typedNameCandidate = R.Candidate(host: "studio.local", port: 7455, kind: MacAddress.lan, via: "")
    typedNameCandidate.typed = true
    var typedLoopback = R.Candidate(host: "127.0.0.1", port: 7455, kind: MacAddress.lan, via: "This Mac")
    typedLoopback.typed = true
    var typedNonLan = R.Candidate(host: "mac.example.net", port: 7456, kind: MacAddress.internet, via: "")
    typedNonLan.typed = true
    check("typed add: another key or non-AppShare TLS at a typed address counts for nothing (never wrongMac)",
          R.classify(.tls(-9808), candidate: typedCandidate, usedTunnel: false) == nil
          && R.classify(.tls(-9808), candidate: typedNonLan, usedTunnel: false) == nil
          && R.classify(.tls(-9836), candidate: typedCandidate, usedTunnel: false) == nil
          && R.classify(.tls(-9825), candidate: typedCandidate, usedTunnel: false) == nil
          && R.classify(.tls(-9829), candidate: typedCandidate, usedTunnel: false) == nil)
    check("typed add: a name that does not resolve at a typed address counts for nothing",
          R.classify(.dns(R.dnsNoSuchName), candidate: typedNameCandidate, usedTunnel: false) == nil
          && R.classify(.dns(R.dnsNoSuchRecord), candidate: typedNameCandidate, usedTunnel: false) == nil)
    check("typed add: the pinned Mac's own refusals and silence still count at a typed address",
          R.classify(.tlsAfterReady(-9825), candidate: typedCandidate, usedTunnel: false) == .revoked
          && R.classify(.tlsAfterReady(-9829), candidate: typedCandidate, usedTunnel: false) == .revoked
          && R.classify(.goodbye(Goodbye.remoteOff), candidate: typedCandidate, usedTunnel: false) == .remoteOff
          && R.classify(.timeout, candidate: typedCandidate, usedTunnel: false) == .noAnswer)
    let newer = SavedMac(macID: MacID.make(fingerprint: Data(repeating: 7, count: 32)),
                         fingerprint: Base64URL.encode(Data(repeating: 7, count: 32)), name: "Mac mini",
                         recognitionKey: Base64URL.encode(Data(repeating: 8, count: 32)), remotePort: 7455,
                         addresses: [wifi], typedAddresses: nil, infoIssuedAt: 0, bonjourName: nil, lastWorked: nil,
                         pairedAt: Date(timeIntervalSince1970: t0 + day), method: "qr", lastConnectedAt: nil, lastRoute: nil)
    check("typed add: no successor key is ever offered at a typed address (even DEBUG loopback or non-LAN)",
          R.successors(of: list[0], at: typedCandidate, in: [list[0], newer], allowLoopback: true).isEmpty
          && R.successors(of: list[0], at: typedLoopback, in: [list[0], newer], allowLoopback: true).isEmpty
          && R.successors(of: list[0], at: typedNonLan, in: [list[0], newer], allowLoopback: true).isEmpty)
    let listedLoopback = R.Candidate(host: "127.0.0.1", port: 7455, kind: MacAddress.lan, via: "This Mac")
    check("typed add: non-typed DEBUG loopback still resolves successors as before",
          !R.successors(of: list[0], at: listedLoopback, in: [list[0], newer], allowLoopback: true).isEmpty)

    // MARK: One destination once (by effective port, host case, and trailing dot)

    check("typed add: the same local address again is refused",
          SavedMacs.addingTyped(localFallback, to: id, in: list, allowLoopback: false, canDial: lanOnly(false)) == .alreadyDialed)
    check("typed add: one of the Mac's own advertised LAN addresses is refused (portless and explicit default port)",
          SavedMacs.addingTyped(MacAddress(host: "192.168.1.20", kind: MacAddress.lan, via: ""),
                                to: id, in: list, allowLoopback: false, canDial: lanOnly(false)) == .alreadyDialed
          && SavedMacs.addingTyped(MacAddress(host: "192.168.1.20", port: 7455, kind: MacAddress.lan, via: ""),
                                   to: id, in: list, allowLoopback: false, canDial: lanOnly(false)) == .alreadyDialed)
    check("typed add: advertised LAN host at a different port is a distinct destination",
          { if case .added = SavedMacs.addingTyped(MacAddress(host: "192.168.1.20", port: 7456, kind: MacAddress.lan, via: ""),
                                                   to: id, in: list, allowLoopback: false, canDial: lanOnly(false)) { return true }; return false }())
    let portlessFallback = MacAddress(host: "192.168.1.35", kind: MacAddress.lan, via: "")
    let addPortless = SavedMacs.addingTyped(portlessFallback, to: id, in: list, allowLoopback: false, canDial: lanOnly(false))
    check("typed add: a host without a port is distinct from the same host on an explicit non-default port",
          { if case .added(let l) = addPortless { return l[0].typedAddresses?.count == 2 }; return false }())
    if case .added(let l) = addPortless {
        check("typed add: the same portless destination again (or explicit remotePort) is refused",
              SavedMacs.addingTyped(portlessFallback, to: id, in: l, allowLoopback: false, canDial: lanOnly(false)) == .alreadyDialed
              && SavedMacs.addingTyped(MacAddress(host: "192.168.1.35", port: 7455, kind: MacAddress.lan, via: ""),
                                       to: id, in: l, allowLoopback: false, canDial: lanOnly(false)) == .alreadyDialed)
    }
    let withLocalName = [record([wifi], typed: [dotLocal])]
    check("typed add: .local case and trailing dot fold to the same destination",
          SavedMacs.addingTyped(MacAddress(host: "STUDIO.local", kind: MacAddress.lan, via: ""),
                                to: id, in: withLocalName, allowLoopback: false, canDial: lanOnly(false)) == .alreadyDialed
          && SavedMacs.addingTyped(dotLocalTrailing, to: id, in: withLocalName, allowLoopback: false, canDial: lanOnly(false)) == .alreadyDialed)
    // A legacy non-dialable VPN entry with a private IP in addresses must not falsely block adding
    // that IP as a local LAN address.
    let legacyVPNPrivate = [record([MacAddress(host: "10.2.0.1", kind: MacAddress.vpn, via: "old VPN")])]
    check("typed add: a non-dialable legacy VPN entry does not block adding a dialable local IP",
          { if case .added = SavedMacs.addingTyped(MacAddress(host: "10.2.0.1", kind: MacAddress.lan, via: ""),
                                                   to: id, in: legacyVPNPrivate, allowLoopback: false, canDial: lanOnly(false)) { return true }; return false }())

    // MARK: Never saved (keepable)

    check("typed add: link-local IPv4, link-local IPv6, and Release loopback are refused as notKeepable",
          SavedMacs.addingTyped(MacAddress(host: "169.254.100.5", kind: MacAddress.lan, via: ""),
                                to: id, in: list, allowLoopback: false, canDial: lanOnly(false)) == .notKeepable
          && SavedMacs.addingTyped(MacAddress(host: "fe80::1234", kind: MacAddress.lan, via: ""),
                                   to: id, in: list, allowLoopback: false, canDial: lanOnly(false)) == .notKeepable
          && SavedMacs.addingTyped(MacAddress(host: "127.0.0.1", kind: MacAddress.lan, via: ""),
                                   to: id, in: list, allowLoopback: false, canDial: lanOnly(false)) == .notKeepable
          && SavedMacs.addingTyped(MacAddress(host: "localhost", kind: MacAddress.lan, via: ""),
                                   to: id, in: list, allowLoopback: false, canDial: lanOnly(false)) == .notKeepable)
    check("typed add: loopback is kept in DEBUG when allowLoopback is true",
          { if case .added = SavedMacs.addingTyped(MacAddress(host: "127.0.0.1", kind: MacAddress.lan, via: ""),
                                                   to: id, in: list, allowLoopback: true, canDial: lanOnly(true)) { return true }; return false }())

    // MARK: The cap (8 typed addresses, preserving existing stored routes)

    let seven = (0..<7).map { MacAddress(host: "192.168.1.\(40 + $0)", kind: MacAddress.lan, via: "") }
    var capped = SavedMacs.addingTyped(MacAddress(host: "192.168.1.99", kind: MacAddress.lan, via: ""),
                                       to: id, in: [record(typed: seven)], allowLoopback: false, canDial: lanOnly(false))
    check("typed add: the eighth typed address is added",
          { if case .added(let l) = capped { return l[0].typedAddresses?.count == 8 }; return false }())
    capped = SavedMacs.addingTyped(MacAddress(host: "192.168.1.100", kind: MacAddress.lan, via: ""),
                                   to: id, in: [record(typed: seven + [localFallback])], allowLoopback: false, canDial: lanOnly(false))
    check("typed add: the ninth is refused as full", capped == .full)

    // MARK: Embedded peer-ID separation, revocation, key replacement, Forget, pending pairing, stale modal

    let openedPairing = SavedMacPairing(list[0])!
    let embedded = record([wifi], embeddedPeerID: "node-1")
    check("typed add: embedded peer-ID record is ineligible, hidden from localCandidates, and rejected as stale target",
          !SavedMacs.canAddTypedLocalAddress(embedded)
          && SavedMacs.addingTyped(localFallback, to: id, in: [embedded], allowLoopback: false, canDial: lanOnly(false)) == .ineligible
          && R.localCandidates(for: embedded, allowLoopback: false, localIPv4: homeNet).isEmpty
          && SavedMacs.activeTypedLocalTarget(openedPairing, in: [embedded], pendingPairing: false) == nil)

    let revoked = SavedMacs.revoking(id, in: [record()]) ?? []
    check("typed add: revoked record is ineligible and clears an open modal",
          SavedMacs.addingTyped(localFallback, to: id, in: revoked, allowLoopback: false, canDial: lanOnly(false)) == .ineligible
          && SavedMacs.activeTypedLocalTarget(openedPairing, in: revoked, pendingPairing: false) == nil)

    let markedNewKey = SavedMacs.markingNewKey(id, in: [record()]) ?? []
    check("typed add: newKey record is ineligible and clears an open modal",
          SavedMacs.addingTyped(localFallback, to: id, in: markedNewKey, allowLoopback: false, canDial: lanOnly(false)) == .ineligible
          && SavedMacs.activeTypedLocalTarget(openedPairing, in: markedNewKey, pendingPairing: false) == nil)

    let replaced = SavedMacs.replacingNewKey(old: id, new: newer.macID, in: markedNewKey + [newer])
    check("typed add: replaced/forgotten record is missing and clears an open modal",
          SavedMacs.addingTyped(localFallback, to: id, in: replaced, allowLoopback: false, canDial: lanOnly(false)) == .missing
          && SavedMacs.activeTypedLocalTarget(openedPairing, in: replaced, pendingPairing: false) == nil
          && SavedMacs.addingTyped(localFallback, to: id, in: [], allowLoopback: false, canDial: lanOnly(false)) == .missing
          && SavedMacs.activeTypedLocalTarget(openedPairing, in: [], pendingPairing: false) == nil)

    var badPin = record()
    badPin.fingerprint = "not-a-pin"
    check("typed add: record without readable pin is ineligible",
          SavedMacs.addingTyped(localFallback, to: id, in: [badPin], allowLoopback: false, canDial: lanOnly(false)) == .ineligible
          && SavedMacs.activeTypedLocalTarget(openedPairing, in: [badPin], pendingPairing: false) == nil)

    check("typed add: pending pairing invalidates active modal target while eligible idle record stays active",
          SavedMacs.activeTypedLocalTarget(openedPairing, in: list, pendingPairing: true) == nil
          && SavedMacs.activeTypedLocalTarget(openedPairing, in: list, pendingPairing: false)?.macID == id)

    let other = SavedMac(macID: MacID.make(fingerprint: Data(repeating: 2, count: 32)),
                         fingerprint: Base64URL.encode(Data(repeating: 2, count: 32)), name: "Studio",
                         recognitionKey: Base64URL.encode(Data(repeating: 3, count: 32)), remotePort: 7455,
                         addresses: [wifi], typedAddresses: nil, infoIssuedAt: 0, bonjourName: nil, lastWorked: nil,
                         pairedAt: Date(timeIntervalSince1970: t0), method: "qr", lastConnectedAt: nil, lastRoute: nil)
    add = SavedMacs.addingTyped(localFallback, to: id, in: [other, record()], allowLoopback: false, canDial: lanOnly(false))
    check("typed add: another record in the list is untouched",
          { if case .added(let l) = add { return l[0] == other && l[1].typedAddresses == [localFallback] }; return false }())

    // MARK: What survives after a kind 18 refresh

    let refreshed = SavedMacs.refreshed(list[0], info: info([wifi], issued: t0 + day - 7), fingerprint: fp,
                                        allowLoopback: false, now: t0 + day) ?? list[0]
    check("typed add: a kind 18's refresh keeps the typed local address",
          refreshed.typedAddresses == [localFallback] && refreshed.addresses == [wifi])
    let afterRefresh = R.localCandidates(for: refreshed, allowLoopback: false, localIPv4: otherNet)
    check("typed add: localCandidates after refresh keeps advertised LAN before typed LAN",
          keys(afterRefresh) == [key("192.168.1.20"), key("192.168.1.35", 7456)]
          && afterRefresh.map(\.typed) == [false, true])

    // A host port refresh makes the bare and explicit saved rows resolve to the same endpoint.
    let namedPort = MacAddress(host: dotLocal.host, port: 7456, kind: MacAddress.lan, via: "")
    let withCopies = record([wifi, dotLocal], typed: [dotLocal, namedPort])
    var embeddedCopy = other
    embeddedCopy.embeddedPeerID = "node-1"
    embeddedCopy.typedAddresses = [dotLocal]
    let authority = SavedMacAuthority([embeddedCopy, withCopies])
    let portChange = MacInfo(macID: id, name: withCopies.name, issuedAt: t0 + day, remoteAccess: true,
                             remotePort: 7456, internet: false, addresses: withCopies.addresses)
    let refreshedPort = SavedMacs.refreshed(withCopies, info: portChange, fingerprint: fp,
                                            allowLoopback: false, now: t0 + day)!
    authority.replace([embeddedCopy, refreshedPort])
    let afterPortChange = authority.snapshot
    var oneLeft = refreshedPort
    oneLeft.typedAddresses = [namedPort]
    var noneLeft = refreshedPort
    noneLeft.typedAddresses = nil
    let stalePort = SavedMacs.removingTyped(dotLocal, displayedPort: withCopies.remotePort, for: openedPairing,
                                           in: afterPortChange, pendingPairing: false)
    let removed = SavedMacs.removingTyped(dotLocal, displayedPort: refreshedPort.remotePort, for: openedPairing,
                                         in: afterPortChange, pendingPairing: false)
    let reloaded = removed.map { SavedMacs.decode(SavedMacs.encode($0)) }
    let removedLast = reloaded.flatMap {
        SavedMacs.removingTyped(namedPort, displayedPort: 7456, for: openedPairing, in: $0, pendingPairing: false)
    }
    check("typed remove: a port refresh keeps the card, rejects the stale row and removes only the selected saved entry",
          SavedMacs.activeTypedLocalTarget(openedPairing, in: afterPortChange, pendingPairing: false) == refreshedPort
          && stalePort == nil && reloaded == [embeddedCopy, oneLeft]
          && removedLast.map { SavedMacs.decode(SavedMacs.encode($0)) } == [embeddedCopy, noneLeft])

    var replacement = refreshedPort
    replacement.pairedAt = replacement.pairedAt.addingTimeInterval(1)
    authority.replace([embeddedCopy, replacement])
    let afterRepair = authority.snapshot
    check("typed address card: the same Mac ID and pin with a new pairing dismisses the card and blocks its stale actions",
          SavedMacs.activeTypedLocalTarget(openedPairing, in: afterRepair, pendingPairing: false) == nil
          && SavedMacs.removingTyped(dotLocal, displayedPort: 7456, for: openedPairing,
                                    in: afterRepair, pendingPairing: false) == nil)
}
