#if canImport(Darwin) && canImport(UniformTypeIdentifiers)
import Darwin
import Foundation
import CryptoKit
import UniformTypeIdentifiers

/// Bounded local file inspection, streaming SHA-256, and stateless chunk reading for Mac → device transfer.
/// Keeps the opened file descriptor alive from hashing through chunk transmission to prevent path/TOCTOU swaps.
public enum FileTransferIO {
    public struct PreparedFile: @unchecked Sendable {
        public let handle: FileHandle
        public let name: String
        public let size: UInt64
        public let sha256: String
        public let mimeType: String?
    }

    public enum PrepareError: Error, Equatable {
        case unreadable
        case notRegularFile
        case invalidName
        case tooLarge(maxBytes: UInt64)
        case cancelled
        case changedDuringRead

        public var userMessage: String {
            switch self {
            case .unreadable: return "AppShare couldn’t open that file."
            case .notRegularFile: return "Only individual files can be sent."
            case .invalidName: return "That file’s name can’t be sent."
            case .tooLarge(let limit): return "Files up to \(limit / 1024 / 1024) MiB can be sent."
            case .cancelled: return "Transfer cancelled."
            case .changedDuringRead: return "The file changed while AppShare was reading it."
            }
        }
    }

    public static func prepare(url: URL, maximum: UInt64 = FileTransfer.maxFileSize, followSymlinks: Bool = true,
                               isCancelled: @escaping @Sendable () -> Bool) -> Result<PreparedFile, PrepareError> {
        guard url.isFileURL else { return .failure(.unreadable) }
        guard let name = FileTransfer.sanitizeFileName(url.lastPathComponent) else {
            return .failure(.invalidName)
        }
        let options = O_RDONLY | O_NONBLOCK | O_CLOEXEC | (followSymlinks ? 0 : O_NOFOLLOW)
        let descriptor = Darwin.open(url.path, options)
        guard descriptor >= 0 else { return .failure(.unreadable) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var keepOpen = false
        defer { if !keepOpen { try? handle.close() } }

        var st = stat()
        guard fstat(handle.fileDescriptor, &st) == 0 else { return .failure(.unreadable) }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return .failure(.notRegularFile) }
        guard st.st_size >= 0 else { return .failure(.unreadable) }
        let size = UInt64(st.st_size)
        guard size <= maximum else { return .failure(.tooLarge(maxBytes: maximum)) }

        var hasher = SHA256()
        var offset: UInt64 = 0
        var buffer = [UInt8](repeating: 0, count: FileTransfer.chunkSize)
        while offset < size {
            if isCancelled() { return .failure(.cancelled) }
            let toRead = Int(min(UInt64(FileTransfer.chunkSize), size - offset))
            let n = pread(handle.fileDescriptor, &buffer, toRead, off_t(offset))
            if n < 0 {
                if errno == EINTR { continue }
                return .failure(.unreadable)
            }
            if n == 0 { return .failure(.changedDuringRead) }
            hasher.update(data: buffer[0..<n])
            offset += UInt64(n)
        }
        // Reject files that grew past the fstat size while hashing.
        var probe: UInt8 = 0
        let extra = pread(handle.fileDescriptor, &probe, 1, off_t(size))
        if extra < 0 { return .failure(.unreadable) }
        if extra > 0 { return .failure(.changedDuringRead) }

        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let ext = url.pathExtension
        let rawMime = ext.isEmpty ? nil : UTType(filenameExtension: ext)?.preferredMIMEType
        let mimeType = FileTransfer.sanitizeMimeType(rawMime)
        keepOpen = true
        return .success(PreparedFile(handle: handle, name: name, size: size, sha256: digest, mimeType: mimeType))
    }

    public static func readChunk(from handle: FileHandle, offset: UInt64, length: Int,
                          isCancelled: @escaping @Sendable () -> Bool) -> Data? {
        guard length > 0, length <= FileTransfer.chunkSize else { return nil }
        var data = Data(count: length)
        var total = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            while total < length {
                if isCancelled() { return false }
                let n = pread(handle.fileDescriptor, base.advanced(by: total), length - total, off_t(offset) + off_t(total))
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                total += n
            }
            return true
        }
        return ok ? data : nil
    }
}

#endif
