import CoreGraphics
import Foundation

var passed = 0, failed = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    if ok { passed += 1 } else { failed += 1; print("FAIL \(what())") }
}

let stageVendor = DesktopDisplays.sillVendor
let stageProduct = DesktopDisplays.stageProduct
let desktopProduct = DesktopDisplays.desktopProduct
let unkn: UInt32 = 0x756e6b6e
let virt: UInt32 = 0x76697274

func role(_ vendor: UInt32, _ product: UInt32, madeByStage: Bool = false) -> DesktopDisplays.Role {
    DesktopDisplays.role(vendor: vendor, product: product, madeByStage: madeByStage)
}

func listed(_ id: UInt32, _ vendor: UInt32, _ product: UInt32, online: Bool = true, active: Bool = true,
            madeByStage: Bool = false) -> HeadlessWindowPolicy.Listed {
    .init(id: id, role: role(vendor, product, madeByStage: madeByStage), online: online, active: active)
}

// MARK: Provenance. Vendor alone is not a role.

check(HeadlessWindowPolicy.kind(role(stageVendor, stageProduct), online: true) == .stage,
      "the stage's vendor and product is the stage")
check(HeadlessWindowPolicy.kind(role(stageVendor, desktopProduct), online: true) == .sills,
      "product 0x0002 is a foreign desktop, not our stage and not a screen")
check(HeadlessWindowPolicy.kind(role(stageVendor, 0x00AB), online: true) == .real,
      "Sill's vendor with any other product is a screen (#200 defect 3)")
check(HeadlessWindowPolicy.kind(role(0, 0, madeByStage: true), online: true) == .stage,
      "an ID this run's stage made that now reads no monitor stays the stage")
check(HeadlessWindowPolicy.kind(role(0x0610, 0x9D07, madeByStage: true), online: true) == .real,
      "an ID the stage once made that now reads a monitor is that monitor")
check(HeadlessWindowPolicy.kind(role(unkn, virt), online: true) == .standIn, "macOS's stand-in")
check(HeadlessWindowPolicy.kind(role(0x10AC, 0x4147), online: false) == .gone,
      "an offline display is gone, whatever it was")
check(HeadlessWindowPolicy.kind(role(stageVendor, stageProduct), online: false) == .gone,
      "a stage that has gone is not a screen")
check(!HeadlessWindowPolicy.countsAsPhysical(.standIn) && !HeadlessWindowPolicy.countsAsPhysical(.sills)
        && !HeadlessWindowPolicy.countsAsPhysical(.stage) && !HeadlessWindowPolicy.countsAsPhysical(.gone)
        && HeadlessWindowPolicy.countsAsPhysical(.real),
      "only a real screen counts as a physical display")

let asleepMonitor = listed(2, 0x10AC, 0x4147, active: false)
let standIn = listed(1, unkn, virt)
let darkStandIn = listed(1, unkn, virt, active: false)
let ourStage = listed(9, stageVendor, stageProduct)
let foreign = listed(8, stageVendor, desktopProduct)
let gone = listed(3, 0x10AC, 0x4147, online: false, active: false)

let onlyStandIn = HeadlessWindowPolicy.census([standIn])
check(onlyStandIn.functioningPhysical == 0 && onlyStandIn.onlineStandIn == 1 && onlyStandIn.activeStandIn == 1,
      "a stand-in is not a functioning physical display")
let asleep = HeadlessWindowPolicy.census([asleepMonitor])
check(asleep.functioningPhysical == 1 && asleep.activePhysical == 0,
      "an asleep monitor still counts")
let mixed = HeadlessWindowPolicy.census([asleepMonitor, standIn, ourStage, foreign, gone])
check(mixed.functioningPhysical == 1 && mixed.ownStage == 1 && mixed.foreignDesktop == 1 && mixed.gone == 1
        && mixed.onlineStandIn == 1,
      "stage, foreign desktop and gone are counted apart from the screen")
check(HeadlessWindowPolicy.screensAsleep(HeadlessWindowPolicy.census([darkStandIn])),
      "a dark stand-in and no physical screen is display sleep")
check(!HeadlessWindowPolicy.screensAsleep(HeadlessWindowPolicy.census([standIn])),
      "a stand-in that is drawing is not display sleep")
check(HeadlessWindowPolicy.screensAsleep(HeadlessWindowPolicy.census([darkStandIn, ourStage])),
      "our stage does not count as the screens having woken")
check(!HeadlessWindowPolicy.screensAsleep(asleep),
      "an asleep monitor is a physical display, not the headless sleep case")
check(!HeadlessWindowPolicy.screensAsleep(HeadlessWindowPolicy.census([asleepMonitor, darkStandIn])),
      "a sleeping panel beside a dark stand-in is not display sleep")
check(HeadlessWindowPolicy.screensAsleep(HeadlessWindowPolicy.census([asleepMonitor, darkStandIn]))
        == DisplayTopology.screensAsleep(DisplayTopology.census([
            sight(2, 0x10AC, 0x4147, active: false), sight(1, unkn, virt, active: false)
        ], revision: 0)),
      "the two census helpers agree about a sleeping panel and a dark stand-in")

// MARK: The gate. No desktop publication.

func openGate() -> HeadlessWindowPolicy.Gate {
    .init(exactWindow: true, clientConnected: true, onConsole: true, unlocked: true, screenRecording: true,
          appKitLoop: true, apiAvailable: true, synthetic: false, permitsDisplay: true, stageDisabled: false)
}

check(HeadlessWindowPolicy.needsStage(openGate(), functioningPhysical: 0), "a logged-in Mac with no screen stages the window")
check(!HeadlessWindowPolicy.needsStage(openGate(), functioningPhysical: 1), "a working screen keeps the window where it is")
var closed = openGate(); closed.onConsole = false
check(!HeadlessWindowPolicy.needsStage(closed, functioningPhysical: 0), "off console makes no display")
var locked = openGate(); locked.unlocked = false
check(!HeadlessWindowPolicy.needsStage(locked, functioningPhysical: 0), "a locked Mac makes no display")
var blind = openGate(); blind.screenRecording = false
check(!HeadlessWindowPolicy.needsStage(blind, functioningPhysical: 0), "no display without Screen Recording")
var desktop = openGate(); desktop.exactWindow = false
check(!HeadlessWindowPolicy.needsStage(desktop, functioningPhysical: 0), "a desktop source is not staged")
var synth = openGate(); synth.synthetic = true
check(!HeadlessWindowPolicy.needsStage(synth, functioningPhysical: 0), "a synthetic host makes no display")
var held = openGate(); held.stageDisabled = true
check(!HeadlessWindowPolicy.needsStage(held, functioningPhysical: 0), "a stage that already failed is not tried again")
var alone = openGate(); alone.clientConnected = false
check(!HeadlessWindowPolicy.needsStage(alone, functioningPhysical: 0), "no device, no display")

check(HeadlessWindowPolicy.publication(openGate(), functioningPhysical: 1, make: .make) == .inPlace,
      "a physical screen uses the existing in-place window")
check(HeadlessWindowPolicy.publication(openGate(), functioningPhysical: 0, make: .make) == .stage,
      "no physical screen stages the approved window")
check(HeadlessWindowPolicy.publication(closed, functioningPhysical: 0, make: .make) == .refuse(.offConsole),
      "off console is a refusal, not a stand-in capture")
check(HeadlessWindowPolicy.publication(locked, functioningPhysical: 0, make: .make) == .refuse(.locked),
      "locked is a refusal")
check(HeadlessWindowPolicy.publication(blind, functioningPhysical: 0, make: .make) == .refuse(.noScreenRecording),
      "missing Screen Recording is a refusal")
check(HeadlessWindowPolicy.publication(openGate(), functioningPhysical: 0, make: .asleep) == .refuse(.asleep),
      "display sleep makes nothing")
check(HeadlessWindowPolicy.publication(openGate(), functioningPhysical: 0, make: .wait(until: 3)) == .refuse(.notSettled),
      "an unsettled list makes nothing yet")
check(HeadlessWindowPolicy.publication(desktop, functioningPhysical: 0, make: .make) == .inPlace,
      "the desktop source is not given a display of its own")
check(!HeadlessWindowPolicy.publishesFullDesktop, "this rule never publishes the full desktop")
for publication in [HeadlessWindowPolicy.Publication.inPlace, .stage, .refuse(.offConsole)] {
    check(HeadlessWindowPolicy.surface(publication) == .exactWindow, "publication \(publication) stays the exact window")
}
check(HeadlessWindowPolicy.refusalNote(.offConsole).contains("console"), "off-console note")
check(HeadlessWindowPolicy.refusalNote(.asleep).contains("asleep"), "asleep note")

// MARK: Integrated sizing.

let stageWindow = CGSize(width: 1180, height: 820)
let stageEnvelope = CGSize(width: 2360, height: 2360)
check(HeadlessWindowPolicy.usesStageSize(window: stageWindow, envelope: stageEnvelope,
                                         stageWindow: stageWindow, stageEnvelope: stageEnvelope),
      "the stage's own size is accepted")
check(HeadlessWindowPolicy.usesStageSize(window: stageWindow, envelope: CGSize(width: 2400, height: 2400),
                                         stageWindow: stageWindow, stageEnvelope: stageEnvelope),
      "an envelope grown to the window's own size is still the stage's")
check(!HeadlessWindowPolicy.usesStageSize(window: CGSize(width: 1920, height: 1080), envelope: stageEnvelope,
                                          stageWindow: stageWindow, stageEnvelope: stageEnvelope),
      "a 1920×1080 desktop fallback is not the window's size")
check(!HeadlessWindowPolicy.usesStageSize(window: stageWindow, envelope: CGSize(width: 800, height: 800),
                                          stageWindow: stageWindow, stageEnvelope: stageEnvelope),
      "an envelope smaller than the stage's is refused")
check(!HeadlessWindowPolicy.usesStageSize(window: CGSize(width: CGFloat.nan, height: 10), envelope: stageEnvelope,
                                          stageWindow: stageWindow, stageEnvelope: stageEnvelope),
      "a non-finite size is refused")

// MARK: Fail closed.

for cause in [HeadlessWindowPolicy.Cause.stop, .disconnect, .offConsole, .captureFailure, .screenReturned, .displayLost] {
    check(HeadlessWindowPolicy.mustRelease(cause), "\(cause) restores and releases")
}

// MARK: The watch. Settle, sleep, and a screen that comes back.

var watch = HeadlessWindowPolicy.Watch()
watch.saw(real: 0, list: ["standin"], asleep: false, at: 10)
check(watch.make(wantedSince: 10, now: 10) == .wait(until: 11), "the first look waits out the settle")
check(watch.make(wantedSince: 10, now: 11) == .make, "a settled headless list makes the stage")
watch.saw(real: 0, list: ["standin", "stage"], asleep: false, at: 11.2)
check(watch.release(now: 12) == .keep, "our own stage arriving is not a physical screen")
watch.saw(real: 1, list: ["screen"], asleep: false, at: 20)
check(watch.release(now: 20) == .wait(until: 22), "a screen that just returned waits out the hysteresis")
check(watch.release(now: 22) == .release, "two seconds of a physical screen releases the stage")
var slept = HeadlessWindowPolicy.Watch()
slept.saw(real: 0, list: ["standin-asleep"], asleep: true, at: 5)
check(slept.make(wantedSince: 5, now: 30) == .asleep, "display sleep makes nothing, however long it lasts")
slept.saw(real: 0, list: ["standin"], asleep: false, at: 40)
check(slept.make(wantedSince: 40, now: 40) == .wait(until: 42), "waking starts the hysteresis")
check(slept.make(wantedSince: 40, now: 42) == .make, "two seconds after wake, still with no screen, makes the stage")
var flickered = HeadlessWindowPolicy.Watch()
flickered.saw(real: 1, list: ["screen"], at: 0)
flickered.saw(real: 0, list: ["standin"], at: 1)
check(flickered.make(wantedSince: 1, now: 2) == .wait(until: 3), "a screen that just left is not treated as headless yet")
check(flickered.make(wantedSince: 1, now: 3) == .make, "two seconds with no screen makes the stage")
var cap = HeadlessWindowPolicy.Watch()
cap.saw(real: 0, list: ["a"], at: 0)
cap.saw(real: 0, list: ["b"], at: 10)
check(cap.make(wantedSince: 0, now: 2) == .wait(until: 3), "a changing list does not move the cap")
check(cap.make(wantedSince: 0, now: 3) == .make, "the settle cap makes the stage three seconds after it was wanted")

// MARK: The coordinator wires the stage to the exact window and releases it.

