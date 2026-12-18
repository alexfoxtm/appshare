"""Mutants of the file-upload check's product sources (the host receiver and store, the Apple sender,
the Share-extension handoff server, the upload wire, name policy and consent records): each copies the
checked sources into a temporary tree, applies one mutation, builds the same fixture as run.sh and
expects the check to fail.
usage: mutants.py ROOT"""
import glob, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = sys.argv[1] if len(sys.argv) > 1 else os.path.abspath(os.path.join(HERE, "..", "..", ".."))

HR = "Sources/SillHost/HostFileReceiver.swift"
HS = "Sources/SillHost/HostFileStore.swift"
HI = "Sources/SillHost/HostIdentity.swift"
HV = "Sources/SillHost/HostViewerModeSession.swift"
PP = "Sources/SillHost/PrivacyPolicy.swift"
SI = "iOSClient/SharedInbox.swift"
AF = "iOSClient/AppleFileSender.swift"
UW = "Sources/StreamProtocol/UploadWire.swift"
UN = "Sources/StreamProtocol/UploadNames.swift"
FT = "Sources/StreamProtocol/FileTransfer.swift"

MUTANTS = [
    # HostFileStore: verification, metadata, and exclusive placement.
    ("a bad digest is saved", HS,
     "guard written == offer.size, hash.finalize().map({ String(format: \"%02x\", $0) }).joined() == offer.sha256 else { throw Failure.hashMismatch }",
     "guard written == offer.size else { throw Failure.hashMismatch }"),
    ("quarantine says it is not a download", HS,
     '"0081;\\(String(Int(Date().timeIntervalSince1970), radix: 16));AppShare;\\(UUID().uuidString)"',
     '"0080;\\(String(Int(Date().timeIntervalSince1970), radix: 16));AppShare;\\(UUID().uuidString)"'),
    ("where-froms names another app", HS,
     '["Received through AppShare"]',
     '["Received through Sill"]'),
    ("a saved file stays private", HS,
     "guard fchmod(fd, 0o644) == 0 else { throw Failure.cantSave }",
     "guard fchmod(fd, 0o600) == 0 else { throw Failure.cantSave }"),
    ("a taken name is treated as free", HS,
     "if result == EEXIST { return true }",
     "if result == EEXIST { return false }"),
    ("a misaligned chunk is written", HS,
     "guard chunk.id == offer.id, chunk.offset == written, written <= offer.size,",
     "guard chunk.id == offer.id, true, written <= offer.size,"),
    ("a volume without RENAME_EXCL cannot save", HS,
     "if result == ENOTSUP || result == EOPNOTSUPP {",
     "if false {"),
    ("the reserved name is not exclusive", HS,
     "let fd = openat(directory.fileDescriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)",
     "let fd = openat(directory.fileDescriptor, name, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)"),
    ("a swapped claimed name is reported saved", HS,
     "current.st_dev == mine.st_dev, current.st_ino == mine.st_ino else { return EEXIST }",
     "current.st_dev == mine.st_dev, current.st_ino == mine.st_ino else { return 0 }"),
    ("a cancelled claim removes a swapped name", HS,
     "guard fstat(fd, &mine) == 0,\n              fstatat(staging.fileDescriptor, aside, &current, AT_SYMLINK_NOFOLLOW) == 0,\n              current.st_dev == mine.st_dev, current.st_ino == mine.st_ino else {",
     "guard fstat(fd, &mine) == 0,\n              fstatat(staging.fileDescriptor, aside, &current, AT_SYMLINK_NOFOLLOW) == 0,\n              true else {"),
    ("the copy is not split across placement steps", HS,
     "guard let allowed = placing(.fill, { 0 }) else { removeIfOurs(name, fd); return nil }",
     "let allowed: Int32 = 0"),
    ("a restore replaces the name it found", HS,
     "if renameatx_np(staging.fileDescriptor, aside, directory.fileDescriptor, name, UInt32(RENAME_EXCL)) == 0 { return }",
     "if renameat(staging.fileDescriptor, aside, directory.fileDescriptor, name) == 0 { return }"),
    ("the default folder is never made", HS,
     "if path == defaultPath, index == parts.count - 1 {",
     "if false, index == parts.count - 1 {"),
    ("a chosen folder is made", HS,
     "if path == defaultPath, index == parts.count - 1 {",
     "if index == parts.count - 1 {"),
    # HostFileReceiver: rows, admission, folder changes, verification and lock holds.
    ("a saved row is cleared by a disconnect", HR,
     "if case .receiving = status, (connection == nil || statusOwner == connection),",
     "if (connection == nil || statusOwner == connection),"),
    ("a second phone's offer is admitted", HR,
     'if t.connection !== connection || t.store.offer.id != offer.id { reject("busy") }',
     'if false { reject("busy") }'),
    ("a file's digest is never verified", HR,
     "if store.written == store.offer.size { try store.verify() }",
     "if false { try store.verify() }"),
    ("a folder change during a receive is allowed", HR,
     "guard active == nil else { return false }",
     "guard true else { return false }"),
    ("a closed link still holds the lock", HR,
     "guard let at = lastEndedAt, let link = lastEndedOn, link.state == .ready else { return .init() }",
     "guard let at = lastEndedAt, let link = lastEndedOn, true else { return .init() }"),
    ("a stale foreground places the file", HR,
     "t.foreground.whileCurrent(placement)",
     "Optional(placement())"),
    # AppleFileSender: drops, confirmation, socket identity and inactive receipts.
    ("a web link is offered as a file", AF,
     "?? (!hasLink && types.contains(.data) ? .data : nil)",
     "?? (types.contains(.data) ? .data : nil)"),
    ("a dropped path becomes a file name", AF,
     "guard FileTransfer.isValidFileName(filename), name != UploadNames.fallback || filename == name else {",
     "guard UploadNames.clean(filename) == name, name != UploadNames.fallback || filename == name else {"),
    ("a background handoff starts before confirmation", AF,
     "if immediately && current(.active) { prepare() }",
     "if immediately { prepare() }"),
    ("a background drop is confirmed for an inactive viewer", AF,
     "guard needsConfirmation, current(.active) else { return }",
     "guard needsConfirmation else { return }"),
    ("a receipt from another socket is taken", AF,
     "guard current(.foreground), owner?.socket === socket, var s = session, s.id == frame.id else { return }",
     "guard current(.foreground), var s = session, s.id == frame.id else { return }"),
    ("a save during temporary inactivity is dropped", AF,
     "guard current(.foreground), owner?.socket === socket, var s = session, s.id == frame.id else { return }",
     "guard current(.active), owner?.socket === socket, var s = session, s.id == frame.id else { return }"),
    # SharedInbox: handoff proof, replay deduplication and immediate delivery.
    ("a wrong handoff proof is accepted", SI,
     "return HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: msg, using: SymmetricKey(data: secret))",
     "return true"),
    ("a replayed batch is delivered twice", SI,
     "completedBatches.first(where: { $0.id == id })?.ack",
     "nil"),
    ("a visible window's handoff is not immediate", SI,
     "let unique = ranked.filter { $0.isSceneVisible() }.count == 1",
     "let unique = ranked.filter { $0.isSceneVisible() }.count == 2"),
    # Upload wire: name policy, direction and chunk bounds.
    ("a hidden name is valid on the wire", UW,
     'FileTransfer.isValidFileName(name) && !name.hasPrefix(".") && !name.contains(":")',
     'FileTransfer.isValidFileName(name) && !name.contains(":")'),
    ("wrong direction frames are parsed", UW,
     "op == .cancel || fromDevice == (op == .offer || op == .chunk) else { return nil }",
     "op == .cancel || fromDevice == (op == .offer || op == .chunk) || op == .chunk else { return nil }"),
    ("an oversized chunk is admitted", UW,
     "&& v.offset <= maxFileSize && UInt64(v.data.count) <= maxFileSize - v.offset",
     "&& v.offset <= maxFileSize && UInt64(v.data.count) <= maxFileSize"),
    ("an offer over the download bound is valid", FT,
     "&& size <= limit",
     "&& size <= limit + 1"),
    # UploadNames: hidden names, format characters and collision numbering.
    ("a hidden name is cleaned without a prefix", UN,
     'if out.utf8.first == UInt8(ascii: ".") { out = fallback + out }',
     'if out.utf8.first == UInt8(ascii: "/") { out = fallback + out }'),
    ("format characters survive cleaning", UN,
     "case .control, .format, .lineSeparator, .paragraphSeparator: continue",
     "case .control, .lineSeparator, .paragraphSeparator: continue"),
    ("a collision is not numbered from 2", UN,
     'let suffix = " (\\(n))" + (ext.map { "." + $0 } ?? "")',
     'let suffix = " (\\(n + 1))" + (ext.map { "." + $0 } ?? "")'),
    # Pairing records, viewer modes, and the lock's file turnaround.
    ("a replacement pairing inherits file consent", HI,
     "replacement.allowFileReceive = nil",
     "replacement.allowFileReceive = current.first { $0.fingerprint == device.fingerprint }?.allowFileReceive"),
    ("a terminal consent link counts as a pointer viewer", HV,
     "var supportsTerminalConsent: Bool { terminalConsent == ViewerTerminalConsent.version }",
     "var supportsTerminalConsent: Bool { false }"),
    ("a file just ended does not hold the lock", PP,
     "static let fileTurnaround: Double = 2.5",
     "static let fileTurnaround: Double = 0"),
]

