import Foundation

/// A renewal's result, as the page and the log say it.
public struct RenewalOutcome: Equatable, Sendable {
    public enum State: String, Codable, Equatable, Sendable {
        /// Xcode issued a new profile that lists the device and the pinned certificate.
        case renewed
        /// Xcode has no account for the team: "Sign in to Xcode". xcodebuild did not run.
        case signedOut
        /// No Xcode: "Install Xcode". xcodebuild did not run.
        case noXcode
        /// The pinned identity is missing or invalid. Nothing ran.
        case noIdentity
        /// The codesigning identities changed during the run (Xcode made a certificate). Never used or revoked.
        case newIdentity
        /// Another renewal holds the lock.
        case busy
        /// Anything else: xcodebuild failed, the new profile is not right, a backup could not be restored.
        case failed
    }

    public var state: State
    public var message: String
    /// The new profile's UUID and expiry (renewed only).
    public var profileUUID: String?
    public var profileExpiry: Date?
    /// The SHA-1s that appeared (newIdentity only).
    public var addedIdentities: [String]

    public init(_ state: State, _ message: String, profileUUID: String? = nil, profileExpiry: Date? = nil, addedIdentities: [String] = []) {
        self.state = state
        self.message = message
        self.profileUUID = profileUUID
        self.profileExpiry = profileExpiry
        self.addedIdentities = addedIdentities
    }

    public static func signInMessage(team: String) -> String { "Sign in to Xcode: Xcode › Settings › Accounts, team \(team)" }
    public static let noXcodeMessage = "Install Xcode to renew the iPad app’s profile"
    public static let noIdentityMessage = "This Mac’s AppShare signing certificate is unavailable"
    public static let newIdentityMessage = "Xcode created a new signing certificate. AppShare did not use or revoke it; check Xcode › Settings › Accounts"
    public static let identityRemovedMessage = "A signing certificate left this Mac’s keychain during the renewal. AppShare did not use or revoke any; check Xcode › Settings › Accounts"
    public static let failedMessage = "Xcode could not renew the iPad app’s profile"
    public static let busyMessage = "Another renewal is running"
}

/// What xcodebuild's output means for the renewal.
public enum XcodebuildOutput {
    public enum Verdict: Equatable, Sendable { case succeeded, signedOut, noXcode, failed }

    public static func classify(_ output: String, status: Int32) -> Verdict {
        // A build that succeeded succeeded, whatever its warnings say about accounts.
        if status == 0 { return .succeeded }
        let text = output.lowercased()
        let account = ["no accounts", "no account for team", "accounts settings", "accounts have valid credentials",
                       "not signed in", "sign in with your apple id", "add an account in accounts"]
        if account.contains(where: text.contains) { return .signedOut }
        let xcode = ["unable to find utility \"xcodebuild\"", "requires xcode", "is a command line tools instance"]
        if xcode.contains(where: text.contains) { return .noXcode }
        return .failed
    }
}

/// The guarded renewal (TwinDesk's mac/ios-provision-profiles.js for one app): Xcode's automatic
/// signing is the only thing that renews a free Personal Team's Xcode-managed profile, and
/// -allowProvisioningUpdates lets it make profiles, App IDs and certificates, so each run is fenced:
///   - before: Xcode installed, an account for the team (only team IDs read), the pinned identity
///     valid and of the team, the full codesigning SHA-1 set recorded; otherwise nothing runs;
///   - one renewal at a time on this Mac (a lock whose owner died is taken over), and a backup left
///     by an interrupted run restored first;
///   - only profiles whose application-identifier is exactly "<team>.<bundle ID>", from both
///     profile folders, are moved aside (a rename on the same volume, into a backup with a
///     manifest), so Xcode issues a new one rather than reusing them;
///   - the stub project (StubProject), never -allowProvisioningDeviceRegistration;
///   - after: the SHA-1 set unchanged (a new identity fails the run, unused and unrevoked), and the
///     newest AppShare profile lists the device and the pinned certificate, is unexpired and is not
///     one moved aside. Preserve profiles still needed by managed devices. A rollback or recovery
///     retires a superseded profile only after verifying its replacement, without replacing any file.
public final class ProfileRenewer {
    public struct Paths {
        public var profileDirs: [URL]
        /// Where backups and the renewal lock live: on the profiles' volume (Xcode's UserData).
        public var backupRoot: URL
        public var xcodePreferences: URL
        public var scratch: URL

        public init(profileDirs: [URL], backupRoot: URL, xcodePreferences: URL, scratch: URL) {
            self.profileDirs = profileDirs
            self.backupRoot = backupRoot
            self.xcodePreferences = xcodePreferences
            self.scratch = scratch
        }

