"""Each one-place mutant of the phone microphone indicator's rules, the mirror audio notice and the
coordinator/menu-bar wiring must fail the phone-mic-indicator check.
usage: mutants.py ROOT"""
import os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))

SW = "Sources/StreamProtocol/Switcher.swift"
IN = "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift"
CO = "Sources/SillHost/StreamCoordinator.swift"
AP = "Sources/SillMenuBar/AppModel.swift"
FILES = (SW, IN, CO, AP)

MUTANTS = [
    # The mirror audio notice (Switcher.swift).
    ("the replaced notice changes the wire name", SW,
     "public enum MicNotice: String, Codable, Sendable { case replaced }",
     'public enum MicNotice: String, Codable, Sendable { case replaced = "mic" }'),
    ("the version moves", SW, "public var version = 1", "public var version = 2"),
    ("the notice is sent even when there is none", SW,
     "public var micNotice: MicNotice?", "public var micNotice: MicNotice? = .replaced"),

    # The arbiter and the indicator's own halves (PhoneMicrophoneIndicator.swift).
    ("a second phone is armed without replacing the first", IN,
     "commands.append(PhoneMicrophoneCommand(control: .replaced, session: previous.session))",
     "commands.append(PhoneMicrophoneCommand(control: .armed, session: previous.session))"),
    ("a replaced phone's sound is still mixed in", IN,
     "package func takesSound(from session: Int) -> Bool { source?.session == session }",
     "package func takesSound(from session: Int) -> Bool { true }"),
    ("a disarm answers the phone", IN,
     "source = nil\n        return []",
     "source = nil\n        return [PhoneMicrophoneCommand(control: .stopped, session: session)]"),
    ("Stop keeps the source", IN,
     "guard let source else { return [] }\n        self.source = nil",
     "guard let source else { return [] }"),
    ("Stop names nothing", IN,
     "return [PhoneMicrophoneCommand(control: .stopped, session: source.session)]", "return []"),
    ("the menu Stop sends before it stops the feed", IN,
     "stopFeed?()\n        for command in commands { send?(command) }",
     "for command in commands { send?(command) }\n        stopFeed?()"),
    ("the menu Stop announces stopped itself", IN,
     "stopFeed?()",
     "stopFeed?()\n        send?(PhoneMicrophoneCommand(control: .stopped, session: 0))"),
    ("a hide stops the feed again", IN,
     "if let session = arbiter.source?.session { arbiter.disarm(session: session) }",
     "if let session = arbiter.source?.session { arbiter.disarm(session: session) }\n        stopFeed?()"),
    ("a hide leaves the source armed", IN,
     "if let session = arbiter.source?.session { arbiter.disarm(session: session) }",
     "if let session = arbiter.source?.session { _ = session }"),

    # The coordinator's wiring, read as text (StreamCoordinator.swift).
    ("the name is not the paired device's", CO, "return device.displayName", "return device.fingerprint"),
    ("the takeover forgets it ended a phone's microphone", CO,
     "if let mirror = mirrorCapture, mirror.recipient == previous, phoneMicrophoneSession == previous {",
     "if let mirror = mirrorCapture, mirror.recipient == previous, false {"),
    ("the notice borrows another picture scope", CO,
     "mirrorAudioReplaced = (previous, mirror.generation.uuidString.lowercased())",
     'mirrorAudioReplaced = (previous, "")'),
    ("the old phone's list never carries the notice", CO,
     "if let replaced = mirrorAudioReplaced, replaced.session == id {",
     "if let replaced = mirrorAudioReplaced, false {"),
    ("the notice says the microphone is on", CO, "notice.mic = .off", "notice.mic = .on"),
    ("the notice is cleared before it is published", CO,
     "publishPicker(replaced.session)\n            mirrorAudioReplaced = nil",
     "mirrorAudioReplaced = nil\n            publishPicker(replaced.session)"),
    ("the notice is never cleared", CO,
     "mirrorAudioReplaced = nil", "mirrorAudioReplaced = mirrorAudioReplaced"),
    ("a failed route keeps the session", CO,
     "case .unavailable, .failed:\n                    self.phoneMicrophoneSession = nil",
     "case .unavailable, .failed:\n                    break"),
    ("the replaced phone is named twice", CO,
     'phoneMicrophoneControl?("microphone.replaced", previous)',
     'phoneMicrophoneControl?("microphone.replaced", previous)\n            phoneMicrophoneControl?("microphone.replaced", previous)'),
    ("a disarm keeps the session", CO,
     "guard phoneMicrophoneSession == ObjectIdentifier(connection) else { return }\n        phoneMicrophoneSession = nil",
     "guard phoneMicrophoneSession == ObjectIdentifier(connection) else { return }\n        _ = phoneMicrophoneSession"),
    ("a system stop does not tell the phone", CO,
     "    private func phoneMicrophoneStopped() {\n        guard let session = phoneMicrophoneSession else { return }\n        phoneMicrophoneSession = nil\n        endSessionMicrophoneRoute()\n        applyMicrophoneBinding()\n        phoneMicrophoneControl?(\"microphone.stopped\", session)",
     "    private func phoneMicrophoneStopped() {\n        guard let session = phoneMicrophoneSession else { return }\n        phoneMicrophoneSession = nil\n        endSessionMicrophoneRoute()\n        applyMicrophoneBinding()\n        phoneMicrophoneControl?(\"microphone.armed\", session)"),
    ("the Mac's Stop does not fence the feed", CO,
     "applyMicrophoneBinding()\n        microphone?.fence()\n        phoneMicrophoneControl?(\"microphone.stopped\", session)",
     "applyMicrophoneBinding()\n        phoneMicrophoneControl?(\"microphone.stopped\", session)"),
    ("the Mac's Stop does not tell the phone", CO,
     "applyMicrophoneBinding()\n        microphone?.fence()\n        phoneMicrophoneControl?(\"microphone.stopped\", session)",
     "applyMicrophoneBinding()\n        microphone?.fence()\n        phoneMicrophoneControl?(\"microphone.armed\", session)"),
    ("lock keeps the phone session", CO,
     "microphoneOwnership.bindShare(.none)\n        phoneMicrophoneSession = nil",
     "microphoneOwnership.bindShare(.none)\n        _ = phoneMicrophoneSession"),
    ("a leaving session does not hide the item", CO,
     "    private func phoneMicrophoneLeft(_ id: ObjectIdentifier) {\n        guard phoneMicrophoneSession == id else { return }\n        phoneMicrophoneSession = nil\n        endSessionMicrophoneRoute()\n        applyMicrophoneBinding()\n        mirrorAudio?.mic = .off\n        publishPhoneMicrophoneSource()\n    }",
     "    private func phoneMicrophoneLeft(_ id: ObjectIdentifier) {\n        guard phoneMicrophoneSession == id else { return }\n        phoneMicrophoneSession = nil\n        endSessionMicrophoneRoute()\n        applyMicrophoneBinding()\n        mirrorAudio?.mic = .off\n    }"),

    # The menu bar's wiring, read as text (AppModel.swift).
    ("the menu Stop runs another thing", AP,
     "indicator.stopFeed = { [weak c] in c?.phoneMicrophoneStop() }",
     "indicator.stopFeed = { [weak c] in _ = c }"),
    ("Stop is wired twice", AP,
     "indicator.stopFeed = { [weak c] in c?.phoneMicrophoneStop() }",
     "indicator.stopFeed = { [weak c] in c?.phoneMicrophoneStop(); c?.phoneMicrophoneStop() }"),
    ("a cleared source does not hide the item", AP,
     "guard let session else { return self.hidePhoneMicrophone() }",
     "guard let session else { return }"),
    ("needs-trust does not ask", AP,
     "self.askPhoneMicrophone(c, session: session)", "_ = session"),
    ("the item does not follow the source", AP,
     "c.onPhoneMicrophoneSourceChange =", "c.onPhoneMicrophoneSourceChanged ="),
]


