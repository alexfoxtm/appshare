"""phone-mic-indicator mutants (Sources/SillMenuBar/PhoneMicrophoneIndicator.swift, Switcher.swift's
MirrorAudioState, and the coordinator and menu text the check reads): each changes one place, must
compile and make the check fail. usage: mutants.py ROOT"""
import os, shutil, subprocess, sys, tempfile

WT = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))
FILES = [
    "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift",
    "Sources/StreamProtocol/Switcher.swift",
    "Sources/SillHost/StreamCoordinator.swift",
    "Sources/SillMenuBar/AppModel.swift",
]
M = [
    # The arbiter.
    ("an arm of the same phone replaces it", "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift",
     "        if let source, source.session == phone.session {", "        if let source {"),
    ("a replaced phone is not told", "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift",
     "            commands.append(PhoneMicrophoneCommand(control: .replaced, session: previous.session))\n", ""),
    ("a first arm names the phone replaced", "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift",
     "        commands.append(PhoneMicrophoneCommand(control: .armed, session: phone.session))",
     "        commands.append(PhoneMicrophoneCommand(control: .replaced, session: phone.session))"),
    ("a disarm leaves the source", "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift",
     "        guard source?.session == session else { return [] }\n        source = nil\n",
     "        guard source?.session == session else { return [] }\n"),
    ("a disarm answers the phone", "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift",
     "        source = nil\n        return []",
     "        source = nil\n        return [PhoneMicrophoneCommand(control: .stopped, session: session)]"),
    ("Stop says replaced", "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift",
     "return [PhoneMicrophoneCommand(control: .stopped, session: source.session)]",
     "return [PhoneMicrophoneCommand(control: .replaced, session: source.session)]"),
    ("Stop keeps the source", "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift",
     "        guard let source else { return [] }\n        self.source = nil\n",
     "        guard let source else { return [] }\n"),
    ("a replaced phone's sound still taken", "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift",
     "package func takesSound(from session: Int) -> Bool { source?.session == session }",
     "package func takesSound(from session: Int) -> Bool { source != nil }"),
    ("Stop runs no Mac half", "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift",
     "        stopFeed?()\n", ""),
    ("the phone told before the feed stops", "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift",
     "        stopFeed?()\n        for command in commands { send?(command) }",
     "        for command in commands { send?(command) }\n        stopFeed?()"),
    ("a hide stops the feed again", "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift",
     "        if let session = arbiter.source?.session { arbiter.disarm(session: session) }\n",
     "        if let session = arbiter.source?.session { arbiter.disarm(session: session) }\n        stopFeed?()\n"),
    ("a hide keeps the source", "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift",
     "        if let session = arbiter.source?.session { arbiter.disarm(session: session) }\n", ""),
    # The mirror audio notice.
    ("the version moves", "Sources/StreamProtocol/Switcher.swift",
     "    public var version = 1\n", "    public var version = 2\n"),
    ("a nil notice is sent as replaced", "Sources/StreamProtocol/Switcher.swift",
     "    public var micNotice: MicNotice?\n", "    public var micNotice: MicNotice? = .replaced\n"),
    ("the notice's name changes", "Sources/StreamProtocol/Switcher.swift",
     "public enum MicNotice: String, Codable, Sendable { case replaced }",
     "public enum MicNotice: String, Codable, Sendable { case replaced = \"lost\" }"),
    # The coordinator.
    ("the name is not the paired device's", "Sources/SillHost/StreamCoordinator.swift",
     "        return device.displayName\n    }\n\n    /// The pairing behind",
     "        return device.fingerprint\n    }\n\n    /// The pairing behind"),
    ("the name looked up on the session", "Sources/SillHost/StreamCoordinator.swift",
     "        guard let fingerprint = routes[session]?.fingerprint,\n              let device = remote?.pairedDevice(for: fingerprint) else { return \"a device\" }",
     "        guard let device = remote?.pairedDevice(for: session) else { return \"a device\" }"),
    ("a successful arm hides the item", "Sources/SillHost/StreamCoordinator.swift",
     "                    self.phoneMicrophoneControl?(\"microphone.armed\", session)\n                    self.mirrorAudio?.mic = .on\n                    self.publishPhoneMicrophoneSource()",
     "                    self.phoneMicrophoneControl?(\"microphone.armed\", session)\n                    self.mirrorAudio?.mic = .on"),
    ("a failed route keeps the session", "Sources/SillHost/StreamCoordinator.swift",
     "                case .unavailable, .failed:\n                    self.phoneMicrophoneSession = nil\n",
     "                case .unavailable, .failed:\n"),
    ("a failed route does not hide the item", "Sources/SillHost/StreamCoordinator.swift",
     "                    self.phoneMicrophoneControl?(\"microphone.denied\", session)\n                    self.publishPhoneMicrophoneSource()",
     "                    self.phoneMicrophoneControl?(\"microphone.denied\", session)"),
    ("the takeover records it for the new phone", "Sources/SillHost/StreamCoordinator.swift",
     "mirrorCapture, mirror.recipient == previous, phoneMicrophoneSession == previous",
     "mirrorCapture, mirror.recipient == previous, phoneMicrophoneSession == next"),
    ("the notice with the wrong scope", "Sources/SillHost/StreamCoordinator.swift",
     "mirrorAudioReplaced = (previous, mirror.generation.uuidString.lowercased())",
     "mirrorAudioReplaced = (previous, mirror.epoch.uuidString.lowercased())"),
    ("the notice never recorded", "Sources/SillHost/StreamCoordinator.swift",
     "            mirrorAudioReplaced = (previous, mirror.generation.uuidString.lowercased())\n", ""),
    ("the old phone's list carries the new one's notice", "Sources/SillHost/StreamCoordinator.swift",
     "if let replaced = mirrorAudioReplaced, replaced.session == id {",
     "if let replaced = mirrorAudioReplaced, replaced.session != id {"),
    ("the notice's mic stays on", "Sources/SillHost/StreamCoordinator.swift",
     "                notice.mic = .off\n", "                notice.mic = .on\n"),
    ("the notice published after it is cleared", "Sources/SillHost/StreamCoordinator.swift",
     "            publishPicker(replaced.session)\n            mirrorAudioReplaced = nil",
     "            mirrorAudioReplaced = nil\n            publishPicker(replaced.session)"),
    ("a disarm keeps the item", "Sources/SillHost/StreamCoordinator.swift",
     "        mirrorAudio?.mic = .off\n        publishPhoneMicrophoneSource()\n    }\n\n    /// The Mac's Stop",
     "        mirrorAudio?.mic = .off\n    }\n\n    /// The Mac's Stop"),
    ("a leaving session keeps the item", "Sources/SillHost/StreamCoordinator.swift",
     "        publishPhoneMicrophoneSource()\n    }\n\n    private func clearMirrorMic",
     "    }\n\n    private func clearMirrorMic"),
    ("a system stop says nothing", "Sources/SillHost/StreamCoordinator.swift",
     "        phoneMicrophoneControl?(\"microphone.stopped\", session)\n        mirrorAudio?.mic = .off\n        publishPhoneMicrophoneSource()\n    }\n\n    /// The feeding phone's session ended",
     "        mirrorAudio?.mic = .off\n        publishPhoneMicrophoneSource()\n    }\n\n    /// The feeding phone's session ended"),
    ("Stop does not fence the feed", "Sources/SillHost/StreamCoordinator.swift",
     "        applyMicrophoneBinding()\n        microphone?.fence()\n        phoneMicrophoneControl?(\"microphone.stopped\", session)",
     "        applyMicrophoneBinding()\n        phoneMicrophoneControl?(\"microphone.stopped\", session)"),
    ("Stop tells the phone twice", "Sources/SillHost/StreamCoordinator.swift",
     "        phoneMicrophoneControl?(\"microphone.stopped\", session)\n        mirrorAudio?.mic = .off\n        publishPhoneMicrophoneSource()\n    }\n\n    /// A system move",
     "        phoneMicrophoneControl?(\"microphone.stopped\", session)\n        phoneMicrophoneControl?(\"microphone.stopped\", session)\n        mirrorAudio?.mic = .off\n        publishPhoneMicrophoneSource()\n    }\n\n    /// A system move"),
    ("a lock keeps the phone", "Sources/SillHost/StreamCoordinator.swift",
     "        phoneMicrophoneSession = nil\n        applyMicrophoneBinding()\n        publishPhoneMicrophoneSource()\n        guard let route = microphoneRoute else { return }",
     "        applyMicrophoneBinding()\n        publishPhoneMicrophoneSource()\n        guard let route = microphoneRoute else { return }"),
    # The menu bar's wiring.
    ("the menu Stop runs nothing", "Sources/SillMenuBar/AppModel.swift",
     "indicator.stopFeed = { [weak c] in c?.phoneMicrophoneStop() }", "indicator.stopFeed = { _ in }"),
    ("Stop wired twice", "Sources/SillMenuBar/AppModel.swift",
     "indicator.stopFeed = { [weak c] in c?.phoneMicrophoneStop() }",
     "indicator.stopFeed = { [weak c] in c?.phoneMicrophoneStop() }\n        indicator.stopFeed = { [weak c] in c?.phoneMicrophoneStop() }"),
    ("the item does not follow the source", "Sources/SillMenuBar/AppModel.swift",
     "c.onPhoneMicrophoneSourceChange =", "c.onPhoneMicrophoneSource ="),
    ("an arm shows it unnamed", "Sources/SillMenuBar/AppModel.swift",
     ["case PhoneMicrophoneControl.armed.rawValue:\n                self.showPhoneMicrophone(session, name: c.phoneMicrophoneName(for: session))",
      "guard let session else { return self.hidePhoneMicrophone() }\n            self.showPhoneMicrophone(session, name: c.phoneMicrophoneName(for: session))"],
     ["case PhoneMicrophoneControl.armed.rawValue:\n                self.showPhoneMicrophone(session, name: \"a device\")",
      "guard let session else { return self.hidePhoneMicrophone() }\n            self.showPhoneMicrophone(session, name: \"a device\")"]),
    ("a cleared source keeps it", "Sources/SillMenuBar/AppModel.swift",
     "guard let session else { return self.hidePhoneMicrophone() }", "guard let session else { return }"),
    ("the indicator sends a second control", "Sources/SillMenuBar/AppModel.swift",
     "indicator.stopFeed = { [weak c] in c?.phoneMicrophoneStop() }",
     "indicator.stopFeed = { [weak c] in c?.phoneMicrophoneStop() }\n        indicator.send = { _ in }"),
    ("needs-trust does not ask", "Sources/SillMenuBar/AppModel.swift",
     "self.askPhoneMicrophone(c, session: session)", "self.hidePhoneMicrophone()"),
]


