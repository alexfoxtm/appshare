"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/mirror-sweep/mutants/, never the file itself); the mirror-sweep check must fail
on every one.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "mirror-sweep"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

SERVER = "Sources/SillHost/StreamServer.swift"
COORDINATOR = "Sources/SillHost/StreamCoordinator.swift"
TEXT_SOURCES = (SERVER, COORDINATOR)

MUTANTS = [
    # The sweep timer, the sample order and the counters it sees.
    ("the sweep timer repeats every two seconds", SERVER,
     "            t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))\n",
     "            t.schedule(deadline: .now() + 1, repeating: 2, leeway: .milliseconds(100))\n"),
    ("a client is not sampled in the sweep", SERVER,
     "            sampleMirrorPressure(client, now: now)\n",
     ""),
    ("a client is sampled twice in the sweep", SERVER,
     "            sampleMirrorPressure(client, now: now)\n",
     "            sampleMirrorPressure(client, now: now)\n"
     "            sampleMirrorPressure(client, now: now)\n"),
    ("the credit second closes after its sample", SERVER,
     "                credit.acknowledgedThisSecond = 0\n"
     "                client.credit = credit\n"
     "                if let oldest = client.waitingFrames.first, now - oldest.queuedAt > 0.15 {\n"
     "                    requireFreshPicture(client)\n"
     "                }\n"
     "            }\n"
     "            sampleMirrorPressure(client, now: now)\n",
     "                credit.acknowledgedThisSecond = 0\n"
     "                sampleMirrorPressure(client, now: now)\n"
     "                client.credit = credit\n"
     "                if let oldest = client.waitingFrames.first, now - oldest.queuedAt > 0.15 {\n"
     "                    requireFreshPicture(client)\n"
     "                }\n"
     "            }\n"),
    ("the second's counters close before its sample", SERVER,
     "            sampleMirrorPressure(client, now: now)\n"
     "            let second = LinkJudge.Second(sent: client.sentThisSecond, withheld: client.withheldThisSecond, taken: client.takenThisSecond,\n"
     "                                          waiting: client.pendingBytes, heard: client.lastHeardAt > since)\n"
     "            client.sentThisSecond = 0\n"
     "            client.withheldThisSecond = 0\n",
     "            client.sentThisSecond = 0\n"
     "            client.withheldThisSecond = 0\n"
     "            sampleMirrorPressure(client, now: now)\n"
     "            let second = LinkJudge.Second(sent: client.sentThisSecond, withheld: client.withheldThisSecond, taken: client.takenThisSecond,\n"
     "                                          waiting: client.pendingBytes, heard: client.lastHeardAt > since)\n"),

    # Reporting, ACKs and the sampler's lifetime.
    ("an admitted sample is not reported", SERVER,
     "        onMirrorPressure?(client.connection, generation, reading)\n",
     ""),
    ("an admitted sample is reported twice", SERVER,
     "        onMirrorPressure?(client.connection, generation, reading)\n",
     "        onMirrorPressure?(client.connection, generation, reading)\n"
     "        onMirrorPressure?(client.connection, generation, reading)\n"),
    ("the reported sample carries a new generation", SERVER,
     "        onMirrorPressure?(client.connection, generation, reading)\n",
     "        onMirrorPressure?(client.connection, UUID(), reading)\n"),
    ("an ACK is not handed to the sampler", SERVER,
     "                            if let credit = client.credit { client.mirrorPressure.acknowledged(credit) }\n",
     ""),
    ("an arriving ACK resets the sampler", SERVER,
     "                            if let credit = client.credit { client.mirrorPressure.acknowledged(credit) }\n",
     "                            client.mirrorPressure = MirrorPressure(credit: client.credit)\n"),
    ("a new picture generation keeps the old sampler", SERVER,
     "                    client.mirrorPressure = MirrorPressure(credit: client.credit, withheld: client.withheldThisSecond)\n",
     "                    _ = client.mirrorPressure\n"),
    ("a new stream keeps the old sampler", SERVER,
     "                client.mirrorPressure = MirrorPressure(credit: client.credit)\n",
     "                _ = client.credit\n"),
    ("a sweep that cannot admit the picture resets its sampler", SERVER,
     "    private func sampleMirrorPressure(_ client: Client, now: TimeInterval) {\n"
     "        let mirror = client.independentMirror\n",
     "    private func sampleMirrorPressure(_ client: Client, now: TimeInterval) {\n"
     "        client.mirrorPressure = MirrorPressure(credit: client.credit)\n"
     "        let mirror = client.independentMirror\n"),
    ("the sampler ignores the mirror's epoch when gated on admission", SERVER,
     "        guard !client.backgroundPaused, let generation = client.scopedPictureGeneration,\n"
     "              let display = mirror?.display ?? scopedPublication?.grant?.mirrorDisplay,\n"
     "              admitsMirror(display: display, generation: generation, epoch: mirror?.epoch ?? scopedCaptureEpoch,\n"
     "                           client: client) else {\n",
     "        guard !client.backgroundPaused, let generation = client.scopedPictureGeneration,\n"
     "              let display = mirror?.display ?? scopedPublication?.grant?.mirrorDisplay,\n"
     "              admitsMirror(display: display, generation: generation, epoch: scopedCaptureEpoch,\n"
     "                           client: client) else {\n"),
    ("the sampler is not gated on admission", SERVER,
     "        guard !client.backgroundPaused, let generation = client.scopedPictureGeneration,\n"
     "              let display = mirror?.display ?? scopedPublication?.grant?.mirrorDisplay,\n"
     "              admitsMirror(display: display, generation: generation, epoch: mirror?.epoch ?? scopedCaptureEpoch,\n"
     "                           client: client) else {\n",
     "        guard !client.backgroundPaused, let generation = client.scopedPictureGeneration,\n"
     "              let display = mirror?.display ?? scopedPublication?.grant?.mirrorDisplay else {\n"),

    # The coordinator's handoff to the Auto policy.
    ("the coordinator drops each pressure reading", COORDINATOR,
     "                self?.takeMirrorPressure(connection: connection, generation: generation, reading: reading)\n",
     "                _ = (connection, generation, reading)\n"),
    ("the coordinator forwards each reading twice", COORDINATOR,
     "                self?.takeMirrorPressure(connection: connection, generation: generation, reading: reading)\n",
     "                self?.takeMirrorPressure(connection: connection, generation: generation, reading: reading)\n"
     "                self?.takeMirrorPressure(connection: connection, generation: generation, reading: reading)\n"),
    ("the coordinator tags each reading with a fresh generation", COORDINATOR,
     "                self?.takeMirrorPressure(connection: connection, generation: generation, reading: reading)\n",
     "                self?.takeMirrorPressure(connection: connection, generation: UUID(), reading: reading)\n"),
    ("an Auto reading is not sampled", COORDINATOR,
     "        let changed = lane.policy.sample(reading)\n",
     "        let changed = false\n"),
    ("each reading samples the Auto policy twice", COORDINATOR,
     "        let changed = lane.policy.sample(reading)\n",
     "        let changed = lane.policy.sample(reading)\n"
     "        _ = lane.policy.sample(reading)\n"),
    ("the sampled policy is not stored back", COORDINATOR,
     "        autoStreams[id] = lane\n"
     "        if changed { applyMirrorLimits(lane.policy.caps, to: id) }\n",
     "        if changed { applyMirrorLimits(lane.policy.caps, to: id) }\n"),
    ("the caps are applied every reading", COORDINATOR,
     "        if changed { applyMirrorLimits(lane.policy.caps, to: id) }\n",
     "        applyMirrorLimits(lane.policy.caps, to: id)\n"),
    ("the caps are never applied", COORDINATOR,
     "        if changed { applyMirrorLimits(lane.policy.caps, to: id) }\n",
     ""),
    ("the caps are applied twice on a change", COORDINATOR,
     "        if changed { applyMirrorLimits(lane.policy.caps, to: id) }\n",
     "        if changed { applyMirrorLimits(lane.policy.caps, to: id) }\n"
     "        if changed { applyMirrorLimits(lane.policy.caps, to: id) }\n"),

    # The real per-second path: sample readings, credit, sender and Auto policy.
    ("a withheld second does not read pressured", "Sources/SillHost/MirrorPressure.swift",
     "        if withheld > withheldAtStart || pacing.recovering { return .pressured }\n",
     "        if pacing.recovering { return .pressured }\n"),
    ("a delivered second does not read healthy", "Sources/SillHost/MirrorPressure.swift",
     "            return acknowledgedVideo && !waiting && !startup ? .healthy : .idle\n",
     "            return .idle\n"),
    ("a first ACK does not confirm the credit", "Sources/SillHost/FramePacing.swift",
     "        confirmed = true\n",
     "        confirmed = false\n"),
    ("a completed video frame is not recorded for the sample", "Sources/SillHost/FramePacing.swift",
     "            if let at = video.oldest { justAcked.append((at, end)) }\n",
     "            if let at = video.oldest { _ = (at, end) }\n"),
    ("Auto falls after two bad seconds", "Sources/SillHost/AutoStreamPolicy.swift",
     "    static let fallAfter = 3\n",
     "    static let fallAfter = 2\n"),
    ("Auto falls one second late", "Sources/SillHost/AutoStreamPolicy.swift",
     "    static let fallAfter = 3\n",
     "    static let fallAfter = 4\n"),
    ("Auto falls to 25 fps", "Sources/SillHost/AutoStreamPolicy.swift",
     "    static let pressuredFPS = 24\n",
     "    static let pressuredFPS = 25\n"),
    ("Auto opens and falls at 1920", "Sources/SillHost/AutoStreamPolicy.swift",
     "    static let initialLongEdge = 1280\n",
     "    static let initialLongEdge = 1920\n"),
    ("pressure does not renew the quiet window", "Sources/SillHost/AutoStreamPolicy.swift",
     "                settled = max(settled, settleAfterFall)\n",
     ""),
    ("the rate raises one second early", "Sources/SillHost/AutoStreamPolicy.swift",
     "    static let raiseFPSAfter = 8\n",
     "    static let raiseFPSAfter = 7\n"),
    ("the rate raises one second late", "Sources/SillHost/AutoStreamPolicy.swift",
     "    static let raiseFPSAfter = 8\n",
     "    static let raiseFPSAfter = 9\n"),
    ("the rate jumps to 60 instead of 30", "Sources/SillHost/AutoStreamPolicy.swift",
     "                        fpsLevel = fpsLevel < startFPS ? startFPS : healthyFPS\n",
     "                        fpsLevel = healthyFPS\n"),
    ("the long edge raises with the rate", "Sources/SillHost/AutoStreamPolicy.swift",
     "    static let raiseLongEdgeAfter = 20\n",
     "    static let raiseLongEdgeAfter = 8\n"),
    ("the fall has no settle window", "Sources/SillHost/AutoStreamPolicy.swift",
     "    static let settleAfterFall = 20\n",
     "    static let settleAfterFall = 0\n"),
    ("a caps change is reported every reading", "Sources/SillHost/AutoStreamPolicy.swift",
     "            return caps != before\n",
     "            return true\n"),
    ("a caps change is never reported", "Sources/SillHost/AutoStreamPolicy.swift",
     "            return caps != before\n",
     "            return false\n"),
]

