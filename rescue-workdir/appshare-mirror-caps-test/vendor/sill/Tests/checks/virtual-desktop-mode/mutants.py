#!/usr/bin/env python3
import os, subprocess, sys
here = os.path.dirname(os.path.abspath(__file__))
root = os.path.abspath(os.path.join(here, "..", "..", ".."))
src = open(os.path.join(root, "Sources", "SillHost", "VirtualDesktopMode.swift")).read()
out = os.path.join(root, ".build", "checks", "virtual-desktop-mode")
mutants = [
    ("default enables the mode", "enabled: Bool = false", "enabled: Bool = true"),
    ("control is on by default", "control: Bool = false", "control: Bool = true"),
    ("the wait defaults to 30 s", "control: Bool = false, retention: Retention = .five", "control: Bool = false, retention: Retention = .thirty"),
    ("an unapproved live app is scoped", "return .deny(.unapprovedApp)", "return .scoped"),
    ("a physical display is dedicated", "if physical.contains(id) { return .physical(id) }", "if false { return .physical(id) }"),
    ("the main display is dedicated", "if id == main { return .main(id) }", "if false { return .main(id) }"),
    ("a missing id is dedicated", "guard id != 0 else { return .missing }", "guard true else { return .missing }"),
    ("a stranger window is allowed", "if !Self.approves(window.bundleID, approved: approved) { return false }", "if false { return false }"),
    ("flush placement uses the wrong edge", "return destFree * fraction", "return destFree * (1 - fraction)"),
    ("a changed object still publishes", "observation.objectID == binding.objectID", "observation.objectID != 0"),
    ("a mirrored display still publishes", "&& !observation.mirrored && !observation.headlessMain", "&& true && !observation.headlessMain"),
    ("view includes control", "guard session?.owner == request.owner, session?.control == true, windowOnBoundDisplay else { return false }", "guard session?.owner == request.owner, windowOnBoundDisplay else { return false }"),
    ("stop releases the display immediately", "let keep = reason == .stopped && live.retention.seconds > 0", "let keep = false"),
    ("lock keeps the display", "let keep = reason == .stopped && live.retention.seconds > 0", "let keep = reason != .quit && live.retention.seconds > 0"),
    ("the hold never ends", "guard let hold, now >= hold.until else {", "guard let hold, now > hold.until + 100 else {"),
    ("the wake stays up", "resources.wakes = max(0, resources.wakes - 1)", "resources.wakes = resources.wakes"),
    ("a retired owner can begin", "if retired.contains(request.owner) || hold != nil { return .deny(.staleOwner) }", "if false { return .deny(.staleOwner) }"),
    ("cadence is capped", "package static func frameRate(_ fps: Int) -> Int { fps }", "package static func frameRate(_ fps: Int) -> Int { min(fps, 30) }"),
    ("a frame keeps the topology of the start", "let topology = topologyHash(active.subtracting([reading.owned]))", "let topology = topologyHash([])"),
    ("a mirrored display still frames", "guard active.contains(reading.owned), !reading.mirrored, reading.main != reading.owned,", "guard active.contains(reading.owned), reading.main != reading.owned,"),
    ("a disarmed binding publishes", "guard let arm, arm.armed, window != 0 else { return false }", "guard let arm, window != 0 else { return false }"),
    ("a replaced revision resumes the binding", "guard let arm, !arm.armed, revision != 0, liveRevision == revision, window != 0 else { return false }", "guard let arm, !arm.armed, revision != 0, window != 0 else { return false }"),
    ("an overtaken start installs", "package func owns(_ ticket: UInt64) -> Bool { ticket != 0 && ticket == latest }", "package func owns(_ ticket: UInt64) -> Bool { ticket != 0 }"),
    ("input takes the new capture", "&& liveEpoch == epoch && liveWindow == admitted.window", "&& liveWindow == admitted.window"),
    ("input lands while disarmed", "guard let admitted, let epoch = admitted.epoch, armed, sender != 0, admitted.window != 0,", "guard let admitted, let epoch = admitted.epoch, sender != 0, admitted.window != 0,"),
    ("another connection inherits the pick", "return replaced.owner == owner && replaced.connection == connection", "return replaced.owner == owner"),
    ("an unread rollback counts as landed", "return (previous, false)", "return (asked, true)"),
    ("a second placement replaces the home", "package static func firstHome(recorded: CGRect?, current: CGRect) -> CGRect { recorded ?? current }", "package static func firstHome(recorded: CGRect?, current: CGRect) -> CGRect { current }"),
    ("another copy of the bundle is the row", "rowPID > 0 && rowPID == returnedPID && rowIdentityMatches", "rowPID > 0 && rowIdentityMatches"),
    ("a frame with no attachment is proven", "guard let attached else { return .unavailable }", "guard let attached else { return .proven }"),
    ("a stale attachment is proven", "guard rectangleKnown(expected), cropMatches(screen, expected) else { return .mismatched }", "guard rectangleKnown(expected) else { return .mismatched }"),
    ("an attachment in pixels is only misplaced", "guard abs(content.width / scale - screen.width) <= 1,\n              abs(content.height / scale - screen.height) <= 1 else { return .incompatible }", "guard true else { return .incompatible }"),
    ("content taller than its on-screen rectangle is compared", "abs(content.height / scale - screen.height) <= 1 else { return .incompatible }", "true else { return .incompatible }"),
    ("an unbounded attachment is compared", "guard rectangleKnown(screen), rectangleKnown(content), scale.isFinite, scale > 0 else { return .incompatible }", "guard scale.isFinite, scale > 0 else { return .incompatible }"),
    ("an unproven binding is handed out", "package var live: Sample? { proof != 0 ? bound : nil }", "package var live: Sample? { bound }"),
    ("publishing proves", "proof = proven.map { VirtualDesktopMode.sampleAdmitted($0, bound: binding) } == true ? next() : 0", "proof = next()"),
    ("a refused frame keeps the binding and its proof", "                self.bound = nil\n                proven = nil\n                proof = 0\n                return .refused", "                return .refused"),
    ("an old capture's frame proves", "guard let producer, sample.epoch == producer else { return .stale }", "guard producer != nil else { return .stale }"),
    ("another stream's frame closes the binding", "            guard bound.stream == sample.stream else { return .stale }\n", ""),
    ("an old capture's failed frame closes its successor", "guard let producer, epoch == producer else { return false }", "guard producer != nil else { return false }"),
    ("another stream's failed frame closes the binding", "            if let bound, bound.stream != stream { return false }\n", ""),
    ("another stream's failed frame drops the waiting frame", "            if let proven, proven.stream != stream { return false }\n", ""),
    ("a binding for another capture is published", "guard let binding, let producer, binding.epoch == producer else {", "guard let binding else {"),
    ("no proof passes for no proof", "package static func proofHolds(_ stamp: UInt64, live: UInt64) -> Bool { stamp != 0 && stamp == live }", "package static func proofHolds(_ stamp: UInt64, live: UInt64) -> Bool { stamp == live }"),
    ("an earlier proof passes for the next", "package static func proofHolds(_ stamp: UInt64, live: UInt64) -> Bool { stamp != 0 && stamp == live }", "package static func proofHolds(_ stamp: UInt64, live: UInt64) -> Bool { stamp != 0 }"),
    ("input lands with no proof", "admitted.window != 0,\n              proofHolds(admitted.proof, live: liveProof) else { return false }", "admitted.window != 0 else { return false }"),
    ("an unproven binding waits without end", "guard let since, since.isFinite, now.isFinite, now >= since, now - since < proofWait else { return .overdue }", "guard since != nil else { return .overdue }"),
    ("stamped input reaches the ordinary share", "stamped || virtualPending ? .verifiedSurface : .ordinary", "virtualPending ? .verifiedSurface : .ordinary"),
    ("parameter sets with no sample are sent", "!verifiedSurface || sampleAdmitted == true", "!verifiedSurface || sampleAdmitted != false"),
    ("a delayed start takes its successor's stream", "            guard owns(ticket) else { return (false, nil) }\n", ""),
    ("a teardown revokes nothing", "package mutating func revoke() { _ = reserve() }", "package mutating func revoke() {}"),
    ("an expired inherited ticket lets the successor publish", "package static func pickHolds(own: Bool?, owed: Bool?) -> Bool { own != false && owed != false }", "package static func pickHolds(own: Bool?, owed: Bool?) -> Bool { own != false }"),
    ("a reused PID is placed", "        return !launchCarried || launchMatches", "        return true"),
    ("another process is placed", "        if expectedPID != 0, expectedPID != windowPID { return false }\n", ""),
    ("a filter at another scale is accepted", "        return abs(filterScale - Double(surfaceScale)) < 0.01", "        return true"),
    ("a window listed somewhere else is the source", "cropMatches(frame, expected), filterScale.isFinite, surfaceScale > 0 else { return false }", "filterScale.isFinite, surfaceScale > 0 else { return false }"),
    ("a refused final placement still commits", "let finalPlacement = contentsAllowed && geometryMatches", "let finalPlacement = true"),
    ("an expired original ticket resumes the old binding", "if ownsRevision && (!ticketHolds || !finalPlacement)", "if ownsRevision && !finalPlacement"),
    ("a stop during replacement keeps the predecessor callbacks", "            if previous != nil {\n                frame = nil\n                attached = nil\n            }\n", ""),
    ("drop the legacy callback",
     "                return .scoped(selection: false, witness: input.hasWitness)",
     "                return .drop"),
    ("negate permitted", "if permitted { return .scoped(selection: true, witness: true) }",
     "if !permitted { return .scoped(selection: true, witness: true) }"),
    ("drop viewport", "input.windowPicker || input.viewport", "input.windowPicker"),
    ("require windows mode on the modes path",
     "if input.hasWitness, input.hasSelection, input.lockMatches {",
     "if input.hasWitness, input.hasSelection, input.lockMatches, input.windowsMode {"),
    ("restrict the legacy else to viewport",
     "            } else {\n                return .scoped(selection: false, witness: input.hasWitness)\n            }",
     "            } else if input.viewport {\n                return .scoped(selection: false, witness: input.hasWitness)\n            }\n            return .drop"),
    ("replace the legacy foreground witness with nil",
     "return .scoped(selection: false, witness: input.hasWitness)",
     "return .scoped(selection: false, witness: false)"),
    ("a stale publication is reported", "return verifiedSurface && live == grant", "return verifiedSurface"),
    ("an unverified publication is reported", "return verifiedSurface && live == grant", "return live == grant"),
]
def compile_check(mode_swift, exe):
    return subprocess.run(
        ["swiftc", "-O", "-package-name", "sill", mode_swift,
         os.path.join(root, "Sources", "SillHost", "StreamRate.swift"),
         os.path.join(root, "Sources", "SillHost", "DisplayTopology.swift"),
         os.path.join(root, "Sources", "StreamProtocol", "DesktopDisplays.swift"),
         os.path.join(here, "main.swift"), "-o", exe],
        capture_output=True, text=True)


