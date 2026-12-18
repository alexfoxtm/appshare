"""Mutants of HeadlessWindowPolicy.swift, and of the coordinator wiring the check reads as text:
each changes one place, is compiled with the check and must make the check fail. A mutant that
does not compile is not counted as caught.
usage: mutants.py
"""
import os, shutil, subprocess, sys

SP = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(SP, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", "headless-window")
os.makedirs(OUT, exist_ok=True)
POLICY = os.path.join(ROOT, "Sources/SillHost/HeadlessWindowPolicy.swift")
TOPOLOGY = os.path.join(ROOT, "Sources/SillHost/DisplayTopology.swift")
DISPLAYS = os.path.join(ROOT, "Sources/StreamProtocol/DesktopDisplays.swift")
COORDINATOR = os.path.join(ROOT, "Sources/SillHost/StreamCoordinator.swift")
READ_FILES = [
    "Sources/SillHost/StreamCoordinator.swift",
    "Sources/SillHost/VirtualStage.swift",
    "Sources/SillHost/HeadlessWindowPolicy.swift",
    "Sources/SillHost/WindowSizer.swift",
    "Sources/SillMenuBar/StatusItemController.swift",
    "Sources/SillMenuBar/ScopedShareWindow.swift",
    "Sources/SillMenuBar/AppShareStatusPanel.swift",
]
raw_policy = open(POLICY).read()
orig = raw_policy.replace("import StreamProtocol\n", "", 1)
raw_sources = {rel: open(os.path.join(ROOT, rel)).read() for rel in READ_FILES}
topology = open(TOPOLOGY).read().replace("import StreamProtocol\n", "", 1)
displays = open(DISPLAYS).read()
main = open(os.path.join(SP, "main.swift")).read()

MUTANTS = [
    ("H1 the host setting is ignored",
     "gate.exactWindow && gate.clientConnected && gate.permitsDisplay && functioningPhysical == 0",
     "gate.exactWindow && gate.clientConnected && functioningPhysical == 0"),
    ("H2 an unknown display list is an empty desktop",
     "        if !displaysKnown {\n",
     "        if false {\n"),
    ("H3 the first same-frame Accessibility window is taken",
     "        matches.count == 1 ? matches[0] : nil\n",
     "        matches.first\n"),
    ("H4 a different window proves the placement",
     "        askedWindow == windowID && askedOwner == owner && askedWindow != 0\n",
     "        askedOwner == owner && askedWindow != 0\n"),
    ("H5 a display with no placement is kept",
     "        return ownsGeneration\n",
     "        return hasPlacement\n"),
    ("H6 an unknown list releases the stage",
     "        guard known else { return .keep }\n",
     "        if !known { /* fall through */ }\n"),
    ("H7 a create the process left armed is forgotten",
     "            if armed { creationFailed() }\n",
     "            if false { creationFailed() }\n"),
    ("H8 restore comes before revoke",
     '    static let stopOrder = ["revoke", "restore"]\n',
     '    static let stopOrder = ["restore", "revoke"]\n'),
    ("H9 display sleep keeps a stage we own",
     "            if asleep { return .releaseForSleep }\n",
     "            if false { return .releaseForSleep }\n"),
    ("H10 the last physical screen disappearing stays in place",
     "        if case .make = make { return .stageForHeadless }\n",
     "        if case .no = make { return .stageForHeadless }\n"),
    ("H11 recovery gives up on a withdrawal that is still going home",
     "        return pending ? .wait : .proceed\n",
     "        return pending ? .stop : .proceed\n"),
    ("H12 recovery keeps the window a withdrawal moved",
     "        return lookedUpSince && !sampleCrossedWithdrawal(sampled: sampled, live: live) ? .keep : .reacquire\n",
     "        return .keep\n"),
    ("H13 a canceled prepare keeps the release a withdrawal took",
     "    static func prepareMayDestroy(prepareToken: UUID, stageToken: UUID) -> Bool { prepareToken == stageToken }\n",
     "    static func prepareMayDestroy(prepareToken: UUID, stageToken: UUID) -> Bool { true }\n"),
    ("H14 Stop cannot supersede a waiting withdrawal",
     "        stopToken == stageToken && sameObject\n",
     "        sameObject\n"),
    ("H16 a withdrawal during the last drain is not an overlap",
     "        pendingAtProof || claimsNow != claimsAtProof\n",
     "        pendingAtProof\n"),
    ("H17 a withdrawal already going home at the proof is not an overlap",
     "        pendingAtProof || claimsNow != claimsAtProof\n",
     "        claimsNow != claimsAtProof\n"),
    ("H15 recovery adopts a window that moved without the share's frame",
     "        guard let live, live.width >= 1, live.height >= 1, live == shareFrame else { return .refuse }\n",
     "        guard let live, live.width >= 1, live.height >= 1 else { return .refuse }\n"),
    ("H18 recovery keeps the window in hand with no lookup since the withdrawal",
     "        return lookedUpSince && !sampleCrossedWithdrawal(sampled: sampled, live: live) ? .keep : .reacquire\n",
     "        return !sampleCrossedWithdrawal(sampled: sampled, live: live) ? .keep : .reacquire\n"),
    ("H19 a withdrawal someone is inside is claimed again",
     "        case .parked: return sameGeneration ? .adopt : .take\n        case .running: return .leave\n",
     "        case .parked: return sameGeneration ? .adopt : .take\n        case .running: return .take\n"),
    ("H20 a parked withdrawal is left where it is",
     "        case .parked: return sameGeneration ? .adopt : .take\n",
     "        case .parked: return .leave\n"),
    ("H21 a parked withdrawal is taken over with a new token",
     "        case .parked: return sameGeneration ? .adopt : .take\n",
     "        case .parked: return .take\n"),
    ("H22 a withdrawal outlives the token it took",
     "        sameDisplay && sameDisplayGeneration && tokenCurrent\n",
     "        sameDisplay && sameDisplayGeneration\n"),
    ("H23 a placement captures past a parked withdrawal",
     "        case .parked: return .restore\n",
     "        case .parked: return .proceed\n"),
    ("H24 a prepare canceled by opt-out refuses the pick",
     "        current && !siblingSwitch && (!permitsDisplay || withdrawalClaimed)\n",
     "        false\n"),
    ("H25 a prepare canceled by Stop goes on in place",
     "        current && !siblingSwitch && (!permitsDisplay || withdrawalClaimed)\n",
     "        !siblingSwitch && (!permitsDisplay || withdrawalClaimed)\n"),
    ("H26 a start goes live on a stage that is being withdrawn",
     "    static func startRepeatsInPlace(hold: WithdrawalHold) -> Bool { hold != .none }\n",
     "    static func startRepeatsInPlace(hold: WithdrawalHold) -> Bool { false }\n"),
    ("H27 a restore gives up a withdrawal parked during its restart",
     "        case .parked: return held && consent ? .again : .leave\n",
     "        case .parked: return .leave\n"),
    ("H28 a restore stops the share for a withdrawal parked during its restart",
     "        case .parked: return held && consent ? .again : .leave\n",
     "        case .parked: return installedIsCurrent ? .stop : .leave\n"),
    ("H29 a restore whose epoch was taken gives the share up",
     "            return held && consent && resumeOwed ? .again : .leave\n",
     "            return .leave\n"),
    ("H30 a restore restarts capture without consent",
     "            return held && consent && resumeOwed ? .again : .leave\n",
     "            return held && resumeOwed ? .again : .leave\n"),
    ("H31 the foreground ends a reserved grant whose withdrawal is owed",
     "        return generationHeld && resumeOwed ? .finishWithdrawal : .ended\n",
     "        return .ended\n"),
    ("H32 the foreground resumes a grant that owes no withdrawal",
     "        return generationHeld && resumeOwed ? .finishWithdrawal : .ended\n",
     "        return generationHeld ? .finishWithdrawal : .ended\n"),
    ("H33 capture recovery starts while someone is inside its withdrawal",
     "        restoreGeneration == shareGeneration || hold == .running\n",
     "        restoreGeneration == shareGeneration\n"),
    ("drop the settlement",
     "        var steps: [ScopedLiveStep] = [.settle]\n",
     "        var steps: [ScopedLiveStep] = []\n"),
    ("negate activation",
     "        guard activated, !mirror else { return [] }",
     "        guard !activated, !mirror else { return [] }"),
    ("publish the catalog before settlement",
     "        var steps: [ScopedLiveStep] = [.settle]\n        if catalog { steps.append(.publishCatalog) }\n        return steps",
     "        var steps: [ScopedLiveStep] = []\n        if catalog { steps.append(.publishCatalog) }\n        steps.append(.settle)\n        return steps"),
    ("settle twice",
     "        var steps: [ScopedLiveStep] = [.settle]\n",
     "        var steps: [ScopedLiveStep] = [.settle, .settle]\n"),
    ("settle on the Mirror start path",
     "        guard activated, !mirror else { return [] }",
     "        guard activated else { return [] }"),
    ("skip settlement when bounds already match",
     "        let skipSettlementWhenBoundsMatch = false\n",
     "        let skipSettlementWhenBoundsMatch = true\n"),
    ("the headless placement gate trusts the raw preflight",
     "            screenRecording: captureAllowed(),\n",
     "            screenRecording: CGPreflightScreenCaptureAccess(),\n",
     "Sources/SillHost/StreamCoordinator.swift"),
    ("the headless placement's prepare trusts the raw preflight",
     "                                                screenRecordingAllowed: captureAllowed())",
     "                                                screenRecordingAllowed: CGPreflightScreenCaptureAccess())",
     "Sources/SillHost/StreamCoordinator.swift"),
    ("the stage guards on the raw preflight again",
     "        guard screenRecordingAllowed else { throw Failure.screenRecordingOff }",
     "        guard CGPreflightScreenCaptureAccess() else { throw Failure.screenRecordingOff }",
     "Sources/SillHost/VirtualStage.swift"),
]

def write_tree(sources):
    tree = os.path.join(OUT, "source-root")
    shutil.rmtree(tree, ignore_errors=True)
    for rel, text in sources.items():
        path = os.path.join(tree, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        open(path, "w").write(text)
    return tree

def compile_check(policy_text, exe):
    open(os.path.join(OUT, "HeadlessWindowPolicy.swift"), "w").write(policy_text)
    open(os.path.join(OUT, "DisplayTopology.swift"), "w").write(topology)
    open(os.path.join(OUT, "DesktopDisplays.swift"), "w").write(displays)
    open(os.path.join(OUT, "main.swift"), "w").write(main)
    if os.path.exists(exe):
        os.remove(exe)
    return subprocess.run(
        ["swiftc", "-O", os.path.join(OUT, "HeadlessWindowPolicy.swift"),
         os.path.join(OUT, "DisplayTopology.swift"),
         os.path.join(OUT, "DesktopDisplays.swift"),
         os.path.join(OUT, "main.swift"), "-o", exe],
        capture_output=True, text=True)


baseline_tree = write_tree(raw_sources)
baseline_exe = os.path.join(OUT, "baseline")
built = compile_check(orig, baseline_exe)
if built.returncode != 0:
    detail = built.stderr.strip().splitlines()
    print("baseline: failed to compile" + (f": {detail[0]}" if detail else ""))
    sys.exit(1)
baseline = subprocess.run([baseline_exe], cwd=baseline_tree, capture_output=True, text=True, timeout=600)
if baseline.returncode != 0:
    print("baseline: failed")
    sys.stdout.write(baseline.stdout)
    sys.stdout.write(baseline.stderr)
    sys.exit(1)
print("baseline: passed")

run = caught = not_run = 0
for mutant in MUTANTS:
    name, old, new = mutant[:3]
    target = mutant[3] if len(mutant) > 3 else "Sources/SillHost/HeadlessWindowPolicy.swift"
    source = raw_sources[target]
    if source.count(old) != 1:
        not_run += 1
        print(f"{name}: not run (pattern found {source.count(old)} times)")
        continue
    changed = dict(raw_sources)
    changed[target] = source.replace(old, new, 1)
    policy_text = changed["Sources/SillHost/HeadlessWindowPolicy.swift"].replace("import StreamProtocol\n", "", 1)
    tree = write_tree(changed)
    exe = os.path.join(OUT, "mutant")
    compiled = compile_check(policy_text, exe)
    if compiled.returncode != 0:
        not_run += 1
        detail = compiled.stderr.strip().splitlines()
        print(f"{name}: not run (did not compile{': ' + detail[0] if detail else ''})")
        continue
    result = subprocess.run([exe], cwd=tree, capture_output=True, text=True, timeout=600)
    run += 1
    failed = [line for line in result.stdout.splitlines() if line.startswith("FAIL")]
    if result.returncode != 0:
        caught += 1
        print(f"{name}: caught ({failed[0][:110] if failed else f'exit {result.returncode}'})")
    else:
        print(f"{name}: NOT CAUGHT")

print(f"run {run}, caught {caught}, not-run {not_run}")
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if not_run == 0 and caught == len(MUTANTS) else 1)