DIRECT = [
    "Sources/SillHost/HostFileReceiver.swift",
    "Sources/SillHost/HostFileStore.swift",
    "Sources/SillHost/HostViewerModeSession.swift",
    "Sources/SillHost/LockPolicy.swift",
    "Sources/SillHost/PrivacyPolicy.swift",
    "Sources/SillHost/HostIdentity.swift",
    "Sources/SillHost/OriginPolicy.swift",
    "iOSClient/SharedInbox.swift",
]
SEAMS = [
    "iOSClient/StreamClient+Clipboard.swift",
    "iOSClient/ShareExtension/ShareViewController.swift",
    "iOSClient/HostSettingsPanel.swift",
    "iOSClient/KeyChords.swift",
    "iOSClient/StreamClient.swift",
    "iOSClient/MacMenuHub.swift",
    "Sources/SillHost/StreamCoordinator.swift",
    "Sources/SillHost/StreamServer.swift",
    "Sources/SillHost/RemoteAccess.swift",
]


def release_fat(work):
    """A check that traps inside the FAT fixture never reaches its own detach. Free the mount, or
    the mutant's temporary tree cannot be removed."""
    mount = os.path.join(work, "fat-volume")
    if not os.path.ismount(mount):
        return
    for arguments in (["detach", "-quiet", mount], ["detach", "-force", "-quiet", mount]):
        if subprocess.run(["/usr/bin/hdiutil", *arguments], capture_output=True).returncode == 0:
            return