        public static func live(scratch: URL) -> Paths {
            Paths(profileDirs: ProfileReader.defaultDirs,
                  backupRoot: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Developer/Xcode/UserData", isDirectory: true),
                  xcodePreferences: XcodeProbe.defaultPreferences, scratch: scratch)
        }
    }

    public static let backupPrefix = ".appshare-ipad-profile-backup-"
    public static let lockName = ".appshare-ipad-profile-renew.lock"
    public static let manifestName = "manifest.tsv"

    let runner: CommandRunner
    let pins: IPadRefreshPins
    let paths: Paths
    let now: () -> Date
    let log: (String) -> Void
    let cancellation: Cancellation?
    let managedUDIDs: () -> [String]

    public init(runner: CommandRunner, pins: IPadRefreshPins, paths: Paths, now: @escaping () -> Date = Date.init,
                cancellation: Cancellation? = nil, managedUDIDs: @escaping () -> [String] = { [] }, log: @escaping (String) -> Void) {
        self.runner = runner
        self.pins = pins
        self.paths = paths
        self.now = now
        self.cancellation = cancellation
        self.managedUDIDs = managedUDIDs
        self.log = log
    }

    /// The exact and only xcodebuild command (run through /usr/bin/xcrun).
    public func xcodebuildArguments(project: URL, derivedData: URL) -> [String] {
        ["xcodebuild", "-project", project.path, "-scheme", StubProject.scheme, "-configuration", "Release",
         "-destination", "generic/platform=iOS", "-derivedDataPath", derivedData.path,
         "DEVELOPMENT_TEAM=\(pins.team)", "CODE_SIGN_STYLE=Automatic", "-allowProvisioningUpdates", "build"]
    }

    var lock: PidLock { PidLock(paths.backupRoot.appendingPathComponent(Self.lockName)) }

    /// The backups an interrupted run left, put back (under the lock; false when one is busy or a
    /// file could not be put back, which then stays in its backup).
    @discardableResult
    public func recoverIfIdle() -> Bool {
        guard (try? lock.acquire()) != nil else { return false }
        defer { lock.release() }
        return recover()
    }

