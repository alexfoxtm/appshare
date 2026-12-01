import Foundation
import Security

func check(_ condition: Bool, _ message: String) {
    guard condition else {
        print("FAIL: \(message)")
        exit(1)
    }
}

let blocked = errSecInteractionNotAllowed
let fixtureItem = "appshare-acl-fixture"
let fixtureBytes = Data(repeating: 0x31, count: 32)

func passwordQuery(_ keychain: SecKeychain) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: fixtureItem,
     kSecAttrAccount as String: "recognition-key",
     kSecMatchSearchList as String: [keychain],
     kSecReturnData as String: true]
}

func readPassword(_ keychain: SecKeychain) -> (OSStatus, Data?) {
    var item: CFTypeRef?
    let status = SecItemCopyMatching(passwordQuery(keychain) as CFDictionary, &item)
    return (status, item as? Data)
}

func lookupKey(_ keychain: SecKeychain) -> (OSStatus, SecKey?) {
    let query: [String: Any] = [
        kSecClass as String: kSecClassKey,
        kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
        kSecAttrLabel as String: fixtureItem,
        kSecMatchSearchList as String: [keychain],
        kSecReturnRef as String: true,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    guard let item, CFGetTypeID(item) == SecKeyGetTypeID() else { return (status, nil) }
    return (status, (item as! SecKey))
}

func runProbe(_ file: String) throws {
    var keychain: SecKeychain?
    check(SecKeychainOpen(file, &keychain) == errSecSuccess, "open temporary keychain")
    guard let keychain else { exit(1) }
    var allowedWhenDone = DarwinBoolean(false)
    var allowedBefore = DarwinBoolean(false)
    check(SecKeychainGetUserInteractionAllowed(&allowedBefore) == errSecSuccess, "read initial interaction state")
    try KeychainIdentityStore.withoutLegacyInteraction {
        let (passwordStatus, _) = readPassword(keychain)
        check(KeychainAccessError("recognition-key", passwordStatus).needsApproval,
              "ACL-protected password lookup returned OSStatus \(passwordStatus)")
        let (keyStatus, key) = lookupKey(keychain)
        check(keyStatus == errSecSuccess, "look up private key without using it: OSStatus \(keyStatus)")
        guard let key else { exit(1) }
        var signingError: CFError?
        let identity = RemoteIdentity(privateKey: key, signingError: &signingError)
        let failure = KeychainAccessError("host key signing", signingError)
        check(identity == nil && failure.needsApproval, "ACL-protected TLS signing returned OSStatus \(failure.status)")
        print("ACL-protected lookup and TLS signing returned OSStatus \(passwordStatus) and \(failure.status)")
    }
    check(SecKeychainGetUserInteractionAllowed(&allowedWhenDone) == errSecSuccess &&
          allowedBefore == allowedWhenDone, "restore interaction state")
}

func realKeychain(_ file: String) throws {
    let password = UUID().uuidString
    var keychainRef: SecKeychain?
    let created = password.withCString {
        SecKeychainCreate(file, UInt32(password.utf8.count), $0, false, nil, &keychainRef)
    }
    check(created == errSecSuccess, "create temporary keychain: OSStatus \(created)")
    guard let keychain = keychainRef else { exit(1) }
    defer { _ = SecKeychainDelete(keychain) }

    // The default legacy ACL trusts this fixture executable. The separate probe has a different
    // signing identifier and requirement.
    let add: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: fixtureItem,
        kSecAttrAccount as String: "recognition-key",
        kSecUseKeychain as String: keychain,
        kSecValueData as String: fixtureBytes,
    ]
    let added = SecItemAdd(add as CFDictionary, nil)
    check(added == errSecSuccess, "create fixture password: OSStatus \(added)")
    let attributes: [String: Any] = [
        kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
        kSecAttrKeySizeInBits as String: 256,
        kSecUseKeychain as String: keychain,
        kSecPrivateKeyAttrs as String: [
            kSecUseKeychain as String: keychain,
            kSecAttrIsPermanent as String: true,
            kSecAttrLabel as String: fixtureItem,
        ],
    ]
    var error: Unmanaged<CFError>?
    guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
        check(false, "create fixture private key: OSStatus \(KeychainAccessError("host key", error?.takeRetainedValue()).status)")
        return
    }
    let keyFingerprint = SPKI.fingerprint(of: key)
    let stage = URL(fileURLWithPath: file).deletingLastPathComponent()
    let probe = stage.appendingPathComponent("acl-probe")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: CommandLine.arguments[0]), to: probe)
    let sign = Process()
    sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    sign.arguments = ["--force", "--sign", "-", "--identifier", "dev.appshare.keychain-acl-probe", probe.path]
    sign.standardError = FileHandle.nullDevice
    try sign.run()
    sign.waitUntilExit()
    check(sign.terminationStatus == 0, "sign the disposable ACL probe")

    let run = Process()
    run.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    run.arguments = ["-c", """
        import subprocess
        import sys
        try:
            sys.exit(subprocess.run(sys.argv[1:], timeout=4).returncode)
        except subprocess.TimeoutExpired:
            sys.exit('ACL probe exceeded four seconds')
        """, probe.path, file]
    try run.run()
    run.waitUntilExit()
    check(run.terminationStatus == 0, "blocked lookup and TLS signing returned without a prompt")
    let (status, stored) = readPassword(keychain)
    check(status == errSecSuccess && stored == fixtureBytes, "blocked password was preserved")
    let (keyStatus, storedKey) = lookupKey(keychain)
    check(keyStatus == errSecSuccess && storedKey.flatMap(SPKI.fingerprint(of:)) == keyFingerprint,
          "blocked private key was preserved")
    print("Temporary legacy keychain: both items preserved")
}