COMPILED = {os.path.relpath(path, ROOT) for path in module.sources(CHECK, ROOT)}


def run_in(exe, cwd):
    """Runs `exe` with `cwd` and CHECK_ROOT pointed at its copy of the text sources."""
    ran = subprocess.run([exe], cwd=cwd, capture_output=True, text=True, timeout=300,
                         env={**os.environ, "CHECK_ROOT": cwd})
    return ran.returncode, ran.stdout + ran.stderr


def write_text_sources(folder, overrides):
    """Puts the text sources the check reads into `folder`, with `overrides` applied."""
    for rel in TEXT_SOURCES:
        dest = os.path.join(folder, rel)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        text = overrides.get(rel, open(os.path.join(ROOT, rel)).read())
        with open(dest, "w") as f:
            f.write(text)


caught = 0
for index, (name, rel, old, new) in enumerate(MUTANTS, 1):
    label = f"m{index:02d} {name}"
    source = open(os.path.join(ROOT, rel)).read()
    if source.count(old) != 1:
        print(f"NOT APPLIED {label}: the text to change occurs {source.count(old)} times", flush=True)
        continue
    folder = os.path.join(OUT, f"m{index:02d}")
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(folder, exist_ok=True)
    exe = os.path.join(folder, "check")
    changed = source.replace(old, new)
    if rel in COMPILED:
        ok, log = module.build(CHECK, ROOT, exe, {rel: changed})
        text_overrides = {}
    else:
        ok, log = module.build(CHECK, ROOT, exe)
        text_overrides = {rel: changed}
    if not ok:
        print(f"DOES NOT COMPILE {label}: {log[:400]}", flush=True)
        continue
    write_text_sources(folder, text_overrides)
    status, output = run_in(exe, folder)
    failed = [line[5:] for line in output.splitlines() if line.startswith("FAIL")]
    hit = status != 0
    caught += hit
    crash = f" (crashed: exit {status})" if status < 0 else ""
    print(f"{'caught' if hit else 'MISSED'} {label}: {len(failed)} failing{crash}"
          f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
