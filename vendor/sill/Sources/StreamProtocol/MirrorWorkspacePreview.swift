import Foundation

/// Kind 217. One composed picture of a Mac Space the Full Screen Mirror stream is not showing.
///
/// A paired hello says `mirrorWorkspacePreviews` 1, and only together with `mirrorWorkspaces`.
/// The payload is 36 ASCII bytes of the display's lowercase UUID, the Space id as a big-endian
/// UInt64, then a JPEG. The whole payload is at most `ImageBlob.sessionThumbnailMaxBytes`.
/// Space id 0 is refused. An older viewer ignores the kind. An older host ignores the hello flag.
public struct MirrorWorkspacePreview: Sendable, Equatable {
    public static let version = 1
    public static let prefixBytes = 44
    public static let maxBytes = ImageBlob.sessionThumbnailMaxBytes

    public let display: String
    public let space: UInt64
    public let jpeg: Data

    public static func encode(display: UUID, space: UInt64, jpeg: Data) -> Data? {
        guard space != 0, jpeg.count >= 4, jpeg.count <= maxBytes - prefixBytes,
              jpeg.starts(with: [0xff, 0xd8]) else { return nil }
        var payload = Data(display.uuidString.lowercased().utf8)
        payload.appendBigEndian(space)
        payload.append(jpeg)
        return payload
    }

    public static func decode(_ payload: Data) -> Self? {
        guard (prefixBytes + 4)...maxBytes ~= payload.count,
              let display = String(data: payload.prefix(36), encoding: .ascii),
              UUID(uuidString: display)?.uuidString.lowercased() == display else { return nil }
        let space = payload.readBigEndian(UInt64.self, at: 36)
        let jpeg = payload.dropFirst(prefixBytes)
        guard space != 0, jpeg.starts(with: [0xff, 0xd8]) else { return nil }
        return Self(display: display, space: space, jpeg: Data(jpeg))
    }

    /// A viewer asks once for the pictures it cleared. This is not a JPEG, so `decode` refuses it.
    public static let returnAsk = Data("return".utf8)

    public static func isReturnAsk(_ payload: Data) -> Bool {
        payload == returnAsk
    }
}

/// Which picture a desktop card draws. A snapshot taken on this device wins.
public enum MirrorWorkspaceCardPicture: Equatable, Sendable {
    case local
    case host
    case none

    public static func choose(hasLocal: Bool, hasHost: Bool) -> Self {
        if hasLocal { return .local }
        if hasHost { return .host }
        return .none
    }

    /// Spaces on one display. `ViewerMirrorState.Workspaces` applies `Spaces.maxCount` to each display.
    public static let hostPictureLimit = ViewerMirrorState.Spaces.maxCount

    /// Listed cards on `grantedDisplay`, in catalog order, at most `limit`.
    /// Cards of other displays cannot hold a host picture, so they do not count and are not kept.
    /// A card that left the list is absent. A local snapshot does not drop the host picture;
    /// the snapshot still wins when the card is drawn. A later card does not evict an earlier one.
    public static func hostPicturesToKeep(listed: [(display: String, space: String)],
                                          grantedDisplay: String?,
                                          limit: Int = hostPictureLimit) -> [String] {
        guard let granted = grantedDisplay, !granted.isEmpty, limit > 0 else { return [] }
        let covered = granted.lowercased()
        var kept: [String] = []
        var seen = Set<String>()
        for card in listed where card.display.lowercased() == covered {
            let key = card.display + ":" + card.space
            guard seen.insert(key).inserted else { continue }
            if kept.count >= limit { continue }
            kept.append(key)
        }
        return kept
    }
}
