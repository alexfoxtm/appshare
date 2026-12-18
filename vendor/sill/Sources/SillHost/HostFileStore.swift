import CryptoKit
import Darwin
import Foundation
import StreamProtocol

/// Holds every directory and the temporary file open until the exclusive rename completes.
final class HostFileStore {
    enum Failure: String, Error { case cantSave, noRoom, invalid, hashMismatch, cancelled }
    static let defaultPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/AppShare").path
    static let staging = ".AppShare Incoming"
    private static let directoryFlags = O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC
    let offer: FileTransfer.Offer
    let folder: String
    private let directory: FileHandle
    private let staging: FileHandle
    private let file: FileHandle
    private let temporary: String
    private var hash = SHA256()
    private(set) var written: UInt64 = 0

    private static func opened(_ fd: Int32) throws -> FileHandle {
        guard fd >= 0 else { throw Failure.cantSave }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private static func path(of fd: Int32) -> String? {
        var bytes = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &bytes) == 0 else { return nil }
        return String(cString: bytes)
    }

    private static func directory(_ path: String, createDefault: Bool) throws -> FileHandle {
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path
        guard path.hasPrefix("/"), path != "/", !path.utf8.contains(0),
              !["/System", "/Library", "/Applications", "/private/etc", "/usr", "/bin", "/sbin", library]
                .contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { throw Failure.cantSave }
        var dir = try opened(open("/", directoryFlags))
        let parts = path.dropFirst().components(separatedBy: "/")
        for (index, name) in parts.enumerated() {
            guard !name.isEmpty, name != ".", name != ".." else { throw Failure.cantSave }
            if createDefault, path == defaultPath, index == parts.count - 1 {
                guard mkdirat(dir.fileDescriptor, name, 0o755) == 0 || errno == EEXIST else { throw Failure.cantSave }
            }
            dir = try opened(openat(dir.fileDescriptor, name, directoryFlags))
        }
        guard Self.path(of: dir.fileDescriptor) == path, faccessat(dir.fileDescriptor, ".", W_OK, 0) == 0 else { throw Failure.cantSave }
        return dir
    }

