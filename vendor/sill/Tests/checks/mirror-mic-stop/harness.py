#!/usr/bin/env python3
"""Builds the mirror-mic-stop check: the Mirror microphone stop's own functions are copied
verbatim from StreamCoordinator.swift into a harness of fakes, compiled and run.

The copy is the point: a change to the stop (or to the 350 ms watch's stop condition) changes
what this check runs, and a mutant of the source changes it too (mutants.py builds from a
mutated copy through MIRROR_MIC_SOURCE). Nothing here starts the host, opens an audio device or
touches a phone.

    python3 harness.py ROOT OUT     write OUT/Harness.swift, compile it with main.swift, run it
"""
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
COORDINATOR = "Sources/SillHost/StreamCoordinator.swift"
MARKERS = [
    "private func micAdvertisedChanged(",
    "private func clearMirrorMic(",
    "private func stopMirrorAudio(",
    "package func phoneMicrophoneStop(",
    "package func phoneMicrophoneDisarm(",
]
WATCH_MARKER = "if (mirrorMicApp?.isTerminated == true || !scopedMicrophoneAvailable)"

TEMPLATE = r'''import Foundation
import Network

// The surroundings of a Mirror microphone stop, faked. The functions under test are copied
// verbatim from StreamCoordinator.swift by harness.py; only their access modifiers are dropped.

final class MirrorMicApp { var isTerminated = false }

struct MirrorCapture {
    let recipient: ObjectIdentifier
    let generation: UUID
    let epoch: UUID
}

struct MirrorAudioState {
    enum Phase: Equatable { case off, pending, on, denied, unavailable }
    var mic: Phase = .off
    var sound: Phase = .off
    var micRequest: String?
    var soundRequest: String?
}

enum MirrorAudioRequest { enum Feature: Equatable { case mic, sound } }

final class FakePrompt {
    var answers: [Bool] = []
    func resolve(_ answer: Bool) { answers.append(answer) }
}

final class FakePublication {
    var last: (mic: Bool, request: String?)?
    @discardableResult
    func setMirrorAudio(mic: Bool, request: String?, generation: UUID, epoch: UUID) -> Bool {
        last = (mic, request)
        return true
    }
}

final class FakeMicrophone {
    var fences = 0
    var revoked: [ObjectIdentifier] = []
    func fence() { fences += 1 }
    func revoked(_ connection: NWConnection) { revoked.append(ObjectIdentifier(connection)) }
}

struct Binding {
    static let none = Binding()
}

final class MirrorMicHarness {
    let publication = FakePublication()
    var mirrorAudio: MirrorAudioState?
    var mirrorAudioPrompt: FakePrompt?
    var mirrorAudioRequests: Set<String> = []
    var mirrorMicApp: MirrorMicApp?
    var mirrorCapture: MirrorCapture?
    var phoneMicrophoneSession: ObjectIdentifier?
    var phoneMicrophoneControl: ((String, ObjectIdentifier) -> Void)?
    var micStates: [ObjectIdentifier: Int] = [:]
    var micAdvertised: Int?
    var scopedMicrophoneAvailable = true
    var connections: [ObjectIdentifier: NWConnection] = [:]
    var microphone: FakeMicrophone? = FakeMicrophone()

    // What a stop did, for the check to read.
    var routeEnds = 0
    var controls: [String] = []

    func broadcastList() {}
    func publishSettings() {}
    func publishPicker(_ id: ObjectIdentifier) {}
    func audioFollow() {}
    func endSessionMicrophoneRoute() { routeEnds += 1 }
    func applyMicrophoneBinding(mirrorRequest: String? = nil) {}
    func publishPhoneMicrophoneSource() {}
    func bindShareMicrophone(_ binding: Binding, mirrorRequest: String? = nil) {}

// __FUNCTIONS__

    /// The Mirror watch's one stop condition, exactly as the 350 ms loop runs it.
    func watchTick(picture: MirrorCapture) {
// __WATCH__
    }
}
'''


def function(source, marker):
    """The declaration at `marker` through its closing brace, access modifier dropped."""
    start = source.index(marker)
    brace = source.index("{", start)
    depth = 0
    for i in range(brace, len(source)):
        if source[i] == "{":
            depth += 1
        elif source[i] == "}":
            depth -= 1
            if depth == 0:
                text = source[start:i + 1]
                first, rest = text.split("\n", 1)
                first = first.replace("private func", "func", 1).replace("package func", "func", 1)
                return first + "\n" + rest
    raise SystemExit(f"mirror-mic-stop: no end for {marker}")


def watch(source):
    """The loop's stop condition, from its `if` through its closing brace."""
    lines = source.splitlines()
    for i, line in enumerate(lines):
        if WATCH_MARKER not in line:
            continue
        out, depth, started = [], 0, False
        for line in lines[i:]:
            out.append(line)
            depth += line.count("{") - line.count("}")
            started = started or "{" in line
            if started and depth == 0:
                return "\n".join(out)
    raise SystemExit("mirror-mic-stop: the 350 ms watch has no stop condition")


def generate(root, out, source=None):
    """Writes OUT/Harness.swift from `source` (a mutated copy) or the repository's coordinator."""
    source = source or os.path.join(root, COORDINATOR)
    text = open(source).read()
    functions = "\n\n".join(function(text, marker) for marker in MARKERS)
    body = TEMPLATE.replace("// __FUNCTIONS__", functions).replace("// __WATCH__", watch(text))
    path = os.path.join(out, "Harness.swift")
    with open(path, "w") as f:
        f.write(body)
    return path


def build(harness, main, out):
    exe = os.path.join(out, "check")
    r = subprocess.run(["swiftc", "-O", harness, main, "-o", exe], capture_output=True, text=True)
    if r.returncode != 0:
        print(r.stdout + r.stderr)
        raise SystemExit(2)
    return exe


def run(exe):
    r = subprocess.run([exe], capture_output=True, text=True, timeout=300)
    return r.returncode, r.stdout + r.stderr


def main(argv):
    root, out = argv[1], argv[2]
    exe = build(generate(root, out), os.path.join(HERE, "main.swift"), out)
    code, output = run(exe)
    print(output, end="")
    return code


if __name__ == "__main__":
    sys.exit(main(sys.argv))