def lift(switcher):
    """The MirrorAudioState declaration, exactly as run.sh lifts it."""
    start = switcher.index("public struct MirrorAudioState")
    depth = 0
    for end in range(start, len(switcher)):
        if switcher[end] == "{": depth += 1
        elif switcher[end] == "}":
            depth -= 1
            if depth == 0:
                return "import Foundation\n" + switcher[start:end + 1] + "\n"


def build(root, out):
    """The check's own build against ROOT (in OUT); returns (ok, compiler output)."""
    parse = subprocess.run(["swiftc", "-parse", SW], cwd=root, capture_output=True, text=True)
    if parse.returncode != 0:
        return False, parse.stdout + parse.stderr
    notice = os.path.join(out, "MirrorAudioState.swift")
    open(notice, "w").write(lift(open(os.path.join(root, SW)).read()))
    exe = os.path.join(out, "check")
    compiled = subprocess.run(["swiftc", "-O", "-package-name", "sill", IN, notice,
                               os.path.join(HERE, "main.swift"), "-o", exe],
                              cwd=root, capture_output=True, text=True)
    return compiled.returncode == 0, compiled.stdout + compiled.stderr


def run(exe, root):
    done = subprocess.run([exe], cwd=root, capture_output=True, text=True, timeout=300)
    return done.returncode, done.stdout + done.stderr


def mutate(root):
    """Each mutant must be found once, compile against a copy of ROOT and make the check fail."""
    caught = 0
    for name, rel, old, new in MUTANTS:
        with tempfile.TemporaryDirectory() as tree:
            for f in FILES:
                os.makedirs(os.path.dirname(os.path.join(tree, f)), exist_ok=True)
                shutil.copyfile(os.path.join(root, f), os.path.join(tree, f))
            target = os.path.join(tree, rel)
            src = open(target).read()
            pairs = list(zip(old, new)) if isinstance(old, list) else [(old, new)]
            counts = [src.count(o) for o, _ in pairs]
            if any(n != 1 for n in counts):
                print(f"NOT APPLIED {name}: pattern found {counts} times", flush=True)
                continue
            for o, n in pairs:
                src = src.replace(o, n)
            open(target, "w").write(src)
            out = os.path.join(tree, ".out")
            os.makedirs(out)
            ok, log = build(tree, out)
            if not ok:
                print(f"DOES NOT COMPILE {name}: {log[:400]}", flush=True)
                continue
            code, log = run(os.path.join(out, "check"), tree)
            failed = [l[5:] for l in log.splitlines() if l.startswith("FAIL")]
            hit = code != 0
            caught += hit
            crash = f" (crashed: exit {code})" if code < 0 else ""
            print(f"{'caught' if hit else 'MISSED'} {name}: {len(failed)} failing{crash}"
                  f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
    print(f"{caught} of {len(MUTANTS)} mutants caught")
    return caught == len(MUTANTS)


if __name__ == "__main__":
    root = sys.argv[1] if len(sys.argv) > 1 else os.path.abspath(os.path.join(HERE, "..", "..", ".."))
    sys.exit(0 if mutate(root) else 1)
