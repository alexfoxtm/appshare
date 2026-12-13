import CryptoKit
import Darwin
import Foundation

// Adapted from AppShare's Apache-2.0 Sill sources (iOSClient/AppleFileSender.swift,
// AppleFileReceipt.swift). See apps/mobile/modules/appshare-network/README.md for the
// upstream notice.

/// The one picked send source, copied into a private directory this type owns. The URL
/// and digest stay native; callers hold only an opaque id and generic metadata.
final class AppShareFileSource: @unchecked Sendable {
    enum Failure: Error, Equatable {
        case unreadable
        case notRegularFile
        case tooLarge(maximum: UInt64)
        case changedDuringRead
        case cancelled
        case storage
    }

    let id = UUID()
    let metadata: AppShareFileMetadata
    let sha256: String

    private let directory: URL
    private let fileURL: URL
    private let lock = NSLock()
    private var released = false

    fileprivate init(directory: URL, fileURL: URL, metadata: AppShareFileMetadata, sha256: String) {
        self.directory = directory
        self.fileURL = fileURL
        self.metadata = metadata
        self.sha256 = sha256
    }

    /// Native-only read of the owned copy, never of the picked URL. Nil after release.
    func withFileURL<Value>(_ body: (URL) throws -> Value) rethrows -> Value? {
        lock.lock()
        let url = released ? nil : fileURL
        lock.unlock()
        guard let url else { return nil }
        return try body(url)
    }

    /// Removes only the directory this instance created, once.
    func release() {
        lock.lock()
        guard !released else { lock.unlock(); return }
        released = true
        lock.unlock()
        try? FileManager.default.removeItem(at: directory)
    }

    deinit { release() }
}

/// The write half: one bounded, hashed private copy of the picked file.
enum AppShareFileStager {
    static let chunkBytes = 65_536
    static let folderPrefix = "appshare-source-"

    /// Copies exactly one regular file into a fresh 0700 directory as a 0600 file,
    /// hashing while it writes. It never follows a link, never reads the picked URL
    /// again afterwards, and removes everything it made on failure or cancellation.
    static func stage(
        from source: URL, approvedName: String, maximumBytes: UInt64,
        isCancelled: () -> Bool
    ) -> Result<AppShareFileSource, AppShareFileSource.Failure> {
        guard source.isFileURL, AppShareFileSelectionPolicy.isApprovedName(approvedName) else {
            return .failure(.unreadable)
        }
        let fd = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .failure(.unreadable) }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= 0 else { return .failure(.unreadable) }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return .failure(.notRegularFile) }
        let size = UInt64(info.st_size)
        guard size <= maximumBytes else { return .failure(.tooLarge(maximum: maximumBytes)) }

        let manager = FileManager.default
        let directory = manager.temporaryDirectory
            .appendingPathComponent(folderPrefix + UUID().uuidString, isDirectory: true)
        let target = directory.appendingPathComponent(approvedName, isDirectory: false)
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
        } catch {
            return .failure(.storage)
        }
        func discard() { try? manager.removeItem(at: directory) }

        let out = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard out >= 0 else { discard(); return .failure(.storage) }
        let output = FileHandle(fileDescriptor: out, closeOnDealloc: true)
        var hasher = SHA256()
        var remaining = size
        while remaining > 0 {
            guard !isCancelled() else { discard(); return .failure(.cancelled) }
            let limit = Int(min(remaining, UInt64(chunkBytes)))
            let failure: AppShareFileSource.Failure? = autoreleasepool {
                guard let chunk = try? input.read(upToCount: limit), !chunk.isEmpty else {
                    return .changedDuringRead
                }
                guard !isCancelled() else { return .cancelled }
                guard (try? output.write(contentsOf: chunk)) != nil else { return .storage }
                hasher.update(data: chunk)
                remaining -= UInt64(chunk.count)
                return nil
            }
            if let failure {
                discard()
                return .failure(failure)
            }
        }
        guard !isCancelled() else { discard(); return .failure(.cancelled) }
        let extra: Data?
        do { extra = try input.read(upToCount: 1) } catch { discard(); return .failure(.unreadable) }
        guard extra?.isEmpty != false else { discard(); return .failure(.changedDuringRead) }
        guard (try? output.close()) != nil else { discard(); return .failure(.storage) }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return .success(AppShareFileSource(
            directory: directory, fileURL: target,
            metadata: AppShareFileMetadata(name: approvedName, byteCount: size), sha256: digest))
    }
}
