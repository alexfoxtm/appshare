"""Mutants of the Mirror slot handover: each changes one compiled file and must make the check fail.
usage: mutants.py WORKTREE"""
import os
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module

CHECK = "mirror-handover"
POLICY = "Sources/SillHost/MirrorHandoverPolicy.swift"
MUTANTS = [
    ("a name or address replaces instead of the pairing key", POLICY,
     "&& newcomer.fingerprint != nil && newcomer.fingerprint == owner.fingerprint",
     "&& newcomer.fingerprint == owner.fingerprint"),
    ("a connection replaces itself", POLICY,
     "newcomer.connection != owner.connection\n            && newcomer.mirroring",
     "newcomer.mirroring"),
    ("an owner that is not mirroring is replaced", POLICY,
     "&& newcomer.mirroring && owner.mirroring",
     "&& newcomer.mirroring"),
    ("an unpaired newcomer replaces", POLICY,
     "&& newcomer.paired && owner.paired",
     "&& owner.paired"),
    ("a stopped spectator is promoted", POLICY,
     "&& $0.controlConsent && !$0.automaticControl && !$0.controlStopped",
     "&& $0.controlConsent && !$0.automaticControl"),
    ("an unpaired spectator is promoted", POLICY,
     "$0.connection != departed && $0.paired && $0.encrypted && $0.local && $0.mirroring",
     "$0.connection != departed && $0.encrypted && $0.local && $0.mirroring"),
    ("the oldest ask wins", POLICY,
     ".max { $0.askedAt < $1.askedAt }?",
     ".min { $0.askedAt < $1.askedAt }?"),
    ("a spectator without consent is promoted", POLICY,
     "&& $0.controlConsent && !$0.automaticControl",
     "&& !$0.automaticControl"),
    ("an automatic-control spectator is promoted", POLICY,
     "&& $0.controlConsent && !$0.automaticControl",
     "&& $0.controlConsent"),
    ("the departing owner is promoted", POLICY,
     "$0.connection != departed && $0.paired",
     "$0.paired"),
]

SESSION = "Sources/SillHost/HostViewerModeSession.swift"
WIRE = "Sources/StreamProtocol/Switcher.swift"
MUTANTS += [
    ("a stopped connection takes control", POLICY, "&& !claim.controlStopped\n", "\n"),
    ("no limit on takeovers", POLICY, "claim.now - $0 >= takeoverSpacing", "claim.now - $0 >= 0"),
    ("an old list takes control", POLICY, "return claim.answersList && mayControl", "return mayControl"),
    ("a device in the background takes control", POLICY, "&& claim.foreground && claim.unlocked", "&& claim.unlocked"),
    ("an unpaired viewer takes control", POLICY, "viewer.paired && viewer.fingerprint != nil && viewer.encrypted",
     "viewer.fingerprint != nil && viewer.encrypted"),
    ("a stopped device is told it may take control", POLICY, "if viewer.controlStopped { return .stopped }", "if viewer.controlStopped { return .taken }"),
    ("the owner is told another device has control", POLICY, "guard let owner, owner != viewer.connection, accessibility",
     "guard owner != nil, accessibility"),
    ("a refused claim leaves its list answerable", SESSION, "lock.withLock { generation = UUID() }\n    }\n\n    /// Drops",
     "lock.withLock { }\n    }\n\n    /// Drops"),
    ("a hold rides beside an offer", WIRE, "(controlHold == nil || (controlConsent == nil && controlScope == nil))", "true"),
]

COORDINATOR = "Sources/SillHost/StreamCoordinator.swift"
TEXT = [
    ("held keys stay down",
     "        _ = publication.setMirrorInput(false, generation: mirror.generation, epoch: mirror.epoch)\n        injector.stopRepeating()\n        injector.releaseKeys(of: mirror.recipient, revoked: true)\n",
     "        _ = publication.setMirrorInput(false, generation: mirror.generation, epoch: mirror.epoch)\n        injector.stopRepeating()\n"),
    ("a repeating key keeps repeating",
     "        _ = publication.setMirrorInput(false, generation: mirror.generation, epoch: mirror.epoch)\n        injector.stopRepeating()\n        injector.releaseKeys(of: mirror.recipient, revoked: true)\n",
     "        _ = publication.setMirrorInput(false, generation: mirror.generation, epoch: mirror.epoch)\n        injector.releaseKeys(of: mirror.recipient, revoked: true)\n"),
    ("the old control outlives the move", "            retireMirrorControl(capture: mirror)\n        } else {\n            // No picture",
     "        } else {\n            // No picture"),
    ("the claimer is promoted before the old control ends",
     "        moveMirrorOwnership(from: owner, to: id)\n        autoStreams[owner] = lane\n        matchingDisplays[owner] = matching\n        promoteMirror(id)\n",
     "        promoteMirror(id)\n        moveMirrorOwnership(from: owner, to: id)\n        autoStreams[owner] = lane\n        matchingDisplays[owner] = matching\n"),
    ("the device that lost control loses its picture", "        keepWatching(mirror, running: running)\n", ""),
]