def build_and_run(root, t):
    sill = os.path.join(t, "sill")
    work = os.path.join(t, "work")
    os.makedirs(work)
    for rel in DIRECT:
        lines = open(os.path.join(sill, rel)).readlines()
        with open(os.path.join(work, os.path.basename(rel)), "w") as out:
            out.writelines(l for l in lines if l.rstrip("\n") != "import StreamProtocol")
    lines = open(os.path.join(sill, "iOSClient/AppleFileSender.swift")).readlines()
    with open(os.path.join(work, "AppleFileSender.swift"), "w") as out:
        out.writelines(l for l in lines if l.rstrip("\n") not in ("import UIKit", "import StreamProtocol"))
    seams = subprocess.run([sys.executable, os.path.join(HERE, "production-seams.py"),
                            os.path.join(sill, "iOSClient"), os.path.join(work, "AppleSeams.swift")],
                           capture_output=True, text=True)
    if seams.returncode != 0:
        return None, "could not extract seams\n" + seams.stderr[:400]
    sources = sorted(glob.glob(os.path.join(sill, "Sources/StreamProtocol/*.swift"))) \
        + sorted(glob.glob(os.path.join(work, "*.swift"))) \
        + [os.path.join(sill, "iOSClient/MacTerminalSessionStore.swift"),
           os.path.join(HERE, "AppleFixture.swift"), os.path.join(HERE, "main.swift")]
    exe = os.path.join(work, "check")
    built = subprocess.run(["swiftc", "-package-name", "AppShareUploadFixture", *sources, "-o", exe],
                           capture_output=True, text=True)
    if built.returncode != 0:
        return None, "did not compile\n" + (built.stdout + built.stderr)[:400]
    try:
        run = subprocess.run([exe, work], capture_output=True, text=True, timeout=300, cwd=sill)
    except subprocess.TimeoutExpired:
        return -1, "timed out"
    finally:
        release_fat(work)
    return run.returncode, (run.stdout + run.stderr)


def main():
    caught = 0
    for name, rel, old, new in MUTANTS:
        original = open(os.path.join(ROOT, rel)).read()
        count = original.count(old)
        if count != 1:
            print(f"NOT APPLIED {name}: pattern found {count} times", flush=True)
            continue
        with tempfile.TemporaryDirectory() as t:
            sill = os.path.join(t, "sill")
            for path in set(DIRECT + SEAMS + ["iOSClient/AppleFileSender.swift", "iOSClient/MacTerminalSessionStore.swift"]):
                dst = os.path.join(sill, path)
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                shutil.copyfile(os.path.join(ROOT, path), dst)
            proto = os.path.join(sill, "Sources/StreamProtocol")
            os.makedirs(proto, exist_ok=True)
            for path in sorted(glob.glob(os.path.join(ROOT, "Sources/StreamProtocol/*.swift"))):
                shutil.copyfile(path, os.path.join(proto, os.path.basename(path)))
            target = os.path.join(sill, rel)
            open(target, "w").write(original.replace(old, new))
            code, out = build_and_run(ROOT, t)
        if code is None:
            print(f"BROKEN {name}: {out}", flush=True)
            continue
        if code != 0:
            caught += 1
            detail = ""
            for line in out.splitlines():
                if "Fixture failed" in line or "Fatal error" in line or "fatalError" in line:
                    detail = line[:140]
                    break
            print(f"caught {name}: {detail or f'exit status {code}'}", flush=True)
        else:
            print(f"MISSED {name}", flush=True)
    print(f"{caught} of {len(MUTANTS)} mutants caught")
    sys.exit(0 if caught == len(MUTANTS) else 1)


if __name__ == "__main__":
    main()