final class FixtureStore: IdentityStore, @unchecked Sendable {
    let key = RemoteKey.generate()!
    let paired = [PairedDevice(fingerprint: "fixture", name: "paired fixture", model: nil, pairedAt: 0, method: "code")]
    var requirePairingLoads = 0
    var summary: String { "fixture" }
    var testDirectory: URL? { nil }
    func loadOrCreateKey() throws -> SecKey { key }
    func loadOrCreateRecognitionKey() throws -> Data { fixtureBytes }
    func loadPaired() throws -> [PairedDevice] { paired }
    func readPaired() throws -> [PairedDevice]? { paired }
    func savePaired(_ devices: [PairedDevice], createIfMissing: Bool) throws { fatalError("unexpected pairing write") }
    func loadRequirePairing() throws -> Data? {
        requirePairingLoads += 1
        if requirePairingLoads == 1 { throw KeychainAccessError("require-pairing", blocked) }
        check(!Thread.isMainThread, "retry must run off the main thread")
        let identity = HostIdentity(privateKey: key, recognitionKey: fixtureBytes)!
        return RequirePairingValue.encode(false, macID: identity.macID, sign: identity.signRecord)
    }
    func saveRequirePairing(_ record: Data) throws { fatalError("unexpected require-pairing write") }
}

@MainActor func startup() async throws {
    check(try KeychainIdentityStore.missing("fixture", errSecItemNotFound), "only not-found permits creation")
    check(try !KeychainIdentityStore.missing("fixture", errSecSuccess), "existing item does not permit creation")
    for status in [errSecInteractionNotAllowed, errSecAuthFailed, errSecDecode] {
        do {
            _ = try KeychainIdentityStore.missing("fixture", status)
            check(false, "OSStatus \(status) did not throw")
        } catch let error as KeychainAccessError {
            check(error.status == status && error.needsApproval == (status != errSecDecode), "classify OSStatus \(status)")
        }
    }

    let store = FixtureStore()
    let hold = DispatchSemaphore(value: 0)
    let (first, work) = await HostIdentityStartup.first {
        hold.wait()
        return HostIdentityStartup.load(store)
    }
    check(first == nil, "startup is not waiting on the blocked store")
    hold.signal()
    let unavailable = await work.value
    check(HostIdentityStartup.needsApproval(unavailable), "report approval for a blocked require-pairing read")
    let recovered = try await HostIdentityStartup.retry { HostIdentityStartup.load(store) }.get()
    check(recovered.identity.fingerprint == SPKI.fingerprint(of: store.key) && recovered.paired == store.paired &&
          !recovered.requirePairing, "retry recovered the same TLS identity, trust list and signed pairing setting")
    print("Startup: blocked store released the main actor and the retry restored the existing identity")
}

do {
    if CommandLine.arguments.count == 2 {
        try runProbe(CommandLine.arguments[1])
    } else {
        try await startup()
        guard let fixture = ProcessInfo.processInfo.environment["APPSHARE_KEYCHAIN_FIXTURE"] else { exit(1) }
        try realKeychain(fixture)
    }
} catch {
    print("FAIL: \(error)")
    exit(1)
}