let coordinator = (try? String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift", encoding: .utf8)) ?? ""
let stageSource = (try? String(contentsOfFile: "Sources/SillHost/VirtualStage.swift", encoding: .utf8)) ?? ""
let policy = (try? String(contentsOfFile: "Sources/SillHost/HeadlessWindowPolicy.swift", encoding: .utf8)) ?? ""
check(coordinator.contains("headlessOwnedStage"), "the coordinator remembers a stage it made for an approved window")
check(coordinator.contains("desktopIndependentWindow"), "the approved window is still the capture filter")
check(coordinator.contains("releaseHeadlessStageNow"), "stop, disconnect, off-console and capture failure release the stage")
check(coordinator.contains("headless.screenReturned"), "a returned physical screen leaves the stage")
check(coordinator.contains("headless.displayLost"), "a display the system removes stops the share")
check(coordinator.contains("headless.refused"), "a refused restart stops the share instead of leaving capture down")
check(coordinator.contains("switchingSibling"), "a sibling switch keeps the stage display")
check(!policy.contains("productID:") && !policy.contains("VirtualDisplay("),
      "the policy does not construct a display")
check(!coordinator.contains("HeadlessWindowPolicy") || coordinator.contains("desktopIndependentWindow"),
      "a headless publication still captures the exact window")
check(coordinator.contains("displayLedger.authorizes"), "capture is authorized by the live claim, not by vendor")
check(coordinator.contains("retryHeadlessDisplay"), "two interrupted creates have a host-local Try Again")
check(coordinator.contains("tearDownAll(.quit)"), "Quit tears down both display lanes")
check(coordinator.contains("case .staged(let placedFrame):\n            applyPlacedFrame(placedFrame, to: share)\n            filter = SCContentFilter(desktopIndependentWindow: window)"),
      "a staged window is captured as that window, not as the stage display")
check(coordinator.contains("return .staged(proved)"),
      "the recipient is sent the proved post-placement frame, not the stage filter")
check(coordinator.contains("applyPlacedFrame"), "the share's frame and input follow the placed bounds before activation")
check(coordinator.contains("exactWindow: true"), "scoped placement asks for the exact window")
check(stageSource.contains("if !exactWindow { evictForeignWindows"), "scoped placement does not evict other windows")
check(stageSource.contains("uniqueFrame: exactWindow"), "an ambiguous same-frame Accessibility match is refused")
check(stageSource.contains("onHeadlessDisplay?(gen)"), "the display generation is bound before the online wait")
let sizerSource = (try? String(contentsOfFile: "Sources/SillHost/WindowSizer.swift", encoding: .utf8)) ?? ""
check(sizerSource.contains("scopedElement(windowID: window.windowID"),
      "scoped placement uses the exact window's Accessibility identity")
check(sizerSource.contains("if p.exactIdentity"), "restore reacquires only that same window")
if let created = stageSource.range(of: "onActualCreate?(.created)"),
   let online = stageSource.range(of: "waitUntilOnline") {
    check(created.lowerBound < online.lowerBound, "the create marker finishes when initialization returns")
} else {
    check(false, "the create marker finishes when initialization returns")
}
if let lost = stageSource.range(of: "private func lost(generation gen: Int)") {
    let body = stageSource[lost.upperBound...]
    let revoke = body.range(of: "onLosing?(lostDisplay, gen)")
    let restore = revoke.map { body[$0.upperBound...].range(of: "releaseWindow()") } ?? nil
    check(revoke != nil && restore != nil, "display loss withdraws the share before it restores the window")
} else {
    check(false, "display loss withdraws the share before it restores the window")
}
check(stageSource.contains("func abandonAttempt"), "an obsolete attempt names the display it may release")
check(coordinator.contains("recoveryMayStart"), "capture recovery can start while its grant is suspended")
check(coordinator.contains("noteHeadlessWant"), "the first empty look is the settle clock")
check(coordinator.contains("mayFitWindow"), "View Only does not take the viewer's size")
check(coordinator.contains("releaseOwnedHome(display:"), "a returned screen releases only the display it watched")
if let permit = coordinator.range(of: "headlessWindowPermitted = appKitLoop && askedDisplay"),
   let same = coordinator.range(of: "guard new != target else {") {
    check(permit.lowerBound < same.lowerBound, "the host setting is applied before the normalized config is compared")
} else {
    check(false, "the host setting is applied before the normalized config is compared")
}
if let stop = coordinator.range(of: "private func stopScopedShare") {
    let body = coordinator[stop.lowerBound...]
    let revoke = body.range(of: "publication.revoke(share.publication.generation)")
    let restore = revoke.map { body[$0.upperBound...].range(of: "releaseHeadlessStageNow(keepingDisplay: sibling") } ?? nil
    check(revoke != nil && restore != nil, "Stop revokes the grant before it restores the window")
} else {
    check(false, "Stop revokes the grant before it restores the window")
}
check(coordinator.contains("displaysKnown: displaysKnown"), "an unknown display list is not treated as no display")
check(coordinator.contains("case .stageForHeadless"), "losing the last physical screen is staged too")
check(coordinator.contains("epochInstalled"), "a watcher checks the capture epoch after it waits")
check(coordinator.contains("headlessWindowPermitted"), "the host's virtual-display setting permits the internal display")
check(coordinator.contains("retryVirtualDisplay"), "Try Again is the existing Virtual Display control")
check(DisplayTopology.recipientSeesSelectedMarker(frameIsSelectedWindow: true, captured: "inside",
                                                  inside: "inside", outside: "outside"),
      "the marker inside the approved window is the one the recipient sees")
check(!DisplayTopology.recipientSeesSelectedMarker(frameIsSelectedWindow: false, captured: "inside",
                                                   inside: "inside", outside: "outside"),
      "a display-sized frame is not proof, even if it names the inside marker")
check(!DisplayTopology.recipientSeesSelectedMarker(frameIsSelectedWindow: true, captured: "outside",
                                                   inside: "inside", outside: "outside"),
      "the marker outside the approved window does not reach the recipient")

// MARK: Topology. Live object, ID and revision. Both lanes.

func sight(_ id: UInt32, _ vendor: UInt32, _ product: UInt32, online: Bool = true, active: Bool = true,
           madeByStage: Bool = false) -> DisplayTopology.Sighting {
    .init(id: id, role: role(vendor, product, madeByStage: madeByStage), online: online, active: active)
}

check(DisplayTopology.surface(sight(2, 0x10AC, 0x4147)) == .physical, "an awake panel is physical")
check(DisplayTopology.surface(sight(2, 0x10AC, 0x4147, active: false)) == .sleeping,
      "a closed lid or a sleeping panel is sleeping, and still a panel")
check(DisplayTopology.surface(sight(1, unkn, virt)) == .standIn, "the stand-in is not a panel")
check(DisplayTopology.surface(sight(9, stageVendor, stageProduct)) == .windowStage, "the window stage")
check(DisplayTopology.surface(sight(8, stageVendor, desktopProduct)) == .ownedDesktop, "product 0x0002 is the owned desktop")
check(DisplayTopology.surface(sight(3, 0x10AC, 0x4147, online: false)) == .removed, "an offline ID is removed")
check(DisplayTopology.surface(sight(4, stageVendor, 0x00AB)) == .physical,
      "vendor alone, with another product, is a physical screen")

let topo = DisplayTopology.census([
    sight(2, 0x10AC, 0x4147, active: false),
    sight(1, unkn, virt, active: false),
    sight(9, stageVendor, stageProduct),
    sight(8, stageVendor, desktopProduct),
    sight(3, 0x10AC, 0x4147, online: false)
], revision: 4)
check(topo.functioningPhysical == 1 && topo.sleeping == 1 && topo.physical == 0 && topo.standIn == 1
        && topo.windowStage == 1 && topo.ownedDesktop == 1 && topo.removed == 1 && topo.revision == 4,
      "the shared census keeps the surfaces apart and carries the revision")
check(DisplayTopology.screensAsleep(DisplayTopology.census([
    sight(1, unkn, virt, active: false), sight(9, stageVendor, stageProduct)
], revision: 0)), "a dark stand-in beside a stage is display sleep")
check(!DisplayTopology.screensAsleep(DisplayTopology.census([sight(2, 0x10AC, 0x4147, active: false)], revision: 0)),
      "a sleeping panel is not the headless sleep case")
check(HeadlessWindowPolicy.census([listed(2, 0x10AC, 0x4147, active: false)]).functioningPhysical
        == DisplayTopology.census([sight(2, 0x10AC, 0x4147, active: false)], revision: 0).functioningPhysical,
      "the publication gate and the topology owner agree on a sleeping panel")

var ledger = DisplayTopology.Ledger()
check(ledger.mayCreate, "a fresh ledger may create")
let first = ledger.noteCreated(lane: .windowStage, object: 0xA1, id: 21)
check(first?.revision == 1, "the first bind is revision 1")
check(ledger.authorizes(lane: .windowStage, object: 0xA1, id: 21, revision: 1), "the live object, ID and revision authorize")
check(!ledger.authorizes(lane: .windowStage, object: 0xA1, id: 21, revision: 0), "a stale revision does not")
check(!ledger.authorizes(lane: .windowStage, object: 0xB2, id: 21, revision: 1), "the same ID on another object does not")
check(!ledger.authorizes(lane: .ownedDesktop, object: 0xA1, id: 21, revision: 1), "the window claim does not authorize the desktop lane")
let desktopClaim = ledger.noteCreated(lane: .ownedDesktop, object: 0xD, id: 40)
check(ledger.authorizes(lane: .windowStage, object: 0xA1, id: 21, revision: 1),
      "binding the desktop lane leaves the window claim")
check(ledger.tearDown(.stop, lane: .ownedDesktop)?.id == 40, "Stop tears down the desktop lane")
check(ledger.authorizes(lane: .windowStage, object: 0xA1, id: 21, revision: 1),
      "tearing down the desktop lane leaves the window claim")
check(!ledger.authorizes(lane: .ownedDesktop, object: 0xD, id: 40, revision: desktopClaim?.revision ?? 0),
      "a torn-down desktop claim does not authorize")
ledger.tearDown(.quit, lane: .windowStage)
check(!ledger.authorizes(lane: .windowStage, object: 0xA1, id: 21, revision: 1), "Quit retires the window claim")
let reused = ledger.noteCreated(lane: .windowStage, object: 0xB2, id: 21)
check(reused != nil && !ledger.authorizes(lane: .windowStage, object: 0xA1, id: 21, revision: 1),
      "an ID the window server reused does not keep the old object")
check(ledger.authorizes(lane: .windowStage, object: 0xB2, id: 21, revision: reused?.revision ?? 0),
      "the new object at that ID authorizes")
check(ledger.noteCreated(lane: .windowStage, object: 0, id: 21) == nil, "a missing object is not a claim")
check(ledger.noteCreated(lane: .windowStage, object: 0xB2, id: 0) == nil, "a missing ID is not a claim")

var latched = DisplayTopology.Ledger()
latched.noteInterruptedCreate()
check(latched.mayCreate && !latched.held, "one interrupted create does not latch")
latched.noteInterruptedCreate()
check(!latched.mayCreate && latched.held && latched.noteCreated(lane: .windowStage, object: 1, id: 1) == nil,
      "two interrupted creates latch the host")
latched.tryAgain()
check(latched.mayCreate && latched.noteCreated(lane: .windowStage, object: 1, id: 7) != nil,
      "Try Again clears the latch and still requires a new live object")
for cause in [DisplayTopology.Cause.stop, .disconnect, .offConsole, .captureFailure, .screenReturned, .displayLost, .quit] {
    check(DisplayTopology.mustTearDown(cause, lane: .windowStage) && DisplayTopology.mustTearDown(cause, lane: .ownedDesktop),
          "\(cause) tears down both lanes")
}
var both = DisplayTopology.Ledger()
_ = both.noteCreated(lane: .windowStage, object: 1, id: 2)
_ = both.noteCreated(lane: .ownedDesktop, object: 3, id: 4)
both.tearDownAll(.quit)
check(both.live.isEmpty, "Quit tears down whichever lanes are live")

// MARK: Astra's hold: placement, ambiguity, Stop, latch, unknown list, both directions.

var unset = openGate()
unset.permitsDisplay = false
check(!HeadlessWindowPolicy.needsStage(unset, functioningPhysical: 0), "the host setting off does not make a display")
check(HeadlessWindowPolicy.publication(unset, functioningPhysical: 0, make: .make) == .inPlace,
      "the host setting off leaves the window where it is")
check(HeadlessWindowPolicy.publication(openGate(), functioningPhysical: 0, make: .make, displaysKnown: false) == .refuse(.unknownDisplays),
      "a failed display list does not authorize a display")
check(HeadlessWindowPolicy.publication(openGate(), functioningPhysical: 0, make: .make, displaysKnown: true) == .stage,
      "a confirmed empty list can stage the window")
check(HeadlessWindowPolicy.provesPlacement(askedWindow: 7, askedOwner: 4, windowID: 7, owner: 4,
                                          live: CGRect(x: 10, y: 10, width: 800, height: 600),
                                          display: CGRect(x: 0, y: 0, width: 1200, height: 800)),
      "the live frame on the made display proves the placement")
check(!HeadlessWindowPolicy.provesPlacement(askedWindow: 7, askedOwner: 4, windowID: 8, owner: 4,
                                           live: CGRect(x: 10, y: 10, width: 800, height: 600),
                                           display: CGRect(x: 0, y: 0, width: 1200, height: 800)),
      "a different window is not the placement")
check(!HeadlessWindowPolicy.provesPlacement(askedWindow: 7, askedOwner: 4, windowID: 7, owner: 4,
                                           live: CGRect(x: 2000, y: 10, width: 800, height: 600),
                                           display: CGRect(x: 0, y: 0, width: 1200, height: 800)),
      "a frame that misses the made display is not the placement")
check(HeadlessWindowPolicy.soleMatch([1]) == 1, "one Accessibility match is the window")
check(HeadlessWindowPolicy.soleMatch([1, 1]) == nil, "two Accessibility windows at one frame are refused")
check(HeadlessWindowPolicy.soleMatch([Int]()) == nil, "no Accessibility window is refused")
check(HeadlessWindowPolicy.releasesOwnedDisplay(ownsGeneration: true, hasDisplay: true, hasPlacement: false),
      "Stop releases a display that has no placement yet")
check(!HeadlessWindowPolicy.releasesOwnedDisplay(ownsGeneration: false, hasDisplay: true, hasPlacement: false),
      "a display this attempt did not create is not released for lack of a placement")
check(!HeadlessWindowPolicy.releasesOwnedDisplay(ownsGeneration: false, hasDisplay: true, hasPlacement: true),
      "another attempt's placement does not release this display")
check(HeadlessWindowPolicy.recoveryMayStart(callerAllows: true, sameGeneration: true, epochMatches: true),
      "a suspended grant can still reach its first frame")
check(!HeadlessWindowPolicy.recoveryMayStart(callerAllows: true, sameGeneration: false, epochMatches: true),
      "recovery does not start a different generation")
check(!HeadlessWindowPolicy.recoveryMayStart(callerAllows: false, sameGeneration: true, epochMatches: true),
      "recovery obeys the caller's authorization")
check(HeadlessWindowPolicy.mayFitWindow(control: true, fitEnabled: true), "control plus fit may resize the window")
check(!HeadlessWindowPolicy.mayFitWindow(control: false, fitEnabled: true), "View Only keeps the window's own size")
check(!HeadlessWindowPolicy.mayFitWindow(control: true, fitEnabled: false), "fit disabled keeps the window's own size")
check(HeadlessWindowPolicy.noteHeadlessWant(existing: nil, physical: 0, asleep: false, known: true, now: 10) == 10,
      "the first confirmed empty desktop starts the settle clock")
check(HeadlessWindowPolicy.noteHeadlessWant(existing: 10, physical: 0, asleep: false, known: true, now: 12) == 10,
      "a later empty look keeps the first settle time")
check(HeadlessWindowPolicy.noteHeadlessWant(existing: 10, physical: 0, asleep: false, known: false, now: 12) == 10,
      "an unknown look does not move the settle clock")
check(HeadlessWindowPolicy.noteHeadlessWant(existing: nil, physical: 0, asleep: false, known: false, now: 12) == nil,
      "an unknown look does not start a display")
check(HeadlessWindowPolicy.placeEntry(current: true, permitsDisplay: false) == .inPlace,
      "a current share with staging off stays in place")
check(HeadlessWindowPolicy.placeEntry(current: false, permitsDisplay: true) == .cancelled,
      "only cancellation refuses staging")
check(HeadlessWindowPolicy.placeEntry(current: false, permitsDisplay: false) == .cancelled,
      "a cancelled recovery is not an in-place share")
check(HeadlessWindowPolicy.placeEntry(current: true, permitsDisplay: true) == .consider,
      "a current permitted share can still stage")
check(HeadlessWindowPolicy.watchAction(owned: false, known: true, physical: 0, asleep: false,
                                       make: .make, release: .keep, permitsDisplay: false) == .keep,
      "an opted-out watcher does not stage")
check(HeadlessWindowPolicy.watchAction(owned: true, known: true, physical: 1, asleep: false,
                                       make: .no, release: .release, permitsDisplay: false) == .releaseForScreen,
      "an opted-out stage that is already up can still leave for a returned screen")
check(!HeadlessWindowPolicy.cleanupMayRelease(acquiredDisplay: false, identityStillMatches: true),
      "cancellation before a display is acquired releases nothing")
check(!HeadlessWindowPolicy.cleanupMayRelease(acquiredDisplay: true, identityStillMatches: false),
      "a late cleanup does not release a replacement display")
check(HeadlessWindowPolicy.cleanupMayRelease(acquiredDisplay: true, identityStillMatches: true),
      "a late cleanup releases the display it captured")
check(!HeadlessWindowPolicy.mayRestoreOwnedStage(shareCurrent: true, generationHeld: true, consent: true, ownerMatches: false),
      "a restore waits only for the display captured before it")
check(HeadlessWindowPolicy.mayResumeInPlace(shareCurrent: true, generationHeld: true, consent: true, displayReleased: true),
      "in-place sharing resumes after the owned display is gone")
check(!HeadlessWindowPolicy.mayResumeInPlace(shareCurrent: true, generationHeld: true, consent: true, displayReleased: false),
      "in-place sharing does not resume while the stage display remains")
check(!HeadlessWindowPolicy.mayResumeInPlace(shareCurrent: true, generationHeld: true, consent: false, displayReleased: true),
      "in-place sharing does not resume without current consent")
check(HeadlessWindowPolicy.fitMove(mayFit: false, window: CGSize(width: 700, height: 600), usable: CGSize(width: 800, height: 800)) == .positionOnly,
      "a window that fits is moved without a resize")
check(HeadlessWindowPolicy.fitMove(mayFit: false, window: CGSize(width: 2000, height: 1000), usable: CGSize(width: 800, height: 800)) == .unableToFit,
      "a window that does not fit is left intact")
check(HeadlessWindowPolicy.fitMove(mayFit: true, window: CGSize(width: 2000, height: 1000), usable: CGSize(width: 800, height: 800))
        == .resize(CGSize(width: 800, height: 800)),
      "fit shrinks the window to the usable area")
let selected = HeadlessWindowPolicy.SeenWindow(id: 7, title: "Notes", onScreen: true)
let otherSpace = HeadlessWindowPolicy.SeenWindow(id: 8, title: "Notes", onScreen: false)
let staleSibling = HeadlessWindowPolicy.SeenWindow(id: 9, title: "Old title", onScreen: false)
check(HeadlessWindowPolicy.liveWindowPick(selected: 7, liveTitle: "Notes", sameFrame: [selected, otherSpace]) == .ambiguous,
      "a same-frame window on another Space is not the selected window")
check(HeadlessWindowPolicy.liveWindowPick(selected: 7, liveTitle: "Notes", sameFrame: [selected, staleSibling]) == .exact,
      "the selected window's live title is used, not a stale sibling title")
check(HeadlessWindowPolicy.liveWindowPick(selected: 7, liveTitle: "Notes", sameFrame: [selected, selected]) == .absent,
      "two copies of the selected window are not a match")
check(HeadlessWindowPolicy.liveWindowPick(selected: 7, liveTitle: "", sameFrame: [selected]) == .absent,
      "an empty live title is not a title match")
let caller = UUID(), successor = UUID()
check(!HeadlessWindowPolicy.mayCleanOwned(acquiredToken: caller, stageToken: successor, acquiredGeneration: 1, stageGeneration: 2),
      "a resumed caller does not clean the display a successor acquired")
check(HeadlessWindowPolicy.mayCleanOwned(acquiredToken: caller, stageToken: caller, acquiredGeneration: 1, stageGeneration: 1),
      "a caller may clean the display it acquired while that token is current")
check(!HeadlessWindowPolicy.cancelBeforeAcquireReleases(),
      "cancellation before this attempt acquires a display releases nothing")
check(!HeadlessWindowPolicy.mayActivateInstalled(restarted: true, epochMatches: true, consent: true, frameReady: false),
      "a restored share stays off until the installed epoch's first frame")
check(!HeadlessWindowPolicy.mayActivateInstalled(restarted: true, epochMatches: false, consent: true, frameReady: true),
      "activation is for the epoch this restart installed")
check(!HeadlessWindowPolicy.mayActivateInstalled(restarted: true, epochMatches: true, consent: false, frameReady: true),
      "activation rechecks consent")
check(HeadlessWindowPolicy.mayActivateInstalled(restarted: true, epochMatches: true, consent: true, frameReady: true),
      "a complete frame of the installed epoch with consent goes live")
check(HeadlessWindowPolicy.optOutWithdraws(ownsDisplay: true, generationHeld: true, deliveryOff: true),
      "an already suspended matching generation withdraws its stage")
check(!HeadlessWindowPolicy.optOutWithdraws(ownsDisplay: true, generationHeld: false, deliveryOff: true),
      "opt-out does not withdraw a generation it no longer holds")
check(HeadlessWindowPolicy.retryWaitsForOwnedRelease(ownsDisplay: true),
      "a retry waits while the owned display is still up")
check(!HeadlessWindowPolicy.retryWaitsForOwnedRelease(ownsDisplay: false),
      "a retry with nothing staged proceeds in place")
check(HeadlessWindowPolicy.geometryWindowPick(selected: 7, onScreen: true, allSpacesIDs: [7, 8], axCount: 1) == .ambiguous,
      "a missing live title with a window on another Space is not a match")
check(HeadlessWindowPolicy.geometryWindowPick(selected: 7, onScreen: false, allSpacesIDs: [7], axCount: 1) == .absent,
      "a missing live title uses the real on-screen flag")
check(HeadlessWindowPolicy.geometryWindowPick(selected: 7, onScreen: true, allSpacesIDs: [7], axCount: 1) == .exact,
      "a missing live title matches the one on-screen window at that frame")
check(HeadlessWindowPolicy.freshPositionSize(live: nil) == nil,
      "position-only does not fall back to a cached size")
check(HeadlessWindowPolicy.freshPositionSize(live: CGSize(width: 700, height: 600)) == CGSize(width: 700, height: 600),
      "position-only uses the fresh live size")
check(!HeadlessWindowPolicy.restoreWritesSize(positionOnly: true),
      "a position-only restore does not write the saved size")
check(HeadlessWindowPolicy.restoreWritesSize(positionOnly: false),
      "a fitted restore may write the size")
check(HeadlessWindowPolicy.suspendedRefitMayStart(
        shareCurrent: true, generationHeld: true, epochMatches: true, recipientCurrent: true,
        unlocked: true, captureAllowed: true, hasLiveBounds: true),
      "a screen-return refit restarts the reserved generation after delivery is suspended")
check(!HeadlessWindowPolicy.suspendedRefitMayStart(
        shareCurrent: true, generationHeld: true, epochMatches: false, recipientCurrent: true,
        unlocked: true, captureAllowed: true, hasLiveBounds: true),
      "a screen-return refit does not start a different epoch")
check(!HeadlessWindowPolicy.suspendedRefitMayStart(
        shareCurrent: true, generationHeld: true, epochMatches: true, recipientCurrent: true,
        unlocked: true, captureAllowed: true, hasLiveBounds: false),
      "a screen-return refit uses the restored window's live bounds")
let shareGeneration = UUID(), winner = UUID(), loser = UUID()
check(HeadlessWindowPolicy.recoveryOwnsRestart(recoveryGeneration: shareGeneration, shareGeneration: shareGeneration),
      "an active capture recovery is the only restart")
check(!HeadlessWindowPolicy.recoveryOwnsRestart(recoveryGeneration: nil, shareGeneration: shareGeneration),
      "opt-out restarts when no capture recovery owns the generation")
let lostRace = HeadlessWindowPolicy.failedAttemptCleanup(installed: loser, current: winner)
check(lostRace.endEpoch == nil && !lostRace.stopCapture,
      "a restart that lost the epoch leaves the winner's stream alone")
let ownedRace = HeadlessWindowPolicy.failedAttemptCleanup(installed: loser, current: loser)
check(ownedRace.endEpoch == loser && ownedRace.stopCapture,
      "a restart stops only the epoch it installed")
let oldToken = UUID(), newToken = UUID()
check(!HeadlessWindowPolicy.mayReleaseAcquired(
        attemptToken: oldToken, stageToken: newToken, sameObject: true, sameGeneration: true, sameWindow: true),
      "the same display object and window under a new token belong to the successor")
check(HeadlessWindowPolicy.mayReleaseAcquired(
        attemptToken: oldToken, stageToken: oldToken, sameObject: true, sameGeneration: true, sameWindow: true),
      "the attempt that still holds the token may release its display")
check(HeadlessWindowPolicy.retiresLocalCapture(reservationHeld: true, shareEnded: true, epochMatches: true),
      "Stop during the first frame retires that stream when the reservation ends")
check(!HeadlessWindowPolicy.retiresLocalCapture(reservationHeld: true, shareEnded: true, epochMatches: false),
      "a successor epoch stays running when the reservation ends")
check(!HeadlessWindowPolicy.retiresLocalCapture(reservationHeld: true, shareEnded: false, epochMatches: true),
      "a share that is still current keeps the stream it just started")
check(HeadlessWindowPolicy.missingTitleRetries(pick: .ambiguous),
      "a missing live title that is ambiguous asks for another sample")
check(HeadlessWindowPolicy.missingTitleRetries(pick: .absent),
      "a missing live title that cannot be seen asks for another sample")
check(!HeadlessWindowPolicy.missingTitleRetries(pick: .exact),
      "an exact window is not sent through the title retry")
check(!HeadlessWindowPolicy.acceptPlacedFrame(liveIdentityFound: false, onDisplay: true),
      "a cached window id is not post-placement proof")
check(HeadlessWindowPolicy.acceptPlacedFrame(liveIdentityFound: true, onDisplay: true),
      "the share's live identity on the display is post-placement proof")
check(HeadlessWindowPolicy.scopedStopStage(ownsDisplay: true, siblingReplacement: false, processExiting: false) == .waitForHome,
      "ordinary Stop waits for the window to leave before the display goes")
check(HeadlessWindowPolicy.scopedStopStage(ownsDisplay: true, siblingReplacement: false, processExiting: true) == .synchronous,
      "process exit still removes the display immediately")
check(HeadlessWindowPolicy.scopedStopStage(ownsDisplay: true, siblingReplacement: true, processExiting: false) == .keepForSibling,
      "a sibling switch keeps the display")
check(HeadlessWindowPolicy.scopedStopStage(ownsDisplay: false, siblingReplacement: false, processExiting: false) == .none,
      "Stop with no stage display does not restore one")
var restoreOwner: UUID? = nil
check(HeadlessWindowPolicy.claimRestoreOwner(existing: restoreOwner),
      "the first restore owns the generation before it waits")
restoreOwner = UUID()
check(!HeadlessWindowPolicy.claimRestoreOwner(existing: restoreOwner),
      "a second restore during the home wait does not start capture")
let winnerEpoch = UUID(), loserEpoch = UUID()
check(!HeadlessWindowPolicy.clearsStartupReservation(heldByGeneration: true, installed: loserEpoch, current: winnerEpoch),
      "the restore that lost its epoch does not clear the startup reservation")
check(HeadlessWindowPolicy.clearsStartupReservation(heldByGeneration: true, installed: winnerEpoch, current: winnerEpoch),
      "only the installed epoch clears the reservation it set")
check(!HeadlessWindowPolicy.mayActivateInstalled(restarted: true, epochMatches: true, consent: true, frameReady: false),
      "activation waits for that epoch's complete frame")
let prepareToken = UUID(), stopToken = UUID(), successorToken = UUID()
var releaseToken = prepareToken
check(HeadlessWindowPolicy.prepareMayDestroy(prepareToken: prepareToken, stageToken: releaseToken),
      "the prepare may release while it still holds the token")
releaseToken = stopToken
check(!HeadlessWindowPolicy.prepareMayDestroy(prepareToken: prepareToken, stageToken: releaseToken),
      "a canceled prepare cannot destroy the display after Stop takes the token")
check(HeadlessWindowPolicy.holdsTransferredRelease(stopToken: stopToken, stageToken: releaseToken, sameObject: true),
      "Stop holds the release before the full-screen action")
check(HeadlessWindowPolicy.mayDestroyWhileWaiting(stopToken: stopToken, stageToken: releaseToken, sameObject: true, placementClear: true),
      "Stop may remove the display after the window has left")
releaseToken = successorToken
check(!HeadlessWindowPolicy.mayDestroyWhileWaiting(stopToken: stopToken, stageToken: releaseToken, sameObject: true, placementClear: true),
      "a successor that reused the display before placing a window is not destroyed")
check(!HeadlessWindowPolicy.stopExitsProcess(.menu), "the menu's Stop keeps the host running")
check(!HeadlessWindowPolicy.stopExitsProcess(.sleep), "sleep keeps the host running")
check(HeadlessWindowPolicy.stopExitsProcess(.quit), "quit is the process-exit path")
check(HeadlessWindowPolicy.scopedStopStage(ownsDisplay: true, siblingReplacement: false,
                                          processExiting: HeadlessWindowPolicy.stopExitsProcess(.menu)) == .waitForHome,
      "menu Stop waits for the window to leave")
check(HeadlessWindowPolicy.scopedStopStage(ownsDisplay: true, siblingReplacement: false,
                                          processExiting: HeadlessWindowPolicy.stopExitsProcess(.sleep)) == .waitForHome,
      "sleep waits for the window to leave")
check(HeadlessWindowPolicy.scopedStopStage(ownsDisplay: true, siblingReplacement: false,
                                          processExiting: HeadlessWindowPolicy.stopExitsProcess(.quit)) == .synchronous,
      "quit still removes the display immediately")
let restoring = UUID(), otherShare = UUID()
check(HeadlessWindowPolicy.withdrawalPending(restoreGeneration: restoring, shareGeneration: restoring),
      "capture recovery waits while its own generation is going home")
check(!HeadlessWindowPolicy.withdrawalPending(restoreGeneration: otherShare, shareGeneration: restoring),
      "another share's restore is not this recovery's withdrawal")
check(HeadlessWindowPolicy.withdrawalWait(pending: true, consent: true) == .wait,
      "capture recovery waits for its own withdrawal for as long as consent holds")
check(HeadlessWindowPolicy.withdrawalWait(pending: true, consent: false) == .stop,
      "capture recovery stops waiting once its consent has gone")
check(HeadlessWindowPolicy.withdrawalWait(pending: false, consent: true) == .proceed,
      "capture recovery validates the restored bounds after withdrawal")
check(HeadlessWindowPolicy.withdrawalWait(pending: false, consent: false) == .stop,
      "a finished withdrawal does not restart a share that lost its consent")
// A slow Accessibility restore, then the whole home wait: every look is still a wait, never a stop.
var slowLooks = 0
for _ in 0..<1_000 where HeadlessWindowPolicy.withdrawalWait(pending: true, consent: true) == .wait { slowLooks += 1 }
check(slowLooks == 1_000, "no number of looks at a withdrawal in progress ends the share")
let staged = CGRect(x: 0, y: 0, width: 800, height: 600)
let home = CGRect(x: 40, y: 40, width: 800, height: 600)
check(HeadlessWindowPolicy.sampleCrossedWithdrawal(sampled: staged, live: home),
      "a withdrawal that moves the window crosses the sampled bounds")
check(!HeadlessWindowPolicy.sampleCrossedWithdrawal(sampled: staged, live: staged),
      "an unchanged sample is still the window recovery looked up")
check(!HeadlessWindowPolicy.withdrawalOverlapped(claimsAtProof: 3, claimsNow: 3, pendingAtProof: false),
      "a recovery no withdrawal crossed starts with the window it proved, as before")
check(HeadlessWindowPolicy.withdrawalOverlapped(claimsAtProof: 3, claimsNow: 4, pendingAtProof: false),
      "a withdrawal claimed during the last drain has overlapped recovery")
check(HeadlessWindowPolicy.withdrawalOverlapped(claimsAtProof: 3, claimsNow: 3, pendingAtProof: true),
      "a withdrawal claimed during recovery's last lookup and still going home has overlapped it")
// Opt-out during a prepare: the withdrawal takes the release in the call that canceled the prepare.
check(HeadlessWindowPolicy.withdrawalOrder == ["claim", "token", "wait"],
      "a withdrawal is claimed and takes the release token before it waits")
let canceledPrepare = UUID(), withdrawalToken = UUID(), laterStop = UUID()
var holder = canceledPrepare
holder = withdrawalToken
check(!HeadlessWindowPolicy.prepareMayDestroy(prepareToken: canceledPrepare, stageToken: holder),
      "a prepare canceled by opt-out cannot destroy the display while the window goes home")
check(!HeadlessWindowPolicy.mayReleaseAcquired(
        attemptToken: canceledPrepare, stageToken: holder, sameObject: true, sameGeneration: true, sameWindow: true),
      "the canceled prepare's caller cannot release the display the withdrawal holds")
check(!HeadlessWindowPolicy.mayCleanOwned(acquiredToken: canceledPrepare, stageToken: holder,
                                          acquiredGeneration: 4, stageGeneration: 4),
      "the canceled prepare no longer owns the display it acquired")
check(HeadlessWindowPolicy.holdsTransferredRelease(stopToken: withdrawalToken, stageToken: holder, sameObject: true),
      "the withdrawal still holds the release after the full-screen wait")
check(!HeadlessWindowPolicy.mayDestroyWhileWaiting(stopToken: withdrawalToken, stageToken: holder, sameObject: true, placementClear: false),
      "the withdrawal does not remove a display a window is recorded on")
check(HeadlessWindowPolicy.mayDestroyWhileWaiting(stopToken: withdrawalToken, stageToken: holder, sameObject: true, placementClear: true),
      "the withdrawal removes the display once the window has left")
holder = laterStop
check(!HeadlessWindowPolicy.mayDestroyWhileWaiting(stopToken: withdrawalToken, stageToken: holder, sameObject: true, placementClear: true),
      "Stop supersedes a withdrawal that is still waiting for the window")
check(HeadlessWindowPolicy.mayDestroyWhileWaiting(stopToken: laterStop, stageToken: holder, sameObject: true, placementClear: true),
      "Stop that took the release from a withdrawal removes the display itself")
// Every order of the waits: the canceled prepare's wake, the withdrawal's restore and its looks, the
// window server's commit of the move, and a later Stop. The holders are judged by the policy's own
// predicates, in the order VirtualStage and the coordinator ask them.
enum TokenRule { case copiedFromPrepare, takenWhenTheTaskRuns, takenInTheOptOutCall }
/// How a prepare that still holds the token gives its display up: in the step that sent the window home
/// (e717c252), or by the stage's own wait (`abandonAttempt` through `releaseOwnedHome`).
enum Abandon { case removesAtOnce, waitsForHome }
enum StageStep { case prepareWakes, prepareLooks, withdrawalTakes, withdrawalRestores, withdrawalLooks, commit, stopTakes, stopRestores, stopLooks }
struct StageRun {
    var holder: UUID
    var displayUp = true, placement = true, onStage = true, restoreSent = false, valid = true
    var removals = 0, removedUnderWindow = false, removedByPrepare = false
    var withdrawalDone = false, stopDone = false, stopHadPlacement = false
    var prepareWaits = false, prepareDone = false
    var withdrawalHadPlacement = true                           // what the claim recorded when it took the token
    mutating func releaseWindow() { if placement { placement = false; restoreSent = true } }
    mutating func destroy(byPrepare: Bool = false) {
        guard displayUp else { return }
        displayUp = false
        removals += 1
        if onStage { removedUnderWindow = true }
        if byPrepare { removedByPrepare = true }
    }
}
func stageRun(_ order: [StageStep], rule: TokenRule, abandon: Abandon = .waitsForHome) -> StageRun {
    let prepare = UUID(), stop = UUID()
    let withdrawal = rule == .copiedFromPrepare ? prepare : UUID()
    var run = StageRun(holder: rule == .takenInTheOptOutCall ? withdrawal : prepare)
    func look(_ token: UUID, done: Bool, byPrepare: Bool = false) -> Bool {   // one poll of releaseOwnedHome; true once it has returned
        guard !done else { return true }
        guard HeadlessWindowPolicy.mayDestroyWhileWaiting(stopToken: token, stageToken: run.holder, sameObject: run.displayUp,
                                                          placementClear: !run.placement) else { return true }
        guard !run.onStage else { return false }
        run.destroy(byPrepare: byPrepare)
        return true
    }
    for step in order + [.prepareLooks, .withdrawalLooks, .stopLooks] {   // the last looks: each wait goes on until the commit
        switch step {
        case .prepareWakes:                                     // abandonAttempt
            guard HeadlessWindowPolicy.prepareMayDestroy(prepareToken: prepare, stageToken: run.holder),
                  HeadlessWindowPolicy.mayReleaseAcquired(attemptToken: prepare, stageToken: run.holder, sameObject: run.displayUp,
                                                          sameGeneration: true, sameWindow: true) else { run.prepareDone = true; continue }
            run.releaseWindow()
            if abandon == .removesAtOnce {
                run.destroy(byPrepare: true)
                run.prepareDone = true
            } else {
                run.prepareWaits = true                         // releaseOwnedHome, under the prepare's own token
            }
        case .prepareLooks:
            guard run.prepareWaits else { continue }
            run.prepareDone = look(prepare, done: run.prepareDone, byPrepare: true)
        case .withdrawalTakes:
            if rule == .takenWhenTheTaskRuns, run.displayUp {
                run.holder = withdrawal
                run.withdrawalHadPlacement = run.placement
            }
        case .withdrawalRestores:                               // holdsTransferredRelease, then releaseOwnedHome
            guard HeadlessWindowPolicy.holdsTransferredRelease(stopToken: withdrawal, stageToken: run.holder, sameObject: run.displayUp),
                  !run.withdrawalHadPlacement || run.placement else { run.withdrawalDone = true; continue }
            run.releaseWindow()
        case .withdrawalLooks:
            run.withdrawalDone = look(withdrawal, done: run.withdrawalDone)
        case .commit:
            guard run.restoreSent else { run.valid = false; continue }   // the window server commits a move that was sent
            run.onStage = false
        case .stopTakes:                                        // releaseOwnedStageAfterStop, before its task
            run.holder = stop
            run.stopHadPlacement = run.placement
        case .stopRestores:
            guard HeadlessWindowPolicy.holdsTransferredRelease(stopToken: stop, stageToken: run.holder, sameObject: run.displayUp),
                  !run.stopHadPlacement || run.placement else { run.stopDone = true; continue }
            run.releaseWindow()
        case .stopLooks:
            run.stopDone = look(stop, done: run.stopDone)
        }
    }
    return run
}
func interleavings(_ sequences: [[StageStep]]) -> [[StageStep]] {
    guard sequences.contains(where: { !$0.isEmpty }) else { return [[]] }
    var all: [[StageStep]] = []
    for (i, sequence) in sequences.enumerated() where !sequence.isEmpty {
        var rest = sequences
        rest[i] = Array(sequence.dropFirst())
        all += interleavings(rest).map { [sequence[0]] + $0 }
    }
    return all
}
let prepareSteps: [StageStep] = [.prepareWakes]
let withdrawalSteps: [StageStep] = [.withdrawalTakes, .withdrawalRestores, .withdrawalLooks, .withdrawalLooks]
let stopSteps: [StageStep] = [.stopTakes, .stopRestores, .stopLooks, .stopLooks]
let optOutOrders = interleavings([prepareSteps, withdrawalSteps, [.commit]])
let optOutThenStopOrders = interleavings([prepareSteps, withdrawalSteps, [.commit], stopSteps])
func runs(_ orders: [[StageStep]], _ rule: TokenRule, _ abandon: Abandon = .waitsForHome) -> [StageRun] {
    orders.map { stageRun($0, rule: rule, abandon: abandon) }.filter(\.valid)
}
let settled = runs(optOutOrders, .takenInTheOptOutCall)
check(settled.count >= 10, "the model runs every order of an opt-out during a prepare (\(settled.count))")
check(settled.allSatisfy { !$0.removedUnderWindow }, "in no order does the display go while the window is still on it")
check(settled.allSatisfy { !$0.removedByPrepare }, "in no order does the canceled prepare remove the display")
check(settled.allSatisfy { $0.removals == 1 && !$0.displayUp && !$0.onStage },
      "in every order the window gets home and the withdrawal removes the display once")
let settledWithStop = runs(optOutThenStopOrders, .takenInTheOptOutCall)
check(settledWithStop.count >= 1_000, "the model runs every order of Stop arriving during that withdrawal (\(settledWithStop.count))")
check(settledWithStop.allSatisfy { !$0.removedUnderWindow && !$0.removedByPrepare },
      "Stop during the withdrawal never removes the display under the window")
check(settledWithStop.allSatisfy { $0.removals == 1 && !$0.displayUp && !$0.onStage },
      "with Stop in any order the display is removed exactly once, after the window is home")
check(runs(optOutOrders, .copiedFromPrepare, .removesAtOnce).contains { $0.removedUnderWindow && $0.removedByPrepare },
      "the model sees the fault of a withdrawal that copies the prepare's token")
check(runs(optOutOrders, .takenWhenTheTaskRuns, .removesAtOnce).contains { $0.removedUnderWindow && $0.removedByPrepare },
      "the model sees the fault of a token taken only once the task runs")
// A pause, or a lock reading ahead of its handler, cancels the prepare and takes no token. The prepare
// still holds the release: its own way out sends the window home and waits, as every other one does.
let prepareWaitSteps: [StageStep] = [.prepareWakes, .prepareLooks, .prepareLooks]
let canceledAlone = runs(interleavings([prepareWaitSteps, [.commit]]), .takenWhenTheTaskRuns)
check(canceledAlone.count >= 3, "the model runs every order of a prepare canceled with its token still its own (\(canceledAlone.count))")
check(canceledAlone.allSatisfy { !$0.removedUnderWindow && $0.removals == 1 && !$0.displayUp && !$0.onStage },
      "a prepare canceled by a pause removes its display once, only after the window is home")
check(runs(interleavings([prepareWaitSteps, [.commit]]), .takenWhenTheTaskRuns, .removesAtOnce)
        .contains { $0.removedUnderWindow && $0.removedByPrepare },
      "the model sees the fault of a canceled prepare that removes the display in the step that sent the window home")
let canceledThenStop = runs(interleavings([prepareWaitSteps, [.commit], stopSteps]), .takenWhenTheTaskRuns)
check(canceledThenStop.count >= 50, "the model runs every order of Stop arriving while the canceled prepare waits (\(canceledThenStop.count))")
check(canceledThenStop.allSatisfy { !$0.removedUnderWindow && $0.removals == 1 && !$0.displayUp && !$0.onStage },
      "Stop in any order with a canceled prepare: the display goes once, after the window is home")
check(canceledThenStop.contains { $0.restoreSent && !$0.removedByPrepare } && canceledThenStop.contains { $0.removedByPrepare },
      "the model reaches Stop taking the release from a prepare that is waiting, and a prepare that finishes first")
let canceledAndWithdrawn = runs(interleavings([prepareWaitSteps, withdrawalSteps, [.commit]]), .takenWhenTheTaskRuns)
check(canceledAndWithdrawn.count >= 50
        && canceledAndWithdrawn.allSatisfy { !$0.removedUnderWindow && $0.removals == 1 && !$0.displayUp && !$0.onStage },
      "a withdrawal that takes the token at any point of the canceled prepare's wait: one removal, after the window is home")
// Whose withdrawal it is. A restore that is restarting capture holds no display; the display on the
// stage has one withdrawal, taken once, parked when its holder may not run it, and taken over with
// the same token by the next one who may.
check(HeadlessWindowPolicy.claimWithdrawal(hold: .none, sameGeneration: false) == .take,
      "a display no withdrawal holds is claimed, whatever restore is restarting capture")
check(HeadlessWindowPolicy.claimWithdrawal(hold: .parked, sameGeneration: true) == .adopt,
      "a parked withdrawal of the same grant is taken over with the token it took")
check(HeadlessWindowPolicy.claimWithdrawal(hold: .parked, sameGeneration: false) == .take,
      "another grant's parked withdrawal does not keep this display")
check(HeadlessWindowPolicy.claimWithdrawal(hold: .running, sameGeneration: true) == .leave,
      "a withdrawal someone is inside keeps its token")
check(HeadlessWindowPolicy.withdrawalIsLive(sameDisplay: true, sameDisplayGeneration: true, tokenCurrent: true),
      "a withdrawal is live while it names the stage's display and holds its token")
check(!HeadlessWindowPolicy.withdrawalIsLive(sameDisplay: true, sameDisplayGeneration: true, tokenCurrent: false),
      "a withdrawal whose token Stop or a new prepare took no longer has the display")
check(!HeadlessWindowPolicy.withdrawalIsLive(sameDisplay: false, sameDisplayGeneration: true, tokenCurrent: true)
        && !HeadlessWindowPolicy.withdrawalIsLive(sameDisplay: true, sameDisplayGeneration: false, tokenCurrent: true),
      "a withdrawal does not outlive the display it was claimed for")
check(HeadlessWindowPolicy.placeHold(.none) == .proceed && HeadlessWindowPolicy.placeHold(.running) == .wait
        && HeadlessWindowPolicy.placeHold(.parked) == .restore,
      "a placement waits for a withdrawal in its waits and runs a parked one itself")
check(HeadlessWindowPolicy.withdrawalPending(restoreGeneration: nil, shareGeneration: restoring, hold: .running),
      "capture recovery waits for a withdrawal of its grant that someone is inside")
check(!HeadlessWindowPolicy.withdrawalPending(restoreGeneration: nil, shareGeneration: restoring, hold: .parked),
      "capture recovery does not wait for a parked withdrawal: its own placement runs it")
check(HeadlessWindowPolicy.canceledPrepareContinues(current: true, siblingSwitch: false, permitsDisplay: false, withdrawalClaimed: false),
      "a prepare canceled by turning staging off goes on in place")
check(HeadlessWindowPolicy.canceledPrepareContinues(current: true, siblingSwitch: false, permitsDisplay: true, withdrawalClaimed: true),
      "a prepare whose release a withdrawal took goes on in place, also when staging is back on")
check(!HeadlessWindowPolicy.canceledPrepareContinues(current: false, siblingSwitch: false, permitsDisplay: false, withdrawalClaimed: true),
      "a prepare canceled by Stop, a lock or a lost recipient still ends")
check(!HeadlessWindowPolicy.canceledPrepareContinues(current: true, siblingSwitch: true, permitsDisplay: false, withdrawalClaimed: true),
      "a prepare canceled by a sibling switch still ends")
check(!HeadlessWindowPolicy.canceledPrepareContinues(current: true, siblingSwitch: false, permitsDisplay: true, withdrawalClaimed: false),
      "a prepare superseded with staging on and no withdrawal is still a stop")
check(HeadlessWindowPolicy.startRepeatsInPlace(hold: .parked) && HeadlessWindowPolicy.startRepeatsInPlace(hold: .running)
        && !HeadlessWindowPolicy.startRepeatsInPlace(hold: .none),
      "a start whose capture came up during a withdrawal goes round again, and otherwise goes live")
check(HeadlessWindowPolicy.restoreTurn(hold: .parked, held: true, consent: true, installedIsCurrent: true, resumeOwed: true) == .again,
      "a withdrawal parked during a restore's restart is that restore's next turn, not a stop")
check(HeadlessWindowPolicy.restoreTurn(hold: .parked, held: true, consent: false, installedIsCurrent: false, resumeOwed: true) == .leave,
      "a restore without consent leaves a parked withdrawal parked")
check(HeadlessWindowPolicy.restoreTurn(hold: .running, held: true, consent: true, installedIsCurrent: true, resumeOwed: true) == .leave,
      "a restore leaves the share to whoever is inside its withdrawal")
check(HeadlessWindowPolicy.restoreTurn(hold: .none, held: true, consent: true, installedIsCurrent: false, resumeOwed: true) == .again,
      "a restore whose epoch a pause cleared or another restart took tries again while the resume is owed")
check(HeadlessWindowPolicy.restoreTurn(hold: .none, held: true, consent: false, installedIsCurrent: false, resumeOwed: true) == .leave,
      "a restore does not restart capture without consent")
check(HeadlessWindowPolicy.restoreTurn(hold: .none, held: true, consent: true, installedIsCurrent: false, resumeOwed: false) == .leave,
      "a restore does not restart a share that is already live")
check(HeadlessWindowPolicy.restoreTurn(hold: .none, held: true, consent: true, installedIsCurrent: true, resumeOwed: true) == .stop,
      "only a restart that failed as the current one stops the share")
check(HeadlessWindowPolicy.foregroundResume(grantLive: true, generationHeld: true, resumeOwed: false) == .restart,
      "a live grant restarts at the foreground as before")
check(HeadlessWindowPolicy.foregroundResume(grantLive: false, generationHeld: true, resumeOwed: true) == .finishWithdrawal,
      "a reserved grant whose delivery a withdrawal suspended finishes that withdrawal at the foreground")
check(HeadlessWindowPolicy.foregroundResume(grantLive: false, generationHeld: true, resumeOwed: false) == .ended,
      "a grant whose capture ended for another reason while away still ends")
check(HeadlessWindowPolicy.foregroundResume(grantLive: false, generationHeld: false, resumeOwed: true) == .ended,
      "a revoked grant is not resumed for a withdrawal it once owed")

// The handoff, run. Every flow below is the coordinator's, cut at its waits, and every decision in it is
// the policy's own. The explorer takes every order of the flows' steps, the user's events and the window
// server's commit of a move, and follows each to its end.
let modelIDs = (0..<512).map { _ in UUID() }
let modelFrame = CGRect(x: 40, y: 60, width: 800, height: 600)
struct ModelRules: Hashable {
    var claimPerDisplay = true       // false: a restore that is restarting capture blocks the claim (9fa0d020)
    var parks = true                 // false: a claim whose holder may not run is dropped
    var foregroundFinishes = true    // false: the foreground needs a live grant (9fa0d020)
    var prepareContinues = true      // false: a prepare canceled by opt-out refuses the pick (9fa0d020)
    var abandonWaits = true          // false: a canceled prepare removes its display as it sends the window home (e717c252)
    var foregroundReadsAfter = true  // false: the foreground reads the window before its withdrawal has settled (e717c252)
    var lookupOwnsStage = true       // false: a full-screen prepare returns its stage without the token (e717c252)
}
struct MClaim: Hashable { var holder: Int; var token: Int; var display: Int; var hadPlacement: Bool }
enum MCaller: Hashable { case driver, placement, stop }
enum MPC: Hashable {
    case enter(MClaim?)                        // a restore's task, before it runs
    case refit                                 // the foreground's ordinary restart, before it runs
    case leftFullScreen(MClaim, MCaller)       // inside a withdrawal, after its first wait
    case homeWait(MClaim, MCaller)             // releaseOwnedHome's wait for the window to leave
    case drained                               // a restart or a start, after capture.stop
    case placeWait                             // a placement waiting for a withdrawal someone is inside
    case prepare(token: Int, claimsAt: Int)    // stage.prepare's settle, the window already on its display
    case abandonWait(token: Int, claimsAt: Int) // a canceled prepare's own way out: releaseOwnedHome under its token
    case pipeline                              // startPipeline's wait for the first frame
    case done
}
enum MRole: Hashable { case restore, start, refit, stop }
struct MFlow: Hashable { var role: MRole; var pc: MPC; var epoch = 0; var installsOwn = false }
enum MEvent: Hashable { case optOut, optIn, pause, foreground, stop }
struct World: Hashable {
    var rules = ModelRules()
    var display: Int? = nil, displays = 0, token = 0, tokens = 0
    var placement = false, onStage = false, moveSent = false
    var books: Int? = nil                                          // headlessDisplayGeneration
    var hold: MClaim? = nil, holdRunning = false, holders = 0, claims = 0
    var restoreOwner: Int? = nil
    var resumeOwed = false, foregroundOwed = false
    var permitted = true, paused = false, switching = false, held = true
    var live = false, interrupted = false, pubEpoch = 0, epoch = 0, epochs = 0
    var removals = 0, removedUnderWindow = false, removedByPrepare = false
    var endedByFlow = false, aborted = false
    var fullScreen = false                                         // the staged window is in a full-screen Space
    var acceptedRetired = false                                    // a prepare handed off a stage whose token had moved
    var flows: [MFlow] = []
    var events: [MEvent] = []

    var consent: Bool { held && !paused && !switching }            // restoreSuspendedStageInPlace
    var withdrawConsent: Bool { held && !paused }                  // withdrawOwnedStage
    var owned: Bool { display != nil && books == display }
    /// A full-screen window is on no list while a withdrawal takes it out of its Space (`leaveFullScreenIfNeeded`).
    var betweenSpaces: Bool {
        fullScreen && flows.contains { if case .leftFullScreen = $0.pc { return true } else { return false } }
    }
    func current(_ i: Int) -> Bool {
        switch flows[i].role {
        case .start: return held
        case .restore: return consent
        case .refit: return consent && live
        case .stop: return false
        }
    }
    func isLive(_ c: MClaim) -> Bool {
        HeadlessWindowPolicy.withdrawalIsLive(sameDisplay: display == c.display, sameDisplayGeneration: books == c.display,
                                              tokenCurrent: token == c.token)
    }
    mutating func holdState() -> HeadlessWindowPolicy.WithdrawalHold {          // headlessWithdrawalHold
        guard let c = hold else { return .none }
        if holdRunning { return .running }
        guard isLive(c) else { hold = nil; return .none }
        return .parked
    }
    mutating func claim() -> MClaim? {                                           // claimHeadlessWithdrawal
        guard owned, let d = display else { return nil }
        if !rules.claimPerDisplay, restoreOwner != nil { return nil }
        let liveHold = hold.flatMap { isLive($0) ? $0 : nil }
        let state: HeadlessWindowPolicy.WithdrawalHold = liveHold == nil ? .none : (holdRunning ? .running : .parked)
        holders += 1
        let c: MClaim
        switch HeadlessWindowPolicy.claimWithdrawal(hold: state, sameGeneration: liveHold != nil) {
        case .leave: return nil
        case .adopt:
            guard let parked = liveHold else { return nil }
            c = MClaim(holder: holders, token: parked.token, display: parked.display, hadPlacement: parked.hadPlacement)
        case .take:
            tokens += 1
            token = tokens
            c = MClaim(holder: holders, token: token, display: d, hadPlacement: placement)
        }
        hold = c
        holdRunning = true
        claims += 1
        resumeOwed = true
        return c
    }
    mutating func park(_ c: MClaim?) {                                           // parkHeadlessWithdrawal
        guard let c, hold?.holder == c.holder else { return }
        if rules.parks { holdRunning = false } else { hold = nil; holdRunning = false }
    }
    mutating func releaseWindow() {
        guard placement else { return }
        placement = false
        if onStage { moveSent = true }
    }
    mutating func destroy(byPrepare: Bool = false) {
        guard display != nil else { return }
        display = nil
        removals += 1
        if onStage { removedUnderWindow = true; onStage = false; moveSent = false }
        if byPrepare { removedByPrepare = true }
    }
    func holds(_ c: MClaim) -> Bool {
        HeadlessWindowPolicy.holdsTransferredRelease(stopToken: modelIDs[c.token], stageToken: modelIDs[token],
                                                     sameObject: display == c.display)
            && (!c.hadPlacement || placement)
    }
    func mayDestroy(_ c: MClaim) -> Bool {
        HeadlessWindowPolicy.mayDestroyWhileWaiting(stopToken: modelIDs[c.token], stageToken: modelIDs[token],
                                                    sameObject: display == c.display, placementClear: !placement)
    }
    mutating func settled() { resumeOwed = false; foregroundOwed = false }       // headlessResumeSettled
    mutating func stopShare(byFlow: Bool) {                                      // stopScopedShare
        guard held else { return }
        held = false; live = false; interrupted = true; pubEpoch = 0
        hold = nil; holdRunning = false; resumeOwed = false; foregroundOwed = false
        if byFlow { endedByFlow = true }
        if let d = display, books == d {                                         // releaseOwnedStageAfterStop
            tokens += 1
            token = tokens
            flows.append(MFlow(role: .stop, pc: .leftFullScreen(
                MClaim(holder: 0, token: token, display: d, hadPlacement: placement), .stop)))
        }
    }
    mutating func abort(_ i: Int) {                                              // a start's abort()
        if held { aborted = true; stopShare(byFlow: true) }
        switching = false
        flows[i].pc = .done
    }
    mutating func finishRestore(_ i: Int) {
        if restoreOwner == i { restoreOwner = nil }
        flows[i].pc = .done
    }
    mutating func enter(_ i: Int, _ claimed: MClaim?) {                          // restoreSuspendedStageInPlace
        guard consent, HeadlessWindowPolicy.claimRestoreOwner(existing: restoreOwner.map { modelIDs[$0] }) else {
            park(claimed)
            flows[i].pc = .done
            return
        }
        restoreOwner = i
        turn(i, claimed)
    }
    mutating func turn(_ i: Int, _ given: MClaim?) {
        var mine = given
        if mine == nil {
            switch holdState() {
            case .running: finishRestore(i); return
            case .parked: mine = claim()
            case .none: break
            }
        }
        if let mine { beginWithdrawal(mine, .driver, i) } else { resume(i) }
    }
    mutating func resume(_ i: Int) {
        guard resumeOwed, consent else { finishRestore(i); return }
        // The foreground's reading, made here: after every withdrawal of this turn has returned.
        if foregroundOwed, HeadlessWindowPolicy.resumeBounds(live: betweenSpaces ? nil : modelFrame) == nil {
            finishRestore(i)
            stopShare(byFlow: true)                                              // "resume.windowBounds"
            return
        }
        beginRestart(i)
    }
    mutating func beginRestart(_ i: Int) {                                       // restartScopedCapture, to its drain
        epochs += 1
        epoch = epochs
        flows[i].epoch = epoch
        flows[i].installsOwn = false
        flows[i].pc = .drained
    }
    mutating func beginWithdrawal(_ c: MClaim, _ who: MCaller, _ i: Int) {       // runHeadlessWithdrawal
        guard holds(c) else { endWithdrawal(c, who, i); return }
        flows[i].pc = .leftFullScreen(c, who)
    }
    mutating func endWithdrawal(_ c: MClaim, _ who: MCaller, _ i: Int) {
        if hold?.holder == c.holder { hold = nil; holdRunning = false }
        let released = display == nil
        if released, token == c.token, books == c.display { books = nil }
        switch who {
        case .stop:
            if released, books == c.display { books = nil }
            flows[i].pc = .done
        case .driver:
            guard HeadlessWindowPolicy.mayResumeInPlace(shareCurrent: held, generationHeld: held, consent: consent,
                                                        displayReleased: released) else { finishRestore(i); return }
            resume(i)
        case .placement:
            guard HeadlessWindowPolicy.mayResumeInPlace(shareCurrent: held, generationHeld: held, consent: withdrawConsent,
                                                        displayReleased: released) else { placementFailed(i); return }
            flows[i].installsOwn = flows[i].role != .start
            startPipeline(i)
        }
    }
    mutating func placementFailed(_ i: Int) {
        if flows[i].role == .start { abort(i) } else { restartEnded(i, false) }
    }
    mutating func placeTop(_ i: Int) {                                           // placeApprovedWindowIfHeadless
        if current(i) {
            switch HeadlessWindowPolicy.placeHold(holdState()) {
            case .wait: flows[i].pc = .placeWait; return
            case .restore: withdrawOwned(i); return
            case .proceed: break
            }
        }
        switch HeadlessWindowPolicy.placeEntry(current: current(i), permitsDisplay: permitted) {
        case .cancelled:
            placementFailed(i)
        case .inPlace:
            if HeadlessWindowPolicy.retryWaitsForOwnedRelease(ownsDisplay: owned) { withdrawOwned(i) } else { startPipeline(i) }
        case .consider:
            if owned, placement { startPipeline(i); return }                     // the stage this share already has
            tokens += 1
            token = tokens
            if display == nil { displays += 1; display = displays }
            books = display
            placement = true; onStage = true; moveSent = false
            flows[i].pc = .prepare(token: token, claimsAt: claims)
        }
    }
    mutating func withdrawOwned(_ i: Int) {                                      // withdrawOwnedStage
        guard owned else { placementFailed(i); return }
        live = false; interrupted = true; pubEpoch = 0
        guard withdrawConsent, let c = claim() else { placementFailed(i); return }
        beginWithdrawal(c, .placement, i)
    }
    mutating func prepareWakes(_ i: Int, _ mine: Int, _ claimsAt: Int) {
        if current(i), permitted {
            if token == mine { startPipeline(i); return }
            if !rules.lookupOwnsStage {                                          // the full-screen return, liveness alone
                acceptedRetired = true
                startPipeline(i)
                return
            }
        }
        if HeadlessWindowPolicy.prepareMayDestroy(prepareToken: modelIDs[mine], stageToken: modelIDs[token]),   // abandonAttempt
           HeadlessWindowPolicy.mayReleaseAcquired(attemptToken: modelIDs[mine], stageToken: modelIDs[token],
                                                   sameObject: display != nil, sameGeneration: true, sameWindow: true) {
            releaseWindow()
            if rules.abandonWaits {
                flows[i].pc = .abandonWait(token: mine, claimsAt: claimsAt)
                return
            }
            destroy(byPrepare: true)
            books = nil
        }
        afterAbandon(i, claimsAt)
    }
    func abandonMayDestroy(_ mine: Int) -> Bool {
        HeadlessWindowPolicy.mayDestroyWhileWaiting(stopToken: modelIDs[mine], stageToken: modelIDs[token],
                                                    sameObject: display != nil, placementClear: !placement)
    }
    mutating func abandonWaited(_ i: Int, _ mine: Int, _ claimsAt: Int) {
        if abandonMayDestroy(mine), !onStage {
            destroy()
            books = nil
        }
        afterAbandon(i, claimsAt)
    }
    mutating func afterAbandon(_ i: Int, _ claimsAt: Int) {
        if rules.prepareContinues,
           HeadlessWindowPolicy.canceledPrepareContinues(current: current(i), siblingSwitch: false, permitsDisplay: permitted,
                                                         withdrawalClaimed: claims != claimsAt) {
            placeTop(i)
        } else {
            placementFailed(i)
        }
    }
    mutating func startPipeline(_ i: Int) {          // the caller's last check, then bindCapture, with no wait between
        if flows[i].role == .start {
            epochs += 1
            flows[i].epoch = epochs
        } else {
            let mayStart = flows[i].role == .restore || flows[i].installsOwn ? held && !paused : current(i)
            guard mayStart, epoch == flows[i].epoch else { restartEnded(i, false); return }
        }
        epoch = flows[i].epoch
        pubEpoch = epoch
        interrupted = false
        flows[i].pc = .pipeline
    }
    mutating func pipelineUp(_ i: Int) {
        let flow = flows[i]
        if flow.role == .start {                                                 // performScopedGrant, after the pipeline
            guard held else { abort(i); return }
            if HeadlessWindowPolicy.startRepeatsInPlace(hold: holdState()) { flows[i].pc = .drained; return }
            guard !interrupted else { abort(i); return }                         // publication.activate(startup)
            live = true
            settled()
            switching = false
            flows[i].pc = .done
            return
        }
        var restarted = (flow.installsOwn ? held && !paused : current(i)) && epoch == flow.epoch
        if restarted, flow.installsOwn {
            restarted = pubEpoch == flow.epoch && !interrupted                   // activateCapture
            if restarted { live = true; settled() }
        }
        restartEnded(i, restarted)
    }
    mutating func restartEnded(_ i: Int, _ restarted: Bool) {
        let flow = flows[i]
        guard flow.role == .restore else { flows[i].pc = .done; return }
        if flow.epoch != 0,
           HeadlessWindowPolicy.mayActivateInstalled(restarted: restarted, epochMatches: epoch == flow.epoch,
                                                     consent: consent, frameReady: restarted),
           pubEpoch == flow.epoch, !interrupted {
            live = true
            settled()
            finishRestore(i)
            return
        }
        switch HeadlessWindowPolicy.restoreTurn(hold: holdState(), held: held, consent: consent,
                                                installedIsCurrent: held && flow.epoch != 0 && epoch == flow.epoch,
                                                resumeOwed: resumeOwed) {
        case .again: turn(i, nil)
        case .leave: finishRestore(i)
        case .stop: finishRestore(i); stopShare(byFlow: true)
        }
    }
    func enabled(_ i: Int) -> Bool {
        switch flows[i].pc {
        case .done: return false
        case .homeWait(let c, _): return !mayDestroy(c) || !onStage
        case .abandonWait(let mine, _): return !abandonMayDestroy(mine) || !onStage
        case .placeWait: return !(hold != nil && holdRunning)
        default: return true
        }
    }
    mutating func step(_ i: Int) {
        let flow = flows[i]
        switch flow.pc {
        case .enter(let claimed): enter(i, claimed)
        case .refit:
            guard held, !paused else { flows[i].pc = .done; return }
            beginRestart(i)
        case .leftFullScreen(let c, let who):
            guard holds(c), c.hadPlacement || !placement else { endWithdrawal(c, who, i); return }
            releaseWindow()
            flows[i].pc = .homeWait(c, who)
        case .homeWait(let c, let who):
            if mayDestroy(c), !onStage { destroy() }
            endWithdrawal(c, who, i)
        case .drained:
            if flow.role == .start {
                guard held else { abort(i); return }
            } else {
                guard current(i), epoch == flow.epoch else { restartEnded(i, false); return }
            }
            placeTop(i)
        case .placeWait: placeTop(i)
        case .prepare(let mine, let claimsAt): prepareWakes(i, mine, claimsAt)
        case .abandonWait(let mine, let claimsAt): abandonWaited(i, mine, claimsAt)
        case .pipeline: pipelineUp(i)
        case .done: break
        }
    }
    mutating func apply(_ event: MEvent) {
        switch event {
        case .optOut:                                                            // setTarget, in one call
            permitted = false
            guard held, owned else { return }
            live = false; interrupted = true; pubEpoch = 0
            let claimed = claim()
            flows.append(MFlow(role: .restore, pc: .enter(claimed)))
        case .optIn:
            permitted = true
        case .pause:                                                             // pauseScopedShareForBackground
            guard held, !paused else { return }
            paused = true
            foregroundOwed = false
            epoch = 0
        case .foreground:                                                        // resumeScopedShareFromBackground
            guard held, paused else { return }
            paused = false
            let verdict = rules.foregroundFinishes
                ? HeadlessWindowPolicy.foregroundResume(grantLive: live, generationHeld: held, resumeOwed: resumeOwed)
                : (live ? .restart : .ended)
            switch verdict {
            case .ended: stopShare(byFlow: true)
            case .finishWithdrawal:
                if !rules.foregroundReadsAfter, betweenSpaces {                  // the bounds, required at once
                    stopShare(byFlow: true)
                    return
                }
                foregroundOwed = true
                flows.append(MFlow(role: .restore, pc: .enter(nil)))
            case .restart:
                flows.append(MFlow(role: .refit, pc: .refit))
            }
        case .stop:
            stopShare(byFlow: false)
        }
    }
    var finished: Bool { events.isEmpty && flows.allSatisfy { $0.pc == .done } }
    /// Sharing in place: the window home, each display made removed once, nothing owed.
    var resumedInPlace: Bool {
        live && held && !endedByFlow && !aborted && display == nil && !onStage && removals == displays
            && hold == nil && restoreOwner == nil && !resumeOwed && !foregroundOwed && !switching
    }
    /// Sharing, in place or on a stage it owns, with nothing owed.
    var sharing: Bool {
        live && held && !endedByFlow && !aborted && hold == nil && restoreOwner == nil && !resumeOwed && !foregroundOwed
            && (display == nil ? !onStage && removals == displays
                               : owned && placement && onStage && removals == displays - 1)
    }
    /// Stopped by the user: the window home and every display made removed once.
    var stoppedClean: Bool {
        !live && !held && !endedByFlow && !aborted && display == nil && !onStage && removals == displays
            && hold == nil && restoreOwner == nil && !resumeOwed
    }
}
struct Explored {
    var states: [World] = []
    var ends: [World] = []
    var stuck = 0          // states from which no finished end can be reached: a deadlock or a spin
    var complete = true
    var faults: Bool { states.contains { $0.removedUnderWindow || $0.removedByPrepare || $0.acceptedRetired } }
}
var modelRuns = 0, modelStates = 0, modelEnds = 0
func explore(_ start: World, limit: Int = 300_000) -> Explored {
    var out = Explored()
    defer { modelRuns += 1; modelStates += out.states.count; modelEnds += out.ends.count }
    var index = [start: 0]
    var next: [[Int]] = [[]]
    out.states = [start]
    var head = 0
    while head < out.states.count {
        let w = out.states[head]
        var following: [World] = []
        for i in w.flows.indices where w.enabled(i) { var v = w; v.step(i); following.append(v) }
        if let event = w.events.first { var v = w; v.events.removeFirst(); v.apply(event); following.append(v) }
        if w.moveSent { var v = w; v.onStage = false; v.moveSent = false; following.append(v) }
        for v in following {
            if let known = index[v] { next[head].append(known); continue }
            guard out.states.count < limit else { out.complete = false; continue }
            index[v] = out.states.count
            next[head].append(out.states.count)
            out.states.append(v)
            next.append([])
        }
        head += 1
    }
    var before: [[Int]] = Array(repeating: [], count: out.states.count)
    for (from, list) in next.enumerated() { for to in list { before[to].append(from) } }
    var reaches = Array(repeating: false, count: out.states.count)
    var queue: [Int] = []
    for (n, list) in next.enumerated() where list.isEmpty {
        out.ends.append(out.states[n])
        if out.states[n].finished { reaches[n] = true; queue.append(n) }
    }
    while let n = queue.popLast() { for from in before[n] where !reaches[from] { reaches[from] = true; queue.append(from) } }
    out.stuck = reaches.filter { !$0 }.count
    return out
}
func liveOnStage(_ events: [MEvent], _ rules: ModelRules = ModelRules()) -> World {
    var w = World()
    w.rules = rules
    w.display = 1; w.displays = 1; w.token = 1; w.tokens = 1
    w.placement = true; w.onStage = true; w.books = 1
    w.live = true; w.pubEpoch = 1; w.epoch = 1; w.epochs = 1
    w.events = events
    return w
}
func starting(_ events: [MEvent], _ rules: ModelRules = ModelRules()) -> World {
    var w = World()
    w.rules = rules
    w.switching = true
    w.flows = [MFlow(role: .start, pc: .drained)]
    w.events = events
    return w
}
func sound(_ run: Explored) -> Bool { run.complete && run.stuck == 0 && !run.faults && !run.ends.isEmpty }
var oldClaim = ModelRules(); oldClaim.claimPerDisplay = false
var oldForeground = ModelRules(); oldForeground.foregroundFinishes = false
var oldPrepare = ModelRules(); oldPrepare.prepareContinues = false
var dropsClaim = ModelRules(); dropsClaim.parks = false
var oldAbandon = ModelRules(); oldAbandon.abandonWaits = false
var oldForegroundRead = ModelRules(); oldForegroundRead.foregroundReadsAfter = false
var oldLookup = ModelRules(); oldLookup.lookupOwnsStage = false
func inAbandonWait(_ w: World) -> Bool {
    w.flows.contains { if case .abandonWait = $0.pc { return true } else { return false } }
}
func fullScreenOnStage(_ events: [MEvent], _ rules: ModelRules = ModelRules()) -> World {
    var w = liveOnStage(events, rules)
    w.fullScreen = true
    return w
}

// One opt-out.
let once = explore(liveOnStage([.optOut]))
check(sound(once) && once.ends.allSatisfy(\.resumedInPlace),
      "one opt-out: in every order the window goes home, the display goes once and the share resumes in place (\(once.states.count) states)")
// Off, on and off again, at every point of the first restore, its restart and the new prepare's settle.
let again = explore(liveOnStage([.optOut, .optIn, .optOut]))
check(sound(again), "a second opt-out: in no order is a display removed under the window or by the canceled prepare (\(again.states.count) states)")
check(again.ends.allSatisfy(\.resumedInPlace),
      "a second opt-out: every order ends sharing in place with each display made removed once")
check(again.states.contains { $0.displays == 2 && $0.restoreOwner != nil && $0.hold != nil && $0.token == $0.hold?.token }
        && again.ends.contains { $0.displays == 2 && $0.removals == 2 },
      "the model reaches a second opt-out that claims the display a restore's restart made, while that restore still restarts")
check(again.states.contains { w in w.hold != nil && !w.holdRunning && w.restoreOwner != nil },
      "the model reaches a withdrawal parked for the restore that is at work")
let third = explore(liveOnStage([.optOut, .optIn, .optOut, .optIn]))
check(sound(third) && third.ends.allSatisfy(\.sharing),
      "off, on, off, on: every order ends sharing, in place or on a stage it owns")
let fourth = explore(liveOnStage([.optOut, .optIn, .optOut, .optIn, .optOut]))
check(sound(fourth) && fourth.ends.allSatisfy(\.resumedInPlace),
      "a third opt-out: every order ends sharing in place (\(fourth.states.count) states)")
var oldClaimAndAbandon = oldClaim; oldClaimAndAbandon.abandonWaits = false
let blocked = explore(liveOnStage([.optOut, .optIn, .optOut], oldClaimAndAbandon))
check(blocked.states.contains { $0.removedByPrepare && $0.removedUnderWindow },
      "the model sees the fault of a claim that a restarting restore blocks: the canceled prepare removes the display under the window")
// Opt-out and the recipient in the background.
for (events, name) in [([MEvent.optOut, .pause, .foreground], "opt-out, then away and back"),
                       ([.pause, .optOut, .foreground], "opt-out while away"),
                       ([.pause, .foreground, .optOut], "opt-out after the return"),
                       ([.optOut, .pause, .foreground, .pause, .foreground], "opt-out, then away and back twice"),
                       ([.pause, .optOut, .foreground, .pause, .foreground], "opt-out while away, then away again")] {
    let run = explore(liveOnStage(events))
    check(sound(run) && run.ends.allSatisfy(\.resumedInPlace),
          "\(name): every order ends sharing in place, with the recipient's foreground served (\(run.states.count) states)")
    check(run.states.allSatisfy { w in !(w.paused && w.hold != nil) || (w.hold?.token == w.token && w.hold?.display == w.display) },
          "\(name): while the recipient is away the withdrawal keeps the display and the token it took")
}
let away = explore(liveOnStage([.pause, .optOut, .foreground]))
check(away.states.contains { w in w.paused && w.hold != nil && !w.holdRunning && w.resumeOwed && w.display != nil },
      "the model reaches a withdrawal parked while the recipient is away, the display still up")
check(explore(liveOnStage([.optOut, .pause, .foreground], oldForeground)).ends.contains(where: \.endedByFlow)
        && explore(liveOnStage([.pause, .optOut, .foreground], oldForeground)).ends.contains(where: \.endedByFlow),
      "the model sees the fault of a foreground that needs a live grant: the share ends and the viewer is sent to the picker")
// A pause while a restart's prepare settles on a new display. Nobody takes the token: the prepare's own
// way out waits for the window before the display goes, and the foreground restarts the share.
let pausedSettle = explore(liveOnStage([.optOut, .optIn, .pause, .foreground]))
check(sound(pausedSettle) && pausedSettle.ends.allSatisfy(\.sharing),
      "a pause during a prepare's settle: in no order does the display go under the window, and every order ends sharing (\(pausedSettle.states.count) states)")
check(pausedSettle.states.contains { w in w.paused && inAbandonWait(w) && w.display != nil && w.onStage },
      "the model reaches a prepare canceled by a pause, waiting with its window still on the display")
check(explore(liveOnStage([.optOut, .optIn, .pause, .foreground], oldAbandon)).states.contains { $0.removedUnderWindow && $0.removedByPrepare },
      "the model sees the fault of a canceled prepare that keeps the token: the display goes under the window")
let pausedTwice = explore(liveOnStage([.optOut, .optIn, .pause, .foreground, .pause, .foreground]))
check(sound(pausedTwice) && pausedTwice.ends.allSatisfy(\.sharing),
      "away and back twice across a prepare's settle: every order ends sharing")
let pausedThenOut = explore(liveOnStage([.optOut, .optIn, .pause, .optOut, .foreground]))
check(sound(pausedThenOut) && pausedThenOut.ends.allSatisfy(\.resumedInPlace),
      "an opt-out that meets a canceled prepare's wait: every order ends sharing in place")
// The recipient returns while a withdrawal takes a full-screen window out of its Space. The window is on
// no list then: the request is recorded, and the window is read once the withdrawal has brought it home.
for (events, name) in [([MEvent.optOut, .pause, .foreground], "full screen: opt-out, then away and back"),
                       ([.pause, .optOut, .foreground], "full screen: opt-out while away"),
                       ([.optOut, .pause, .foreground, .pause, .foreground], "full screen: away and back twice")] {
    let run = explore(fullScreenOnStage(events))
    check(sound(run) && run.ends.allSatisfy(\.resumedInPlace),
          "\(name): every order ends sharing in place (\(run.states.count) states)")
}
check(explore(fullScreenOnStage([.optOut, .pause, .foreground])).states.contains { $0.betweenSpaces && $0.foregroundOwed && $0.held },
      "the model reaches a foreground recorded while the window is between Spaces")
check(explore(fullScreenOnStage([.optOut, .pause, .foreground], oldForegroundRead)).ends.contains(where: \.endedByFlow),
      "the model sees the fault of a foreground that reads the window at once: a resumable share ends during the full-screen exit")
// Opt-out during the first start of a valid pick.
let firstStart = explore(starting([.optOut]))
check(sound(firstStart) && firstStart.ends.allSatisfy(\.resumedInPlace) && !firstStart.states.contains(where: \.aborted),
      "opt-out during a start: in every order the pick goes live in place, never aborted (\(firstStart.states.count) states)")
check(firstStart.states.contains { w in w.switching && w.hold != nil && !w.holdRunning }
        && firstStart.states.contains { w in w.switching && w.hold != nil && w.flows[0].pc == .pipeline },
      "the model reaches an opt-out parked for a start, during its prepare and with its capture already up on the stage")
let startAgain = explore(starting([.optOut, .optIn]))
check(sound(startAgain) && startAgain.ends.allSatisfy(\.sharing) && !startAgain.states.contains(where: \.aborted),
      "off and on during a start: every order ends sharing, never aborted")
let startTwice = explore(starting([.optOut, .optIn, .optOut]))
check(sound(startTwice) && startTwice.ends.allSatisfy(\.resumedInPlace) && !startTwice.states.contains(where: \.aborted),
      "off, on and off during a start: every order ends sharing in place, never aborted")
check(explore(starting([.optOut], oldPrepare)).ends.contains(where: \.aborted),
      "the model sees the fault of a canceled prepare that refuses: the valid pick is aborted")
check(explore(starting([.optOut], dropsClaim)).ends.contains(where: \.aborted),
      "the model sees the fault of a claim dropped instead of parked: a start whose capture is up on the stage is aborted")
check(!startAgain.states.contains(where: \.acceptedRetired)
        && explore(starting([.optOut, .optIn], oldLookup)).states.contains(where: \.acceptedRetired),
      "the model sees the fault of a prepare that returns its stage after the token moved, and never reaches it with the check")
// Stop, in every order with all of the above.
for (world, name) in [(liveOnStage([.optOut, .stop]), "Stop after opt-out"),
                      (liveOnStage([.optOut, .optIn, .optOut, .stop]), "Stop after a second opt-out"),
                      (liveOnStage([.optOut, .pause, .stop]), "Stop while away after opt-out"),
                      (liveOnStage([.pause, .optOut, .foreground, .stop]), "Stop after the return"),
                      (liveOnStage([.optOut, .optIn, .pause, .stop]), "Stop while a canceled prepare waits"),
                      (fullScreenOnStage([.optOut, .pause, .foreground, .stop]), "Stop after a return during a full-screen exit"),
                      (starting([.optOut, .stop]), "Stop during a start after opt-out")] {
    let run = explore(world)
    check(sound(run) && run.ends.allSatisfy(\.stoppedClean),
          "\(name): in every order the window is home before each display goes, once, and nothing restarts (\(run.states.count) states)")
    check(run.states.allSatisfy { w in w.held || (!w.live && w.hold == nil && !w.resumeOwed) },
          "\(name): Stop leaves no withdrawal and no resume owed, and nothing live")
}
// #453 after a withdrawal: the loop of reacquireRecoveredWindow, its lookups handing out new objects.
func reacquired(sampled: CGRect, live: CGRect, crossing: Set<Int> = []) -> (object: Int, lookups: Int)? {
    var held = (object: 0, bounds: sampled)                 // object 0: the SCWindow from before the drain
    var lookedUpSince = false, lookups = 0, claims = 0
    while true {
        switch HeadlessWindowPolicy.recoveredWindow(sampled: held.bounds, live: live, shareFrame: live, lookedUpSince: lookedUpSince) {
        case .keep: return (held.object, lookups)
        case .refuse: return nil
        case .reacquire: break
        }
        guard lookups < 3 else { return nil }
        lookups += 1
        let claimsAtLookup = claims
        if crossing.contains(lookups) { claims += 1 }       // a withdrawal claimed during this lookup
        lookedUpSince = false
        if claims == claimsAtLookup { held = (lookups, live); lookedUpSince = true }
    }
}
check(HeadlessWindowPolicy.recoveredWindow(sampled: staged, live: staged, shareFrame: staged, lookedUpSince: false) == .reacquire,
      "a window that came home to the rectangle it was staged at is still looked up again")
check(HeadlessWindowPolicy.recoveredWindow(sampled: staged, live: staged, shareFrame: staged, lookedUpSince: true) == .keep,
      "the window ScreenCaptureKit listed after the withdrawal is the one captured")
check(HeadlessWindowPolicy.recoveredWindow(sampled: staged, live: home, shareFrame: home, lookedUpSince: false) == .reacquire
        && HeadlessWindowPolicy.recoveredWindow(sampled: staged, live: home, shareFrame: home, lookedUpSince: true) == .reacquire,
      "a window a withdrawal sent home is looked up again")
check(HeadlessWindowPolicy.recoveredWindow(sampled: home, live: home, shareFrame: home, lookedUpSince: true) == .keep,
      "the window looked up again at its home is the one captured")
check(HeadlessWindowPolicy.recoveredWindow(sampled: staged, live: home, shareFrame: staged, lookedUpSince: true) == .refuse,
      "a window that moved without the share's frame following is not adopted")
check(HeadlessWindowPolicy.recoveredWindow(sampled: staged, live: nil, shareFrame: staged, lookedUpSince: true) == .refuse,
      "a window that is gone after the drain is not captured from its old sample")
check(HeadlessWindowPolicy.recoveredWindow(sampled: .zero, live: .zero, shareFrame: .zero, lookedUpSince: true) == .refuse,
      "an empty live frame is not a window to capture")
if let same = reacquired(sampled: staged, live: staged) {
    check(same.object != 0 && same.lookups == 1, "unchanged bounds: recovery captures a window from one lookup made after the withdrawal")
} else {
    check(false, "unchanged bounds: recovery captures a window from one lookup made after the withdrawal")
}
if let moved = reacquired(sampled: staged, live: home) {
    check(moved.object != 0 && moved.lookups == 1, "moved home: recovery captures a window from one lookup made after the withdrawal")
} else {
    check(false, "moved home: recovery captures a window from one lookup made after the withdrawal")
}
if let crossed = reacquired(sampled: staged, live: staged, crossing: [1]) {
    check(crossed.object == 2 && crossed.lookups == 2, "a lookup a withdrawal crossed is made again")
} else {
    check(false, "a lookup a withdrawal crossed is made again")
}
check(reacquired(sampled: staged, live: staged, crossing: [1, 2, 3]) == nil,
      "recovery never captures a window from a lookup a withdrawal crossed")
// The same in the source: where the token is taken, who runs a withdrawal, and where recovery reads the window again.
func body(of source: String, from start: String, to end: String) -> String? {
    guard let a = source.range(of: start), let b = source.range(of: end, range: a.upperBound..<source.endIndex) else { return nil }
    return String(source[a.upperBound..<b.lowerBound])
}
func ordered(_ text: String?, _ parts: [String]) -> Bool {
    guard let text else { return false }
    var from = text.startIndex
    for part in parts {
        guard let hit = text.range(of: part, range: from..<text.endIndex) else { return false }
        from = hit.upperBound
    }
    return true
}
let optOut = body(of: coordinator, from: "if wasPermitted && !headlessWindowPermitted {", to: "// Share clipboard with devices")
check(ordered(optOut, ["publication.suspendDelivery(generation)", "let claimed = claimHeadlessWithdrawal(generation: generation)",
                       "Task { @MainActor", "restoreSuspendedStageInPlace(share, cause: .stop, claimed: claimed)"]),
      "opt-out takes the release in the call that canceled the prepare, before its task is scheduled")
check(ordered(optOut, ["guard let share else {", "self.parkHeadlessWithdrawal(claimed)"]),
      "an opt-out whose share is gone leaves its claim parked with its token")
let claimBody = body(of: coordinator, from: "private func claimHeadlessWithdrawal(generation: UUID)", to: "\n    }\n")
check(ordered(claimBody, ["liveHeadlessWithdrawal()", "HeadlessWindowPolicy.claimWithdrawal(", "case .leave:\n            return nil",
                          "token: parked.token)", "token: stage.takeReleaseOwnership())",
                          "headlessWithdrawal = (claim, true)", "headlessWithdrawalClaims += 1", "headlessResumeOwed = generation"])
        && claimBody?.contains("await") == false,
      "a claim keeps a parked token, takes a new one otherwise, and records itself, with no wait")
check(claimBody?.contains("headlessRestoreOwner") == false && claimBody?.contains("claimHeadlessRestore") == false,
      "a claim on the display does not ask which restore is restarting capture")
let releaseHomeBody = body(of: coordinator, from: "private func releaseHeadlessStageHome(", to: "\n    }\n")
check(ordered(releaseHomeBody, ["guard ownsHeadlessRelease(", "liveHeadlessWithdrawal() == nil",
                               "let token = attemptToken ?? stage.takeReleaseOwnership()",
                               "await stage.leaveFullScreenIfNeeded(", "guard holds() else { return }",
                               "await stage.releaseOwnedHome(", "token: token",
                               "guard stage.acquisitionToken == token else { return }"]),
      "cleanup keeps a proven attempt token or takes a fresh coordinator token, and respects an existing withdrawal")
check(coordinator.components(separatedBy: "claimHeadlessWithdrawal(generation:").count == 6,
      "opt-out, a returned screen, a retry's restore and a restore's next turn all claim the same way")
check(coordinator.contains("let claimed = self.claimHeadlessWithdrawal(generation: share.publication.generation)\n"
                           + "                    await self.restoreSuspendedStageInPlace(share, cause: .screenReturned, claimed: claimed)"),
      "a returned screen claims before the restore's first wait")
let liveBody = body(of: coordinator, from: "private func liveHeadlessWithdrawal()", to: "\n    }\n")
check(ordered(liveBody, ["HeadlessWindowPolicy.withdrawalIsLive(", "sameDisplay: stage.display === held.claim.display",
                         "stage.displayGeneration == held.claim.displayGeneration",
                         "headlessDisplayGeneration == held.claim.displayGeneration",
                         "tokenCurrent: stage.acquisitionToken == held.claim.token"]),
      "a recorded withdrawal counts only for the stage's display, its books and its token")
let parkBody = body(of: coordinator, from: "private func parkHeadlessWithdrawal(", to: "\n    }\n")
check(ordered(parkBody, ["guard headlessWithdrawal?.claim.holder == claim.holder else { return }", "headlessWithdrawal?.running = false"])
        && parkBody?.contains("= nil") == false && parkBody?.contains("takeReleaseOwnership") == false,
      "parking keeps the claim and its token and only marks nobody inside")
let runBody = body(of: coordinator, from: "private func runHeadlessWithdrawal(", to: "\n    }\n")
check(ordered(runBody, ["defer { if headlessWithdrawal?.claim.holder == claim.holder { headlessWithdrawal = nil } }",
                        "stopToken: claim.token, stageToken: stage.acquisitionToken, sameObject: stage.display === claim.display)",
                        "guard holds() else { return false }", "await stage.leaveFullScreenIfNeeded(",
                        "guard holds() else { return false }", "await stage.releaseOwnedHome(", "token: claim.token)",
                        "guard stage.display == nil else { return false }"]),
      "a withdrawal moves the window and removes the display only while its claim holds the release")
let driver = body(of: coordinator, from: "private func restoreSuspendedStageInPlace(", to: "\n    }\n")
check(ordered(driver, ["let owner = claimHeadlessRestore(generation: generation) else {", "if let claimed { parkHeadlessWithdrawal(claimed) }",
                       "defer { releaseHeadlessRestore(owner) }", "while true {",
                       "case .running: return", "case .parked: claim = claimHeadlessWithdrawal(generation: generation)",
                       "await runHeadlessWithdrawal(mine, share: share, cause: cause)",
                       "guard headlessResumeOwed == generation, held(), consent() else { return }",
                       "await restartScopedCapture(for: share", "publication.activateCapture(installed, generation: generation)",
                       "headlessResumeSettled(share)", "HeadlessWindowPolicy.restoreTurn(",
                       "case .again:\n                retireReservation()\n                continue",
                       "case .stop:\n                stopScopedShare("]),
      "a restore that may not run parks its claim; one that runs sends the display home, reads consent again, restarts, and takes a parked claim as its next turn")
check(ordered(driver, ["func consent() -> Bool {", "lockReading == .unlocked && !shuttingDown && !switching",
                       "&& !share.backgroundPaused && share.connection.state == .ready"]),
      "a restore's consent is the current lock, the foreground, the recipient and no start in progress")
let withdrawBody = body(of: coordinator, from: "private func withdrawOwnedStage(", to: "\n    }\n")
check(ordered(withdrawBody, ["publication.suspendDelivery(generation)",
                             "guard let claim = claimHeadlessWithdrawal(generation: generation) else { return false }",
                             "await runHeadlessWithdrawal(claim, share: share, cause: .screenReturned)", "displayReleased: released)"]),
      "a placement's own restore claims, or takes over the parked claim, and runs it")
let placement = body(of: coordinator, from: "private func placeApprovedWindowIfHeadless(", to: "private func provedHeadlessFrame(")
check(ordered(placement, ["while true {", "HeadlessWindowPolicy.placeHold(headlessWithdrawalHold(generation: share.publication.generation))",
                          "case .restore:\n                    return .needsSuspendedRestore", "HeadlessWindowPolicy.placeEntry(",
                          "let claimsAtPrepare = headlessWithdrawalClaims", "HeadlessWindowPolicy.canceledPrepareContinues(",
                          "withdrawalClaimed: headlessWithdrawalClaims != claimsAtPrepare)", "try await stage.prepare(",
                          "guard stillThisAttempt(), scopedShare?.switchingSibling != true else {",
                          "if goesOnInPlace() { continue }\n                        return .refused(\"stopped\")",
                          "if case .superseded = failure {",
                          "if goesOnInPlace() { continue }\n                        return .refused(\"stopped\")"]),
      "a placement meets its grant's withdrawal first, and a prepare that opt-out canceled goes on in place instead of refusing")
let start = body(of: coordinator, from: "private func performScopedGrant(", to: "guard publication.activate(startup) else { return abort() }")
check(ordered(start, ["while true {", "placeApprovedWindowIfHeadless(window, share: share, current: fitCurrent)",
                      "guard await withdrawOwnedStage(share) else { return abort() }", "try await startPipeline(",
                      "if fitCurrent(), HeadlessWindowPolicy.startRepeatsInPlace(hold: headlessWithdrawalHold(generation: startup)) {",
                      "guard fitCurrent() else { return abort() }",
                      "guard HeadlessWindowPolicy.startRepeatsInPlace(hold: headlessWithdrawalHold(generation: startup)) else { break }",
                      "await capture.stop(owned: capture.currentStream)", "guard fitCurrent() else { return abort() }"]),
      "a start whose capture came up during a withdrawal of its stage goes round again in place")
let startTail = body(of: start ?? "", from: "server.resetForNewStream()\n        }\n        // The hello may have landed", to: "controlFailure()")
check(startTail != nil && startTail?.contains("await ") == false,
      "nothing waits between a start's last look at the withdrawal and its activation")
let departed = body(of: coordinator, from: "server.onClientDisconnected =", to: "server.onClientCountChanged =")
let heldDrop = body(of: departed ?? "", from: "if !usedViewerModes, !manualDisconnect,", to: "} else {")
let stopScoped = body(of: coordinator, from: "private func stopScopedShare(reason:", to: "private func finishScopedCapture(")
let fitRestore = body(of: coordinator, from: "private func restoreFits(", to: "private func verifyStoppedScopedFit(")
let fitUpdate = body(of: coordinator, from: "private func updateScopedFit(", to: "private func logScopedFit(")
let retry = body(of: coordinator, from: "private func verifyStoppedScopedFit(", to: "private func stageHome(")
let regularRetry = body(of: fitRestore ?? "", from: "if !verifyTargets.isEmpty", to: "return putBack")
check(ordered(departed, ["share.connection === connection, share.publication.recipient == id",
                         "let remoteDropHold = route?.isRemote == true && supportsExplicitDisconnect"])
        && ordered(heldDrop, ["self.backgroundHold?.generation == share.publication.generation", "share.wasPublished",
                              "self.backgroundHold?.expiresAt",
                              "ProcessInfo.processInfo.systemUptime + 60", "preserveExpiry: remaining)",
                              #"self.stopScopedShare(reason: "disconnect.hold", windowSwitch: false, keepFitForReconnect: true)"#])
        && ordered(stopScoped, ["publication.revoke(share.publication.generation)", "releaseOwnedStageAfterStop()",
                                "restoreStoppedITermStyle(share, replacingWith: sibling)", "scopedShare = nil",
                                "updateScopedFit(share, to: live)", "restoreFits(keeping: sibling, stopping: share"])
        && ordered(fitUpdate, ["ContinuousClock.now < pendingUntil", "let asked = fits.record(id)?.asked",
                               "!WindowRestore.same(frame.size, asked) { return }", "fits.updateSettled(id, to: frame)"])
        && ordered(fitRestore, ["fits.restore(", "s.decision.flatMap(WindowRestore.homeForStage)",
                                "s.decision == .home && pending != nil", "verifyStoppedScopedFit(fit, share: share)"])
        && ordered(retry, ["fit.owns(live)", "self.sizer.restore(fit.placement)", "ContinuousClock.now < pendingUntil"])
        && ordered(regularRetry, ["self.scopedShare == nil, self.backgroundHold == nil", "self.sizer.restore(placement)"])
        && regularRetry?.contains("self.active") == false,
      "socket teardown restores immediately and verifies pending fits within their settle window, while regular Aa Off can retry")
let holdCleanup = body(of: coordinator, from: "private func cancelBackgroundHold(", to: "private func claimBackgroundHold(")
let holdExpiry = body(of: coordinator, from: "private func startBackgroundHold(", to: "private func pauseScopedShareForBackground(")
let claim = body(of: coordinator, from: "private func claimBackgroundHold(", to: "private func closeScopedLockedRecipient(")
check(holdCleanup?.contains("restoreFits(") == false && claim?.contains("restoreFits(") == false
        && ordered(holdExpiry, ["pointer: share.pointerRequested", "terminal: share.terminal != nil",
                                "share.pausedDefaultInputFromPicker", "microphoneRoute?.hasDefaultInput == true"])
        && ordered(holdExpiry, ["guard !Task.isCancelled", "self.cancelBackgroundHold()",
                                "live.publication.generation == hold.generation", "self.stopScopedShare("])
        && ordered(claim, ["hold.fingerprint == fp", "systemUptime < hold.expiresAt", "hold.launched.matches(liveApp)",
                           "pointer: hold.pointer, terminal: hold.terminal", "hold.microphone && self.target.deviceMicrophone",
                           "defaultInput: hold.defaultInputFromPicker != nil", "requestAutomationPermission: false", "reconnecting: hold"])
        && ordered(start, ["choice.id == hold.windowID, share.launched == hold.launched", "CFEqual(exact, fit.placement.element)",
                           "before: fit.placement.originalFrame", "lastScopedGeneration = startup", "scopedShare = share"])
        && ordered(retry, ["self.lastScopedGeneration == share.publication.generation", "self.streamCallbackEpoch == epoch",
                           "self.scopedShare == nil", "self.stage.placement?.windowID != id", "self.fits.entries[id] == nil",
                           "let live = share.liveBounds()", "CFEqual(exact, fit.placement.element)", "self.sizer.restore(fit.placement)"]),
      "only the exact paired reconnect can inherit its effective controls and fitted window home, with the old retry fenced")
let stoppedStyle = body(of: coordinator, from: "private func restoreStoppedITermStyle(", to: "private func refitScopedShare(")
check(ordered(claim, ["$0.generation == hold.generation ? $0.task : nil", "await restore.value",
                      "guard current(), ProcessInfo.processInfo.systemUptime < hold.expiresAt",
                      "await self.lookupPickerContent", "await self.performScopedGrant"])
        && ordered(stoppedStyle, ["await self.confirmITermRestore", "stoppedITermRestore = (generation, task)"]),
      "a fast iTerm reconnect waits for the departing grant's bounded style retry before reading the frame for the new fit")
check(ordered(stoppedStyle, ["replacement == nil && self.lastScopedGeneration == generation",
                            "!Task.isCancelled && (stillDeparted || sameSwitch)", "self.lockGate.snapshot == restoreLock",
                            "self.requestITermRestore(share, element: element, allowed: current)"])
        && ordered(claim, ["self.grantEpoch == epoch && self.lastScopedGeneration == hold.generation",
                           "self.lockGate.snapshot == claimLock", "self.scopedRecipientIsCurrent(recipient)",
                           "await restore.value", "guard current(), ProcessInfo.processInfo.systemUptime < hold.expiresAt"]),
      "a lock change or superseding grant fences the departing retry and invalidates a reconnect waiting on it")
let pauseBody = body(of: coordinator, from: "private func pauseScopedShareForBackground(", to: "private func resumeScopedShareFromBackground(")
check(pauseBody?.contains("if headlessForegroundOwed == share.publication.generation { headlessForegroundOwed = nil }") == true
        && pauseBody?.contains("headlessWithdrawal = nil") == false && pauseBody?.contains("headlessResumeOwed = nil") == false
        && pauseBody?.contains("takeReleaseOwnership") == false && pauseBody?.contains("publication.revoke") == false
        && pauseBody?.contains("suspendDelivery") == false,
      "a pause keeps the reserved grant, the withdrawal and its token, and the resume it owes")
let foreground = body(of: coordinator, from: "private func resumeScopedShareFromBackground(", to: "private func cancelBackgroundHold(")
check(ordered(foreground, ["await hardwareReturn.task.value", "self.scopedHardwareReturn?.attempt == hardwareReturn.attempt",
                           "if self.headlessResumeOwed == generation", "self.scopedHardwareReturn = nil",
                           "await self.restoreSuspendedStageInPlace(", "guard let bounds = share.liveBounds()",
                           "self.startScopedHardwareReturn(share, resumedFromBackground: true)"]),
      "foreground joins a canceled encoder return and finishes any owed withdrawal before restarting")
check(ordered(foreground, ["guard !reading.locked, captureAllowed() else {", "HeadlessWindowPolicy.foregroundResume(",
                           "grantLive: publication.grant == share.publication, generationHeld: publication.contains(generation)",
                           "resumeOwed: headlessResumeOwed == generation",
                           "case .ended:\n            stopClosedScopedShare(share, reason: \"resume.captureEnded\")",
                           "case .finishWithdrawal:", "headlessForegroundOwed = generation",
                           "restoreSuspendedStageInPlace(share, cause: .stop, claimed: nil)", "case .restart:"]),
      "the foreground finishes an owed withdrawal of a reserved grant instead of ending it")
let finishing = body(of: foreground ?? "", from: "case .finishWithdrawal:", to: "case .restart:")
check(finishing != nil && finishing?.contains("clipboard.setEnabled") == false && finishing?.contains("startScopedMicrophone") == false
        && finishing?.contains("activate") == false,
      "that foreground gives the recipient nothing until the restore has read consent again and gone live")
let settledBody = body(of: coordinator, from: "private func headlessResumeSettled(", to: "\n    }\n")
check(ordered(settledBody, ["if headlessResumeOwed == generation { headlessResumeOwed = nil }",
                            "guard headlessForegroundOwed == generation else { return }", "headlessForegroundOwed = nil",
                            "clipboard.setEnabled(share.publication.clipboard)", "resumeScopedMicrophone(share)"]),
      "going live settles the owed resume, then gives a returned recipient its clipboard and microphone")
func occurrences(_ needle: String, in text: String) -> Int {
    text.components(separatedBy: needle).count - 1
}
let mirrorBody = body(of: coordinator, from: "private func startViewerMirror(", to: "private func refreshMirrorSpaces(") ?? ""
let mirrorActivations = occurrences("publication.activateCapture(", in: mirrorBody)
let scopedActivations = occurrences("publication.activateCapture(", in: coordinator) - mirrorActivations
let startupActivations = occurrences("publication.activate(startup)", in: coordinator)
let settlementCalls = occurrences("headlessResumeSettled(", in: coordinator) - 1
let expectedHeadlessSettlements = [
    "restoreSuspendedStageInPlace headlessResumeSettled ( share )",
    "performScopedGrant headlessResumeSettled ( share )",
    "restartInterruptedScopedCapture self . headlessResumeSettled ( share , microphone : false )",
    "restartScopedCapture headlessResumeSettled ( share )",
]
let headlessTokens = swiftSourceTokens(coordinator)
check(!mirrorBody.isEmpty && mirrorActivations == 1 && !mirrorBody.contains("headlessResumeSettled(")
        && settlementCalls == scopedActivations + startupActivations && settlementCalls == 4
        && headlessSettlements(headlessTokens) == expectedHeadlessSettlements,
      "every place a scoped generation goes live settles what a withdrawal owed")
func skipSwiftLiteral(_ source: String, _ i: inout String.Index) -> Bool {
    guard i < source.endIndex else { return false }
    let c = source[i]
    if c == "/" {
        let n = source.index(after: i)
        guard n < source.endIndex else { return false }
        if source[n] == "/" {
            i = source[n...].firstIndex(of: "\n") ?? source.endIndex
            return true
        }
        if source[n] == "*" {
            var j = source.index(after: n)
            while j < source.endIndex {
                if source[j] == "*" {
                    let k = source.index(after: j)
                    if k < source.endIndex, source[k] == "/" {
                        i = source.index(after: k)
                        return true
                    }
                }
                j = source.index(after: j)
            }
            i = source.endIndex
            return true
        }
    }
    if c == "\"" {
        var j = source.index(after: i)
        while j < source.endIndex {
            if source[j] == "\\" {
                j = source.index(after: j)
                if j < source.endIndex { j = source.index(after: j) }
                continue
            }
            if source[j] == "\"" {
                i = source.index(after: j)
                return true
            }
            j = source.index(after: j)
        }
        i = source.endIndex
        return true
    }
    return false
}

func isSwiftIdent(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

func keywordAt(_ source: String, _ i: String.Index, _ word: String) -> Bool {
    guard source[i...].hasPrefix(word) else { return false }
    if i > source.startIndex, isSwiftIdent(source[source.index(before: i)]) { return false }
    let end = source.index(i, offsetBy: word.count)
    if end < source.endIndex, isSwiftIdent(source[end]) { return false }
    return true
}

func balancedBraceBody(_ source: String, open: String.Index) -> String? {
    guard source[open] == "{" else { return nil }
    var i = source.index(after: open)
    let start = i
    var depth = 1
    while i < source.endIndex {
        if skipSwiftLiteral(source, &i) { continue }
        if source[i] == "{" { depth += 1 }
        else if source[i] == "}" {
            depth -= 1
            if depth == 0 { return String(source[start..<i]) }
        }
        i = source.index(after: i)
    }
    return nil
}

enum ActivationSettle {
    case settled
    case earlyExit
    case missed
}

func isExitKeyword(_ source: String, _ i: String.Index) -> Bool {
    keywordAt(source, i, "return") || keywordAt(source, i, "throw")
        || keywordAt(source, i, "break") || keywordAt(source, i, "continue")
}

/// A settlement is the call statement `headlessResumeSettled(…)` or `self.headlessResumeSettled(…)`,
/// and nothing else on that line. A ternary, an operator, or a bare reference is not a call.
func isUnconditionalSettlementCall(_ source: String, _ at: String.Index) -> Bool {
    let word = "headlessResumeSettled"
    var begin = at
    let selfDot = "self."
    if let pre = source.index(begin, offsetBy: -selfDot.count, limitedBy: source.startIndex),
       source[pre..<begin] == selfDot,
       pre == source.startIndex || !isSwiftIdent(source[source.index(before: pre)]) {
        begin = pre
    }
    while begin > source.startIndex {
        let prev = source.index(before: begin)
        let ch = source[prev]
        if ch == " " || ch == "\t" { begin = prev; continue }
        break
    }
    if begin > source.startIndex {
        let prev = source[source.index(before: begin)]
        if prev != "\n" && prev != "{" && prev != ";" { return false }
    }
    var i = source.index(at, offsetBy: word.count)
    while i < source.endIndex {
        let ch = source[i]
        if ch == " " || ch == "\t" || ch == "\n" { i = source.index(after: i); continue }
        break
    }
    guard i < source.endIndex, source[i] == "(" else { return false }
    var depth = 0
    while i < source.endIndex {
        let ch = source[i]
        if ch == "\"" {
            i = source.index(after: i)
            while i < source.endIndex {
                if source[i] == "\\" {
                    i = source.index(after: i)
                    if i < source.endIndex { i = source.index(after: i) }
                    continue
                }
                if source[i] == "\"" { i = source.index(after: i); break }
                i = source.index(after: i)
            }
            continue
        }
        if ch == "(" { depth += 1 }
        else if ch == ")" {
            depth -= 1
            if depth == 0 { i = source.index(after: i); break }
        }
        i = source.index(after: i)
    }
    guard depth == 0, i <= source.endIndex else { return false }
    while i < source.endIndex {
        let ch = source[i]
        if ch == " " || ch == "\t" { i = source.index(after: i); continue }
        break
    }
    if i < source.endIndex, source[i] == ";" {
        i = source.index(after: i)
        while i < source.endIndex {
            let ch = source[i]
            if ch == " " || ch == "\t" { i = source.index(after: i); continue }
            break
        }
    }
    if i < source.endIndex, source[i] == "/" {
        let next = source.index(after: i)
        if next < source.endIndex, source[next] == "/" { return true }
    }
    if i >= source.endIndex { return true }
    let end = source[i]
    return end == "\n" || end == "}"
}

func settlementAt(_ source: String, _ i: String.Index, _ depth: Int) -> ActivationSettle? {
    guard depth == 0, keywordAt(source, i, "headlessResumeSettled") else { return nil }
    return isUnconditionalSettlementCall(source, i) ? .settled : .earlyExit
}

/// An unconditional `headlessResumeSettled(…)` call statement before any exit. A `return`,
/// `throw`, `break`, or `continue` at any depth leaves first. A mention that is not that call
/// is not settlement.
func settlesBeforeBranchReturn(_ body: String) -> ActivationSettle {
    var i = body.startIndex
    var depth = 0
    while i < body.endIndex {
        if skipSwiftLiteral(body, &i) { continue }
        let c = body[i]
        if c == "{" { depth += 1 }
        else if c == "}" { if depth > 0 { depth -= 1 } }
        else if isExitKeyword(body, i) { return .earlyExit }
        else if let found = settlementAt(body, i, depth) { return found }
        i = body.index(after: i)
    }
    return .missed
}

func ifSuccessSettles(_ source: String, _ activation: String) -> ActivationSettle {
    guard activation.hasSuffix("{"), let site = source.range(of: activation) else { return .missed }
    let open = source.index(before: site.upperBound)
    guard let body = balancedBraceBody(source, open: open) else { return .missed }
    return settlesBeforeBranchReturn(body)
}

func guardSuccessSettles(_ source: String, _ activation: String) -> ActivationSettle {
    guard let site = source.range(of: activation) else { return .missed }
    var i = site.upperBound
    var depth = 0
    while i < source.endIndex {
        if skipSwiftLiteral(source, &i) { continue }
        let c = source[i]
        if c == "{" { depth += 1 }
        else if c == "}" {
            if depth == 0 { return .missed }
            depth -= 1
        } else if isExitKeyword(source, i) {
            return .earlyExit
        } else if let found = settlementAt(source, i, depth) {
            return found
        }
        i = source.index(after: i)
    }
    return .missed
}

struct SrcTok {
    var text: String
    var lower: String.Index
    var upper: String.Index
}

func srcTokens(_ text: String) -> [SrcTok] {
    var out: [SrcTok] = []
    var i = text.startIndex
    func ident(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "$" }
    func emit(_ end: String.Index) {
        out.append(SrcTok(text: String(text[i..<end]), lower: i, upper: end))
        i = end
    }
    let operators = ["===", "...", "..<", ">>=", "<<=", "??", "->", "==", "!=", "<=", ">=", "&&", "||", "+=", "-=", "*=", "/=", "?."]
    while i < text.endIndex {
        let c = text[i]
        if c == "\n" { emit(text.index(after: i)); continue }
        if c == "\r" || c == " " || c == "\t" { i = text.index(after: i); continue }
        if c == "/" {
            let next = text.index(after: i)
            if next < text.endIndex, text[next] == "/" {
                i = next
                while i < text.endIndex, text[i] != "\n" { i = text.index(after: i) }
                continue
            }
            if next < text.endIndex, text[next] == "*" {
                i = text.index(after: next)
                while i < text.endIndex {
                    let after = text.index(after: i)
                    if text[i] == "*", after < text.endIndex, text[after] == "/" {
                        i = text.index(after: after)
                        break
                    }
                    i = text.index(after: i)
                }
                continue
            }
        }
        if c == "\"" {
            var j = text.index(after: i)
            while j < text.endIndex {
                if text[j] == "\\" {
                    j = text.index(after: j)
                    if j < text.endIndex { j = text.index(after: j) }
                    continue
                }
                if text[j] == "\"" { j = text.index(after: j); break }
                j = text.index(after: j)
            }
            emit(j)
            continue
        }
        if c == "#" {
            var j = text.index(after: i)
            while j < text.endIndex, ident(text[j]) { j = text.index(after: j) }
            emit(j)
            continue
        }
        var matched = false
        for op in operators {
            guard let end = text.index(i, offsetBy: op.count, limitedBy: text.endIndex), text[i..<end] == op else { continue }
            emit(end)
            matched = true
            break
        }
        if matched { continue }
        if ident(c) {
            var j = text.index(after: i)
            while j < text.endIndex, ident(text[j]) { j = text.index(after: j) }
            emit(j)
            continue
        }
        emit(text.index(after: i))
    }
    return out
}


struct HeadlessRegion {
    var anchor: [String]
    var end: [String]
    var fixture: String
    var activation: String
    var name: String
}

let headlessRegions = [
    HeadlessRegion(
        anchor: ["publication", ".", "activateCapture", "(", "installed", ",", "generation", ":", "generation", ")"],
        end: ["let", "turn", "=", "HeadlessWindowPolicy", ".", "restoreTurn"],
        fixture: "Tests/checks/headless-window/shipped-regions/restore.swift",
        activation: "publication.activateCapture(installed, generation: generation) {",
        name: "a restore that activates the installed capture"),
    HeadlessRegion(
        anchor: ["publication", ".", "activate", "(", "startup", ")"],
        end: ["noteConfirmedScopedShare", "(", "share", ")"],
        fixture: "Tests/checks/headless-window/shipped-regions/startup.swift",
        activation: "guard publication.activate(startup) else { return abort() }",
        name: "a start that activates its generation"),
    HeadlessRegion(
        anchor: ["self", ".", "publication", ".", "activateCapture", "(", "installed", ",", "generation", ":", "share", ".", "publication", ".", "generation", ")"],
        end: ["share", ".", "refitting", "=", "false"],
        fixture: "Tests/checks/headless-window/shipped-regions/recovery.swift",
        activation: "self.publication.activateCapture(installed, generation: share.publication.generation) {",
        name: "a recovered capture that activates"),
    HeadlessRegion(
        anchor: ["publication", ".", "activateCapture", "(", "epoch", ",", "generation", ":", "share", ".", "publication", ".", "generation", ")"],
        end: ["share", ".", "appliedAwayVideoTarget", "="],
        fixture: "Tests/checks/headless-window/shipped-regions/refit.swift",
        activation: "publication.activateCapture(epoch, generation: share.publication.generation) else { return false }",
        name: "a direct refit that activates"),
]

func headlessSettlements(_ tokens: [SwiftSourceToken]) -> [String] {
    var out: [String] = []
    var i = 1
    while i + 1 < tokens.count {
        if tokens[i].text == "headlessResumeSettled", tokens[i + 1].text == "(", tokens[i - 1].text != "func" {
            let member = swiftMemberBody(tokens, containing: i)?.name ?? "-"
            let start = tokens[i - 1].text == "." ? i - 2 : i
            if let close = swiftMatchingClose(tokens, open: i + 1) {
                out.append(member + " " + tokens[start...close].map(\.text).joined(separator: " "))
                i = close
            }
        }
        i += 1
    }
    return out
}

func headlessCallLater(_ tokens: ArraySlice<SwiftSourceToken>) -> Bool {
    let list = Array(tokens)
    guard list.count > 1 else { return false }
    for i in 0..<(list.count - 1) where list[i].text == "headlessResumeSettled" && list[i + 1].text == "(" {
        if i == 0 || list[i - 1].text != "func" { return true }
    }
    return false
}

// From the function's opening brace through the success region, token by token with the shipped
// function. The anchor is found in the token stream, so a commented-out activation is not one.
// There is no hole. A later settlement in the same function fails closed, and the call is still
// required before an exit.
func settlesRegion(_ region: HeadlessRegion) {
    let hits = swiftFindAll(headlessTokens, region.anchor)
    let anchor = hits.count == 1 ? hits[0] : nil
    let member = anchor.flatMap { swiftMemberBody(headlessTokens, containing: $0) }
    let endAt: Int? = {
        guard let anchor, let member else { return nil }
        return swiftFindAll(headlessTokens, region.end).first { $0 > anchor && $0 <= member.close }
    }()
    let shipped = (try? String(contentsOfFile: region.fixture, encoding: .utf8)).map(swiftSourceTokens)
    let span: [SwiftSourceToken] = {
        guard let member, let endAt, endAt > member.open else { return [] }
        return Array(headlessTokens[member.open..<endAt])
    }()
    let tokensMatch = shipped != nil && span.map(\.text) == shipped!.map(\.text)
    let later = member != nil && endAt != nil && headlessCallLater(headlessTokens[endAt!...member!.close])
    let flow: ActivationSettle
    if !tokensMatch || later || anchor == nil {
        flow = .earlyExit
    } else {
        let slice = String(coordinator[headlessTokens[member!.open].start...headlessTokens[member!.close].end])
        if region.activation.hasSuffix("{") {
            flow = ifSuccessSettles(slice, region.activation)
        } else {
            flow = guardSuccessSettles(slice, region.activation)
        }
    }
    if flow == .earlyExit {
        print("unrecognized control flow in \(region.name); update the check")
    }
    let settled = tokensMatch && !later && flow == .settled
    check(settled, "\(region.name) settles that generation after the activation")
}
for region in headlessRegions { settlesRegion(region) }
let stopBody = body(of: coordinator, from: "if scopedCaptureRecovery == share.publication.generation { scopedCaptureRecovery = nil }",
                    to: "scopedCaptureRetryPolicy[share.publication.generation] = nil")
check(ordered(stopBody, ["if headlessWithdrawal?.claim.generation == share.publication.generation { headlessWithdrawal = nil }",
                         "if headlessResumeOwed == share.publication.generation { headlessResumeOwed = nil }",
                         "if headlessForegroundOwed == share.publication.generation { headlessForegroundOwed = nil }"]),
      "Stop drops the grant's withdrawal record and whatever it owed")
let waitBody = body(of: coordinator, from: "private func awaitHeadlessWithdrawal(", to: "\n    }\n")
check(waitBody?.contains("HeadlessWindowPolicy.withdrawalWait(") == true
        && waitBody?.contains("hold: headlessWithdrawalHold(generation: generation))") == true
        && waitBody?.contains("deadline") == false && waitBody?.contains("ContinuousClock") == false,
      "capture recovery has no deadline of its own for the withdrawal")
let restart = body(of: coordinator, from: "private func restartScopedCapture(for share: ScopedWindowShare",
                   to: "private func handleScoped(")
let restoredFrame = CGRect(x: 10, y: 10, width: 640, height: 480)
let frameBeforeRecoveryActivation = restoredFrame.offsetBy(dx: 40, dy: 0)
let recovery = body(of: coordinator, from: "private func restartInterruptedScopedCapture(",
                    to: "private func restartScopedCapture(for share: ScopedWindowShare")
let movedSample = HeadlessWindowPolicy.resumeBounds(live: frameBeforeRecoveryActivation)
check(movedSample == frameBeforeRecoveryActivation
        && HeadlessWindowPolicy.resumeBounds(live: frameBeforeRecoveryActivation, matching: frameBeforeRecoveryActivation) == movedSample
        && ordered(recovery, ["let requiredFrame = hardwareReturn == nil ? nil : share.frame",
                              "resumeBounds(live: share.liveBounds(), matching: requiredFrame) else { break }",
                              "await self.lookupPickerContent(", "$0.windowID == share.window.windowID",
                              "$0.owningApplication?.processID == share.process.processIdentifier",
                              "$0.isOnScreen && $0.frame == bounds", "var restartWindow = window",
                              "captureWindow: restartWindow, provedAt: provedAt,"])
        && ordered(restart, ["await capture.stop(owned: ownedStream)", "let placed = await placeApprovedWindowIfHeadless(",
                             "if recoversCapture, case .inPlace = usable", "HeadlessWindowPolicy.withdrawalOverlapped(",
                             "inPlaceBounds = again.bounds", "} else {", "guard attemptCurrent(),",
                             "resumeBounds(live: share.liveBounds(), matching: window.frame) == bounds else { return false }",
                             "if share.frame != bounds { applyPlacedFrame(bounds, to: share) }",
                             "filter = SCContentFilter(desktopIndependentWindow: window)"]),
      "a window moved before the first loss retry rebinds at its newly listed frame after the drain")
check(HeadlessWindowPolicy.resumeBounds(live: restoredFrame, matching: frameBeforeRecoveryActivation) == nil
        && HeadlessWindowPolicy.resumeBounds(live: frameBeforeRecoveryActivation, matching: restoredFrame) == nil,
      "a second move invalidates the lookup, and an encoder return still requires its bound frame")
check(ordered(recovery, ["while let delay = retries.nextDelay(current: current())",
                         "await self.lookupPickerContent(", "$0.isOnScreen && $0.frame == bounds",
                         "await self.capture.stop(owned: retiring)", "guard current() else { break }",
                         "if live != share.frame {",
                         "if hardwareReturn == nil, self.headlessWithdrawalClaims == provedAt { continue }",
                         "if beforeRestart != restartBounds {",
                         "if hardwareReturn == nil, self.headlessWithdrawalClaims == provedAt { continue }",
                         "self.scopedStarting = share.publication.generation"]),
      "independent movement during the drain spends another bounded loss retry before capture starts")
check(!HeadlessWindowPolicy.mayActivateInstalled(
    restarted: true, epochMatches: true, consent: true, frameReady: true,
    boundsMatch: frameBeforeRecoveryActivation == restoredFrame)
        && ordered(restart, ["let activateDirectRefit = activateInstalled && !recovering",
                             "guard (activateDirectRefit ? resumed() : current())", "if activateDirectRefit {",
                             "publication.activateCapture(epoch"])
        && ordered(recovery, ["let restarted = await self.restartScopedCapture(", "let boundsMatch = share.liveBounds() == share.frame",
                              "frameReady: self.capture.hasCompleteFrame, boundsMatch: boundsMatch",
                              "self.publication.activateCapture(installed"]),
      "a restored window moved before its first recovery frame leaves delivery suspended")
check(!HeadlessWindowPolicy.mayActivateInstalled(
    restarted: true, epochMatches: true, consent: true, frameReady: true,
    boundsMatch: frameBeforeRecoveryActivation == restoredFrame)
        && HeadlessWindowPolicy.restoreTurn(hold: .none, held: true, consent: true,
                                            installedIsCurrent: true, resumeOwed: true) == .stop
        && ordered(driver, ["await restartScopedCapture(", "let boundsMatch = share.liveBounds() == share.frame",
                            "let recipientCurrent = fingerprint.map", "!Task.isCancelled && recipientCurrent && captureAllowed()",
                            "boundsMatch: boundsMatch", "publication.activateCapture(installed",
                            "let turn = HeadlessWindowPolicy.restoreTurn(", "case .stop:", "stopScopedShare(",
                            "retireReservation()"]),
      "nested withdrawal rejects a moved or unavailable window before activation and retires its capture")
check(ordered(restart, ["guard current(), !share.backgroundPaused,",
                        "virtualDesktopGrant == nil, virtualDesktopAttempt == nil else { return false }",
                        "let epoch = UUID()",
                        "await capture.stop(owned: ownedStream)", "let attemptCurrent = {",
                        "current() && share.captureEpoch == epoch && !share.backgroundPaused",
                        "awaitHeadlessWithdrawal(generation: share.publication.generation, current: attemptCurrent)",
                        "placeApprovedWindowIfHeadless(window, share: share, current: attemptCurrent)",
                        "guard attemptCurrent() else { return false }", "withdrawOwnedStage(share)",
                        "HeadlessWindowPolicy.withdrawalOverlapped(claimsAtProof: claimsAtProof, claimsNow: headlessWithdrawalClaims,",
                        "pendingAtProof: pendingAtProof)",
                        "reacquireRecoveredWindow(share, sampled: bounds, window: window", "window = again.window",
                        "case .inPlace:\n            filter = SCContentFilter(desktopIndependentWindow: window)",
                        "?? inPlaceBounds.size"]),
      "recovery reads the exact window and bounds again after the last drain and move, before the filter")
check(ordered(restart, ["let claimsAtProof = provedAt ?? headlessWithdrawalClaims", "let pendingAtProof = HeadlessWindowPolicy.withdrawalPending(",
                        "|| headlessWithdrawalHold(generation: share.publication.generation) != .none", "let epoch = UUID()"])
        && body(of: restart ?? "", from: "provedAt: Int? = nil", to: "let epoch = UUID()")?.contains("await ") == false,
      "recovery counts withdrawals, and reads one already decided, before its first wait")
let proof = body(of: coordinator, from: "guard await self.awaitHeadlessWithdrawal(generation: share.publication.generation, current: current) else { break }",
                 to: "self.headlessResumeSettled(share, microphone: false)")
check(ordered(proof, ["var provedAt = self.headlessWithdrawalClaims", "await self.lookupPickerContent(",
                      "provedAt = self.headlessWithdrawalClaims", "await self.lookupPickerContent(",
                      "captureWindow: restartWindow, provedAt: provedAt,"])
        && body(of: proof ?? "", from: "else { break }", to: "var provedAt = self.headlessWithdrawalClaims")?.contains("await ") == false,
      "recovery counts withdrawals from before each lookup that proves its window")
let betweenReadAndFilter = body(of: restart ?? "", from: "inPlaceBounds = again.bounds", to: "filter = SCContentFilter(desktopIndependentWindow: window)")
check(betweenReadAndFilter != nil && betweenReadAndFilter?.contains("await ") == false,
      "nothing waits between that read and the filter")
let reacquire = body(of: coordinator, from: "private func reacquireRecoveredWindow(", to: "\n    }\n")
check(ordered(reacquire, ["var lookedUpSince = false",
                          "awaitHeadlessWithdrawal(generation: share.publication.generation, current: current)",
                          "HeadlessWindowPolicy.recoveredWindow(sampled: held.bounds, live: live, shareFrame: share.frame,",
                          "lookedUpSince: lookedUpSince)", "case .keep: return held",
                          "let claimsAtLookup = headlessWithdrawalClaims", "await lookupPickerContent(", "lookedUpSince = false",
                          "if headlessWithdrawalClaims == claimsAtLookup, let fresh = content?.windows.first(where: {",
                          "$0.frame == live", "held = (fresh, live)", "lookedUpSince = true"]),
      "the window is returned only by a pass that looked it up after the withdrawal, with none crossing that lookup")
check(reacquire?.components(separatedBy: "lookedUpSince = true").count == 2,
      "only a ScreenCaptureKit lookup that met no withdrawal marks the window as looked up")
check(stageSource.contains("if exactWindow, !ownsReturned() { throw Failure.superseded }"),
      "a prepare that lost the release does not grow the display under the way home")
check(stageSource.contains("if exactWindow, !handedStillOurs { throw Failure.superseded }"),
      "a prepare that lost the release at its last lookup reports the share stopped, not a display failure")
check(ordered(body(of: stageSource, from: "// (5c)", to: "let err = sizer.move("),
              ["await Task.sleep", "if exactWindow, !ownsReturned() { throw Failure.superseded }",
               "for attempt in 0..<2", "if exactWindow, !ownsReturned() { throw Failure.superseded }"]),
      "a prepare that lost its token during a Space transition cannot move the window on wake")
check(ordered(body(of: stageSource, from: "if exactWindow, let d = display, let w = homeward", to: "var ownedDisplay:"),
              ["await awaitHomeward(w, on: d, requireListedDeparture: true, while: ownsOutgoingDisplay)",
               "ownsOutgoingDisplay() else", "if !went.left", "finishHomewardRemoval(w.placement",
               "waitForListing: true", "guard stillWanted()", "guard liveApprovedBounds?() != nil",
               "try await ensureDisplay"])
        && ordered(body(of: stageSource, from: "// (6) Place the window", to: "let err = sizer.move("),
                   ["if exactWindow, liveApprovedBounds?() == nil", "await abandonAttempt(", "throw Failure.windowMissing"])
        && coordinator.contains("liveApprovedBounds: share.liveBounds, stillWanted: stillThisAttempt"),
      "a sibling reuses a vacated display or retires it with the outgoing record before acquiring")
let registration = body(of: stageSource, from: "func recordPlacement()", to: "// (5b)")
let refusedMove = body(of: stageSource, from: "if exactWindow, liveApprovedBounds?() == nil {", to: "if cursorBefore == nil")
let firstMove = body(of: stageSource, from: "if exactWindow, liveApprovedBounds?() == nil {", to: "guard err == .success")
check(ordered(registration, ["placement = p", "EmergencySnapshot.set(", "if !exactWindow || placement?.windowID == p.windowID"]),
      "an untouched fresh scoped window has no placement or emergency restore record")
check(ordered(firstMove, ["await abandonAttempt(", "throw Failure.windowMissing", "recordPlacement()", "let err = sizer.move("])
        && refusedMove?.contains("recordPlacement()") == false,
      "a failed first-move proof releases only the acquired display before any new restore record or AX move")
check(HeadlessWindowPolicy.fullScreenPlacement(freshScoped: true, coversStage: false, intersectsStage: true,
                                               axFullScreen: true) == .refuse
        && ordered(body(of: stageSource, from: "let fullScreenPlacement =", to: "var crop = Self.fullScreenCrop"),
                   ["if fullScreenPlacement == .refuse", "token: ownedToken, owner: nil",
                    "throw Failure.notOnDisplay", "if fullScreenPlacement == .staged", "recordPlacement()"]),
      "a fresh full-screen window overlapping only a strip of the stage leaves no restore record or AX move")
check(HeadlessWindowPolicy.fullScreenPlacement(freshScoped: true, coversStage: true, intersectsStage: true,
                                               axFullScreen: true) == .staged
        && HeadlessWindowPolicy.fullScreenPlacement(freshScoped: false, coversStage: false, intersectsStage: true,
                                                   axFullScreen: true) == .staged,
      "a fresh window covering the stage or an already-owned full-screen placement retains its restore record")
let reservedEpoch = UUID(), laterEpoch = UUID()
check(HeadlessWindowPolicy.retiresOwnedReservation(held: true, installed: reservedEpoch, liveReservation: reservedEpoch, currentEpoch: nil),
      "pause of the reserved epoch retires that startup reservation")
check(!HeadlessWindowPolicy.retiresOwnedReservation(held: true, installed: reservedEpoch, liveReservation: laterEpoch, currentEpoch: nil),
      "pause leaves a successor's startup reservation in place")
let menuSource = (try? String(contentsOfFile: "Sources/SillMenuBar/StatusItemController.swift", encoding: .utf8)) ?? ""
if let menuStop = menuSource.range(of: "case .stopWindowShare:") {
    let body = String(menuSource[menuStop.upperBound...].prefix(240))
    check(body.contains("stopScopedShareAtMac()") && !body.contains("HeadlessWindowPolicy"),
          "the menu's Stop uses the ordinary default and no host-internal type")
} else {
    check(false, "the menu's Stop uses the ordinary default and no host-internal type")
}
let preShare = CGRect(x: 10, y: 20, width: 800, height: 600)
let fitted = CGRect(x: 0, y: 0, width: 1200, height: 800)
check(HeadlessWindowPolicy.stagedHome(preShare: preShare, fitted: fitted) == preShare,
      "the stage's way home is the frame from before the fit")
check(HeadlessWindowPolicy.stagedHome(preShare: nil, fitted: fitted) == nil,
      "a window with no fit record is not given the fitted frame as its home")
check(HeadlessWindowPolicy.retainsPreFitRecord(stagingSucceeded: false),
      "a failed staging keeps the pre-share fit record")
check(!HeadlessWindowPolicy.retainsPreFitRecord(stagingSucceeded: true),
      "a successful staging hands the pre-share home to the stage")
var settleClock: Double? = nil
var settleWatch = HeadlessWindowPolicy.Watch()
settleClock = HeadlessWindowPolicy.noteHeadlessWant(existing: settleClock, physical: 0, asleep: false, known: false, now: 0)
settleClock = HeadlessWindowPolicy.noteHeadlessWant(existing: settleClock, physical: 0, asleep: false, known: false, now: 1)
check(settleWatch.settleMake(confirmedEmptySince: settleClock, displaysKnown: false, now: 1) != .make,
      "unknown reads do not authorize a display")
settleClock = HeadlessWindowPolicy.noteHeadlessWant(existing: settleClock, physical: 0, asleep: false, known: true, now: 1)
settleWatch.saw(real: 0, list: ["none"], at: 1)
check(settleWatch.settleMake(confirmedEmptySince: settleClock, displaysKnown: true, now: 1) != .make,
      "the first confirmed empty look does not authorize a display immediately")
check(settleWatch.settleMake(confirmedEmptySince: settleClock, displaysKnown: true, now: 2) == .make,
      "settling is counted from the confirmed empty look")
check(HeadlessWindowPolicy.Watch.giveUp(started: 0) == 3, "giving up is a separate clock from the settle")
let sharedAsleep = DisplayTopology.census([
    sight(2, 0x10AC, 0x4147, active: false), sight(1, unkn, virt, active: false)
], revision: 4)
let fromShared = HeadlessWindowPolicy.census(from: sharedAsleep)
check(fromShared.functioningPhysical == sharedAsleep.functioningPhysical
        && HeadlessWindowPolicy.screensAsleep(fromShared) == DisplayTopology.screensAsleep(sharedAsleep),
      "the headless census is the shared topology census")
check(HeadlessWindowPolicy.noteHeadlessWant(existing: 10, physical: 1, asleep: false, known: true, now: 12) == nil,
      "a physical panel clears the settle clock")
check(HeadlessWindowPolicy.stopOrder == ["revoke", "restore"], "revoke comes before restore")
check(HeadlessWindowPolicy.watchAction(owned: true, known: false, physical: 0, asleep: false, make: .make, release: .release) == .keep,
      "an unknown list neither releases nor creates")
check(HeadlessWindowPolicy.watchAction(owned: true, known: true, physical: 1, asleep: false, make: .no, release: .release) == .releaseForScreen,
      "a returned physical screen releases the stage")
check(HeadlessWindowPolicy.watchAction(owned: true, known: true, physical: 0, asleep: true, make: .asleep, release: .keep) == .releaseForSleep,
      "display sleep releases a stage we own")
check(HeadlessWindowPolicy.watchAction(owned: false, known: true, physical: 0, asleep: false, make: .make, release: .keep) == .stageForHeadless,
      "the last physical screen disappearing stages the window")
check(HeadlessWindowPolicy.watchAction(owned: false, known: true, physical: 1, asleep: false, make: .no, release: .keep) == .keep,
      "a physical screen that is still there stays in place")
var latch = HeadlessWindowPolicy.CreateLatch()
latch.arm()
latch.interruptedExit()
check(latch.count == 1 && !latch.held && !latch.armed, "a create interrupted by exit counts once")
latch.arm()
latch.creationFailed()
check(latch.held, "a second actual create failure latches")
latch.tryAgain()
check(!latch.held && latch.count == 0 && !latch.armed, "Try Again clears the durable latch")
var ax = HeadlessWindowPolicy.CreateLatch(armed: false, count: 1)
check(!ax.held, "an Accessibility refusal is not recorded as a create")

print("handoff model: \(modelRuns) runs, \(modelStates) states, \(modelEnds) ends")
print("headless-window: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