    /// Whether this Mac can put a file in the folder: a probe is created and renamed there, then
    /// removed. A volume without RENAME_EXCL still passes, because `commit` falls back to a
    /// reserved rename; one that cannot take a file at all fails here, when the folder is chosen,
    /// rather than after a whole transfer.
    private static func placesFile(_ dir: FileHandle) -> Bool {
        let name = ".AppShare Probe " + UUID().uuidString
        let moved = name + ".moved"
        let fd = openat(dir.fileDescriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        close(fd)
        guard renameat(dir.fileDescriptor, name, dir.fileDescriptor, moved) == 0 else {
            unlinkat(dir.fileDescriptor, name, 0)
            return false
        }
        unlinkat(dir.fileDescriptor, moved, 0)
        return true
    }

    static func validate(_ path: String, createDefault: Bool = false) -> Bool {
        guard let dir = try? directory(path, createDefault: createDefault) else { return false }
        return placesFile(dir)
    }

    /// Whether the folder can take a file now, or is the default AppShare can make again.
    /// A chosen folder must already be there; AppShare never creates one the person chose.
    static func usable(_ path: String) -> Bool {
        if validate(path) { return true }
        guard path == defaultPath else { return false }
        var entry = stat()
        guard lstat(path, &entry) != 0, errno == ENOENT else { return false }
        return (try? directory((path as NSString).deletingLastPathComponent, createDefault: false)) != nil
    }

    init(folder: String, offer: FileTransfer.Offer) throws {
        guard UploadWire.Frame.offer(offer).encoded() != nil else { throw Failure.invalid }
        self.folder = folder
        self.offer = offer
        directory = try Self.directory(folder, createDefault: true)
        let d = directory.fileDescriptor
        var space = statfs()
        guard fstatfs(d, &space) == 0, space.f_bavail >= (offer.size + 2_000_000_000) / UInt64(max(1, space.f_bsize)) + 1 else {
            throw Failure.noRoom
        }
        guard mkdirat(d, Self.staging, 0o700) == 0 || errno == EEXIST else { throw Failure.cantSave }
        staging = try Self.opened(openat(d, Self.staging, Self.directoryFlags))
        var st = stat()
        guard fstat(staging.fileDescriptor, &st) == 0, st.st_uid == getuid(),
              fchmod(staging.fileDescriptor, 0o700) == 0 else { throw Failure.cantSave }
        // Local random name; a peer never chooses or reuses another writer's staging file.
        temporary = UUID().uuidString.lowercased() + ".part"
        file = try Self.opened(openat(staging.fileDescriptor, temporary, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600))
        guard flock(file.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else { throw Failure.cantSave }
    }

    deinit { unlinkat(staging.fileDescriptor, temporary, 0) }

    func write(_ chunk: FileTransfer.Chunk) throws {
        guard chunk.id == offer.id, chunk.offset == written, written <= offer.size,
              UInt64(chunk.data.count) <= offer.size - written else { throw Failure.invalid }
        do { try file.write(contentsOf: chunk.data) } catch {
            throw (errno == ENOSPC || errno == EDQUOT) ? Failure.noRoom : Failure.cantSave
        }
        hash.update(data: chunk.data)
        written += UInt64(chunk.data.count)
    }

    func verify() throws {
        guard written == offer.size, hash.finalize().map({ String(format: "%02x", $0) }).joined() == offer.sha256 else { throw Failure.hashMismatch }
        let fd = file.fileDescriptor
        let quarantine = Data("0081;\(String(Int(Date().timeIntervalSince1970), radix: 16));AppShare;\(UUID().uuidString)".utf8)
        let origin = try PropertyListSerialization.data(fromPropertyList: ["Received through AppShare"], format: .binary, options: 0)
        for (key, data) in [("com.apple.quarantine", quarantine), ("com.apple.metadata:kMDItemWhereFroms", origin)] {
            guard data.withUnsafeBytes({ fsetxattr(fd, key, $0.baseAddress, $0.count, 0, 0) }) == 0 else { throw Failure.cantSave }
        }
        guard fchmod(fd, 0o644) == 0, fsync(fd) == 0 else { throw Failure.cantSave }
    }

    /// The exclusive rename, which never replaces a name but which exFAT and FAT32 refuse.
    private func renameExclusive(_ name: String) -> Int32 {
        renameatx_np(staging.fileDescriptor, temporary, directory.fileDescriptor, name, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
    }

    /// For a volume without RENAME_EXCL: claim the name with an exclusive create, then rename over
    /// our own placeholder. An existing file still loses only to EEXIST, so nothing is replaced.
    private func renameReserved(_ name: String) -> Int32 {
        let d = directory.fileDescriptor
        let placeholder = openat(d, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard placeholder >= 0 else { return errno }
        var claimed = stat()
        let known = fstat(placeholder, &claimed) == 0
        close(placeholder)
        if renameat(staging.fileDescriptor, temporary, d, name) == 0 { return 0 }
        let failure = errno
        // Remove only our own placeholder: a name swapped out from under us is not ours to delete.
        var current = stat()
        if known, fstatat(d, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
           current.st_dev == claimed.st_dev, current.st_ino == claimed.st_ino {
            unlinkat(d, name, 0)
        }
        return failure
    }

    /// Called only by the current consent/connection owner, after verification. Never replaces a name.
    func commit(placing: (_ rename: () -> Int32) -> Int32?) throws -> UploadWire.Receipt {
        var source = stat(), named = stat()
        guard Self.path(of: directory.fileDescriptor) == folder,
              Self.path(of: staging.fileDescriptor) == folder + "/" + Self.staging,
              fstat(file.fileDescriptor, &source) == 0, source.st_nlink == 1, source.st_size == Int64(offer.size),
              fstatat(staging.fileDescriptor, temporary, &named, AT_SYMLINK_NOFOLLOW) == 0,
              named.st_dev == source.st_dev, named.st_ino == source.st_ino else { throw Failure.cantSave }
        var error: Failure?
        let name = UploadNames.unique(UploadNames.clean(offer.name)) { name in
            guard error == nil else { return false }
            let receipt = UploadWire.Receipt(id: offer.id, savedFolder: folder, savedName: name)
            guard UploadWire.Frame.complete(receipt).encoded() != nil else { error = .cantSave; return false }
            guard let first = placing({ self.renameExclusive(name) }) else { error = .cancelled; return false }
            var result = first
            if result == ENOTSUP || result == EOPNOTSUPP {
                // The volume has no exclusive rename (exFAT, FAT32): reserve the name instead.
                guard let second = placing({ self.renameReserved(name) }) else { error = .cancelled; return false }
                result = second
            }
            if result == 0 { return false }
            if result == EEXIST { return true }
            error = .cantSave
            return false
        }
        if let error { throw error }
        guard let name else { throw Failure.cantSave }
        return .init(id: offer.id, savedFolder: folder, savedName: name)
    }

    static func sweep(_ folder: String) {
        guard let dest = try? directory(folder, createDefault: false),
              let dir = try? opened(openat(dest.fileDescriptor, staging, directoryFlags)),
              let entries = fdopendir(dup(dir.fileDescriptor)) else { return }
        defer { closedir(entries) }
        while let entry = readdir(entries) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
            guard name.hasSuffix(".part"), FileTransfer.isValidToken(String(name.dropLast(5))),
                  let handle = try? opened(openat(dir.fileDescriptor, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)) else { continue }
            var st = stat()
            if fstat(handle.fileDescriptor, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(),
               flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) == 0 { unlinkat(dir.fileDescriptor, name, 0) }
        }
    }
}
