import Foundation
import StreamProtocol

/// A URL selects an existing pairing. Its address is never handed to the network connector.
enum ConnectionLink: Equatable {
    case macID(String)
    case address(ParsedAddress)

    struct Target: Equatable {
        let macID: String
        let pin: Data
        let pairedAt: Date

        init?(mac: SavedMac) {
            guard mac.revoked != true, mac.newKey != true, mac.embeddedPeerID == nil,
                  let pin = mac.fingerprintData, MacID.make(fingerprint: pin) == mac.macID else { return nil }
            self.macID = mac.macID
            self.pin = pin
            self.pairedAt = mac.pairedAt
        }

        func matches(_ mac: SavedMac?) -> Bool {
            mac.flatMap(Target.init(mac:)) == self
        }
    }

    enum Failure: Error, Equatable {
        case malformed, outsideLAN, missing, ambiguous, needsPairing

        var message: String {
            switch self {
            case .malformed: return "This AppShare connection link is invalid."
            case .outsideLAN: return "Connection links require a saved Mac on the local network."
            case .missing: return "This Mac isn’t saved on this device. Pair it in AppShare first."
            case .ambiguous: return "More than one saved Mac uses this address. Copy a link from the Mac’s row in AppShare."
            case .needsPairing: return "Pair this Mac again in AppShare, then open its connection link."
            }
        }
    }

    static func parse(_ url: URL) -> ConnectionLink? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "appshare", parts.host?.lowercased() == "connect",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/",
              let items = parts.queryItems, items.count == 1, let value = items[0].value else { return nil }
        switch items[0].name {
        case "mac":
            guard value.utf8.allSatisfy({ $0 < 128 }) else { return nil }
            let id = value.uppercased()
            return MacID.isWellFormed(id) ? .macID(id) : nil
        case "address":
            guard case .success(let address) = AddressParser.parse(value) else { return nil }
            return .address(address)
        default: return nil
        }
    }

    static func url(for mac: SavedMac) -> URL? {
        guard Target(mac: mac) != nil else { return nil }
        return URL(string: "appshare://connect?mac=\(mac.macID)")
    }

    func target(in savedMacs: [SavedMac], allowLoopback: Bool) -> Result<Target, Failure> {
        let matches: [SavedMac]
        switch self {
        case .macID(let id):
            matches = savedMacs.filter { $0.macID == id }
        case .address(let address):
            guard RemoteDialPolicy.canDialOnLAN(RemoteDialPolicy.address(for: address), allowLoopback: allowLoopback) else {
                return .failure(.outsideLAN)
            }
            let host = Self.addressKey(address.host)
            matches = savedMacs.filter { mac in
                RemoteDialPolicy.localCandidates(for: mac, allowLoopback: allowLoopback, localIPv4: [],
                                                connectionLink: true).contains {
                    Self.addressKey($0.host) == host && (address.port == nil || address.port == $0.port)
                }
            }
        }
        guard matches.count <= 1 else { return .failure(.ambiguous) }
        guard let mac = matches.first else { return .failure(.missing) }
        guard mac.embeddedPeerID == nil else { return .failure(.outsideLAN) }
        guard let target = Target(mac: mac) else { return .failure(.needsPairing) }
        return .success(target)
    }

    private static func addressKey(_ value: String) -> String? {
        guard case .success(let address) = AddressParser.parse(value) else { return nil }
        let lower = address.host.lowercased()
        return lower.hasSuffix(".") ? String(lower.dropLast()) : lower
    }
}
