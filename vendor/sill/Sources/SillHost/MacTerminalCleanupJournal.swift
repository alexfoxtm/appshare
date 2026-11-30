import Darwin
import Foundation

/// Durable stop intents for this user's keeper. This format has no terminal data or input.
struct MacTerminalCleanupJournal {
    enum Intent: Codable, Equatable {
        case clear
        case end(MacTerminalKeeperIPC.Shell, lease: UUID)

        init?(_ request: MacTerminalKeeperIPC.Request) {
            switch request.operation {
            case .clear: self = .clear
            case .end:
                guard let shell = request.shell, shell.valid, let lease = request.lease else { return nil }
                self = .end(shell, lease: lease)
            default: return nil
            }
        }

        var request: MacTerminalKeeperIPC.Request {
            switch self {
            case .clear: return .init(operation: .clear)
            case .end(let shell, let lease): return .init(operation: .end, shell: shell, lease: lease)
            }
        }
    }

    struct Entry: Codable, Equatable {
        let id: UUID
        let intent: Intent
    }

    let directory: String
    private let file = "cleanup.json"
    private let limit = 64 * 1024
    private struct Unavailable: Error {}

    func record(_ intent: Intent) throws -> Entry {
        try locked(create: true) { fd, entries in
            if intent != .clear, let existing = entries.first(where: { $0.intent == intent }) { return existing }
            let entry = Entry(id: UUID(), intent: intent)
            let next = intent == .clear ? [entry] : entries + [entry]
            try write(next, to: fd)
            return entry
        }
    }

    func first() throws -> Entry? {
        try locked { _, entries in entries.first }
    }

    func confirm(_ entry: Entry) throws {
        try locked { fd, entries in
            guard entries.contains(entry) else { return }
            try write(entries.filter { $0.id != entry.id }, to: fd)
        }
    }

    private func locked<T>(create: Bool = false, _ body: (Int32, [Entry]) throws -> T) throws -> T {
        if create, mkdir(directory, 0o700) != 0, errno != EEXIST { throw Unavailable() }
        let dir = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if dir < 0, !create, errno == ENOENT { return try body(-1, []) }
        guard dir >= 0 else { throw Unavailable() }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700 else { throw Unavailable() }
        let lock = openat(dir, "cleanup.lock", O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard lock >= 0 else { throw Unavailable() }
        defer { close(lock) }
        guard privateFile(lock), flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Unavailable() }
        let source = openat(dir, file, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if source < 0, errno == ENOENT { return try body(dir, []) }
        guard source >= 0 else { throw Unavailable() }
        let handle = FileHandle(fileDescriptor: source, closeOnDealloc: true)
        guard privateFile(source), let data = try handle.read(upToCount: limit + 1),
              data.count <= limit else { throw Unavailable() }
        let entries = try JSONDecoder().decode([Entry].self, from: data)
        guard entries.allSatisfy({ Intent($0.intent.request) != nil }) else { throw Unavailable() }
        return try body(dir, entries)
    }

    private func privateFile(_ fd: Int32) -> Bool {
        var info = stat()
        return fstat(fd, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_uid == geteuid() &&
            info.st_nlink == 1 && info.st_mode & 0o777 == 0o600
    }

    private func write(_ entries: [Entry], to dir: Int32) throws {
        let data = try JSONEncoder().encode(entries)
        guard data.count <= limit else { throw Unavailable() }
        // The journal lock makes a single staging name sufficient and bounds leftovers after a kill.
        let name = ".cleanup.tmp"
        guard unlinkat(dir, name, 0) == 0 || errno == ENOENT else { throw Unavailable() }
        let fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Unavailable() }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { unlinkat(dir, name, 0) }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard renameat(dir, name, dir, file) == 0, fsync(dir) == 0 else { throw Unavailable() }
    }
}
