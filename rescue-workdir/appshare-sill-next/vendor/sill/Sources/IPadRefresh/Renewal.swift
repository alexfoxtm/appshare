import CryptoKit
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
    /// The limiting profile's UUID and expiry (renewed only).
    public var profileUUID: String?
    public var profileExpiry: Date?
    public var profileUUIDs: [String]?
    /// The SHA-1s that appeared (newIdentity only).
    public var addedIdentities: [String]

    public init(_ state: State, _ message: String, profileUUID: String? = nil, profileExpiry: Date? = nil,
                profileUUIDs: [String]? = nil, addedIdentities: [String] = []) {
        self.state = state
        self.message = message
        self.profileUUID = profileUUID
        self.profileExpiry = profileExpiry
        self.profileUUIDs = profileUUIDs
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
///   - only profiles for the exact app ID and, when required, the exact Share extension ID, from both
///     profile folders, are moved aside (a rename on the same volume, into a backup with a
///     manifest), so Xcode issues a new one rather than reusing them;
///   - the stub project (StubProject), never -allowProvisioningDeviceRegistration;
///   - after: the SHA-1 set unchanged (a new identity fails the run, unused and unrevoked), and the
///     newest profile for each component lists the device and pinned certificate, is usable and was
///     not parked. Preserve usable coverage for every device listed by a parked profile.
///     Rollback and recovery verify the replacement before retiring a superseded profile.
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
    private static let pairBackupPrefix = backupPrefix + "pair-"
    public static let lockName = ".appshare-ipad-profile-renew.lock"
    public static let manifestName = "manifest.tsv"

    let runner: CommandRunner
    let pins: IPadRefreshPins
    let paths: Paths
    let now: () -> Date
    let log: (String) -> Void
    let cancellation: Cancellation?
    let store: StateStore

    public init(runner: CommandRunner, pins: IPadRefreshPins, paths: Paths, now: @escaping () -> Date = Date.init,
                cancellation: Cancellation? = nil, store: StateStore, log: @escaping (String) -> Void) {
        self.runner = runner
        self.pins = pins
        self.paths = paths
        self.now = now
        self.cancellation = cancellation
        self.store = store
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
        guard let names = try? fm.contentsOfDirectory(atPath: paths.backupRoot.path) else { return false }
        var ok = true
        for name in names.sorted() where name.hasPrefix(Self.backupPrefix) {
            let backup = paths.backupRoot.appendingPathComponent(name, isDirectory: true)
            log("[ipad-refresh] restoring profiles an interrupted renewal moved aside (\(name))")
            ok = restore(backup) && ok
        }
        return ok
    }

    private func hasType(_ url: URL, _ type: mode_t) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == type
    }

    private func matches(_ url: URL, _ bytes: Data) -> Bool {
        hasType(url, S_IFREG) && (try? Data(contentsOf: url)) == bytes
    }

    private func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// Xcode's profile directories are shared by runners with separate enrollment stores.
    private func needsRestoration(_ old: ProfileFacts, among active: [ProfileFacts], at instant: Date) -> Bool {
        let component: ProfileComponent = ProfileSelection.isAppShares(old, pins: pins, component: .shareExtension) ? .shareExtension : .app
        return old.devices.contains { device in
            guard ProfileSelection.judge(old, udid: device, pins: pins, now: instant,
                                         component: component) == nil else { return false }
            let includesShare = ProfileSelection.judge(old, udid: device, pins: pins, now: instant,
                                                      component: component, includesShare: true) == nil
            return !active.contains { replacement in
                replacement.expiration >= old.expiration &&
                ProfileSelection.judge(replacement, udid: device, pins: pins, now: instant,
                                       component: component, includesShare: includesShare) == nil &&
                matches(URL(fileURLWithPath: replacement.path), replacement.raw)
            }
        }
    }

    /// Released writers used NNN-basename. Multi-device writers prefix that with the target UDID.
    private func validEntry(original: URL, parked: URL, in backup: URL) -> Bool {
        let filename = original.lastPathComponent
        let suffix = "-" + filename
        guard filename.hasSuffix(".mobileprovision"), parked.lastPathComponent.hasSuffix(suffix),
              paths.profileDirs.contains(where: { $0.appendingPathComponent(filename).path == original.path }),
              backup.appendingPathComponent(parked.lastPathComponent).path == parked.path else { return false }
        let fields = parked.lastPathComponent.dropLast(suffix.count).components(separatedBy: "--")
        guard fields.count == 1 || (fields.count == 2 && DeviceList.isUDID(fields[0])),
              let digits = fields.last, digits.count >= 3, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
        return digits.count == 3 || digits.first != "0"
    }

    /// The old atomic writer could leave its temporary file in the backup before the first
    /// manifest existed. Preserve those exact temporary files outside the active backup.
    private func preserveManifestTemps(in backup: URL) throws {
        for name in try FileManager.default.contentsOfDirectory(atPath: backup.path)
        where name.range(of: #"^\.manifest\.tsv\.[1-9][0-9]*\.[0-9A-Fa-f]{8}\z"#, options: .regularExpression) != nil {
            let temp = backup.appendingPathComponent(name)
            guard hasType(temp, S_IFREG) else { continue }
            let evidence = paths.backupRoot.appendingPathComponent(".appshare-interrupted-manifest-" + UUID().uuidString)
            try Files.renameExclusive(temp, evidence)
            log("[ipad-refresh] saved interrupted manifest at \(evidence.path)")
        }
    }

    private func restore(_ backup: URL) -> Bool {
        guard hasType(backup, S_IFDIR), (try? preserveManifestTemps(in: backup)) != nil else { return false }
        let manifest = backup.appendingPathComponent(Self.manifestName)
        guard hasType(manifest, S_IFREG), let data = try? Data(contentsOf: manifest),
              let text = String(data: data, encoding: .utf8) else { return rmdir(backup.path) == 0 }
        var ok = true
        for line in text.split(separator: "\n").reversed() {
            let parts = line.components(separatedBy: "\t")
            guard (2...3).contains(parts.count), parts[0].hasPrefix("/"), parts[1].hasPrefix("/") else { ok = false; continue }
            let expected = parts.count == 3 ? parts[2] : nil
            if let expected, expected.range(of: #"^[0-9a-f]{64}\z"#, options: .regularExpression) == nil {
                ok = false
                continue
            }
            let original = URL(fileURLWithPath: parts[0]), parked = URL(fileURLWithPath: parts[1])
            guard validEntry(original: original, parked: parked, in: backup) else { ok = false; continue }
            var info = stat()
            if lstat(parked.path, &info) != 0 {
                if errno != ENOENT { ok = false }
                continue // restored already, or the writer died before parking it
            }
            guard info.st_mode & S_IFMT == S_IFREG, let bytes = try? Data(contentsOf: parked),
                  expected.map({ digest(bytes) == $0 }) ?? true else { ok = false; continue }
            do {
                try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard matches(parked, bytes) else { ok = false; continue }
                try Files.renameExclusive(parked, original)
                log("[ipad-refresh] restored \(original.lastPathComponent)")
            } catch let error as POSIXError where error.code == .EEXIST {
                if !recoverCollision(parked, original: original, bytes: bytes) {
                    log("[ipad-refresh] could not resolve \(original.lastPathComponent); kept in \(backup.path)")
                    ok = false
                }
            } catch {
                log("[ipad-refresh] could not restore \(original.lastPathComponent): \(error); kept in \(backup.path)")
                ok = false
            }
        }
        return ok && removeDrainedBackup(backup, manifestBytes: data)
    }

    private func removeDrainedBackup(_ backup: URL, manifestBytes: Data?) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: backup.path) else { return false }
        if names == [Self.manifestName], let manifestBytes {
            let manifest = backup.appendingPathComponent(Self.manifestName)
            guard matches(manifest, manifestBytes), unlink(manifest.path) == 0 else { return false }
        }
        return rmdir(backup.path) == 0
    }

    private func recoverCollision(_ parked: URL, original: URL, bytes: Data) -> Bool {
        if matches(original, bytes) {
            return (try? store.withStateLock {
                _ = try store.settingsForUpdate()
                return matches(original, bytes) && matches(parked, bytes) && unlink(parked.path) == 0
            }) == true
        }
        guard let dir = try? Files.makeTempDirectory(in: paths.scratch, prefix: "restore-profile-") else { return false }
        defer { try? FileManager.default.removeItem(at: dir) }
        // Decode outside the management lock, even if the interrupted target was cancelled.
        let reader = ProfileReader(runner: runner is ProcessRunner ? ProcessRunner() : runner, dirs: paths.profileDirs)
        let paired = parked.deletingLastPathComponent().lastPathComponent.hasPrefix(Self.pairBackupPrefix)
        func owns(_ profile: ProfileFacts) -> Bool {
            ProfileSelection.isAppShares(profile, pins: pins) ||
                (paired && ProfileSelection.isAppShares(profile, pins: pins, component: .shareExtension))
        }
        guard let old = reader.read(parked, scratch: dir), old.raw == bytes, owns(old) else { return false }
        let active = reader.all(scratch: dir)
        return (try? store.withStateLock {
            _ = try store.settingsForUpdate()
            if paired || needsRestoration(old, among: active, at: now()) {
                return restoreAlongside(parked, original: original, verified: bytes)
            }
            guard let occupant = active.first(where: { $0.path == original.path }), owns(occupant),
                  matches(original, occupant.raw), matches(parked, old.raw) else { return false }
            return unlink(parked.path) == 0
        }) == true
    }

    private func restoreAlongside(_ parked: URL, original: URL, verified: Data) -> Bool {
        let directory = original.deletingLastPathComponent().standardizedFileURL
        guard paths.profileDirs.contains(where: { $0.standardizedFileURL.path == directory.path }) else { return false }
        let base = "AppShare-preserved-" + digest(verified)
        var filename = base
        while true {
            let destination = directory.appendingPathComponent(filename + ".mobileprovision")
            do {
                guard matches(parked, verified) else { return false }
                try Files.renameExclusive(parked, destination)
                break
            } catch let error as POSIXError where error.code == .EEXIST {
                var info = stat()
                if lstat(destination.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                   (try? Data(contentsOf: destination)) == verified {
                    guard matches(parked, verified), unlink(parked.path) == 0 else { return false }
                    break
                }
                filename = base + "-" + UUID().uuidString
            } catch { return false }
        }
        log("[ipad-refresh] restored a profile alongside \(original.lastPathComponent)")
        return true
    }

    public func renew(udid: String, includesShare: Bool = false, checkTarget: () throws -> Void = {}) -> RenewalOutcome {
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
            let project = try StubProject.write(to: dir.appendingPathComponent("project", isDirectory: true), pins: pins, includesShare: includesShare)
            let reader = ProfileReader(runner: runner, dirs: paths.profileDirs)
            let components: [ProfileComponent] = includesShare ? [.app, .shareExtension] : [.app]
            let current = reader.all(scratch: dir).filter { profile in
                components.contains { ProfileSelection.isAppShares(profile, pins: pins, component: $0) }
            }
            let parkedDir = try Files.makeTempDirectory(in: paths.backupRoot, prefix: includesShare ? Self.pairBackupPrefix : Self.backupPrefix)
            backup = parkedDir
            restoreNeeded = true
            let manifest = parkedDir.appendingPathComponent(Self.manifestName)
            var lines = ""
            var entries: [(profile: ProfileFacts, parked: URL)] = []
            for (i, p) in current.enumerated() {
                try cancellation?.check()
                let original = URL(fileURLWithPath: p.path)
                let parked = parkedDir.appendingPathComponent(udid + "--" + String(format: "%03d-", i) + original.lastPathComponent)
                guard validEntry(original: original, parked: parked, in: parkedDir),
                      original.path.rangeOfCharacter(from: .newlines.union(CharacterSet(charactersIn: "\t"))) == nil,
                      matches(original, p.raw) else { throw CommandError.launch("invalid profile backup entry") }
                // The manifest first: a kill between the two leaves a line whose parked file is
                // missing, which restore skips.
                lines += "\(original.path)\t\(parked.path)\t\(digest(p.raw))\n"
                try Files.writeAtomically(Data(lines.utf8), to: manifest, stagingIn: paths.backupRoot)
                try Files.renameExclusive(original, parked)   // same volume: a rename, never a copy
                entries.append((p, parked))
            }
            let moved = entries.map { $0.profile.uuid }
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
            var replacements: [(component: ProfileComponent, profile: ProfileFacts)] = []
            for component in components {
                guard let newest = ProfileSelection.newest(fresh, pins: pins, component: component), !moved.contains(newest.uuid),
                      ProfileSelection.judge(newest, udid: udid, pins: pins, now: now(),
                                             component: component, includesShare: includesShare) == nil else {
                    log("[ipad-refresh] no new development profile for \(pins.bundleID(for: component)) with device \(udid) and the pinned certificate")
                    return RenewalOutcome(.failed, RenewalOutcome.failedMessage + ": the new profile does not list this device and certificate")
                }
                replacements.append((component, newest))
            }
            let renewed = InstallProfiles(app: replacements[0].profile, shareExtension: includesShare ? replacements[1].profile : nil)
            try store.withStateLock {
                _ = try store.settingsForUpdate()
                try checkTarget()
                try cancellation?.check()
                let instant = now()
                guard replacements.allSatisfy({ component, profile in
                    matches(URL(fileURLWithPath: profile.path), profile.raw) &&
                        ProfileSelection.judge(profile, udid: udid, pins: pins, now: instant,
                                               component: component, includesShare: includesShare) == nil
                }) else {
                    throw CommandError.launch("replacement changed or expired")
                }
                // From here on, leave any incomplete cleanup for recovery. A rollback must never
                // reinterpret a changed or unlisted file as one of this run's verified originals.
                restoreNeeded = false
                let written = entries.isEmpty ? nil : Data(lines.utf8)
                guard written.map({ matches(manifest, $0) }) ?? true else { throw CommandError.launch("backup manifest changed") }
                var drained = true
                for (profile, parked) in entries {
                    let original = URL(fileURLWithPath: profile.path)
                    let needed = needsRestoration(profile, among: fresh, at: now())
                    guard matches(parked, profile.raw) else {
                        drained = false
                        continue
                    }
                    if needed {
                        do { try Files.renameExclusive(parked, original) }
                        catch let error as POSIXError where error.code == .EEXIST {
                            if !restoreAlongside(parked, original: original, verified: profile.raw) { drained = false }
                        }
                        catch { drained = false }
                    } else if unlink(parked.path) != 0 { drained = false }
                }
                guard drained, removeDrainedBackup(parkedDir, manifestBytes: written) else { throw CommandError.launch("backup not empty") }
            }
            for (_, profile) in replacements {
                log("[ipad-refresh] renewed: profile \(profile.uuid) until \(IPadRefreshTime.iso(profile.expiration))")
            }
            return RenewalOutcome(.renewed, "", profileUUID: renewed.limiting.uuid, profileExpiry: renewed.limiting.expiration,
                                  profileUUIDs: replacements.map(\.profile.uuid))
        } catch CommandError.cancelled {
            return RenewalOutcome(.failed, "Stopped")
        } catch {
            log("[ipad-refresh] renewal stopped: \(error)")
            return RenewalOutcome(.failed, RenewalOutcome.failedMessage)
        }
    }
}