def run_check(exe, args=(), env=None):
    # Drop an inherited override. Substitution is an argument on the coordinator-mutant
    # invocation only; the baseline and the mode mutants read the tracked source.
    if env is None:
        env = os.environ.copy()
        env.pop("CHECK_COORDINATOR_SOURCE", None)
    return subprocess.run([exe, *args], capture_output=True, text=True, timeout=60, env=env)


baseline_dir = os.path.join(out, "baseline")
os.makedirs(baseline_dir, exist_ok=True)
baseline_exe = os.path.join(baseline_dir, "check")
built = compile_check(os.path.join(root, "Sources", "SillHost", "VirtualDesktopMode.swift"), baseline_exe)
if built.returncode != 0:
    print("baseline: failed to compile")
    print(built.stderr)
    sys.exit(1)
baseline = run_check(baseline_exe)
if baseline.returncode != 0:
    print("baseline: failed")
    sys.stdout.write(baseline.stdout)
    sys.stdout.write(baseline.stderr)
    sys.exit(1)
print("baseline: passed")

run = caught = not_run = 0
for i, (name, old, new) in enumerate(mutants, 1):
    if src.count(old) != 1:
        not_run += 1
        print(f"M{i:02} NOT RUN  {name}: found {src.count(old)} times")
        continue
    directory = os.path.join(out, f"m{i:02}")
    os.makedirs(directory, exist_ok=True)
    mode_path = os.path.join(directory, "VirtualDesktopMode.swift")
    open(mode_path, "w").write(src.replace(old, new, 1))
    exe = os.path.join(directory, "check")
    built = compile_check(mode_path, exe)
    if built.returncode != 0:
        not_run += 1
        print(f"M{i:02} NOT RUN  {name}: did not compile")
        continue
    ran = run_check(exe)
    run += 1
    if ran.returncode != 0:
        caught += 1
        print(f"M{i:02} CAUGHT   {name}")
    else:
        print(f"M{i:02} MISSED   {name}")