TEXT += [
    ("a reconnect starts controlling again", "mirrorStopHolds.holds(key)", "false"),
    ("Stop Control is kept only for the connection",
     "            mirrorStopHolds.stop(key)\n", "            viewerModes[mirror.recipient]?.markMirrorControlStopped()\n"),
    ("Allow Control leaves the device stopped",
     "        if let key {\n            mirrorStopHolds.allow(key)\n            persistMirrorControlStops()\n        }\n",
     "        if let key {\n            persistMirrorControlStops()\n        }\n"),
    ("a removed pairing keeps the Stop", "        mirrorStopHolds.pairingRemoved(key)\n", ""),
    ("the double failure is left ownerless",
     "            if let successor = waitingMirrorSuccessor(replacing: id) {\n"
     "                viewerModeOwner = successor\n"
     "                promoteMirror(successor)\n"
     "            }\n"
     "            if viewerModeOwner == nil { resetViewerMode(id) }\n", ""),
    ("a hold is named without its switch", "Self.namesControlHold ? hold : nil", "hold"),
    ("the promoted viewer's Stop takes the watcher branch",
     "independentMirrors[id], request.mode == .mirror, viewerModeOwner != id,",
     "independentMirrors[id], request.mode == .mirror,"),
    ("the suspended scope is read before the running switch",
     "        if let running = mirrorConsentSwitch, running.recipient == mirror.recipient, running.picture == mirror.generation {\n"
     "            return MirrorStopTarget(picture: mirror.generation, connection: session.identity,\n"
     "                                    state: .controlling(request: running.request))\n"
     "        }\n", ""),
    ("a switching row holds the dead scope",
     "state: .controlling(request: running.request)", "state: .controlling(request: running.scope)"),
]

TEXT += [
    ("a stopped device is offered App Windows", "if mirrorControlStopped(id) { return [.mirror] }",
     "if mirrorControlStopped(id) { return [.mirror, .windows] }"),
    ("a stopped device's held keys stay down",
     "            injector.stopRepeating()\n            injector.releaseKeys(of: other, revoked: true)\n",
     "            injector.stopRepeating()\n"),
    ("a stopped device's Terminal stays open", "            if mode == .terminal { macTerminal.disconnect(other) }\n", ""),
    ("an owner that left without a picture leaves the slot empty",
     "guard viewerModeOwner == id, mirrorCapture == nil || mirrorCapture?.recipient == id,",
     "guard viewerModeOwner == id, mirrorCapture?.recipient == id,"),
    ("Stop is not saved",
     "            mirrorStopHolds.stop(key)\n            persistMirrorControlStops()\n",
     "            mirrorStopHolds.stop(key)\n"),
]

root = sys.argv[1]
pure = module.mutate(CHECK, MUTANTS, root)
caught = 0
source = open(os.path.join(root, COORDINATOR)).read()
with tempfile.TemporaryDirectory() as work:
    exe, copy = os.path.join(work, "check"), os.path.join(work, "coordinator.swift")
    ok, log = module.build(CHECK, root, exe)
    if not ok:
        print(log)
        sys.exit(2)
    for name, old, new in TEXT:
        if source.count(old) != 1:
            print(f"NOT APPLIED {name}: pattern found {source.count(old)} times")
            continue
        open(copy, "w").write(source.replace(old, new))
        hit = subprocess.run([exe, "--coordinator-mutant", copy], cwd=root, capture_output=True, timeout=120).returncode != 0
        caught += hit
        print(f"{'caught' if hit else 'MISSED'} {name}")
total = len(MUTANTS) + len(TEXT)
print(f"{(len(MUTANTS) if pure else 0) + caught} of {total} mutants caught")
sys.exit(0 if pure and caught == len(TEXT) else 1)
