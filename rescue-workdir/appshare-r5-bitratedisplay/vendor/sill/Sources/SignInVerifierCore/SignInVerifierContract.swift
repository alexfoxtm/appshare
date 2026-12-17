import CryptoKit
import Foundation

/// AppShare's sign-in verifier: the on-demand system daemon (SMAppService.daemon) that proves, as root and from the
/// kernel's own socket records, that the host's live loopback connection to 127.0.0.1:5900 reaches Apple's
/// screensharingd. It exists because an unprivileged host cannot read root's socket owners on current macOS; the host
/// still tries its own direct proof first (ScreenSignInService.after) and asks the daemon only when that cannot decide.
///
/// The contract is one call: the caller's own live ephemeral port in, one boolean out. Nothing else crosses: no pid
/// (the daemon reads the caller's from the connection), no table, path, identity or credential, no command.
public enum SignInVerifierContract {
    /// launchd's label, the Mach service and the helper's code-signing identifier.
    public static let machService = "dev.appshare.mac.signin-verifier"
    /// SMAppService.daemon(plistName:): Contents/Library/LaunchDaemons/<this> in the app bundle.
    public static let plistName = "dev.appshare.mac.signin-verifier.plist"
    /// The plist's BundleProgram, relative to the app bundle.
    public static let bundleProgram = "Contents/Library/HelperTools/dev.appshare.mac.signin-verifier"
    /// The only host allowed to call, and the only copy: the genuine installation.
    public static let hostIdentifier = "dev.appshare.mac"
    public static let hostExecutable = "/Applications/AppShare.app/Contents/MacOS/AppShare"
    public static let helperExecutable = "/Applications/AppShare.app/" + bundleProgram

    /// Apple's Screen Sharing, as launchd runs it.
    public static let screenSharingLabel = "com.apple.screensharing"
    public static let screenSharingPlist = "/System/Library/LaunchDaemons/com.apple.screensharing.plist"
    public static let screenSharingProgram =
        "/System/Library/CoreServices/RemoteManagement/screensharingd.bundle/Contents/MacOS/screensharingd"
    public static let screenSharingRequirement = "identifier \"com.apple.screensharing.daemon\" and anchor apple"
    public static let screenSharingPort: UInt16 = 5900

    /// The whole request, start to answer, on either side. Past it the answer is false.
    public static let requestBudget: TimeInterval = 2.0
    /// The daemon exits this long after its last request ended; launchd starts it again on the next.
    public static let idleExit: TimeInterval = 20
    /// At most this many descriptors are looked at per process; a process holding more is not proved.
    public static let maxDescriptors = 8192
}

/// The XPC interface. Exported by the daemon, called by the host. `localPort` is the source port of the host's own
/// connection to 127.0.0.1:5900; the reply is true only when the kernel proves the exact reciprocal tuple.
@objc public protocol SignInVerifying {
    func verifyLoopback(localPort: UInt16, reply: @escaping (Bool) -> Void)
}

/// Code-signing requirements derived from the running code's own verified signature, never from a file or argument:
/// the peer must carry exactly `identifier`, chain to Apple's developer CA, and be signed by the very same leaf
/// certificate (and team) as the code asking. Ad-hoc or unsigned code has no requirement: the caller fails closed.
public enum SignInSigning {
    public struct Signer: Equatable, Sendable {
        public var team: String
        /// SHA-1 of the leaf certificate's DER, upper-case hex, as `certificate leaf = H"…"` takes it.
        public var leafSHA1: String
        public init(team: String, leafSHA1: String) { self.team = team; self.leafSHA1 = leafSHA1 }
    }

    public static func requirement(identifier: String, signer: Signer) -> String? {
        guard valid(identifier), signer.team.count == 10, signer.team.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }),
              signer.leafSHA1.count == 40, signer.leafSHA1.allSatisfy({ $0.isHexDigit && !$0.isLowercase }) else { return nil }
        return "anchor apple generic and identifier \"\(identifier)\""
            + " and certificate 1[field.1.2.840.113635.100.6.2.1] exists"
            + " and certificate leaf[subject.OU] = \"\(signer.team)\""
            + " and certificate leaf = H\"\(signer.leafSHA1)\""
    }

    private static func valid(_ identifier: String) -> Bool {
        !identifier.isEmpty && identifier.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
    }

    /// A certificate's SHA-1 fingerprint, upper-case hex: the form `certificate leaf = H"…"` names a certificate by.
    /// The pin sits beside the team and Apple-chain clauses; it is not the only boundary.
    public static func fingerprint(_ der: Data) -> String {
        Insecure.SHA1.hash(data: der).map { String(format: "%02X", $0) }.joined()
    }

    /// This process's own signer, read from its own code after checking that code is valid. Nil when ad-hoc,
    /// unsigned, without a team, or anything is unreadable.
    public static func ownSigner() -> Signer? {
        var me: SecCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCheckValidity(me, [], nil) == errSecSuccess else { return nil }
        var staticCode: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopyStaticCode(me, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let team = dict[kSecCodeInfoTeamIdentifier as String] as? String,
              let certs = dict[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certs.first else { return nil }
        let der = SecCertificateCopyData(leaf) as Data
        return Signer(team: team, leafSHA1: fingerprint(der))
    }
}