def lift(switcher, out):
    """MirrorAudioState, from its declaration to its closing brace, exactly as run.sh lifts it."""
    source = open(switcher).read()
    start = source.index("public struct MirrorAudioState")
    depth = 0
    for end in range(start, len(source)):
        if source[end] == "{": depth += 1
        elif source[end] == "}":
            depth -= 1
            if depth == 0: break
    open(out, "w").write("import Foundation\n" + source[start:end + 1] + "\n")


def build(t):
    """The check's own build (run.sh), over the tree at t: parse Switcher, lift the notice, compile."""
    switcher = os.path.join(t, "Sources/StreamProtocol/Switcher.swift")
    parsed = subprocess.run(["swiftc", "-parse", switcher], capture_output=True, text=True)
    if parsed.returncode != 0:
        return None, parsed.stdout + parsed.stderr
    lifted = os.path.join(t, "MirrorAudioState.swift")
    lift(switcher, lifted)
    exe = os.path.join(t, "check")
    c = subprocess.run(["swiftc", "-O", "-package-name", "sill",
                        os.path.join(t, "Sources/SillMenuBar/PhoneMicrophoneIndicator.swift"),
                        lifted, os.path.join(HERE, "main.swift"), "-o", exe],
                       capture_output=True, text=True)
    return (exe, None) if c.returncode == 0 else (None, c.stdout + c.stderr)


