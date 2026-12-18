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

    /// Opens `path` as a folder, making AppShare's own default folder (`defaultPath`) again when
    /// it is gone. A folder the person chose is never made: it must already be there.
    private static func directory(_ path: String, defaultPath: String) throws -> FileHandle {
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path
        guard path.hasPrefix("/"), path != "/", !path.utf8.contains(0),
              !["/System", "/Library", "/Applications", "/private/etc", "/usr", "/bin", "/sbin", library]
                .contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else { throw Failure.cantSave }
        var dir = try opened(open("/", directoryFlags))
        let parts = path.dropFirst().components(separatedBy: "/")
        for (index, name) in parts.enumerated() {
            guard !name.isEmpty, name != ".", name != ".." else { throw Failure.cantSave }
            if path == defaultPath, index == parts.count - 1 {
                guard mkdirat(dir.fileDescriptor, name, 0o755) == 0 || errno == EEXIST else { throw Failure.cantSave }
            }
            dir = try opened(openat(dir.fileDescriptor, name, directoryFlags))
        }
        guard Self.path(of: dir.fileDescriptor) == path, faccessat(dir.fileDescriptor, ".", W_OK, 0) == 0 else { throw Failure.cantSave }
        return dir
    }

    /// Whether `path` can take a file. `defaultPath` is the folder AppShare may make again: its
    /// own default outside the checks.
    static func validate(_ path: String, defaultPath: String = HostFileStore.defaultPath) -> Bool {
        (try? directory(path, defaultPath: defaultPath)) != nil
    }

    init(folder: String, offer: FileTransfer.Offer) throws {
        guard UploadWire.Frame.offer(offer).encoded() != nil else { throw Failure.invalid }
        self.folder = folder
        self.offer = offer
        directory = try Self.directory(folder, defaultPath: Self.defaultPath)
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
            guard let result = placing({
                renameatx_np(staging.fileDescriptor, temporary, directory.fileDescriptor, name, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
            }) else { error = .cancelled; return false }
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
        guard let dest = try? directory(folder, defaultPath: Self.defaultPath),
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
