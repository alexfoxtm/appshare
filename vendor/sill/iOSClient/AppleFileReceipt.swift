import CryptoKit
import Darwin
import Foundation
import StreamProtocol

/// One Mac → iPhone or iPad file (kind 209) in a directory this receipt owns.
///
/// `init`, `append`, `verify`, and `discard` are synchronous. The session calls them only on its
/// serial file queue, never the UI or network queue. Nothing is created until `init`. The file is a
/// private `0600` regular file opened `O_EXCL` | `O_NOFOLLOW` inside a `0700` directory. Its name is
/// the offer's original name only when `FileTransfer` already accepts that name unchanged, so a
/// remote path or link cannot choose where bytes go. There is no document picker and no file-provider
/// save: after `verify` the UI exports `url`, and `discard`, a failed write or check, and `deinit`
/// delete that directory alone.
final class AppleFileReceipt {
    enum Fault: Error, Equatable {
        case invalid
        case hashMismatch
        case storage
    }

    let offer: FileTransfer.Offer
    let url: URL
    private(set) var received: UInt64

    private let directory: URL
    private let fileName: String
    private let directoryDevice: dev_t
    private let directoryInode: ino_t
    private var handle: FileHandle?
    private var hasher = SHA256()
    private var phase = Phase.receiving
    private var removed = false

    private enum Phase {
        case receiving
        case verified
        case failed
    }

    private struct Prepared {
        let directory: URL
        let url: URL
        let name: String
        let device: dev_t
        let inode: ino_t
        let handle: FileHandle
    }

    init(offer: FileTransfer.Offer, root: URL = FileManager.default.temporaryDirectory) throws {
        let prepared = try Self.prepare(offer: offer, root: root)
        self.offer = offer
        self.url = prepared.url
        self.received = 0
        self.directory = prepared.directory
        self.fileName = prepared.name
        self.directoryDevice = prepared.device
        self.directoryInode = prepared.inode
        self.handle = prepared.handle
    }

    func append(_ chunk: FileTransfer.Chunk) throws {
        guard phase == .receiving else { throw Fault.invalid }
        guard chunk.isValid, chunk.id == offer.id, chunk.offset == received else { throw invalidate(.invalid) }
        let count = UInt64(chunk.data.count)
        guard received <= offer.size, count <= offer.size - received else { throw invalidate(.invalid) }
        guard writeAll(chunk.data, at: received) else { throw invalidate(.storage) }
        var st = stat()
        let fd = handle?.fileDescriptor ?? -1
        guard fd >= 0, fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size >= 0,
              UInt64(st.st_size) == received + count else {
            throw invalidate(.invalid)
        }
        hasher.update(data: chunk.data)
        received += count
    }

    func verify() throws {
        if phase == .verified { return }
        guard phase == .receiving else { throw Fault.invalid }
        guard received == offer.size, fileStillOurs() else { throw invalidate(.invalid) }
        let digest = Self.hex(hasher.finalize())
        guard digest == offer.sha256 else { throw invalidate(.hashMismatch) }
        guard syncHandle() else { throw invalidate(.storage) }
        closeHandle()
        phase = .verified
    }

    func discard() {
        phase = .failed
        removeOwnDirectory()
    }

    deinit {
        removeOwnDirectory()
    }

    /// A new directory and an empty exclusive file, or a throw after removing anything this call created.
    private static func prepare(offer: FileTransfer.Offer, root: URL) throws -> Prepared {
        guard offer.isValid, let name = FileTransfer.sanitizeFileName(offer.name), name == offer.name,
              isSingleComponent(name) else {
            throw Fault.invalid
        }
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard let made = makeDirectory(directory) else { throw Fault.storage }
        let fd = name.withCString { openat(made.fd, $0, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600) }
        if fd < 0 || fchmod(fd, 0o600) != 0 || !isEmptyRegular(fd) {
            if fd >= 0 {
                close(fd)
                _ = name.withCString { unlinkat(made.fd, $0, 0) }
            }
            close(made.fd)
            removeEmptyDirectory(directory, device: made.device, inode: made.inode)
            throw Fault.storage
        }
        close(made.fd)
        return Prepared(directory: directory, url: directory.appendingPathComponent(name, isDirectory: false),
                        name: name, device: made.device, inode: made.inode,
                        handle: FileHandle(fileDescriptor: fd, closeOnDealloc: false))
    }

