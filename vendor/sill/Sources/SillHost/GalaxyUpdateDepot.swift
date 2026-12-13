import Foundation
import StreamProtocol

/// Only the APK selected locally by the staging tool can be served. A viewer supplies neither
/// a filename nor a path. Its request selects the matching SHA-256 of the current staged artifact.
package enum GalaxyUpdateDepot {
    package static func staged() -> (artifact: FileTransfer.UpdateArtifact, url: URL)? {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AppShare/android-update", isDirectory: true)
        let metadata = base.appendingPathComponent("update.json")
        guard let handle = try? FileHandle(forReadingFrom: metadata) else { return nil }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: FileTransfer.maxControlPayloadBytes + 1),
              bytes.count <= FileTransfer.maxControlPayloadBytes,
              let artifact = Wire.decode(FileTransfer.UpdateArtifact.self, from: bytes), artifact.isValid else { return nil }
        let url = base.appendingPathComponent(artifact.sha256 + ".apk")
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, let length = info.fileSize,
              length > 0, UInt64(length) == artifact.size else { return nil }
        return (artifact, url)
    }
}