caught = 0
for name, rel, old, new in M:
    with tempfile.TemporaryDirectory() as t:
        for f in FILES:
            dst = os.path.join(t, f)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            shutil.copy(os.path.join(WT, f), dst)
        path = os.path.join(t, rel)
        text = open(path).read()
        pairs = list(zip(old, new)) if isinstance(old, list) else [(old, new)]
        counts = [text.count(o) for o, _ in pairs]
        if any(n != 1 for n in counts):
            print(f"NOT APPLIED {name}: pattern found {counts} times", flush=True)
            continue
        for o, n in pairs:
            text = text.replace(o, n, 1)
        open(path, "w").write(text)
        exe, log = build(t)
        if exe is None:
            print(f"DOES NOT COMPILE {name}: {log[:400]}", flush=True)
            continue
        r = subprocess.run([exe], cwd=t, capture_output=True, text=True)
        failed = [l[5:] for l in r.stdout.splitlines() if l.startswith("FAIL")]
        hit = r.returncode != 0
        caught += hit
        crash = f" (crashed: exit {r.returncode})" if r.returncode < 0 else ""
        print(f"{'caught' if hit else 'MISSED'} {name}: {len(failed)} failing{crash}"
              f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
print(f"{caught} of {len(M)} mutants caught")
sys.exit(0 if caught == len(M) else 1)