    private static func makeDirectory(_ directory: URL) -> (fd: Int32, device: dev_t, inode: ino_t)? {
        let created = directory.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return mkdir(path, 0o700) == 0
        }
        guard created else { return nil }
        let fd = directory.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else {
            directory.withUnsafeFileSystemRepresentation { path in
                if let path { rmdir(path) }
            }
            return nil
        }
        var st = stat()
        guard fchmod(fd, 0o700) == 0, fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            close(fd)
            directory.withUnsafeFileSystemRepresentation { path in
                if let path { rmdir(path) }
            }
            return nil
        }
        return (fd, st.st_dev, st.st_ino)
    }

    private static func isEmptyRegular(_ fd: Int32) -> Bool {
        guard fd >= 0 else { return false }
        var st = stat()
        return fstat(fd, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG && st.st_size == 0 && st.st_nlink == 1
    }

    private static func isSingleComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\")
            && (name as NSString).lastPathComponent == name
    }

    /// Removes `directory` only when it is still the inode `init` created, and only its file name.
    private static func removeEmptyDirectory(_ directory: URL, device: dev_t, inode: ino_t) {
        let fd = directory.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { return }
        var st = stat()
        let match = fstat(fd, &st) == 0 && st.st_dev == device && st.st_ino == inode
        close(fd)
        guard match else { return }
        directory.withUnsafeFileSystemRepresentation { path in
            if let path { rmdir(path) }
        }
    }

    private func fileStillOurs() -> Bool {
        guard let fd = handle?.fileDescriptor, fd >= 0, url.lastPathComponent == fileName else { return false }
        var onFD = stat()
        guard fstat(fd, &onFD) == 0, (onFD.st_mode & S_IFMT) == S_IFREG, onFD.st_size >= 0,
              UInt64(onFD.st_size) == received else { return false }
        var onPath = stat()
        let listed = url.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return lstat(path, &onPath) == 0
        }
        guard listed, (onPath.st_mode & S_IFMT) == S_IFREG else { return false }
        return onPath.st_dev == onFD.st_dev && onPath.st_ino == onFD.st_ino
    }

    private func writeAll(_ data: Data, at offset: UInt64) -> Bool {
        guard let fd = handle?.fileDescriptor, fd >= 0, !data.isEmpty else { return false }
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            var written = 0
            while written < data.count {
                let n = pwrite(fd, base.advanced(by: written), data.count - written, off_t(offset) + off_t(written))
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                written += n
            }
            return true
        }
    }

    private func syncHandle() -> Bool {
        guard let fd = handle?.fileDescriptor, fd >= 0 else { return false }
        while fsync(fd) != 0 {
            if errno != EINTR { return false }
        }
        return true
    }

    private func closeHandle() {
        guard let openHandle = handle else { return }
        handle = nil
        let raw = openHandle.fileDescriptor
        guard raw >= 0 else { return }
        while close(raw) != 0 && errno == EINTR {}
    }

    private func removeOwnDirectory() {
        closeHandle()
        guard !removed else { return }
        removed = true
        guard Self.isSingleComponent(fileName) else { return }
        let dirfd = directory.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard dirfd >= 0 else { return }
        var st = stat()
        let match = fstat(dirfd, &st) == 0 && st.st_dev == directoryDevice && st.st_ino == directoryInode
        if match {
            _ = fileName.withCString { unlinkat(dirfd, $0, 0) }
        }
        close(dirfd)
        guard match else { return }
        Self.removeEmptyDirectory(directory, device: directoryDevice, inode: directoryInode)
    }

    @discardableResult
    private func invalidate(_ fault: Fault) -> Fault {
        phase = .failed
        removeOwnDirectory()
        return fault
    }

    private static func hex(_ digest: SHA256Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