# Coordinator publication order. The check reads the tracked StreamCoordinator.swift.
# These mutants are written to a copy. Only this invocation is allowed to read that copy.
coord_path = os.path.join(root, "Sources", "SillHost", "StreamCoordinator.swift")
coord_src = open(coord_path).read()
coord_mutants = [
    ("a catalog sender publishes the staged window",
     "virtualDesktopCatalogDelivery(to: connection, window: virtualDesktopCommittedCatalog)",
     "virtualDesktopCatalogDelivery(to: connection, window: stagedVirtualDesktopCatalog())"),
    ("a retarget throw is granted when the grant changed",
     "        } catch {\n            return false\n        }",
     "        } catch {\n            return virtualDesktopGrant != previous\n        }"),
    ("the original ticket is checked before the live crop is read",
     "            let placedCrop = readVirtualDesktopCrop()\n            let framesAllowed = virtualDesktopHost.framesAllowed()\n            let grantMatches = virtualDesktopGrant == previous\n            let epochReady = epoch != nil\n            let geometryMatches = synthetic || placedCrop != nil\n            let attemptCurrent = virtualDesktopStill(fence, connection: connection)\n            let ticketHolds = VirtualDesktopMode.pickHolds(",
     "            let ticketHolds = VirtualDesktopMode.pickHolds(\n            let placedCrop = readVirtualDesktopCrop()\n            let framesAllowed = virtualDesktopHost.framesAllowed()\n            let grantMatches = virtualDesktopGrant == previous\n            let epochReady = epoch != nil\n            let geometryMatches = synthetic || placedCrop != nil\n            let attemptCurrent = virtualDesktopStill(fence, connection: connection)\n            let ignoredTicket = VirtualDesktopMode.pickHolds("),
    ("the candidate catalog is committed before the binding opens",
     "        guard openVerifiedCapture(epoch: epoch, crop: crop, arm: arm, publicationDeadline: {",
     "        virtualDesktopCommittedCatalog = staged\n        guard openVerifiedCapture(epoch: epoch, crop: crop, arm: arm, publicationDeadline: {"),
    ("placement publishes the candidate into the committed catalog",
     "        virtualDesktopPresented = (title: title, app: app, bundle: window.bundleID)\n",
     "        virtualDesktopPresented = (title: title, app: app, bundle: window.bundleID)\n        virtualDesktopCommittedCatalog = stagedVirtualDesktopCatalog()\n"),
    ("a start sends the catalog before its binding exists",
     "        if ticket != nil { virtualDesktopPickReady.insert(fence.revision) }\n        do {",
     "        if ticket != nil { virtualDesktopPickReady.insert(fence.revision) }\n        sendVirtualDesktopCatalog(to: connection, generation: started.grant)\n        do {"),
    ("the binding opens on a ticket checked before the last topology read",
     """        let window = virtualDesktopWindow.id
        guard virtualDesktopEpoch == epoch, window != 0,
              VirtualDesktopMode.bindingPublishable(arm, epoch: epoch, window: window),
              virtualDesktopHost.framesAllowed(),
              let displayID = virtualDesktopHost.session?.displayID, displayID != 0,
              let foreground = virtualDesktopForeground else { return false }
        let streamID = capture.currentStream.map { UInt64(UInt(bitPattern: ObjectIdentifier($0))) } ?? 0
        let topology = virtualDesktopHost.session?.binding.topology ?? 0
        let deadline = publicationDeadline()
        guard pickerNow < deadline,
              server.setVerifiedCapture(epoch: epoch, window: window, display: displayID, topology: topology,
                                        crop: crop, displayActive: true, stream: streamID,
                                        foreground: foreground, publishBefore: deadline) else { return false }""",
     """        let deadline = publicationDeadline()
        guard pickerNow < deadline else { return false }
        let window = virtualDesktopWindow.id
        guard virtualDesktopEpoch == epoch, window != 0,
              VirtualDesktopMode.bindingPublishable(arm, epoch: epoch, window: window),
              virtualDesktopHost.framesAllowed(),
              let displayID = virtualDesktopHost.session?.displayID, displayID != 0,
              let foreground = virtualDesktopForeground else { return false }
        let streamID = capture.currentStream.map { UInt64(UInt(bitPattern: ObjectIdentifier($0))) } ?? 0
        let topology = virtualDesktopHost.session?.binding.topology ?? 0
        guard server.setVerifiedCapture(epoch: epoch, window: window, display: displayID, topology: topology,
                                        crop: crop, displayActive: true, stream: streamID,
                                        foreground: foreground) else { return false }"""),
    ("the host's session names the Virtual Desktop viewer",
     "return routes[live.recipient]?.pairedName",
     "return virtualDesktopHost.session.flatMap { session in routes.first(where: { $0.value.fingerprint.map(Base64URL.encode) == session.recipient })?.value.pairedName }"),
    ("the host's control is announced as the Virtual Desktop's",
     "package var virtualDesktopControlActive: Bool { virtualDesktopLiveGrant?.control == true }",
     "package var virtualDesktopControlActive: Bool { virtualDesktopHost.control }"),
    ("an unmatched publication is reported",
     "VirtualDesktopMode.grantReported(live: live.generation, verifiedSurface: live.verifiedSurface,\n                                               grant: virtualDesktopGrant)",
     "VirtualDesktopMode.grantReported(live: live.generation, verifiedSurface: live.verifiedSurface,\n                                               grant: live.generation)"),
]
for index, (name, old, new) in enumerate(coord_mutants, len(mutants) + 1):
    if coord_src.count(old) != 1:
        not_run += 1
        print(f"M{index:02} NOT RUN  {name}: found {coord_src.count(old)} times")
        continue
    directory = os.path.join(out, f"m{index:02}")
    os.makedirs(directory, exist_ok=True)
    copy_path = os.path.join(directory, "StreamCoordinator.swift")
    open(copy_path, "w").write(coord_src.replace(old, new, 1))
    ran = run_check(baseline_exe, ["--coordinator-mutant", copy_path])
    run += 1
    if ran.returncode != 0:
        caught += 1
        print(f"M{index:02} CAUGHT   {name}")
    else:
        print(f"M{index:02} MISSED   {name}")
total = len(mutants) + len(coord_mutants)
print(f"run {run}, caught {caught}, not-run {not_run}")
print(f"{caught} of {total} mutants caught")
sys.exit(0 if not_run == 0 and caught == total else 1)
