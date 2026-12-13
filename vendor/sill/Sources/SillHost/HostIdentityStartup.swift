import Foundation
import Security
import StreamProtocol

/// Loads the keys and pairing state as one snapshot before publishing a TLS listener.
package enum HostIdentityStartup {
    package struct LoadedIdentity: Sendable {
        let identity: HostIdentity
        let paired: [PairedDevice]
        let requirePairing: Bool
    }

    package typealias IdentityLoad = Result<LoadedIdentity, any Error>

    package static func load(_ store: IdentityStore, readRequirePairing: Bool = true) -> IdentityLoad {
        Result {
            if let keychain = store as? KeychainIdentityStore {
                return try keychain.loadStartupIdentity(readRequirePairing: readRequirePairing)
            }
            let remote = try makeTLS(store.loadOrCreateKey())
            let recognition = try store.loadOrCreateRecognitionKey()
            guard recognition.count == 32 else { throw IdentityStoreError("the recognition key is damaged") }
            let identity = HostIdentity(remote: remote, recognitionKey: recognition)
            let paired = try store.loadPaired()
            return snapshot(identity, paired: paired, record: readRequirePairing ? try store.loadRequirePairing() : nil)
        }
    }

    static func makeTLS(_ key: SecKey) throws -> RemoteIdentity {
        var signingError: CFError?
        guard let remote = RemoteIdentity(privateKey: key, signingError: &signingError) else {
            if let signingError { throw KeychainAccessError("host key signing", signingError) }
            throw IdentityStoreError("the key could not make a TLS identity")
        }
        return remote
    }

    static func snapshot(_ identity: HostIdentity, paired: [PairedDevice], record: Data?) -> LoadedIdentity {
        let requirePairing = record.map { data in
            RequirePairingValue.decode(data, macID: identity.macID,
                                       verify: { identity.verifyRecord($0, signature: $1) })
        } ?? true
        return LoadedIdentity(identity: identity, paired: paired, requirePairing: requirePairing)
    }

    /// Give a responsive keychain a chance to load before starting the host. A stalled read can't
    /// delay a closed listener indefinitely, and its return can't race a second keychain attempt.
    package static func first(
        _ load: @escaping @Sendable () -> IdentityLoad
    ) async -> (IdentityLoad?, Task<IdentityLoad, Never>) {
        let (events, event) = AsyncStream<IdentityLoad>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let work = Task.detached(priority: .userInitiated) {
            let result = load()
            event.yield(result)
            event.finish()
            return result
        }
        let deadline = Task {
            try? await Task.sleep(for: .milliseconds(150))
            event.finish()
        }
        let first = await events.first { _ in true }
        deadline.cancel()
        return (first, work)
    }

    package static func needsApproval(_ load: IdentityLoad) -> Bool {
        guard case .failure(let error) = load else { return false }
        return (error as? KeychainAccessError)?.needsApproval == true
    }

    package static func retry(_ load: @escaping @Sendable () -> IdentityLoad) async -> IdentityLoad {
        await Task.detached(priority: .userInitiated, operation: load).value
    }
}