    /// Backups left by an interrupted run go back first. Every one of them; false when anything stays.
    func recover() -> Bool {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: paths.backupRoot.path) else { return true }
        var ok = true
        for name in names.sorted() where name.hasPrefix(Self.backupPrefix) {
            let backup = paths.backupRoot.appendingPathComponent(name, isDirectory: true)
            log("[ipad-refresh] restoring profiles an interrupted renewal moved aside (\(name))")
            ok = restore(backup) && ok
        }
        return ok
    }

    /// Restore without overwriting active profiles. Recovery considers every current enrollment.
    /// A successful renewal supplies the specific parked bytes still needed by its siblings.
    func restore(_ backup: URL, keeping required: [String: Data]? = nil) -> Bool {
        let fm = FileManager.default
        let manifest = backup.appendingPathComponent(Self.manifestName)
        guard let text = try? String(contentsOf: manifest, encoding: .utf8) else {
            // Nothing parked (it was made but nothing moved) or an unreadable manifest: only an empty
            // backup goes.
            if removeDrainedBackup(backup) { return true }
            log("[ipad-refresh] backup \(backup.lastPathComponent) has no readable manifest; kept")
            return false
        }
        var ok = true
        for line in text.split(separator: "\n").reversed() {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let original = URL(fileURLWithPath: parts[0]), parked = URL(fileURLWithPath: parts[1])
            guard parked.deletingLastPathComponent().standardizedFileURL.path == backup.standardizedFileURL.path else {
                ok = false
                continue
            }
            // On success keep only the profiles another managed device still needs.
            if let required, required[original.path] == nil { continue }
            guard fm.fileExists(atPath: parked.path) else { continue }  // already back
            do {
                try fm.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Files.renameExclusive(parked, original)
                log("[ipad-refresh] restored \(original.lastPathComponent)")
            } catch let error as POSIXError where error.code == .EEXIST {
                let resolved: Bool
                if let a = try? Data(contentsOf: parked), let b = try? Data(contentsOf: original), a == b {
                    resolved = unlink(parked.path) == 0
                } else if let verified = required?[original.path] {
                    resolved = restoreAlongside(parked, original: original, verified: verified)
                } else {
                    resolved = recoverCollision(parked, original: original)
                }
                if !resolved {
                    log("[ipad-refresh] \(original.lastPathComponent) exists again with other contents; the parked copy stays in \(backup.path)")
                    ok = false
                }
            } catch {
                log("[ipad-refresh] could not restore \(original.lastPathComponent): \(error); kept in \(backup.path)")
                ok = false
            }
        }
        guard ok else { return false }
        if required != nil { return (try? fm.removeItem(at: backup)) != nil }
        return removeDrainedBackup(backup)
    }

    private func removeDrainedBackup(_ backup: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: backup.path) else { return false }
        if names == [Self.manifestName] {
            guard unlink(backup.appendingPathComponent(Self.manifestName).path) == 0 else { return false }
        }
        return rmdir(backup.path) == 0
    }

    private func recoverCollision(_ parked: URL, original: URL) -> Bool {
        let name = parked.lastPathComponent.components(separatedBy: "--")
        var info = stat()
        guard name.count >= 2, DeviceList.isUDID(name[0]), lstat(parked.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let dir = try? Files.makeTempDirectory(in: paths.scratch, prefix: "restore-profile-") else { return false }
        defer { try? FileManager.default.removeItem(at: dir) }
        // Recovery after cancellation can still decode CMS facts. No other commands use this runner.
        let reader = ProfileReader(runner: runner is ProcessRunner ? ProcessRunner() : runner, dirs: paths.profileDirs)
        guard let old = reader.read(parked, scratch: dir), ProfileSelection.isAppShares(old, pins: pins) else { return false }
        let active = reader.all(scratch: dir)
        let instant = now()
        for udid in managedUDIDs() where ProfileSelection.judge(old, udid: udid, pins: pins, now: instant) == nil {
            let replacement = ProfileSelection.choose(active, udid: udid, pins: pins, now: instant)
            if old.expiration > (replacement?.expiration ?? .distantPast) {
                return restoreAlongside(parked, original: original, verified: old.raw)
            }
        }
        // Only a verified AppShare occupant at the original path can retire a superseded backup.
        guard let current = active.first(where: { $0.path == original.path }), ProfileSelection.isAppShares(current, pins: pins),
              (try? Data(contentsOf: original)) == current.raw, (try? Data(contentsOf: parked)) == old.raw else { return false }
        return unlink(parked.path) == 0
    }

    private func restoreAlongside(_ parked: URL, original: URL, verified: Data) -> Bool {
        let directory = original.deletingLastPathComponent().standardizedFileURL
        guard paths.profileDirs.contains(where: { $0.standardizedFileURL.path == directory.path }),
              (try? Data(contentsOf: parked)) == verified,
              let hash = try? IPAInventory.sha256(of: parked) else { return false }
        let base = "AppShare-preserved-" + hash
        var filename = base
        while true {
            let destination = directory.appendingPathComponent(filename + ".mobileprovision")
            do {
                try Files.renameExclusive(parked, destination)
                break
            } catch let error as POSIXError where error.code == .EEXIST {
                var info = stat()
                if lstat(destination.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                   (try? Data(contentsOf: destination)) == verified {
                    guard unlink(parked.path) == 0 else { return false }
                    break
                }
                filename = base + "-" + UUID().uuidString
            } catch { return false }
        }
        log("[ipad-refresh] restored a profile alongside \(original.lastPathComponent)")
        return true
    }

    public func renew(udid: String,
                      commitWhileManaged: (_ commit: ([String]) throws -> Void) throws -> Void = { try $0([]) }) -> RenewalOutcome {
        let udid = udid.uppercased()
        // An interrupted run's backup goes back first, whatever this run then finds (signed out, no
        // Xcode, no identity).
        do { try lock.acquire() } catch {
            log("[ipad-refresh] another renewal is running")
            return RenewalOutcome(.busy, RenewalOutcome.busyMessage)
        }
        defer { lock.release() }
        guard recover() else { return RenewalOutcome(.failed, RenewalOutcome.failedMessage + ": an earlier backup could not be restored") }

        let probe = XcodeProbe(runner: runner, preferences: paths.xcodePreferences)
        guard probe.installed() else { return RenewalOutcome(.noXcode, RenewalOutcome.noXcodeMessage) }
        guard probe.hasAccount(team: pins.team) else {
            return RenewalOutcome(.signedOut, RenewalOutcome.signInMessage(team: pins.team))
        }
        guard let before = try? runner.run("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning"], timeout: 30),
              before.status == 0, Certificates.pinnedListed(before.out, pins: pins),
              let pem = try? runner.run("/usr/bin/security", ["find-certificate", "-a", "-c", "Apple Development:", "-p"], timeout: 30),
              pem.status == 0, Certificates.pinnedTeam(pem.out, pins: pins) else {
            return RenewalOutcome(.noIdentity, RenewalOutcome.noIdentityMessage)
        }
        let identitiesBefore = Certificates.sha1Set(before.out)

        let fm = FileManager.default
        var work: URL?
        var backup: URL?
        var restoreNeeded = false
        defer {
            if restoreNeeded, let backup, !restore(backup) { log("[ipad-refresh] profiles kept in \(backup.path)") }
            if let work { try? fm.removeItem(at: work) }
        }
        do {
            let dir = try Files.makeTempDirectory(in: paths.scratch, prefix: "appshare-ipad-provision-")
            work = dir
            let project = try StubProject.write(to: dir.appendingPathComponent("project", isDirectory: true), pins: pins)
            let reader = ProfileReader(runner: runner, dirs: paths.profileDirs)
            let current = reader.all(scratch: dir).filter { ProfileSelection.isAppShares($0, pins: pins) }
            let parkedDir = try Files.makeTempDirectory(in: paths.backupRoot, prefix: Self.backupPrefix)
            backup = parkedDir
            restoreNeeded = true
            let manifest = parkedDir.appendingPathComponent(Self.manifestName)
            var lines = ""
            var moved: [String] = []
            for (i, p) in current.enumerated() {
                try cancellation?.check()
                let original = URL(fileURLWithPath: p.path)
                let parked = parkedDir.appendingPathComponent(udid + "--" + String(format: "%03d-", i) + original.lastPathComponent)
                // The manifest first: a kill between the two leaves a line whose parked file is
                // missing, which restore skips.
                lines += "\(original.path)\t\(parked.path)\n"
                try Files.writeAtomically(Data(lines.utf8), to: manifest)
                try Files.renameExclusive(original, parked)   // same volume: a rename, never a copy
                moved.append(p.uuid)
            }
            if !moved.isEmpty { log("[ipad-refresh] moved aside \(moved.count) AppShare profile(s): \(moved.joined(separator: ", "))") }

            let args = xcodebuildArguments(project: project, derivedData: dir.appendingPathComponent("build", isDirectory: true))
            let output: String
            let status: Int32
            do {
                let r = try runner.run("/usr/bin/xcrun", args, timeout: 600)
                output = r.text
                status = r.status
            } catch CommandError.cancelled {
                throw CommandError.cancelled
            } catch {
                output = "\(error)"
                status = 1
            }
            guard let after = try? runner.run("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning"], timeout: 30), after.status == 0 else {
                return RenewalOutcome(.failed, RenewalOutcome.failedMessage + ": could not list the signing identities afterwards")
            }
            let identitiesAfter = Certificates.sha1Set(after.out)
            if identitiesAfter != identitiesBefore {
                let added = identitiesAfter.subtracting(identitiesBefore).sorted()
                log("[ipad-refresh] the codesigning identities changed during the renewal; added: \(added.isEmpty ? "none" : added.joined(separator: ", ")) (not used, not revoked)")
                return RenewalOutcome(.newIdentity, added.isEmpty ? RenewalOutcome.identityRemovedMessage : RenewalOutcome.newIdentityMessage,
                                      addedIdentities: added)
            }
            switch XcodebuildOutput.classify(output, status: status) {
            case .signedOut: return RenewalOutcome(.signedOut, RenewalOutcome.signInMessage(team: pins.team))
            case .noXcode: return RenewalOutcome(.noXcode, RenewalOutcome.noXcodeMessage)
            case .failed:
                let lastError = output.split(separator: "\n").last { $0.contains("error:") }.map { String($0.prefix(240)) }
                log("[ipad-refresh] xcodebuild failed (status \(status))\(lastError.map { ": \($0)" } ?? "")")
                return RenewalOutcome(.failed, RenewalOutcome.failedMessage)
            case .succeeded: break
            }
            let fresh = reader.all(scratch: dir)
            guard let newest = ProfileSelection.newest(fresh, pins: pins), !moved.contains(newest.uuid),
                  ProfileSelection.judge(newest, udid: udid, pins: pins, now: now()) == nil else {
                log("[ipad-refresh] the new profile does not list \(udid) with the pinned certificate, or is not new")
                return RenewalOutcome(.failed, RenewalOutcome.failedMessage + ": the new profile does not list this device and certificate")
            }
            try commitWhileManaged { managedUDIDs in
                try cancellation?.check()
                var needed: [String: Data] = [:]
                for other in managedUDIDs where other != udid {
                    guard let old = ProfileSelection.choose(current, udid: other, pins: pins, now: now()) else { continue }
                    let replacement = ProfileSelection.choose(fresh, udid: other, pins: pins, now: now())
                    if old.expiration > (replacement?.expiration ?? .distantPast) { needed[old.path] = old.raw }
                }
                if needed.isEmpty {
                    try fm.removeItem(at: parkedDir)
                } else {
                    guard restore(parkedDir, keeping: needed) else { throw CommandError.launch("restore shared provisioning profile") }
                }
                restoreNeeded = false
            }
            log("[ipad-refresh] renewed: profile \(newest.uuid) until \(IPadRefreshTime.iso(newest.expiration))")
            return RenewalOutcome(.renewed, "", profileUUID: newest.uuid, profileExpiry: newest.expiration)
        } catch CommandError.cancelled {
            return RenewalOutcome(.failed, "Stopped")
        } catch {
            log("[ipad-refresh] renewal stopped: \(error)")
            return RenewalOutcome(.failed, RenewalOutcome.failedMessage)
        }
    }
}
