import Darwin
import Foundation
import LocalAuthentication
import Security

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

    private struct State: Codable {
        let boot: UUID
        let lockDevice: Int32
        let lockInode: UInt64
        var entries: [Entry]
    }

    private static let boot: UUID? = {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, (1...64).contains(size) else { return nil }
        var value = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &value, &size, nil, 0) == 0 else { return nil }
        return UUID(uuidString: String(cString: value))
    }()

    struct Storage: Sendable {
        let read: @Sendable () throws -> Data?
        let write: @Sendable (Data, Bool) throws -> Void

        /// An already-entitled private app group. The file-based login keychain cannot
        /// authenticate the creator of an item and is never used for cleanup authority.
        static func appProtected() -> Self? {
            let group = "5H4D7574Z4.dev.appshare.mac"
            guard let task = SecTaskCreateFromSelf(nil) else { return nil }
            let appID = SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil) as? String
            let groups = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) as? [String]
            guard appID == group || groups?.contains(group) == true else { return nil }
            return .init(read: {
                var query = query(group: group)
                query[kSecReturnData as String] = true
                query[kSecMatchLimit as String] = kSecMatchLimitOne
                var item: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &item)
                if status == errSecItemNotFound { return nil }
                guard status == errSecSuccess, let data = item as? Data else { throw Unavailable() }
                return data
            }, write: { data, create in
                var query = query(group: group)
                let status: OSStatus
                if create {
                    query[kSecValueData as String] = data
                    query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                    status = SecItemAdd(query as CFDictionary, nil)
                } else {
                    status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
                }
                guard status == errSecSuccess else { throw Unavailable() }
            })
        }

        private static func query(group: String) -> [String: Any] {
            let context = LAContext()
            context.interactionNotAllowed = true
            return [
                kSecUseDataProtectionKeychain as String: true,
                kSecAttrAccessGroup as String: group,
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "dev.appshare.mac.terminal",
                kSecAttrAccount as String: "keeper-cleanup-v1",
                kSecUseAuthenticationContext as String: context,
            ]
        }
    }

    let directory: String
    let storage: Storage
    private let limit = 64 * 1024
    private struct Unavailable: Error {}

    func record(_ intent: Intent, keeperAbsent: () -> Bool) throws -> Entry {
        try locked(keeperAbsent: keeperAbsent) { current in
            if intent != .clear, let existing = current.entries.first(where: { $0.intent == intent }) { return existing }
            let entry = Entry(id: UUID(), intent: intent)
            var next = current
            next.entries = intent == .clear ? [entry] : current.entries + [entry]
            try write(next)
            return entry
        }
    }

    func first(keeperAbsent: () -> Bool = { false }) throws -> Entry? {
        try locked(keeperAbsent: keeperAbsent) { $0.entries.first }
    }

    func confirm(_ entry: Entry) throws {
        try locked { current in
            guard current.entries.contains(entry) else { return }
            var next = current
            next.entries.removeAll { $0.id == entry.id }
            try write(next)
        }
    }

    /// Run admission while holding the same lock that serializes accepted stop intents.
    func whileClear<T>(_ admit: () -> T?) throws -> T? {
        try locked { state in state.entries.isEmpty ? admit() : nil }
    }

    private func locked<T>(keeperAbsent: () -> Bool = { false }, _ body: (State) throws -> T) throws -> T {
        if mkdir(directory, 0o700) != 0, errno != EEXIST { throw Unavailable() }
        let dir = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw Unavailable() }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700 else { throw Unavailable() }
        let lock = openat(dir, "cleanup.lock", O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard lock >= 0 else { throw Unavailable() }
        defer { close(lock) }
        guard let identity = privateFile(lock), flock(lock, LOCK_EX | LOCK_NB) == 0, let boot = Self.boot else {
            throw Unavailable()
        }
        // A missing protected record can never mean "empty" while an older keeper is alive.
        guard let data = try storage.read() else {
            guard keeperAbsent() else { throw Unavailable() }
            let initial = State(boot: boot, lockDevice: identity.st_dev, lockInode: identity.st_ino, entries: [])
            try storage.write(JSONEncoder().encode(initial), true)
            return try body(initial)
        }
        guard data.count <= limit else { throw Unavailable() }
        let state = try JSONDecoder().decode(State.self, from: data)
        guard state.entries.allSatisfy({ Intent($0.intent.request) != nil }) else { throw Unavailable() }
        // The protected record pins the lock inode. A same-UID process replacing the
        // coordination file cannot split two legitimate brokers into separate locks.
        // This binding cannot detect older valid bytes returned by the protected store itself.
        if state.boot != boot {
            guard keeperAbsent() else { throw Unavailable() }
            let next = State(boot: boot, lockDevice: identity.st_dev, lockInode: identity.st_ino, entries: state.entries)
            try write(next)
            return try body(next)
        }
        guard state.lockDevice == identity.st_dev, state.lockInode == identity.st_ino else { throw Unavailable() }
        return try body(state)
    }

    private func privateFile(_ fd: Int32) -> stat? {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_nlink == 1, info.st_mode & 0o777 == 0o600 else { return nil }
        return info
    }

    private func write(_ state: State) throws {
        let data = try JSONEncoder().encode(state)
        guard data.count <= limit else { throw Unavailable() }
        try storage.write(data, false)
    }
}
