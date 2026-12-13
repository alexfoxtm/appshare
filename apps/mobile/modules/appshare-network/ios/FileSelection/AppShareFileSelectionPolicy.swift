import Foundation

// Adapted from AppShare's Apache-2.0 Sill sources (iOSClient/AppleFileSender.swift,
// AppleFileReceipt.swift, AppleFileReceiveViews.swift and StreamProtocol/FileTransfer.swift).
// See apps/mobile/modules/appshare-network/README.md for the upstream notice.

/// Generic metadata for one explicitly selected file. It carries no URL, path, bookmark
/// or bytes: only the approved name and the length native code measured.
struct AppShareFileMetadata: Equatable {
    let name: String
    let byteCount: UInt64
}

/// The allowlisted result vocabulary. Values are stable strings and never embed a path,
/// a provider message or anything the picker returned verbatim.
enum AppShareFileResultCode: String, Equatable {
    case busy
    case empty
    case multiple
    case notFileURL = "not-file-url"
    case directory
    case notRegularFile = "not-regular-file"
    case invalidName = "invalid-name"
    case unknownSize = "unknown-size"
    case tooLarge = "too-large"
    case unreadable
    case notCurrent = "not-current"
    case exportFailed = "export-failed"
}

/// One picked item described without its URL, so `decideSendSource` stays pure.
struct AppShareFileCandidate: Equatable {
    let isFileURL: Bool
    let isDirectory: Bool
    let isRegularFile: Bool
    let name: String
    let byteCount: UInt64?
}

/// The decision half of the Apple file-selection slice: no UIKit, no file I/O.
enum AppShareFileSelectionPolicy {
    /// The host's real per-file upload limit (UploadWire). Send is capped here even
    /// before a connection exists.
    static let maximumSendBytes: UInt64 = 2 * 1024 * 1024 * 1024
    /// FileTransfer's Mac → device per-file limit for an already verified receive.
    static let maximumReceivedBytes: UInt64 = 100 * 1024 * 1024
    static let maximumNameBytes = 255

    enum Decision: Equatable {
        case accept(AppShareFileMetadata)
        case refuse(AppShareFileResultCode)
    }

    /// The pinned single-component name rules from StreamProtocol FileTransfer:
    /// non-empty, at most 255 UTF-8 bytes, not a relative marker, no separators,
    /// controls, bidi overrides or invisible format characters.
    static func isApprovedName(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maximumNameBytes,
              value != ".", value != "..",
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        for scalar in value.unicodeScalars {
            if scalar == "/" || scalar == "\\" || scalar.value == 0 { return false }
            if scalar.value < 0x20 || scalar.value == 0x7F || (0x80...0x9F).contains(scalar.value) { return false }
            if (0x2028...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value) { return false }
            if (0x200B...0x200F).contains(scalar.value) || (0x2060...0x2064).contains(scalar.value)
                || scalar.value == 0xFEFF { return false }
        }
        return true
    }

    /// Exactly one explicit regular file, under the live owner. A picker result that
    /// arrives after cancel or after a replacement owner is stale and never adopted.
    static func decideSendSource(
        owner: UUID, currentOwner: UUID?, candidates: [AppShareFileCandidate],
        maximumBytes: UInt64 = maximumSendBytes
    ) -> Decision {
        guard currentOwner == owner else { return .refuse(.notCurrent) }
        guard let candidate = candidates.first else { return .refuse(.empty) }
        guard candidates.count == 1 else { return .refuse(.multiple) }
        guard candidate.isFileURL else { return .refuse(.notFileURL) }
        guard !candidate.isDirectory else { return .refuse(.directory) }
        guard candidate.isRegularFile else { return .refuse(.notRegularFile) }
        guard isApprovedName(candidate.name) else { return .refuse(.invalidName) }
        guard let byteCount = candidate.byteCount else { return .refuse(.unknownSize) }
        guard byteCount <= maximumBytes else { return .refuse(.tooLarge) }
        return .accept(AppShareFileMetadata(name: candidate.name, byteCount: byteCount))
    }

    /// The export source is an already verified receive: its approved name and length
    /// were checked before it became ready, and only the live owner may still export it.
    static func decideExport(
        owner: UUID, currentOwner: UUID?, name: String, byteCount: UInt64,
        maximumBytes: UInt64 = maximumReceivedBytes
    ) -> Decision {
        guard currentOwner == owner else { return .refuse(.notCurrent) }
        guard isApprovedName(name) else { return .refuse(.invalidName) }
        guard byteCount <= maximumBytes else { return .refuse(.tooLarge) }
        return .accept(AppShareFileMetadata(name: name, byteCount: byteCount))
    }
}
