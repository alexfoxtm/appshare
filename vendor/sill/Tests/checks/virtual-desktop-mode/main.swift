import CoreGraphics
import Foundation

let mode = VirtualDesktopMode.self
var failed = 0
func check(_ name: String, _ ok: Bool) {
    if ok { return }
    failed += 1
    print("FAIL \(name)")
}

let recipient = "abcDEF12-_"
let other = "otherDeviceKey"
let app = "com.apple.TextEdit"
let stranger = "com.example.Other"

func approval(on: Bool = true, who: String = recipient, bundles: [String] = [app], control: Bool = false,
              retention: VirtualDesktopMode.Retention = .five) -> VirtualDesktopMode.Approval {
    VirtualDesktopMode.Approval(enabled: on, recipient: who, bundleIDs: bundles, control: control, retention: retention).normalized()
}

func request(_ approval: VirtualDesktopMode.Approval, bundle: String = app, paired: Bool = true,
             who: String = recipient, hello: Int? = VirtualDesktopMode.helloGeneration, locked: Bool = false,
             offConsole: Bool = false, revoked: Bool = false, connected: Bool = true, owner: UInt64 = 1,
             permissions: [String] = [], bypass: Bool = false) -> VirtualDesktopMode.Request {
    .init(approval: approval, paired: paired, recipient: who, peerGeneration: hello, bundleID: bundle,
          locked: locked, offConsole: offConsole, revoked: revoked, connected: connected, owner: owner,
          permissionChanges: permissions, screenSignInBypass: bypass)
}

func binding(_ id: UInt32 = 7) -> VirtualDesktopMode.Binding {
    .init(objectID: 99, displayID: id, topology: 3)
}

func seen(_ id: UInt32 = 7, object: UInt64 = 99, topology: UInt64 = 3, mirrored: Bool = false,
          headless: Bool = false, physical: Bool = false, main: Bool = false) -> VirtualDesktopMode.Observation {
    .init(objectID: object, displayID: id, topology: topology, mirrored: mirrored, headlessMain: headless,
          physical: physical, main: main)
}

let off = approval(on: false)
check("default is scoped", VirtualDesktopMode.Book().decide(request(off)) == .scoped)
check("wrong recipient stays scoped", VirtualDesktopMode.Book().decide(request(approval(), who: other)) == .scoped)
check("older peer stays scoped", VirtualDesktopMode.Book().decide(request(approval(), hello: nil)) == .scoped)
check("unapproved app stays scoped", VirtualDesktopMode.Book().decide(request(approval(), bundle: stranger)) == .scoped)
check("hello 2 stays scoped", VirtualDesktopMode.Book().decide(request(approval(), hello: 2)) == .scoped)
check("cadence is unchanged", VirtualDesktopMode.frameRate(120) == 120 && VirtualDesktopMode.frameRate(30) == 30)
check("approval starts off", VirtualDesktopMode.Approval().enabled == false && VirtualDesktopMode.Approval().control == false)
check("wait starts at 5", VirtualDesktopMode.Approval().retention == .five)
check("listed id is physical", VirtualDesktopMode.claim(id: 1, physical: [1], main: 2) == .physical(1))
check("main id is main", VirtualDesktopMode.claim(id: 2, physical: [1], main: 2) == .main(2))
check("new id is dedicated", VirtualDesktopMode.claim(id: 7, physical: [1], main: 2) == .dedicated(7))
check("zero is not a display", VirtualDesktopMode.claim(id: 0, physical: [], main: 1) == .missing)

var book = VirtualDesktopMode.Book()
let ask = request(approval(control: true))
check("approved route", book.decide(ask) == .virtualDesktop)
check("physical claim does not start", book.begin(ask, claim: .physical(1), homes: [:], binding: binding(1), grant: UUID()) == nil)
check("main claim does not start", book.begin(ask, claim: .main(2), homes: [:], binding: binding(2), grant: UUID()) == nil)
check("vendor match is not a binding", book.begin(ask, claim: .dedicated(7), homes: [:], binding: .init(objectID: 0, displayID: 7, topology: 3), grant: UUID()) == nil)
check("nothing allocated", book.resources == .init() && book.session == nil)

let grant = UUID()
let started = book.begin(ask, claim: .dedicated(7), homes: [4: CGRect(x: 10, y: 20, width: 30, height: 40)], binding: binding(), grant: grant)
check("dedicated start", started?.displayID == 7 && started?.grant == grant && started?.control == true)
check("one display and one wake", book.resources == .init(displays: 1, wakes: 1))
check("frames while bound", book.framesAllowed(seen()))
check("id change stops frames", !book.framesAllowed(seen(8)))
check("object change stops frames", !book.framesAllowed(seen(object: 100)))
check("topology change stops frames", !book.framesAllowed(seen(topology: 4)))
check("mirror stops frames", !book.framesAllowed(seen(mirrored: true)))
check("headless main stops frames", !book.framesAllowed(seen(headless: true)))
check("physical stops frames", !book.framesAllowed(seen(physical: true)))
check("main stops frames", !book.framesAllowed(seen(main: true)))
check("control on the bound display", book.admitsControl(ask, windowOnBoundDisplay: true))
check("control off the display", !book.admitsControl(ask, windowOnBoundDisplay: false))

var viewOnly = VirtualDesktopMode.Book()
let viewAsk = request(approval(control: false))
_ = viewOnly.begin(viewAsk, claim: .dedicated(7), homes: [:], binding: binding(), grant: UUID())
check("view does not include control", viewOnly.session?.control == false && !viewOnly.admitsControl(viewAsk, windowOnBoundDisplay: true))

check("unapproved while live is denied", book.decide(request(approval(), bundle: stranger)) == .deny(.unapprovedApp))
check("locked is denied", book.decide(request(approval(), locked: true)) == .deny(.locked))
check("off console is denied", book.decide(request(approval(), offConsole: true)) == .deny(.offConsole))
check("revoked is denied", book.decide(request(approval(), revoked: true)) == .deny(.revoked))
check("disconnected is denied", book.decide(request(approval(), connected: false)) == .deny(.disconnected))
check("sign-in bypass is denied", book.decide(request(approval(), bypass: true)) == .deny(.lockBypass))
check("a permission change is denied", book.decide(request(approval(), permissions: ["clipboard"])) == .deny(.permission))
check("another owner is stale", book.decide(request(approval(), owner: 2)) == .deny(.staleOwner))

let from = CGRect(x: 0, y: 0, width: 1000, height: 800)
let to = CGRect(x: 0, y: 0, width: 500, height: 400)
let flush = VirtualDesktopMode.placed(CGRect(x: 800, y: 100, width: 200, height: 100), from: from, to: to)
check("flush right stays flush", flush.maxX == to.maxX && flush.width == 200)
let oversized = VirtualDesktopMode.placed(CGRect(x: 0, y: 0, width: 2000, height: 50), from: from, to: to)
check("window is not larger than the display", oversized.width == 500)

let desk = CGRect(x: 0, y: 0, width: 1000, height: 800)
let windows = [
    VirtualDesktopMode.WindowSnap(id: 4, bundleID: app, frame: CGRect(x: 10, y: 20, width: 80, height: 60)),
    VirtualDesktopMode.WindowSnap(id: 6, bundleID: "dev.appshare.mac", frame: CGRect(x: 20, y: 20, width: 40, height: 40)),
]
check("approved contents", VirtualDesktopMode.contentsAllowed(windows, approved: app, ownBundle: "dev.appshare.mac", on: desk))
check("empty owner is refused", !VirtualDesktopMode.contentsAllowed(windows + [.init(id: 5, bundleID: "", frame: CGRect(x: 30, y: 30, width: 40, height: 40))], approved: app, ownBundle: "dev.appshare.mac", on: desk))
check("unknown geometry is refused", !VirtualDesktopMode.contentsAllowed([.init(id: 4, bundleID: app, frame: .zero)], approved: app, ownBundle: "dev.appshare.mac", on: desk))
check("no approved window is refused", !VirtualDesktopMode.contentsAllowed([windows[1]], approved: app, ownBundle: "dev.appshare.mac", on: desk))
check("stranger contents", !VirtualDesktopMode.contentsAllowed(windows + [.init(id: 8, bundleID: stranger, frame: CGRect(x: 40, y: 40, width: 50, height: 50), layer: 3)], approved: app, ownBundle: "dev.appshare.mac", on: desk))
let helperBundle = app + ".helper"
let helperFrame = CGRect(x: 40, y: 40, width: 80, height: 60)
let helperWindow = VirtualDesktopMode.WindowSnap(id: 77, bundleID: helperBundle, frame: helperFrame, pid: 1703)
check("a helper bundle is the approved app", VirtualDesktopMode.contentsAllowed([helperWindow], approved: app, ownBundle: "dev.appshare.mac", on: desk))
check("AppShare's window does not refuse the helper", VirtualDesktopMode.contentsAllowed([helperWindow, windows[1]], approved: app, ownBundle: "dev.appshare.mac", on: desk))
check("the helper window keeps its process", VirtualDesktopMode.sourceWindow([helperWindow], approved: app, exact: 77)?.pid == 1703)
check("the helper window is the exact selection", VirtualDesktopMode.oneWindow([helperWindow], approved: app, exact: 77, on: desk)?.id == 77)
check("a helper matches without regard to case", VirtualDesktopMode.contentsAllowed([.init(id: 78, bundleID: helperBundle.uppercased(), frame: helperFrame, pid: 1703)], approved: app, ownBundle: "dev.appshare.mac", on: desk))
check("the app bundle matches without regard to case", VirtualDesktopMode.approves(app.uppercased(), approved: app))
check("an unrelated bundle is not a helper", !VirtualDesktopMode.approves(stranger, approved: app) && !VirtualDesktopMode.contentsAllowed([.init(id: 79, bundleID: stranger, frame: helperFrame, pid: 4)], approved: app, ownBundle: "dev.appshare.mac", on: desk))
check("a bundle that does not extend the app is refused", !VirtualDesktopMode.approves(app + "Extra", approved: app))
check("an empty window bundle is not a helper", !VirtualDesktopMode.approves("", approved: app))
check("an empty parent approves nothing", !VirtualDesktopMode.approves(".helper", approved: ""))
check("AppShare's own bundle is not the picture", !VirtualDesktopMode.contentsAllowed([.init(id: 6, bundleID: "dev.appshare.mac", frame: helperFrame)], approved: app, ownBundle: "dev.appshare.mac", on: desk))
check("the helper process is resolved before placement", VirtualDesktopMode.windowProcess([helperWindow], approved: app) == 1703)
check("pid -1 is not the placed process", VirtualDesktopMode.windowProcess([.init(id: 81, bundleID: helperBundle, frame: helperFrame, pid: -1)], approved: app) == nil)
check("one exact window", VirtualDesktopMode.oneWindow(windows, approved: app, exact: 4, on: desk)?.id == 4)
check("several windows are not one apps action", VirtualDesktopMode.oneWindow(windows + [.init(id: 9, bundleID: app, frame: CGRect(x: 100, y: 100, width: 80, height: 60))], approved: app, exact: nil, on: desk) == nil)
let plan = VirtualDesktopMode.openPlan(windows, approved: app, from: from, to: to)
check("only the approved window moves", plan.moves.map(\.id) == [4] && plan.homes[4]?.origin.x == 10)
let homes = VirtualDesktopMode.homePlan(plan.homes)
check("return uses the recorded frame", homes == [.init(id: 4, frame: plan.homes[4]!)])

let stopped = book.endAccess(1, at: 10, reason: .stopped)
check("stop revokes the grant at once", stopped.grantRevoked && book.session == nil && book.resources.wakes == 0)
check("stop keeps the display for 5 s", !stopped.releaseDisplay && book.resources.displays == 1 && book.hold?.until == 15)
check("no frames during the hold", !book.framesAllowed(seen()) && !book.grantLive)
check("no control during the hold", !book.admitsControl(ask, windowOnBoundDisplay: true))
check("same owner cannot reacquire", book.decide(ask) == .deny(.staleOwner))
check("hold blocks a second display", book.begin(request(approval(), owner: 9), claim: .dedicated(7), homes: [:], binding: binding(), grant: UUID()) == nil)
let early = book.tick(at: 14)
check("hold remains until 5 s", !early.releaseDisplay && book.resources.displays == 1)
let due = book.tick(at: 15)
check("display is gone at 5 s", due.releaseDisplay && book.resources == .init() && book.hold == nil)
let again = book.tick(at: 20)
check("a second tick does not go negative", !again.releaseDisplay && book.resources == .init())

var longer = VirtualDesktopMode.Book()
_ = longer.begin(request(approval(retention: .thirty)), claim: .dedicated(7), homes: [:], binding: binding(), grant: UUID())
let waited = longer.endAccess(1, at: 0, reason: .stopped)
check("30 s is the other host wait", !waited.releaseDisplay && longer.hold?.until == 30)
check("30 s has no grant", longer.session == nil && longer.resources.wakes == 0 && longer.resources.displays == 1)
_ = longer.tick(at: 30)
check("30 s then zero", longer.resources == .init())

for reason in [VirtualDesktopMode.EndReason.lock, .revoke, .viewerDisconnect, .offConsole, .approval, .provenance, .quit] {
    var one = VirtualDesktopMode.Book()
    _ = one.begin(ask, claim: .dedicated(7), homes: [1: .zero], binding: binding(), grant: UUID())
    let ended = one.endAccess(1, at: 0, reason: reason)
    check("\(reason) drops the display now", ended.grantRevoked && ended.releaseDisplay && one.resources == .init() && one.hold == nil)
}

var replaced = VirtualDesktopMode.Book()
_ = replaced.begin(ask, claim: .dedicated(7), homes: [4: CGRect(x: 8, y: 0, width: 1, height: 1)], binding: binding(), grant: grant)
let moved = replaced.retarget(request(approval(bundles: [app, "com.apple.Preview"], control: false), bundle: "com.apple.Preview"), homes: [:])
check("retarget keeps the display", moved?.session.displayID == 7 && moved?.session.binding == binding() && replaced.resources.displays == 1)
check("retarget restores the previous frame", moved?.previous == [.init(id: 4, frame: CGRect(x: 8, y: 0, width: 1, height: 1))])
check("retarget can remove control", replaced.session?.control == false)

check("unreadable observation stops frames", !replaced.framesAllowed(VirtualDesktopMode.Observation(objectID: 99, displayID: 7, topology: 3, unreadable: true)))
let surface = VirtualDesktopMode.surface(width: 1280, height: 800, turn: 1, custom: false, scale: nil, fps: 60)
check("rotation is already in the panel", surface?.width == 1280 && surface?.height == 800 && surface?.scale == 2 && surface?.hertz == 60 && surface?.fps == 60)
let custom = VirtualDesktopMode.surface(width: 1600, height: 900, turn: 0, custom: true, scale: 1, fps: 120)
check("custom stays inside the limits", custom?.scale == 1 && custom?.hertz == 120 && custom?.width == 1600 && custom?.fps == 120)
check("an unlisted custom size is refused", VirtualDesktopMode.surface(width: 1500, height: 900, turn: 0, custom: true, scale: 1, fps: 60) == nil)
check("the listed custom sizes are the only ones", VirtualDesktopMode.boundedCustom(width: 1920, height: 1080)?.width == 1920 && VirtualDesktopMode.boundedCustom(width: 1000, height: 800) == nil)
check("custom scale is bounded", VirtualDesktopMode.surface(width: 1600, height: 900, turn: 0, custom: true, scale: 3, fps: 60) == nil)
check("a desktop picture is not delivered", !VirtualDesktopMode.delivers(picture: .display, surfaceGrant: true, locked: false, epochMatches: true, catalogMatches: true, recipientMatches: true, grantAllows: true))
check("the paired recipient gets the verified surface", VirtualDesktopMode.delivers(picture: .verifiedSurface, surfaceGrant: true, locked: false, epochMatches: true, catalogMatches: true, recipientMatches: true, grantAllows: true))
check("a second viewer gets nothing", !VirtualDesktopMode.delivers(picture: .verifiedSurface, surfaceGrant: true, locked: false, epochMatches: true, catalogMatches: false, recipientMatches: false, grantAllows: true))
check("a window grant does not accept the surface", !VirtualDesktopMode.delivers(picture: .verifiedSurface, surfaceGrant: false, locked: false, epochMatches: true, catalogMatches: true, recipientMatches: true, grantAllows: true))
let matched = VirtualDesktopMode.Cadence(asked: 60, pixels: 1280 * 800, software: false, delivered: 60, frameAgeMs: 12, reportedAgeMs: 12)
check("delivered rate and age match", VirtualDesktopMode.cadenceMatches(matched))
check("a changed age does not match", !VirtualDesktopMode.cadenceMatches(VirtualDesktopMode.Cadence(asked: 60, pixels: 1280 * 800, software: false, delivered: 60, frameAgeMs: 12, reportedAgeMs: 40)))
check("approved marker is the window", VirtualDesktopMode.seesApprovedMarker(frameIsSelectedWindow: true, captured: "IN", approved: "IN", excluded: "OUT"))
check("excluded marker is not in the frame", !VirtualDesktopMode.seesApprovedMarker(frameIsSelectedWindow: true, captured: "OUT", approved: "IN", excluded: "OUT"))
check("a display frame is not the window", !VirtualDesktopMode.seesApprovedMarker(frameIsSelectedWindow: false, captured: "IN", approved: "IN", excluded: "OUT"))
let local = VirtualDesktopMode.localCrop(CGRect(x: 100, y: 50, width: 80, height: 60), display: CGRect(x: 100, y: 50, width: 500, height: 400))
check("crop is display-local", local == CGRect(x: 0, y: 0, width: 80, height: 60))
check("global origin is not a crop", VirtualDesktopMode.localCrop(CGRect(x: 0, y: 0, width: 80, height: 60), display: CGRect(x: 100, y: 50, width: 500, height: 400)) == nil)
check("pointer hits the approved window", VirtualDesktopMode.controlHits(pointer: true, point: CGPoint(x: 4, y: 4), focused: nil, approved: 4, local: CGRect(x: 0, y: 0, width: 80, height: 60)))
check("pointer misses outside it", !VirtualDesktopMode.controlHits(pointer: true, point: CGPoint(x: 90, y: 4), focused: 4, approved: 4, local: CGRect(x: 0, y: 0, width: 80, height: 60)))
check("keys need the focused window", VirtualDesktopMode.controlHits(pointer: false, point: nil, focused: 4, approved: 4, local: CGRect(x: 0, y: 0, width: 80, height: 60)) && !VirtualDesktopMode.controlHits(pointer: false, point: nil, focused: 5, approved: 4, local: CGRect(x: 0, y: 0, width: 80, height: 60)))
let placedFrame = CGRect(x: 10, y: 10, width: 80, height: 60)
check("a later user move is kept", VirtualDesktopMode.restoreTarget(original: CGRect(x: 1, y: 1, width: 80, height: 60), originalDisplayAlive: true, placed: placedFrame, current: CGRect(x: 40, y: 40, width: 80, height: 60), fallback: desk) == nil)
check("an unchanged window returns home", VirtualDesktopMode.restoreTarget(original: CGRect(x: 1, y: 1, width: 80, height: 60), originalDisplayAlive: true, placed: placedFrame, current: placedFrame, fallback: desk)?.minX == 1)
let parked = VirtualDesktopMode.reachableTitle(CGRect(x: -20, y: 900, width: 80, height: 60), on: desk)
check("the title bar stays on the remaining display", parked.maxY <= desk.maxY && parked.maxY >= desk.minY + 28)
var stage = DisplayTopology.Ledger()
var desktop = DisplayTopology.Ledger()
let stageClaim = stage.noteCreated(lane: .windowStage, object: 5, id: 5)
let desktopClaim = desktop.noteCreated(lane: .ownedDesktop, object: 7, id: 7)
check("each lane has its own lease", stageClaim?.revision == 1 && desktopClaim?.revision == 1)
let replacedDesktop = desktop.noteCreated(lane: .ownedDesktop, object: 9, id: 9)
check("a late teardown does not remove the replacement", desktop.tearDown(.stop, lane: .ownedDesktop, object: 7, revision: desktopClaim?.revision ?? 0) == nil && desktop.authorizes(lane: .ownedDesktop, object: 9, id: 9, revision: replacedDesktop?.revision ?? 0))
_ = desktop.tearDown(.stop, lane: .ownedDesktop, object: 9, revision: replacedDesktop?.revision ?? 0)
check("stopping the desktop leaves the window stage", stage.authorizes(lane: .windowStage, object: 5, id: 5, revision: 1) && !desktop.authorizes(lane: .ownedDesktop, object: 9, id: 9, revision: replacedDesktop?.revision ?? 0))
let fence = VirtualDesktopMode.AttemptFence(owner: 3, stop: 1, approval: approval(), lockRevision: 4, epoch: nil)
check("the same attempt may continue", VirtualDesktopMode.attemptCurrent(fence, stop: 1, approval: approval(), lockRevision: 4, paired: true, connected: true, revoked: false, locked: false, offConsole: false, epoch: nil))
check("stop ends the attempt", !VirtualDesktopMode.attemptCurrent(fence, stop: 2, approval: approval(), lockRevision: 4, paired: true, connected: true, revoked: false, locked: false, offConsole: false, epoch: nil))
var fresh = VirtualDesktopMode.Book()
_ = fresh.begin(request(approval(), owner: 3), claim: .dedicated(7), homes: [:], binding: binding(), grant: UUID())
_ = fresh.endAccess(3, at: 0, reason: .approval)
fresh.retire(3)
check("a retired owner stays denied", fresh.decide(request(approval(), owner: 3)) == .deny(.staleOwner))
check("the next start uses a new owner", fresh.decide(request(approval(), owner: 4)) == .virtualDesktop)
let otherDisplay = CGRect(x: 2000, y: 0, width: 1000, height: 800)
let away = VirtualDesktopMode.WindowSnap(id: 41, bundleID: app, frame: CGRect(x: 2100, y: 40, width: 80, height: 60), pid: 9)
check("the selected window is found on another display", VirtualDesktopMode.sourceWindow([away], approved: app, exact: 41)?.pid == 9)
check("a window on the destination is not required", VirtualDesktopMode.sourceWindow([away], approved: app, exact: 41)?.frame.minX == 2100)
check("two windows are not one apps action", VirtualDesktopMode.sourceWindow([away, VirtualDesktopMode.WindowSnap(id: 42, bundleID: app, frame: CGRect(x: 2200, y: 40, width: 80, height: 60))], approved: app, exact: nil) == nil)
let otherCopy = VirtualDesktopMode.WindowSnap(id: 42, bundleID: app, frame: CGRect(x: 100, y: 40, width: 80, height: 60), pid: 8)
check("another copy of the bundle is not the launched process", VirtualDesktopMode.sourceWindow([away, otherCopy], approved: app, exact: nil, pid: 9)?.id == 41)
let home = CGRect(x: 2100, y: 40, width: 80, height: 60)
check("home is recorded before a partial move can count", !VirtualDesktopMode.placementKept(homeRecorded: true, writesSucceeded: false, readBackMatches: false))
check("a verified move keeps the recorded home", VirtualDesktopMode.placementKept(homeRecorded: true, writesSucceeded: true, readBackMatches: true))
let global = VirtualDesktopMode.globalTarget(x: 0.5, y: 0.25, window: home)
check("a normalized pointer lands in the window", global?.x == 2140 && global?.y == 55)
check("a pointer outside the window is refused", VirtualDesktopMode.globalTarget(x: 1.2, y: 0.25, window: home) == nil)
let epoch = UUID()
let crop = CGRect(x: 8, y: 8, width: 80, height: 60)
let admitted = VirtualDesktopMode.QueuedFrame(epoch: epoch, liveEpoch: epoch, window: 41, liveWindow: 41, display: 7, liveDisplay: 7, displayActive: true, topology: 3, liveTopology: 3, crop: crop, liveCrop: crop)
check("a queued frame matches the live capture", VirtualDesktopMode.queuedFrameAdmitted(admitted))
var stale = admitted
stale.liveEpoch = UUID()
check("a queued frame from the previous epoch is dropped", !VirtualDesktopMode.queuedFrameAdmitted(stale))
stale = admitted
stale.liveWindow = 42
check("a queued frame for another window is dropped", !VirtualDesktopMode.queuedFrameAdmitted(stale))
stale = admitted
stale.liveDisplay = 8
check("a queued frame from another display is dropped", !VirtualDesktopMode.queuedFrameAdmitted(stale))
stale = admitted
stale.liveCrop = CGRect(x: 40, y: 8, width: 80, height: 60)
check("a moved crop is dropped", !VirtualDesktopMode.queuedFrameAdmitted(stale))
let sampleCrop = CGRect(x: 8, y: 8, width: 80, height: 60)
let boundSample = VirtualDesktopMode.Sample(epoch: epoch, window: 41, display: 7, topology: 3, crop: sampleCrop, stream: 5)
check("a sample matches the bound geometry", VirtualDesktopMode.sampleAdmitted(boundSample, bound: boundSample))
var movedSample = boundSample
movedSample.crop = CGRect(x: 40, y: 8, width: 80, height: 60)
check("a sample from a moved window is not admitted", !VirtualDesktopMode.sampleAdmitted(movedSample, bound: boundSample))
var otherStream = boundSample
otherStream.stream = 6
check("a sample from another stream is not admitted", !VirtualDesktopMode.sampleAdmitted(otherStream, bound: boundSample))
check("a waiting list does not reach the live recipient", !VirtualDesktopMode.waitingListAdmitted(recipientIsGrant: true))
check("another viewer's waiting list still goes", VirtualDesktopMode.waitingListAdmitted(recipientIsGrant: false))
check("the fourth software hang does not restart", !VirtualDesktopMode.recoveryMayRestart(softwareHangs: 4) && VirtualDesktopMode.recoveryMayRestart(softwareHangs: 3))
let ownedDisplay = CGRect(x: 2000, y: 0, width: 1000, height: 800)
check("the window under the point is the selection", VirtualDesktopMode.hitAdmitted(point: CGPoint(x: 2140, y: 55), under: 41, approved: 41, frame: home, display: ownedDisplay))
check("a sibling under the point is refused", !VirtualDesktopMode.hitAdmitted(point: CGPoint(x: 2140, y: 55), under: 42, approved: 41, frame: home, display: ownedDisplay))
check("focus follows the retained element", VirtualDesktopMode.focusAdmitted(sameElement: true) && !VirtualDesktopMode.focusAdmitted(sameElement: false))
check("a failed restore keeps the home", VirtualDesktopMode.homeRecordKept(confirmed: false, userMoved: false))
check("a confirmed restore drops the home", !VirtualDesktopMode.homeRecordKept(confirmed: true, userMoved: false))
check("a later move after a verified placement may drop the home", !VirtualDesktopMode.homeRecordKept(confirmed: false, userMoved: true))
check("a partial placement keeps the first home", VirtualDesktopMode.partialHomeKept(landed: false, confirmed: false))
check("a confirmed partial restore drops the home", !VirtualDesktopMode.partialHomeKept(landed: false, confirmed: true))
let launchURL = URL(fileURLWithPath: "/Applications/Example.app")
check("the launched process is the one that returned", VirtualDesktopMode.launchedProcess(bundleURL: launchURL, returnedURL: launchURL, pid: 9, terminated: false, identityMatches: true, bundleID: app, returnedBundleID: app))
check("another bundle url is not the launch", !VirtualDesktopMode.launchedProcess(bundleURL: launchURL, returnedURL: URL(fileURLWithPath: "/Applications/Other.app"), pid: 9, terminated: false, identityMatches: true, bundleID: app, returnedBundleID: app))
check("a dead process is not the launch", !VirtualDesktopMode.launchedProcess(bundleURL: launchURL, returnedURL: launchURL, pid: 9, terminated: true, identityMatches: true, bundleID: app, returnedBundleID: app))
check("a pid of -1 is not a launched process", !VirtualDesktopMode.launchedProcess(bundleURL: launchURL, returnedURL: launchURL, pid: -1, terminated: false, identityMatches: true, bundleID: app, returnedBundleID: app))
check("the next window waits until the previous one has left", !VirtualDesktopMode.retargetMayPlace(previousStillOnDisplay: true) && VirtualDesktopMode.retargetMayPlace(previousStillOnDisplay: false))
check("a second connection does not own the live picker", VirtualDesktopMode.pickerReserved(liveOwner: 4, connectionOwner: nil) && !VirtualDesktopMode.pickerReserved(liveOwner: 4, connectionOwner: 4))
check("an acquired display is released with its owner", VirtualDesktopMode.releaseAcquired(sessionOwner: 4, acquiredOwner: 4, acquiredRevision: 8, liveRevision: 8) && !VirtualDesktopMode.releaseAcquired(sessionOwner: 9, acquiredOwner: 4, acquiredRevision: 8, liveRevision: 8))
check("a successor revision keeps the display", !VirtualDesktopMode.releaseAcquired(sessionOwner: 4, acquiredOwner: 4, acquiredRevision: 8, liveRevision: 9))
check("an overlay is not the approved window", !VirtualDesktopMode.hitTarget(front: 90, approved: 41) && VirtualDesktopMode.hitTarget(front: 41, approved: 41))
let replayGrant = UUID()
let replayEpoch = UUID()
check("replay keeps the grant and window", VirtualDesktopMode.replayOwns(sender: 3, eventSender: 3, grant: replayGrant, liveGrant: replayGrant, window: 41, liveWindow: 41, epoch: replayEpoch, liveEpoch: replayEpoch))
check("replay refuses another grant", !VirtualDesktopMode.replayOwns(sender: 3, eventSender: 3, grant: replayGrant, liveGrant: UUID(), window: 41, liveWindow: 41, epoch: replayEpoch, liveEpoch: replayEpoch))
check("replay refuses another sender", !VirtualDesktopMode.replayOwns(sender: 3, eventSender: 4, grant: replayGrant, liveGrant: replayGrant, window: 41, liveWindow: 41, epoch: replayEpoch, liveEpoch: replayEpoch))
check("replay refuses another capture", !VirtualDesktopMode.replayOwns(sender: 3, eventSender: 3, grant: replayGrant, liveGrant: replayGrant, window: 41, liveWindow: 41, epoch: replayEpoch, liveEpoch: UUID()))
check("a partial write keeps the home", VirtualDesktopMode.failedPlacementKeepsHome(readBackMatches: false) && !VirtualDesktopMode.failedPlacementKeepsHome(readBackMatches: true))
check("an unread inventory does not say the previous window left", !VirtualDesktopMode.previousLeft(inventoryRead: false, stillThere: false) && VirtualDesktopMode.previousLeft(inventoryRead: true, stillThere: false))
let cleanupEpoch = UUID()
check("ordinary cleanup does not take a virtual successor", !VirtualDesktopMode.cleanupOwns(virtualGrant: true, epoch: cleanupEpoch, liveEpoch: cleanupEpoch))
check("ordinary cleanup keeps its own epoch", VirtualDesktopMode.cleanupOwns(virtualGrant: false, epoch: cleanupEpoch, liveEpoch: cleanupEpoch) && !VirtualDesktopMode.cleanupOwns(virtualGrant: false, epoch: cleanupEpoch, liveEpoch: UUID()))
var owned = VirtualDesktopMode.AttemptFence(owner: 4, stop: 1, approval: approval(), lockRevision: 4, epoch: nil, ticket: "ticket-a", connection: 11, revision: 8)
check("the continuation keeps its own connection", VirtualDesktopMode.attemptOwns(owned, connection: 11, liveRevision: 8))
check("a missing revision is not this attempt", !VirtualDesktopMode.attemptOwns(owned, connection: 11, liveRevision: nil))
check("a newer attempt ends the older continuation", !VirtualDesktopMode.attemptOwns(owned, connection: 11, liveRevision: 9))
check("another connection is not this attempt", !VirtualDesktopMode.attemptOwns(owned, connection: 12, liveRevision: nil))
check("the exact window is required", VirtualDesktopMode.contentsAllowed([away], approved: app, ownBundle: "dev.appshare.mac", on: otherDisplay, exact: 41))
check("another window of the same app is not the selection", !VirtualDesktopMode.contentsAllowed([away], approved: app, ownBundle: "dev.appshare.mac", on: otherDisplay, exact: 99))
check("empty bundle is refused", VirtualDesktopMode.bundleID("") == nil)
var retiredBook = VirtualDesktopMode.Book()
for owner in UInt64(1)...80 { retiredBook.retire(owner) }
check("retired owners stay bounded", retiredBook.retired.count <= VirtualDesktopMode.Book.retiredLimit && retiredBook.retired.contains(80) && !retiredBook.retired.contains(1))
check("a recent retired owner stays denied", retiredBook.decide(request(approval(), owner: 80)) == .deny(.staleOwner))
check("bad recipient is dropped", VirtualDesktopMode.Approval(enabled: true, recipient: "bad recipient", bundleIDs: ["ok.app"]).normalized().recipient == "")

// Astra 9b9c580d: live surface, capture arm, capture captureSlot, input admission, pick inheritance, homes, row process.
let vdOwned: UInt32 = 7
let vdBounds = CGRect(x: 2000, y: 0, width: 1200, height: 900)
func reading(active: Set<UInt32>? = [1, 7], mirrored: Bool = false, main: UInt32 = 1,
             window: CGRect? = CGRect(x: 2100, y: 100, width: 400, height: 300)) -> VirtualDesktopMode.SurfaceReading {
    .init(owned: vdOwned, active: active, mirrored: mirrored, main: main, displayBounds: vdBounds, windowBounds: window)
}
let calmSurface = VirtualDesktopMode.liveSurface(reading())
check("a live frame names the owned display and the window's place",
      calmSurface.display == vdOwned && calmSurface.crop == CGRect(x: 100, y: 100, width: 400, height: 300))
check("the topology is the other displays", calmSurface.topology == VirtualDesktopMode.topologyHash([1]) && calmSurface.topology != 0)
check("another display changes the topology with the window unmoved",
      VirtualDesktopMode.liveSurface(reading(active: [1, 2, 7])).topology != calmSurface.topology)
check("a reLost display changes the topology", VirtualDesktopMode.liveSurface(reading(active: [7])).topology != calmSurface.topology)
check("an unreadable display list matches nothing",
      VirtualDesktopMode.liveSurface(reading(active: nil)) == .init(display: 0, topology: 0, crop: .zero))
check("the owned display gone is display 0", VirtualDesktopMode.liveSurface(reading(active: [1])).display == 0)
check("a mirrored display is display 0", VirtualDesktopMode.liveSurface(reading(mirrored: true)).display == 0)
check("the owned display as main is display 0", VirtualDesktopMode.liveSurface(reading(main: vdOwned)).display == 0)
check("an unread window is display 0", VirtualDesktopMode.liveSurface(reading(window: nil)).display == 0)
let armEpoch = UUID()
let armSample = VirtualDesktopMode.Sample(epoch: armEpoch, window: 41, display: vdOwned, topology: calmSurface.topology,
                                              crop: calmSurface.crop, stream: 5)
func frame(_ live: VirtualDesktopMode.LiveSurface) -> VirtualDesktopMode.Sample {
    .init(epoch: armEpoch, window: 41, display: live.display, topology: live.topology, crop: live.crop, stream: 5)
}
check("a frame read as the binding is admitted", VirtualDesktopMode.sampleAdmitted(frame(calmSurface), bound: armSample))
check("a frame after a topology change is refused with the window unmoved",
      !VirtualDesktopMode.sampleAdmitted(frame(VirtualDesktopMode.liveSurface(reading(active: [1, 2, 7]))), bound: armSample))
check("a frame from a mirrored display is refused",
      !VirtualDesktopMode.sampleAdmitted(frame(VirtualDesktopMode.liveSurface(reading(mirrored: true))), bound: armSample))

var arm = VirtualDesktopMode.CaptureArm(epoch: armEpoch, window: 41, armed: true)
check("an armed binding publishes its epoch and window", VirtualDesktopMode.bindingPublishable(arm, epoch: armEpoch, window: 41))
check("no binding publishes nothing", !VirtualDesktopMode.bindingPublishable(nil, epoch: armEpoch, window: 41))
check("another epoch is not this binding", !VirtualDesktopMode.bindingPublishable(arm, epoch: UUID(), window: 41))
check("another window is not this binding", !VirtualDesktopMode.bindingPublishable(arm, epoch: armEpoch, window: 42))
check("an armed binding is not resumed", !VirtualDesktopMode.bindingResumable(arm, revision: 9, liveRevision: 9, liveEpoch: armEpoch, window: 41))
arm.armed = false
check("a disarmed binding is not published by its watcher", !VirtualDesktopMode.bindingPublishable(arm, epoch: armEpoch, window: 41))
check("the live revision resumes the binding it disarmed", VirtualDesktopMode.bindingResumable(arm, revision: 9, liveRevision: 9, liveEpoch: armEpoch, window: 41))
check("a replaced revision does not resume", !VirtualDesktopMode.bindingResumable(arm, revision: 9, liveRevision: 10, liveEpoch: armEpoch, window: 41))
check("a new capture is not resumed as the old", !VirtualDesktopMode.bindingResumable(arm, revision: 9, liveRevision: 9, liveEpoch: UUID(), window: 41))
check("a new window is not resumed as the old", !VirtualDesktopMode.bindingResumable(arm, revision: 9, liveRevision: 9, liveEpoch: armEpoch, window: 42))

func retarget(_ ticket: Bool, contents: Bool = true, geometry: Bool = true, grant: Bool = true, frames: Bool = true,
              epoch: Bool = true, current: Bool = true, owns: Bool = true) -> VirtualDesktopMode.RetargetCommit {
    VirtualDesktopMode.retargetCommit(ticketHolds: ticket, contentsAllowed: contents, geometryMatches: geometry,
                                      grantMatches: grant, framesAllowed: frames, epochReady: epoch,
                                      attemptCurrent: current, ownsRevision: owns)
}
check("a retarget commits when the final placement and the original ticket both hold", retarget(true) == .commit)
check("a retarget whose window moved tears its own revision down", retarget(true, geometry: false) == .tearDown)
check("a retarget whose contents no longer match tears its own revision down", retarget(true, contents: false) == .tearDown)
check("an expired original ticket tears the owning revision down", retarget(false) == .tearDown)
check("a failed final placement does not tear down the revision that replaced it",
      retarget(true, geometry: false, current: false, owns: false) == .resume)
check("a lost connection resumes the binding this revision disarmed", retarget(true, current: false) == .resume)

var captureSlot = VirtualDesktopMode.CaptureReservation()
let startA = captureSlot.reserve()
check("the only start owns the captureSlot", captureSlot.owns(startA))
let startB = captureSlot.reserve()
check("a start that was overtaken while it waited installs nothing", !captureSlot.owns(startA) && captureSlot.owns(startB))
check("no ticket owns nothing", !captureSlot.owns(0))

let inputGrant = UUID()
let admittedInput = VirtualDesktopMode.InputAdmission(grant: inputGrant, recipient: 3, epoch: armEpoch, window: 41, proof: 7)
func owns(_ admitted: VirtualDesktopMode.InputAdmission?, sender: UInt64 = 3, grant: UUID? = inputGrant, recipient: UInt64 = 3,
          epoch: UUID? = armEpoch, window: UInt32 = 41, armed: Bool = true, proof: UInt64 = 7) -> Bool {
    VirtualDesktopMode.inputOwns(admitted, sender: sender, liveGrant: grant, liveRecipient: recipient, liveEpoch: epoch,
                                 liveWindow: window, armed: armed, liveProof: proof)
}
check("input lands under what admitted it", owns(admittedInput))
check("input with no admission lands nowhere", !owns(nil))
check("input admitted with no capture lands nowhere",
      !owns(.init(grant: inputGrant, recipient: 3, epoch: nil, window: 41, proof: 0), epoch: nil, proof: 0))
check("input admitted before a retarget does not take the new capture", !owns(admittedInput, epoch: UUID()))
check("input admitted before a retarget does not take the new window", !owns(admittedInput, window: 42))
check("input does not cross to another grant", !owns(admittedInput, grant: UUID()))
check("input does not cross to another recipient", !owns(admittedInput, recipient: 4) && !owns(admittedInput, sender: 4))
check("input does not land while the binding is disarmed", !owns(admittedInput, armed: false))

let pickStarter = VirtualDesktopMode.AttemptFence(owner: 4, stop: 1, approval: approval(), lockRevision: 4, epoch: nil,
                                              ticket: "ticket-a", connection: 11, revision: 8)
check("a viewport of the same owner takes the pick over",
      VirtualDesktopMode.successorInheritsPick(replaced: pickStarter, owner: 4, connection: 11, successorHasTicket: false, replacedOwesPick: true))
check("a new pick inherits nothing",
      !VirtualDesktopMode.successorInheritsPick(replaced: pickStarter, owner: 4, connection: 11, successorHasTicket: true, replacedOwesPick: true))
check("a settled start owes nothing",
      !VirtualDesktopMode.successorInheritsPick(replaced: pickStarter, owner: 4, connection: 11, successorHasTicket: false, replacedOwesPick: false))
check("another owner inherits nothing",
      !VirtualDesktopMode.successorInheritsPick(replaced: pickStarter, owner: 5, connection: 11, successorHasTicket: false, replacedOwesPick: true))
check("another connection inherits nothing",
      !VirtualDesktopMode.successorInheritsPick(replaced: pickStarter, owner: 4, connection: 12, successorHasTicket: false, replacedOwesPick: true))
check("no replaced attempt, nothing to inherit",
      !VirtualDesktopMode.successorInheritsPick(replaced: nil, owner: 4, connection: 11, successorHasTicket: false, replacedOwesPick: true))

let homeFrame = CGRect(x: 40, y: 60, width: 800, height: 600)
let placedOnce = CGRect(x: 2040, y: 60, width: 800, height: 600)
let placedTwice = CGRect(x: 2010, y: 30, width: 700, height: 500)
check("the first placement records the frame it found", VirtualDesktopMode.firstHome(recorded: nil, current: homeFrame) == homeFrame)
check("a second placement keeps the first home", VirtualDesktopMode.firstHome(recorded: homeFrame, current: placedOnce) == homeFrame)
let rePlaced = VirtualDesktopMode.replaced(previous: placedOnce, asked: placedTwice, verified: true, rollbackConfirmed: false)
check("a verified second placement is where the window is", rePlaced.placed == placedTwice && rePlaced.landed)
check("the window at its second placement is not a user move, and goes to the first home",
      VirtualDesktopMode.restoreTarget(original: VirtualDesktopMode.firstHome(recorded: homeFrame, current: placedOnce),
                                       originalDisplayAlive: true, placed: rePlaced.placed, current: placedTwice,
                                       fallback: vdBounds) == homeFrame)
let reRolled = VirtualDesktopMode.replaced(previous: placedOnce, asked: placedTwice, verified: false, rollbackConfirmed: true)
check("a failed second placement reRolled back is at the first placement", reRolled.placed == placedOnce && reRolled.landed)
let reLost = VirtualDesktopMode.replaced(previous: placedOnce, asked: placedTwice, verified: false, rollbackConfirmed: false)
check("a failed second placement that cannot be read back is unknown", reLost.placed == placedOnce && !reLost.landed)
check("an unknown placement keeps its home until a restore is read back",
      VirtualDesktopMode.partialHomeKept(landed: reLost.landed, confirmed: false) && !VirtualDesktopMode.partialHomeKept(landed: reLost.landed, confirmed: true))

check("the running row's own process is the one placed", VirtualDesktopMode.rowProcess(rowPID: 500, returnedPID: 500, rowIdentityMatches: true))
check("another running copy of the bundle is refused", !VirtualDesktopMode.rowProcess(rowPID: 500, returnedPID: 501, rowIdentityMatches: true))
check("the same PID from another launch is refused", !VirtualDesktopMode.rowProcess(rowPID: 500, returnedPID: 500, rowIdentityMatches: false))
check("a row with no process is not a running row", !VirtualDesktopMode.rowProcess(rowPID: 0, returnedPID: 0, rowIdentityMatches: true))

// The sample's own attachment. The binding's crop (100,100,400,300) on a display at (2000,0).
let onScreen = VirtualDesktopMode.boundFrame(calmSurface.crop, on: vdBounds)
func attachedFrame(screen: CGRect? = CGRect(x: 2100, y: 100, width: 400, height: 300),
                   content: CGRect? = CGRect(x: 0, y: 0, width: 400, height: 300),
                   scale: Double? = 1) -> VirtualDesktopMode.FrameAttachment {
    .init(screenRect: screen, contentRect: content, contentScale: scale)
}
check("the binding's crop on its display is the expected rectangle", onScreen == CGRect(x: 2100, y: 100, width: 400, height: 300))
check("a frame attached at the binding's rectangle is proven", VirtualDesktopMode.frameProof(attachedFrame(), expected: onScreen) == .proven)
check("a frame with no attachment is unavailable", VirtualDesktopMode.frameProof(nil, expected: onScreen) == .unavailable)
check("a frame with no on-screen rectangle is unavailable",
      VirtualDesktopMode.frameProof(attachedFrame(screen: nil), expected: onScreen) == .unavailable)
check("a frame with no content rectangle is unavailable",
      VirtualDesktopMode.frameProof(attachedFrame(content: nil), expected: onScreen) == .unavailable)
check("a frame with no content scale is unavailable",
      VirtualDesktopMode.frameProof(attachedFrame(scale: nil), expected: onScreen) == .unavailable)
check("a stale attachment, where the window was, is mismatched",
      VirtualDesktopMode.frameProof(attachedFrame(screen: CGRect(x: 2140, y: 100, width: 400, height: 300)), expected: onScreen) == .mismatched)
check("the same crop on a display that moved is mismatched",
      VirtualDesktopMode.frameProof(attachedFrame(screen: CGRect(x: 100, y: 100, width: 400, height: 300)), expected: onScreen) == .mismatched)
check("a display-local rectangle is not the global one",
      VirtualDesktopMode.frameProof(attachedFrame(screen: calmSurface.crop), expected: onScreen) == .mismatched)
check("a bottom-left origin is mismatched",
      VirtualDesktopMode.frameProof(attachedFrame(screen: CGRect(x: 2100, y: 680, width: 400, height: 300)), expected: onScreen) == .mismatched)
check("a rectangle in pixels at 2x is incompatible",
      VirtualDesktopMode.frameProof(attachedFrame(screen: CGRect(x: 4200, y: 200, width: 800, height: 600)), expected: onScreen) == .incompatible)
check("pixels at 2x at the expected origin are incompatible",
      VirtualDesktopMode.frameProof(attachedFrame(screen: CGRect(x: 2100, y: 100, width: 800, height: 600)), expected: onScreen) == .incompatible)
check("content scaled to half is still the same points",
      VirtualDesktopMode.frameProof(attachedFrame(content: CGRect(x: 0, y: 0, width: 200, height: 150), scale: 0.5), expected: onScreen) == .proven)
check("a content scale of zero is incompatible", VirtualDesktopMode.frameProof(attachedFrame(scale: 0), expected: onScreen) == .incompatible)
check("a content scale that is not a number is incompatible", VirtualDesktopMode.frameProof(attachedFrame(scale: Double.nan), expected: onScreen) == .incompatible)
check("an infinite on-screen rectangle is incompatible", VirtualDesktopMode.frameProof(attachedFrame(screen: .infinite), expected: onScreen) == .incompatible)
check("an empty on-screen rectangle is incompatible", VirtualDesktopMode.frameProof(attachedFrame(screen: .zero), expected: onScreen) == .incompatible)
check("an on-screen rectangle with no origin is incompatible",
      VirtualDesktopMode.frameProof(attachedFrame(screen: CGRect(x: CGFloat.nan, y: 100, width: 400, height: 300)), expected: onScreen) == .incompatible)
check("content wider than its on-screen rectangle is incompatible",
      VirtualDesktopMode.frameProof(attachedFrame(content: CGRect(x: 0, y: 0, width: 800, height: 300)), expected: onScreen) == .incompatible)
check("content taller than its on-screen rectangle is incompatible",
      VirtualDesktopMode.frameProof(attachedFrame(content: CGRect(x: 0, y: 0, width: 400, height: 600)), expected: onScreen) == .incompatible)
check("one point of rounding is proven",
      VirtualDesktopMode.frameProof(attachedFrame(screen: CGRect(x: 2101, y: 100, width: 400, height: 300)), expected: onScreen) == .proven)
check("two points away is mismatched",
      VirtualDesktopMode.frameProof(attachedFrame(screen: CGRect(x: 2102, y: 100, width: 400, height: 300)), expected: onScreen) == .mismatched)
check("a binding with no rectangle proves nothing", VirtualDesktopMode.frameProof(attachedFrame(), expected: .zero) == .mismatched)

// Frame proof: who may prove, what a refused frame takes away, and what a late callback cannot touch.
let ledgerEpoch = UUID()
func bound(_ epoch: UUID = ledgerEpoch, stream: UInt64 = 5, x: CGFloat = 100) -> VirtualDesktopMode.Sample {
    VirtualDesktopMode.Sample(epoch: epoch, window: 41, display: 7, topology: 9,
                              crop: CGRect(x: x, y: 100, width: 400, height: 300), stream: stream)
}
var ledger = VirtualDesktopMode.ProofLedger()
ledger.publish(bound())
check("a binding for a capture nobody announced is not published", ledger.bound == nil)
check("a frame of a capture nobody announced proves nothing", ledger.prove(bound()) == .stale && ledger.proven == nil)
ledger.begin(ledgerEpoch)
ledger.publish(bound())
check("a published binding no frame has proven is not handed out", ledger.bound != nil && ledger.live == nil && ledger.proof == 0)
check("a never-proven binding gives input no proof", ledger.currentProof(for: ledgerEpoch) == 0)
ledger.publish(bound())
check("the watcher publishing it again proves nothing", ledger.live == nil && ledger.proof == 0)
check("another stream's failed frame does not close an unproven binding",
      !ledger.invalidate(epoch: ledgerEpoch, stream: 6) && ledger.bound != nil)
check("a proven frame of the published capture and stream opens it",
      ledger.prove(bound()) == .admitted && ledger.live == bound() && ledger.proof != 0)
let firstProof = ledger.proof
check("the proof is the published capture's", ledger.currentProof(for: ledgerEpoch) == firstProof
        && ledger.currentProof(for: UUID()) == 0 && ledger.currentProof(for: nil) == 0)
ledger.publish(bound())
check("the same binding published again keeps its proof", ledger.proof == firstProof)
check("a second proven frame keeps the same proof", ledger.prove(bound()) == .admitted && ledger.proof == firstProof)
check("another capture's frame changes nothing", ledger.prove(bound(UUID())) == .stale && ledger.proof == firstProof)
check("another stream's frame changes nothing", ledger.prove(bound(stream: 6, x: 300)) == .stale && ledger.proof == firstProof)
check("another capture's failed frame closes nothing",
      !ledger.invalidate(epoch: UUID(), stream: 5) && ledger.proof == firstProof && ledger.bound != nil)
check("another stream's failed frame closes nothing",
      !ledger.invalidate(epoch: ledgerEpoch, stream: 6) && ledger.proof == firstProof && ledger.bound != nil)
check("a frame somewhere else takes the binding and its proof",
      ledger.prove(bound(x: 300)) == .refused && ledger.bound == nil && ledger.proven == nil && ledger.proof == 0)
ledger.publish(bound())
check("the watcher reopening it after a refused frame has no proof",
      ledger.bound != nil && ledger.live == nil && ledger.currentProof(for: ledgerEpoch) == 0)
check("a new proven frame is a new proof", ledger.prove(bound()) == .admitted && ledger.proof != 0 && ledger.proof != firstProof)
check("input stamped under the earlier proof does not pass for the new one",
      !VirtualDesktopMode.proofHolds(firstProof, live: ledger.proof))
check("a failed frame of this capture and stream takes the binding and its proof",
      ledger.invalidate(epoch: ledgerEpoch, stream: 5) && ledger.bound == nil && ledger.proven == nil && ledger.proof == 0)
ledger.publish(bound())
check("reopened after a failed frame, it has no proof", ledger.live == nil && ledger.proof == 0)

var waitingLedger = VirtualDesktopMode.ProofLedger()
waitingLedger.begin(ledgerEpoch)
check("a proven frame before publication waits", waitingLedger.prove(bound()) == .pending && waitingLedger.live == nil && waitingLedger.proof == 0)
check("another stream's failed frame does not drop the waiting frame",
      !waitingLedger.invalidate(epoch: ledgerEpoch, stream: 6) && waitingLedger.proven == bound())
waitingLedger.publish(bound())
check("the binding that names the waiting frame is proven by it", waitingLedger.live == bound() && waitingLedger.proof != 0)
let earlyProof = waitingLedger.proof
waitingLedger.publish(nil)
check("a closed binding has no proof", waitingLedger.live == nil && waitingLedger.currentProof(for: ledgerEpoch) == 0)
waitingLedger.publish(bound())
check("opened again by the main actor, its proof is a new one", waitingLedger.proof != 0 && waitingLedger.proof != earlyProof)
var elsewhere = VirtualDesktopMode.ProofLedger()
elsewhere.begin(ledgerEpoch)
_ = elsewhere.prove(bound(x: 300))
elsewhere.publish(bound())
check("a waiting frame from somewhere else proves no binding", elsewhere.live == nil && elsewhere.proof == 0)

let successorEpoch = UUID()
waitingLedger.begin(successorEpoch)
check("a new capture starts with no binding, frame or proof", waitingLedger.bound == nil && waitingLedger.proven == nil && waitingLedger.proof == 0)
check("the old capture's late frame does not prove its successor", waitingLedger.prove(bound()) == .stale && waitingLedger.proven == nil)
waitingLedger.publish(bound())
check("the old capture's binding is not published over its successor", waitingLedger.bound == nil)
waitingLedger.publish(bound(successorEpoch, stream: 8))
check("the old capture's late failed frame does not close its successor",
      !waitingLedger.invalidate(epoch: ledgerEpoch, stream: 5) && !waitingLedger.invalidate(epoch: ledgerEpoch, stream: 8) && waitingLedger.bound != nil)
check("the successor is proven by its own frame", waitingLedger.prove(bound(successorEpoch, stream: 8)) == .admitted && waitingLedger.proof != 0)
check("the old capture's late failed frame does not take the successor's proof",
      !waitingLedger.invalidate(epoch: ledgerEpoch, stream: 8) && waitingLedger.proof != 0)
waitingLedger.begin(nil)
check("after the stop nothing is published or proven",
      waitingLedger.bound == nil && waitingLedger.proof == 0 && waitingLedger.prove(bound(successorEpoch, stream: 8)) == .stale)

check("a proven binding is not waiting", VirtualDesktopMode.proofOutcome(proof: 4, since: nil, now: 10) == .proven)
check("an unproven binding waits inside the limit", VirtualDesktopMode.proofOutcome(proof: 0, since: 10, now: 12.9) == .waiting)
check("an unproven binding is overdue at the limit", VirtualDesktopMode.proofOutcome(proof: 0, since: 10, now: 13) == .overdue)
check("an unproven binding with no start is overdue", VirtualDesktopMode.proofOutcome(proof: 0, since: nil, now: 10) == .overdue)
check("a clock that ran backwards is overdue", VirtualDesktopMode.proofOutcome(proof: 0, since: 10, now: 9) == .overdue)
check("a clock that cannot be read is overdue", VirtualDesktopMode.proofOutcome(proof: 0, since: 10, now: Double.nan) == .overdue)

check("input admitted with no proof lands nowhere",
      !owns(.init(grant: inputGrant, recipient: 3, epoch: armEpoch, window: 41, proof: 0), proof: 0)
        && !owns(.init(grant: inputGrant, recipient: 3, epoch: armEpoch, window: 41, proof: 0)))
check("input does not outlive the proof it was admitted under", !owns(admittedInput, proof: 0))
check("input admitted under an earlier proof does not take the next", !owns(admittedInput, proof: 8))
check("held input replays only under its own proof",
      VirtualDesktopMode.proofHolds(7, live: 7) && !VirtualDesktopMode.proofHolds(7, live: 8)
        && !VirtualDesktopMode.proofHolds(7, live: 0) && !VirtualDesktopMode.proofHolds(0, live: 0))

check("stamped input goes to its own grant's check after Virtual Desktop ended",
      VirtualDesktopMode.inputRoute(stamped: true, virtualPending: false) == .verifiedSurface)
check("the ended grant owns none of it", !owns(admittedInput, grant: nil, epoch: nil, window: 0, armed: false, proof: 0))
check("input while Virtual Desktop is pending is its own", VirtualDesktopMode.inputRoute(stamped: false, virtualPending: true) == .verifiedSurface)
check("ordinary input is ordinary", VirtualDesktopMode.inputRoute(stamped: false, virtualPending: false) == .ordinary)

check("parameter sets with no sample are not a verified surface's", !VirtualDesktopMode.parameterSetsAdmitted(verifiedSurface: true, sampleAdmitted: nil))
check("parameter sets queued before a clear are not sent", !VirtualDesktopMode.parameterSetsAdmitted(verifiedSurface: true, sampleAdmitted: false))
check("parameter sets of an admitted sample are sent", VirtualDesktopMode.parameterSetsAdmitted(verifiedSurface: true, sampleAdmitted: true))
check("another picture's parameter sets are not this rule's", VirtualDesktopMode.parameterSetsAdmitted(verifiedSurface: false, sampleAdmitted: nil))

// Capture slot: A reserves, B reserves and installs, then A reaches the slot.
var slot = VirtualDesktopMode.CaptureReservation()
var installed: Int? = 1
var frame: Int? = 9
var attached: Int? = 8
let delayed = slot.reserve()
let successor = slot.reserve()
var took = slot.detach(successor, from: &installed, frame: &frame, attached: &attached)
check("the newest start takes the predecessor out to stop it", took.owned && took.previous == 1 && installed == nil)
check("detaching the predecessor drops its callbacks with its stream", frame == nil && attached == nil)
installed = 2
frame = 9
attached = 8
took = slot.detach(delayed, from: &installed, frame: &frame, attached: &attached)
check("a delayed start does not stop its successor", !took.owned && took.previous == nil && installed == 2 && frame == 9 && attached == 8)
installed = nil
frame = 4
attached = 5
let empty = slot.reserve()
took = slot.detach(empty, from: &installed, frame: &frame, attached: &attached)
check("an empty slot keeps callbacks that are not a predecessor's", took.owned && took.previous == nil && frame == 4 && attached == 5)
frame = 4
attached = 5
installed = 2
let reservedBeforeStop = slot.reserve()
slot.revoke()
check("the owner's teardown revokes a start that has not installed", !slot.owns(reservedBeforeStop))
took = slot.detach(reservedBeforeStop, from: &installed, frame: &frame, attached: &attached)
check("a revoked start takes nothing", !took.owned && installed == 2 && frame == 4 && attached == 5)
let afterStop = slot.reserve()
check("a start reserved after the teardown owns the slot", slot.owns(afterStop))

check("no ticket of either kind lets a revision go on", VirtualDesktopMode.pickHolds(own: nil, owed: nil))
check("its own live ticket lets it go on", VirtualDesktopMode.pickHolds(own: true, owed: nil))
check("an inherited live ticket lets it go on", VirtualDesktopMode.pickHolds(own: nil, owed: true))
check("an inherited ticket past its deadline stops the successor", !VirtualDesktopMode.pickHolds(own: nil, owed: false))
check("its own ticket past its deadline stops it", !VirtualDesktopMode.pickHolds(own: false, owed: nil))
check("a live own ticket does not cover an expired inherited one", !VirtualDesktopMode.pickHolds(own: true, owed: false))

check("the named process in its verified launch is placed",
      VirtualDesktopMode.placementOwner(expectedPID: 50, windowPID: 50, launchCarried: true, launchMatches: true))
check("the same PID from another launch is not placed, first placement or later",
      !VirtualDesktopMode.placementOwner(expectedPID: 50, windowPID: 50, launchCarried: true, launchMatches: false))
check("another process's window is not placed",
      !VirtualDesktopMode.placementOwner(expectedPID: 50, windowPID: 51, launchCarried: true, launchMatches: true))
check("a pick that named no process places by its window",
      VirtualDesktopMode.placementOwner(expectedPID: 0, windowPID: 51, launchCarried: false, launchMatches: false))
check("a window with no process is not placed",
      !VirtualDesktopMode.placementOwner(expectedPID: 0, windowPID: 0, launchCarried: false, launchMatches: false))

let listedFrame = CGRect(x: 2100, y: 100, width: 400, height: 300)
func target(window: UInt32 = 41, frame: CGRect? = listedFrame, filterScale: Double = 2, surfaceScale: Int = 2) -> Bool {
    VirtualDesktopMode.filterTarget(window: window, placed: 41, frame: frame, expected: listedFrame,
                                    filterScale: filterScale, surfaceScale: surfaceScale)
}
check("the placed window where it was placed is the capture source", target())
check("another window is not the capture source", !target(window: 42) && !target(window: 0))
check("a window listed somewhere else is not the capture source",
      !target(frame: CGRect(x: 100, y: 100, width: 400, height: 300)) && !target(frame: nil))
check("a filter at another scale is not the negotiated picture", !target(filterScale: 1) && !target(filterScale: Double.nan))
check("a surface with no scale has no capture source", !target(filterScale: 0, surfaceScale: 0))

// The coordinator's own publication order. Helper decisions do not prove this.
let sourceRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
/// Only the coordinator-mutant invocation passes this argument. An inherited environment
/// variable must not point the ordinary check, or the unmutated baseline, at another file.
func coordinatorMutantSource() -> String? {
    let args = CommandLine.arguments
    guard let flag = args.firstIndex(of: "--coordinator-mutant"), flag + 1 < args.count else { return nil }
    let path = args[flag + 1]
    return path.isEmpty ? nil : path
}
func sourceText(_ path: String) -> String {
    if path == "Sources/SillHost/StreamCoordinator.swift", let override = coordinatorMutantSource() {
        return (try? String(contentsOfFile: override, encoding: .utf8)) ?? ""
    }
    return (try? String(contentsOf: sourceRoot.appendingPathComponent(path), encoding: .utf8)) ?? ""
}
let coordinator = sourceText("Sources/SillHost/StreamCoordinator.swift")
let captureSource = sourceText("Sources/SillHost/WindowCapture.swift")
check("the coordinator and capture sources read (\(sourceRoot.path))", !coordinator.isEmpty && !captureSource.isEmpty)

func slice(_ source: String, from: String, to: String) -> String {
    guard let start = source.range(of: from),
          let end = source.range(of: to, range: start.upperBound..<source.endIndex) else { return "" }
    return String(source[start.lowerBound..<end.lowerBound])
}
func inOrder(_ body: String, _ markers: [String], _ name: String) {
    var cursor = body.startIndex
    for marker in markers {
        guard let found = body.range(of: marker, range: cursor..<body.endIndex) else {
            check("\(name) keeps \(marker) in order", false)
            return
        }
        cursor = found.upperBound
    }
    check(name, true)
}

let catalogDelivery = slice(coordinator, from: "private func virtualDesktopCatalogDelivery(", to: "private func sendVirtualDesktopCatalog(")
check("the catalog builder is present", !catalogDelivery.isEmpty)
check("the catalog builder uses only the window it was given",
      !catalogDelivery.contains("virtualDesktopWindow") && !catalogDelivery.contains("virtualDesktopPresented"))
let catalogSend = slice(coordinator, from: "private func sendVirtualDesktopCatalog(", to: "private func noteVirtualDesktopContents(")
check("the generic catalog sender reads the committed window", catalogSend.contains("window: virtualDesktopCommittedCatalog"))
check("the generic catalog sender does not read a staged window",
      !catalogSend.contains("virtualDesktopPresented") && !catalogSend.contains("stagedVirtualDesktopCatalog"))
check("a picker republish goes through the generic catalog sender",
      slice(coordinator, from: "private func publishPicker(", to: "private func republishPickers(").contains("sendVirtualDesktopCatalog("))
check("picker expiry republishes through that sender",
      slice(coordinator, from: "private func armPickerTick(", to: "private func startPick(").contains("republishPickers()"))
let placement = slice(coordinator, from: "private func placeOneVirtualDesktopWindow(", to: "private static func axTitle(")
check("placement keeps the candidate window out of the committed catalog",
      !placement.isEmpty && !placement.contains("virtualDesktopCommittedCatalog"))

let retarget = slice(coordinator, from: "private func retargetVirtualDesktop(", to: "private func publishCommittedVirtualDesktop(")
inOrder(retarget, [
    "try await startPipeline(",
    "let stagedCatalog = stagedVirtualDesktopCatalog()",
    "let catalogDelivery = virtualDesktopCatalogDelivery(to: connection, window: stagedCatalog)",
    "let contentsAllowed = virtualDesktopContentsAllowed(bundleID)",
    "let placedCrop = readVirtualDesktopCrop()",
    "let ticketHolds = VirtualDesktopMode.pickHolds(",
    "switch VirtualDesktopMode.retargetCommit(",
    "releaseVirtualDesktopAcquisition(grant, owner: fence.owner, revision: fence.revision)",
    "publishCommittedVirtualDesktop(",
], "a retarget reads and builds the catalog before the original ticket, then publishes")
check("a retarget publishes the committed catalog once",
      retarget.components(separatedBy: "publishCommittedVirtualDesktop(").count == 2)
check("a retarget throw reports failure", retarget.contains("} catch {\n            return false\n        }"))
check("a retarget throw does not become granted when the grant changed",
      !retarget.contains("virtualDesktopGrant != previous\n"))
check("no startup throw reports granted", !coordinator.contains("return virtualDesktopGrant != previous"))

let publisher = slice(coordinator, from: "private func publishCommittedVirtualDesktop(", to: "private func endVirtualDesktopCurtain(")
inOrder(publisher, [
    "openVerifiedCapture(epoch: epoch, crop: crop, arm: arm, publicationDeadline:",
    "virtualDesktopStill(fence, connection: connection)",
    "pickerBroker.deadline(for:",
    "return min(own, owed)",
    "virtualDesktopAttempt = next",
    "virtualDesktopCapture = arm",
    "virtualDesktopCommittedCatalog = staged",
    "server.sendScoped(delivery.message",
    "watchVirtualDesktopGeometry()",
], "the binding opens before the candidate catalog is committed, sent, and watched")
check("the commit records a candidate catalog exactly once",
      publisher.components(separatedBy: "virtualDesktopCommittedCatalog = staged").count == 2)
check("publishing the binding does not read the window again",
      !publisher.contains("readVirtualDesktopCrop") && !publisher.contains("liveBounds")
      && !publisher.contains("virtualDesktopContentsAllowed"))

let opener = slice(coordinator, from: "private func openVerifiedCapture(", to: "private func publishVerifiedCapture(")
inOrder(opener, [
    "virtualDesktopHost.framesAllowed()",
    "let streamID = capture.currentStream",
    "let topology = virtualDesktopHost.session",
    "let deadline = publicationDeadline()",
    "guard pickerNow < deadline",
    "server.setVerifiedCapture(",
    "publishBefore: deadline",
    "virtualDesktopFrames.open(epoch)",
], "the last topology and stream reads precede the picker deadline and any binding publication")
let setter = slice(sourceText("Sources/SillHost/StreamServer.swift"),
                   from: "func setVerifiedCapture(", to: "func clearVerifiedCapture(")
inOrder(setter, ["verifiedLock.lock()", "ProcessInfo.processInfo.systemUptime < deadline",
                 "verified.publish(VirtualDesktopMode.Sample"],
        "waiting on the publication lock cannot let an expired ticket open")

let starting = slice(coordinator, from: "private func startVirtualDesktop(", to: "private func openApprovedApp(")
inOrder(starting, ["virtualDesktopCurtainHandoff = true", "stopScopedShare(reason: \"virtualDesktop.handoff\"",
                   "capture.revokeStarts()", "active = .none", "encoder = nil", "server.resetForNewStream()",
                   "virtualDesktopSurface(for: connection)", "virtualDesktopHost.open("],
        "handoff retains the curtain and retires the outgoing pipeline even if replacement fails")
inOrder(starting, ["loadCreateLatchIfNeeded()", "!createLatch.held", "displayLedger.mayCreate",
                   "headlessCensus()", "census.functioningPhysical > 0", "onActualCreate: noteCreate"],
        "real Virtual Desktop creation uses the shared latch and functioning physical census")
let desktopHost = sourceText("Sources/SillHost/VirtualDesktopHost.swift")
inOrder(desktopHost, ["guard mayCreate(), still()", "onActualCreate(.armed)", "try VirtualDisplay(",
                     "onActualCreate(.failed)", "onActualCreate(.created)", "await made.waitUntilOnline()"],
        "create events bracket the actual constructor and settle before online wait")
inOrder(publisher, ["guard openVerifiedCapture", "virtualDesktopCurtainHandoff = false",
                    "noteDarkenShareBegan()", "watchVirtualDesktopGeometry()"],
        "only the successful commit completes the curtain handoff")
let repeatDelivery = slice(coordinator, from: "private func applyVerifiedDesktopInput(", to: "private func releaseOnly(")
let injectorSource = sourceText("Sources/SillHost/InputInjector.swift")
let repeatStep = slice(injectorSource, from: "private func repeatStep(", to: "private func postRepeat(")
inOrder(repeatDelivery, ["VirtualDesktopMode.inputOwns", "self.server.verifiedProof", "guard stillAuthorized()",
                         "repeatAuthorization: stillAuthorized"],
        "the delivered key and its repeat keep the original stamped authorization")
inOrder(repeatStep, ["repeatAuthorization?()", "stopRepeating()", "postRepeat("],
        "loss of proof ends the held repeat before posting")
check("a background viewer cannot use or publish a binding from its old lifetime",
      opener.contains("foreground: foreground")
      && setter.contains("foreground?() == true")
      && sourceText("Sources/SillHost/StreamServer.swift").contains("guard verifiedForeground?() == true else { return 0 }")
      && starting.contains("guard let foreground, foreground(), !Task.isCancelled")
      && coordinator.contains("virtualDesktopOwned(by: id), virtualDesktopForeground?() != true"))
struct PickerRequest {
    var kind: String
    var pinned: Bool
    var locked: Bool
    var hasModes: Bool
    var witness: Bool
    var lockMatches: Bool
    var activeMode: String
    var permits: Bool
    var hasCallback: Bool
}

struct PickerCallbackRecord {
    var passedSelection: Bool
    var foregroundWitness: Bool
}

enum PickerValue: Equatable {
    case missing
    case flag(Bool)
    case token(String)
}

var pickerDriveError = ""

enum Tok: Equatable {
    case id(String)
    case op(String)
    case not, qmark, colon, comma, lparen, rparen, lbrace, rbrace, eof
}

struct Parser {
    var toks: [Tok]
    var i = 0
    func peek(_ ahead: Int = 0) -> Tok {
        let j = i + ahead
        return j < toks.count ? toks[j] : .eof
    }
    mutating func pop() -> Tok {
        let t = peek()
        if i < toks.count { i += 1 }
        return t
    }
}

indirect enum Expr {
    case id(String)
    case call(String, [Expr])
    case optionalCall(String, [Expr])
    case unaryNot(Expr)
    case binary(String, Expr, Expr)
    case ternary(Expr, Expr, Expr)
    case map(Expr, Expr)
}

func tokenize(_ text: String) -> [Tok] {
    let chars = Array(text)
    var i = 0
    var out: [Tok] = []
    func isIdent(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "$" }
    while i < chars.count {
        let c = chars[i]
        if c.isWhitespace { i += 1; continue }
        if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
            while i < chars.count && chars[i] != "\n" { i += 1 }
            continue
        }
        if c == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
            i += 2
            while i + 1 < chars.count && !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
            i = min(i + 2, chars.count)
            continue
        }
        if c == "\"" {
            i += 1
            while i < chars.count && chars[i] != "\"" {
                if chars[i] == "\\" { i += 1 }
                if i < chars.count { i += 1 }
            }
            if i < chars.count { i += 1 }
            out.append(.id("\"string\""))
            continue
        }
        if i + 1 < chars.count {
            let two = String(chars[i...i + 1])
            if two == "==" || two == "!=" || two == "&&" || two == "||" {
                out.append(.op(two)); i += 2; continue
            }
        }
        switch c {
        case "!": out.append(.not); i += 1
        case "?": out.append(.qmark); i += 1
        case ":": out.append(.colon); i += 1
        case ",": out.append(.comma); i += 1
        case "(": out.append(.lparen); i += 1
        case ")": out.append(.rparen); i += 1
        case "{": out.append(.lbrace); i += 1
        case "}": out.append(.rbrace); i += 1
        default:
            if c == "." || isIdent(c) {
                let start = i
                if c == "." { i += 1 }
                while i < chars.count && isIdent(chars[i]) { i += 1 }
                while i < chars.count && chars[i] == "." && i + 1 < chars.count && isIdent(chars[i + 1]) {
                    i += 1
                    while i < chars.count && isIdent(chars[i]) { i += 1 }
                }
                out.append(.id(String(chars[start..<i])))
            } else {
                i += 1
            }
        }
    }
    return out
}

func parseExpression(_ text: String) -> Expr? {
    var p = Parser(toks: tokenize(text))
    guard let expr = parseTernary(&p), case .eof = p.peek() else { return nil }
    return expr
}

func parseTernary(_ p: inout Parser) -> Expr? {
    guard let cond = parseOr(&p) else { return nil }
    if case .qmark = p.peek() {
        _ = p.pop()
        guard let yes = parseTernary(&p), case .colon = p.pop(), let no = parseTernary(&p) else { return nil }
        return .ternary(cond, yes, no)
    }
    return cond
}

func parseOr(_ p: inout Parser) -> Expr? {
    guard var left = parseAnd(&p) else { return nil }
    while case .op("||") = p.peek() {
        _ = p.pop()
        guard let right = parseAnd(&p) else { return nil }
        left = .binary("||", left, right)
    }
    return left
}

func parseAnd(_ p: inout Parser) -> Expr? {
    guard var left = parseCmp(&p) else { return nil }
    while case .op("&&") = p.peek() {
        _ = p.pop()
        guard let right = parseCmp(&p) else { return nil }
        left = .binary("&&", left, right)
    }
    return left
}

func parseCmp(_ p: inout Parser) -> Expr? {
    guard var left = parseUnary(&p) else { return nil }
    if case .op(let op) = p.peek(), op == "==" || op == "!=" {
        _ = p.pop()
        guard let right = parseUnary(&p) else { return nil }
        left = .binary(op, left, right)
    }
    return left
}

func parseUnary(_ p: inout Parser) -> Expr? {
    if case .not = p.peek() {
        _ = p.pop()
        guard let inner = parseUnary(&p) else { return nil }
        return .unaryNot(inner)
    }
    return parsePrimary(&p)
}

func calleeName(_ expr: Expr) -> String {
    if case .id(let name) = expr { return name }
    return ""
}

func parsePrimary(_ p: inout Parser) -> Expr? {
    if case .lparen = p.peek() {
        _ = p.pop()
        guard let inner = parseTernary(&p), case .rparen = p.pop() else { return nil }
        return parsePostfix(inner, &p)
    }
    guard case .id(let name) = p.pop() else { return nil }
    return parsePostfix(.id(name), &p)
}

func parseArg(_ p: inout Parser) -> Expr? {
    if case .id = p.peek(), case .colon = p.peek(1) {
        _ = p.pop(); _ = p.pop()
    }
    return parseTernary(&p)
}

func parsePostfix(_ base: Expr, _ p: inout Parser) -> Expr? {
    var expr = base
    while true {
        if case .qmark = p.peek(), case .lparen = p.peek(1) {
            _ = p.pop(); _ = p.pop()
            var args: [Expr] = []
            if !parseArgList(&p, &args) { return nil }
            expr = .optionalCall(calleeName(expr), args)
            continue
        }
        if case .lparen = p.peek() {
            _ = p.pop()
            var args: [Expr] = []
            if !parseArgList(&p, &args) { return nil }
            expr = .call(calleeName(expr), args)
            continue
        }
        if case .id(let member) = p.peek(), member == ".map", case .lbrace = p.peek(1) {
            _ = p.pop(); _ = p.pop()
            guard let body = parseTernary(&p), case .rbrace = p.pop() else { return nil }
            expr = .map(expr, body)
            continue
        }
        break
    }
    return expr
}

func parseArgList(_ p: inout Parser, _ args: inout [Expr]) -> Bool {
    if case .rparen = p.peek() { _ = p.pop(); return true }
    while true {
        guard let arg = parseArg(&p) else { return false }
        args.append(arg)
        if case .comma = p.peek() { _ = p.pop(); continue }
        if case .rparen = p.peek() { _ = p.pop(); return true }
        return false
    }
}

func sameValue(_ left: PickerValue, _ right: PickerValue) -> Bool {
    switch (left, right) {
    case (.missing, .missing): return true
    case (.flag(let a), .flag(let b)): return a == b
    case (.token(let a), .token(let b)): return a == b
    default: return false
    }
}

func resolveName(_ name: String, _ request: PickerRequest, _ bind: [String: PickerValue]) -> PickerValue? {
    if let bound = bind[name] { return bound }
    switch name {
    case "nil": return .missing
    case "true": return .flag(true)
    case "false": return .flag(false)
    case "header.kind": return .token(request.kind)
    case ".windowPicker": return .token("windowPicker")
    case ".viewport": return .token("viewport")
    case ".windows": return .token("windows")
    case ".mirror": return .token("mirror")
    case "client.route.fingerprint": return request.pinned ? .token("fingerprint") : .missing
    case "arrived.locked": return .flag(request.locked)
    case "client.viewerModes": return request.hasModes ? .token("modes") : .missing
    case "self.onScopedPicker": return request.hasCallback ? .token("callback") : .missing
    case "modes.selected": return request.hasModes ? .token("selection") : .missing
    case "modes.activeMode": return .token(request.activeMode)
    case "selected.lockRevision": return request.lockMatches ? .token("revision") : .token("other-revision")
    case "lockAtArrival.revision": return .token("revision")
    case "self.scopedPublication": return .token("publication")
    case ".ping": return .token(".ping")
    case ".clientStats": return .token(".clientStats")
    case ".hello": return .token(".hello")
    case ".pairingWanted": return .token(".pairingWanted")
    case ".selectSource": return .token(".selectSource")
    default:
        return nil
    }
}

let modeledRoutingNames: Set<String> = [
    "nil", "true", "false",
    "header.kind",
    ".windowPicker", ".viewport", ".windows", ".mirror",
    ".ping", ".clientStats", ".hello", ".pairingWanted", ".selectSource",
    "client.route.fingerprint", "arrived.locked", "client.viewerModes",
    "self.onScopedPicker", "self.scopedPublication",
    "modes.selected", "modes.activeMode", "selected.lockRevision", "lockAtArrival.revision",
]

func evalCall(_ name: String, _ request: PickerRequest) -> PickerValue? {
    switch name {
    case "client.pickerForeground": return request.witness ? .token("witness") : .missing
    case "WindowPickerMessage.parse": return .token("action")
    case "modes.permitsPicker": return .flag(request.permits)
    case "StreamMessage": return .token("message")
    case "onScopedPicker": return .token("callback")
    case "ObjectIdentifier": return .token("identifier")
    default: return nil
    }
}

func referencesUnknownCall(_ expr: Expr, _ request: PickerRequest) -> Bool {
    switch expr {
    case .id:
        return false
    case .call(let name, let args):
        if evalCall(name, request) == nil { return true }
        return args.contains { referencesUnknownCall($0, request) }
    case .optionalCall:
        return true
    case .unaryNot(let inner):
        return referencesUnknownCall(inner, request)
    case .binary(_, let left, let right):
        return referencesUnknownCall(left, request) || referencesUnknownCall(right, request)
    case .ternary(let cond, let yes, let no):
        return referencesUnknownCall(cond, request) || referencesUnknownCall(yes, request)
            || referencesUnknownCall(no, request)
    case .map(let receiver, let body):
        return referencesUnknownCall(receiver, request) || referencesUnknownCall(body, request)
    }
}

func evalExpr(_ expr: Expr, _ request: PickerRequest, _ bind: [String: PickerValue]) -> PickerValue? {
    switch expr {
    case .id(let name):
        return resolveName(name, request, bind)
    case .unaryNot(let inner):
        guard case .flag(let value)? = evalExpr(inner, request, bind) else { return nil }
        return .flag(!value)
    case .binary(let op, let left, let right):
        guard let lv = evalExpr(left, request, bind), let rv = evalExpr(right, request, bind) else { return nil }
        switch op {
        case "&&":
            guard case .flag(let a) = lv, case .flag(let b) = rv else { return nil }
            return .flag(a && b)
        case "||":
            guard case .flag(let a) = lv, case .flag(let b) = rv else { return nil }
            return .flag(a || b)
        case "==": return .flag(sameValue(lv, rv))
        case "!=": return .flag(!sameValue(lv, rv))
        default: return nil
        }
    case .ternary(let cond, let yes, let no):
        guard case .flag(let value)? = evalExpr(cond, request, bind) else { return nil }
        return evalExpr(value ? yes : no, request, bind)
    case .call(let name, let args):
        if let bound = bind[name] { return bound }
        if referencesUnknownCall(.call(name, args), request) { return nil }
        return evalCall(name, request)
    case .optionalCall:
        return nil
    case .map(let receiver, let body):
        guard let base = evalExpr(receiver, request, bind) else { return nil }
        if case .missing = base { return .missing }
        return evalExpr(body, request, bind)
    }
}

func isCallback(_ name: String, _ bind: [String: PickerValue]) -> Bool {
    if name == "onScopedPicker" { return true }
    if case .token("callback")? = bind[name] { return true }
    return false
}

final class BlockScan {
    let chars: [Character]
    var i = 0
    init(_ text: String) { chars = Array(text) }
    func skip() { while i < chars.count && chars[i].isWhitespace { i += 1 } }
    func starts(_ prefix: String) -> Bool {
        let want = Array(prefix)
        guard i + want.count <= chars.count else { return false }
        return Array(chars[i..<(i + want.count)]) == want
    }
    func eat(_ prefix: String) -> Bool {
        guard starts(prefix) else { return false }
        i += prefix.count
        return true
    }
    func startsKeyword(_ word: String) -> Bool {
        let want = Array(word)
        guard i + want.count <= chars.count else { return false }
        guard Array(chars[i..<(i + want.count)]) == want else { return false }
        if i > 0 {
            let prev = chars[i - 1]
            if prev.isLetter || prev.isNumber || prev == "_" { return false }
        }
        let after = i + want.count
        if after < chars.count {
            let next = chars[after]
            if next.isLetter || next.isNumber || next == "_" { return false }
        }
        return true
    }
    func eatKeyword(_ word: String) -> Bool {
        guard startsKeyword(word) else { return false }
        i += word.count
        return true
    }
    var rest: String { i >= chars.count ? "" : String(chars[i...]) }
}

func readBalanced(_ scan: BlockScan, open: Character, close: Character) -> String? {
    scan.skip()
    guard scan.i < scan.chars.count, scan.chars[scan.i] == open else { return nil }
    var depth = 0
    let start = scan.i + 1
    while scan.i < scan.chars.count {
        let c = scan.chars[scan.i]
        if c == open { depth += 1 }
        if c == close {
            depth -= 1
            if depth == 0 {
                let body = String(scan.chars[start..<scan.i])
                scan.i += 1
                return body
            }
        }
        scan.i += 1
    }
    return nil
}

func readCondition(_ scan: BlockScan) -> String? {
    let start = scan.i
    var paren = 0, brace = 0, bracket = 0
    while scan.i < scan.chars.count {
        let c = scan.chars[scan.i]
        if c == "(" { paren += 1 }
        else if c == ")" { paren -= 1 }
        else if c == "[" { bracket += 1 }
        else if c == "]" { bracket -= 1 }
        else if c == "{" {
            if paren == 0 && brace == 0 && bracket == 0 {
                return String(scan.chars[start..<scan.i])
            }
            brace += 1
        } else if c == "}" {
            brace -= 1
        }
        scan.i += 1
    }
    return nil
}

func continuesLine(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    return trimmed.hasSuffix(":") || trimmed.hasSuffix("?") || trimmed.hasSuffix(",")
        || trimmed.hasSuffix("&&") || trimmed.hasSuffix("||") || trimmed.hasSuffix("=")
}

func readStatement(_ scan: BlockScan) -> String {
    let start = scan.i
    var paren = 0, brace = 0, bracket = 0
    while scan.i < scan.chars.count {
        let c = scan.chars[scan.i]
        if c == "(" { paren += 1 }
        else if c == ")" { paren -= 1 }
        else if c == "[" { bracket += 1 }
        else if c == "]" { bracket -= 1 }
        else if c == "{" { brace += 1 }
        else if c == "}" { brace -= 1 }
        else if c == "\n", paren == 0, brace == 0, bracket == 0 {
            let line = String(scan.chars[start..<scan.i])
            if continuesLine(line) { scan.i += 1; continue }
            let stmt = String(scan.chars[start..<scan.i])
            scan.i += 1
            return stmt
        }
        scan.i += 1
    }
    return String(scan.chars[start..<scan.i])
}

func splitClauses(_ text: String) -> [String] {
    var parts: [String] = []
    var current = ""
    var paren = 0, brace = 0, bracket = 0
    for c in text {
        if c == "(" { paren += 1 }
        else if c == ")" { paren -= 1 }
        else if c == "[" { bracket += 1 }
        else if c == "]" { bracket -= 1 }
        else if c == "{" { brace += 1 }
        else if c == "}" { brace -= 1 }
        if c == ",", paren == 0, brace == 0, bracket == 0 {
            parts.append(current)
            current = ""
            continue
        }
        current.append(c)
    }
    if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(current) }
    return parts
}

func evalClauses(_ text: String, _ request: PickerRequest, _ bind: inout [String: PickerValue]) -> Bool? {
    for clause in splitClauses(text) {
        let trimmed = clause.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("let ") {
            let rest = trimmed.dropFirst(4).trimmingCharacters(in: .whitespaces)
            guard let eq = rest.firstIndex(of: "=") else { pickerDriveError = "let without ="; return nil }
            let name = rest[..<eq].trimmingCharacters(in: .whitespaces)
            let exprText = rest[rest.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let expr = parseExpression(exprText) else { pickerDriveError = "let expr \(exprText)"; return nil }
            guard let value = evalExpr(expr, request, bind) else { pickerDriveError = "let value \(exprText)"; return nil }
            if case .missing = value { return false }
            bind[String(name)] = value
        } else {
            guard let expr = parseExpression(trimmed) else { pickerDriveError = "clause \(trimmed)"; return nil }
            guard case .flag(let ok)? = evalExpr(expr, request, bind) else { pickerDriveError = "clause value \(trimmed)"; return nil }
            if !ok { return false }
        }
    }
    return true
}

func recordCallback(_ expr: Expr, _ request: PickerRequest, _ bind: [String: PickerValue], _ records: inout [PickerCallbackRecord]) -> Bool {
    guard case .call(_, let args) = expr, args.count >= 5 else {
        pickerDriveError = "callback arity"
        return false
    }
    guard let selection = evalExpr(args[3], request, bind), let foreground = evalExpr(args[4], request, bind) else {
        pickerDriveError = "callback args"
        return false
    }
    let passedSelection: Bool
    switch selection {
    case .missing: passedSelection = false
    case .token("selection"): passedSelection = true
    default:
        pickerDriveError = "selection \(selection)"
        return false
    }
    let witness: Bool
    switch foreground {
    case .token("witness"): witness = true
    case .missing: witness = false
    default:
        pickerDriveError = "foreground \(foreground)"
        return false
    }
    records.append(PickerCallbackRecord(passedSelection: passedSelection, foregroundWitness: witness))
    return true
}

final class PickerDrive {
    var returned = false
}

func leadingControl(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let words = ["return", "throw", "guard", "switch", "for", "while", "do", "defer", "break", "continue", "repeat", "catch", "fallthrough"]
    for word in words {
        guard trimmed.hasPrefix(word) else { continue }
        let rest = trimmed.dropFirst(word.count)
        if let next = rest.first, next.isLetter || next.isNumber || next == "_" { continue }
        return word
    }
    return nil
}

func execStatement(_ text: String, _ request: PickerRequest, _ bind: inout [String: PickerValue], _ records: inout [PickerCallbackRecord], _ drive: PickerDrive) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return true }
    if let word = leadingControl(trimmed) {
        if word == "return" || word == "throw" {
            drive.returned = true
            return true
        }
        pickerDriveError = "unrecognized control flow in receive routing; update the check"
        return false
    }
    if isLetBinding(trimmed) {
        guard let held = evalClauses(trimmed, request, &bind) else {
            pickerDriveError = "unrecognized control flow in receive routing; update the check"
            return false
        }
        if !held {
            pickerDriveError = "unrecognized control flow in receive routing; update the check"
            return false
        }
        return true
    }
    guard let expr = parseExpression(trimmed) else {
        pickerDriveError = "unrecognized control flow in receive routing; update the check"
        return false
    }
    if case .call(let name, _) = expr, isCallback(name, bind) {
        return recordCallback(expr, request, bind, &records)
    }
    pickerDriveError = "unrecognized control flow in receive routing; update the check"
    return false
}

func isLetBinding(_ text: String) -> Bool {
    guard text.hasPrefix("let") else { return false }
    let rest = text.dropFirst(3)
    if let next = rest.first, next.isLetter || next.isNumber || next == "_" { return false }
    return true
}

func readUntilKeyword(_ scan: BlockScan, _ word: String) -> String? {
    let start = scan.i
    var paren = 0, brace = 0, bracket = 0
    while scan.i < scan.chars.count {
        let c = scan.chars[scan.i]
        if c == "(" { paren += 1 }
        else if c == ")" { paren -= 1 }
        else if c == "[" { bracket += 1 }
        else if c == "]" { bracket -= 1 }
        else if c == "{" { brace += 1 }
        else if c == "}" { brace -= 1 }
        else if paren == 0, brace == 0, bracket == 0, scan.startsKeyword(word) {
            return String(scan.chars[start..<scan.i])
        }
        scan.i += 1
    }
    return nil
}

func execGuard(_ scan: BlockScan, _ request: PickerRequest, _ bind: inout [String: PickerValue], _ records: inout [PickerCallbackRecord], _ drive: PickerDrive) -> Bool {
    scan.skip()
    guard scan.eatKeyword("guard") else {
        pickerDriveError = "unrecognized control flow in receive routing; update the check"
        return false
    }
    scan.skip()
    guard let condition = readUntilKeyword(scan, "else") else {
        pickerDriveError = "unrecognized control flow in receive routing; update the check"
        return false
    }
    guard scan.eatKeyword("else") else {
        pickerDriveError = "unrecognized control flow in receive routing; update the check"
        return false
    }
    scan.skip()
    guard let body = readBalanced(scan, open: "{", close: "}") else {
        pickerDriveError = "unrecognized control flow in receive routing; update the check"
        return false
    }
    var taken = bind
    guard let decision = evalClauses(condition, request, &taken) else {
        pickerDriveError = "unrecognized control flow in receive routing; update the check"
        return false
    }
    if !guardElseExits(body, request, bind) {
        if pickerDriveError.isEmpty {
            pickerDriveError = "unrecognized control flow in receive routing; update the check"
        }
        return false
    }
    if !decision {
        if !execBlock(body, request, bind, &records, drive) { return false }
        if !drive.returned {
            pickerDriveError = "unrecognized control flow in receive routing; update the check"
            return false
        }
    }
    return true
}

func guardElseExits(_ body: String, _ request: PickerRequest, _ bind: [String: PickerValue]) -> Bool {
    var throwaway: [PickerCallbackRecord] = []
    let saved = pickerDriveError
    let probe = PickerDrive()
    guard execBlock(body, request, bind, &throwaway, probe) else { return false }
    pickerDriveError = saved
    return probe.returned
}

func execBlock(_ text: String, _ request: PickerRequest, _ bind: [String: PickerValue], _ records: inout [PickerCallbackRecord], _ drive: PickerDrive) -> Bool {
    let scan = BlockScan(text)
    var local = bind
    while true {
        scan.skip()
        if scan.i >= scan.chars.count || drive.returned { return true }
        if scan.startsKeyword("guard") {
            if !execGuard(scan, request, &local, &records, drive) { return false }
            if drive.returned { return true }
            continue
        }
        if scan.startsKeyword("if") {
            if !execIf(scan, request, &local, &records, drive) { return false }
            if drive.returned { return true }
            continue
        }
        if scan.startsKeyword("return") || scan.startsKeyword("throw") {
            _ = readStatement(scan)
            drive.returned = true
            return true
        }
        if scan.startsKeyword("switch") || scan.startsKeyword("for") || scan.startsKeyword("while")
            || scan.startsKeyword("defer") || scan.startsKeyword("do") || scan.startsKeyword("break")
            || scan.startsKeyword("continue") || scan.startsKeyword("repeat") || scan.startsKeyword("catch")
            || scan.startsKeyword("fallthrough") {
            pickerDriveError = "unrecognized control flow in receive routing; update the check"
            return false
        }
        if scan.i < scan.chars.count && scan.chars[scan.i] == "{" {
            guard let inner = readBalanced(scan, open: "{", close: "}") else {
                pickerDriveError = "unrecognized control flow in receive routing; update the check"
                return false
            }
            if !execBlock(inner, request, local, &records, drive) { return false }
            if drive.returned { return true }
            continue
        }
        let stmt = readStatement(scan)
        if !execStatement(stmt, request, &local, &records, drive) { return false }
        if drive.returned { return true }
    }
}

func execIf(_ scan: BlockScan, _ request: PickerRequest, _ bind: inout [String: PickerValue], _ records: inout [PickerCallbackRecord], _ drive: PickerDrive) -> Bool {
    scan.skip()
    guard scan.eat("if") else { pickerDriveError = "expected if"; return false }
    scan.skip()
    guard let condition = readCondition(scan) else { pickerDriveError = "condition"; return false }
    guard let body = readBalanced(scan, open: "{", close: "}") else { pickerDriveError = "if body"; return false }
    var takenBind = bind
    let decision = evalClauses(condition, request, &takenBind)
    guard let decision else {
        pickerDriveError = "unrecognized control flow in receive routing; update the check"
        return false
    }
    if decision {
        if !execBlock(body, request, takenBind, &records, drive) { return false }
    }
    scan.skip()
    if scan.eat("else") {
        scan.skip()
        if scan.startsKeyword("if") {
            if decision { return skipIf(scan) }
            return execIf(scan, request, &bind, &records, drive)
        }
        guard let elseBody = readBalanced(scan, open: "{", close: "}") else { pickerDriveError = "else body"; return false }
        if !decision {
            if !execBlock(elseBody, request, bind, &records, drive) { return false }
        }
    }
    return true
}

func skipIf(_ scan: BlockScan) -> Bool {
    scan.skip()
    guard scan.eat("if") else { return false }
    scan.skip()
    guard readCondition(scan) != nil, readBalanced(scan, open: "{", close: "}") != nil else { return false }
    scan.skip()
    if scan.eat("else") {
        scan.skip()
        if scan.startsKeyword("if") { return skipIf(scan) }
        return readBalanced(scan, open: "{", close: "}") != nil
    }
    return true
}

func stripSwiftComments(_ source: String) -> String {
    var out = ""
    let chars = Array(source)
    var i = 0
    while i < chars.count {
        if chars[i] == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
            while i < chars.count && chars[i] != "\n" { i += 1 }
            continue
        }
        if chars[i] == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
            i += 2
            while i + 1 < chars.count && !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
            i = min(i + 2, chars.count)
            continue
        }
        if chars[i] == "\"" {
            out.append(chars[i]); i += 1
            while i < chars.count {
                out.append(chars[i])
                if chars[i] == "\\" { i += 1; if i < chars.count { out.append(chars[i]); i += 1 }; continue }
                if chars[i] == "\"" { i += 1; break }
                i += 1
            }
            continue
        }
        out.append(chars[i])
        i += 1
    }
    return out
}

func balancedSpanEnd(_ source: String, open: String.Index) -> String.Index? {
    var depth = 0
    var i = open
    while i < source.endIndex {
        let c = source[i]
        if c == "\"" {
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
        if c == "{" { depth += 1 }
        else if c == "}" {
            depth -= 1
            if depth == 0 { return source.index(after: i) }
        }
        i = source.index(after: i)
    }
    return nil
}

/// The scoped-publication `if`, from its condition through the window-picker branch. The
/// condition is evaluated; a branch inserted ahead of that picker is on the path.
func pickerRouting(_ source: String) -> (condition: String, body: String)? {
    let clean = stripSwiftComments(source)
    let header = "if let publication = self.scopedPublication,"
    let marker = "} else if header.kind == .windowPicker || header.kind == .viewport {"
    guard let pubAt = clean.range(of: header), let mark = clean.range(of: marker),
          mark.lowerBound > pubAt.lowerBound else { return nil }
    let condStart = clean.index(pubAt.lowerBound, offsetBy: 3)
    var i = pubAt.lowerBound
    var paren = 0
    var openPub: String.Index?
    while i < clean.endIndex {
        let c = clean[i]
        if c == "(" { paren += 1 }
        else if c == ")" { paren -= 1 }
        else if c == "{", paren == 0 { openPub = i; break }
        i = clean.index(after: i)
    }
    guard let openPub, condStart < openPub else { return nil }
    let branchOpen = clean.index(before: mark.upperBound)
    guard clean[branchOpen] == "{", let branchEnd = balancedSpanEnd(clean, open: branchOpen) else { return nil }
    let start = clean.index(after: openPub)
    guard start < branchEnd else { return nil }
    return (String(clean[condStart..<openPub]), String(clean[start..<branchEnd]))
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


let shippedPickerCondition = "let publication = self.scopedPublication,\n                   header.kind != .ping, header.kind != .clientStats, header.kind != .hello,\n                   header.kind != .pairingWanted "
let shippedPickerBody = "\n                    let id = ObjectIdentifier(c)\n                    if header.kind == .selectSource {\n                        if !arrived.locked, client.route.fingerprint != nil, let grant = publication.grant,\n                           grant.recipient == id, payload.count <= 512 {\n                            self.onScopedGrantMessage?(StreamMessage(kind: header.kind, timestamp: header.timestamp,\n                                                          isKeyframe: header.isKeyframe, payload: payload), c, lockAtArrival, grant.generation)\n                        }\n                    } else if header.kind == .windowPicker || header.kind == .viewport {\n                        // AppShare's device-side pick, and a device's usable area for the shared window's fit\n                        // (`Viewport.fitSharedWindow`, waiting or active): only a pinned session, never while\n                        // locked; the coordinator checks pairing, the advertisement and the Mac's consent.\n                        if client.route.fingerprint != nil, !arrived.locked {\n                            let message = StreamMessage(kind: header.kind, timestamp: header.timestamp,\n                                                        isKeyframe: header.isKeyframe, payload: payload)\n                            if header.kind == .windowPicker || client.viewerModes != nil, let onScopedPicker = self.onScopedPicker {\n                                if let modes = client.viewerModes {\n                                    if let foreground = client.pickerForeground(), let selected = modes.selected, selected.lockRevision == lockAtArrival.revision {\n                                        let permitted = header.kind == .viewport ? modes.activeMode == .windows :\n                                            WindowPickerMessage.parse(payload).map { modes.permitsPicker($0.action, under: selected) } == true\n                                        if permitted { onScopedPicker(message, c, lockAtArrival, selected, foreground) }\n                                    }\n                                } else {\n                                    onScopedPicker(message, c, lockAtArrival, nil, client.pickerForeground())\n                                }\n                            } else {\n                                self.onMessage?(message, c, lockAtArrival)\n                            }\n                        }\n                    }"

// The routing region is compared token by token with the shipped region. A newline is a
// token, and comments are dropped. The only holes are routing conditions. A condition that
// is not the shipped condition must use names, `let`, `!`, `&&`, `||`, `==`, `!=`, `=`,
// `.`, commas, and parentheses, and a call is accepted only when the evaluator models that
// call with no arguments. Anything else — another statement, a changed argument, a second
// callback, a capture, or `#if` — fails closed. A hole that the grammar accepts is still
// evaluated, so a modeled condition that skips a pick fails the callback check.

final class TokWalk {
    let source: String
    let toks: [SrcTok]
    var i = 0
    init(_ source: String) {
        self.source = source
        self.toks = srcTokens(source)
    }
    func peek() -> String? { i < toks.count ? toks[i].text : nil }
    func pop() { if i < toks.count { i += 1 } }
    var done: Bool { i >= toks.count }
}

func takeCondition(_ walk: TokWalk, _ terminator: String) -> String? {
    let start = walk.i
    var depth = 0
    while walk.i < walk.toks.count {
        let token = walk.toks[walk.i].text
        if depth == 0, token == terminator { break }
        if token == "(" || token == "[" || token == "{" { depth += 1 }
        else if token == ")" || token == "]" || token == "}" {
            depth -= 1
            if depth < 0 { return nil }
        }
        walk.i += 1
    }
    guard walk.i > start, walk.i < walk.toks.count, walk.toks[walk.i].text == terminator else { return nil }
    return String(walk.source[walk.toks[start].lower..<walk.toks[walk.i - 1].upper])
}

func routingTokenAllowed(_ text: String) -> Bool {
    if text == "\n" { return true }
    switch text {
    case "!", "&&", "||", "==", "!=", "=", "(", ")", ",", ".": return true
    default: break
    }
    if text.hasPrefix("#") { return false }
    guard let first = text.first, first.isLetter || first == "_" || first == "$" else { return false }
    if text.allSatisfy(\.isNumber) { return false }
    return text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
}

func modeledCallName(_ name: String) -> Bool {
    switch name {
    case "client.pickerForeground", "WindowPickerMessage.parse", "modes.permitsPicker",
         "StreamMessage", "onScopedPicker", "ObjectIdentifier":
        return true
    default:
        return false
    }
}

func callsModeled(_ expr: Expr, _ bound: Set<String> = []) -> Bool {
    switch expr {
    case .id(let name):
        return bound.contains(name) || modeledRoutingNames.contains(name)
    case .call(let name, let args):
        return modeledCallName(name) && args.isEmpty && args.allSatisfy { callsModeled($0, bound) }
    case .unaryNot(let inner):
        return callsModeled(inner, bound)
    case .binary(_, let left, let right):
        return callsModeled(left, bound) && callsModeled(right, bound)
    case .ternary, .optionalCall, .map:
        return false
    }
}

func routingHoleGrammar(_ text: String) -> Bool {
    guard srcTokens(text).allSatisfy({ routingTokenAllowed($0.text) }) else { return false }
    for clause in splitClauses(text) {
        let trimmed = clause.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return false }
        let exprText: String
        if isLetBinding(trimmed) {
            let rest = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
            guard let eq = rest.firstIndex(of: "=") else { return false }
            let name = rest[..<eq].trimmingCharacters(in: .whitespaces)
            if name.isEmpty || name.contains(where: { $0.isWhitespace }) || name.contains(".") { return false }
            if modeledRoutingNames.contains(name) { return false }
            exprText = rest[rest.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            exprText = trimmed
        }
        guard let expr = parseExpression(exprText), callsModeled(expr) else { return false }
    }
    return true
}

func routingConditionAllowed(_ live: String, _ shipped: String) -> Bool {
    if srcTokens(live).map(\.text) == srcTokens(shipped).map(\.text) { return true }
    return routingHoleGrammar(live)
}

func matchIf(_ live: TokWalk, _ shipped: TokWalk) -> Bool {
    guard live.peek() == "if", shipped.peek() == "if" else { return false }
    live.pop(); shipped.pop()
    guard let liveCond = takeCondition(live, "{"), let shipCond = takeCondition(shipped, "{") else { return false }
    guard routingConditionAllowed(liveCond, shipCond) else { return false }
    guard live.peek() == "{", shipped.peek() == "{" else { return false }
    live.pop(); shipped.pop()
    guard matchStatements(live, shipped) else { return false }
    guard live.peek() == "}", shipped.peek() == "}" else { return false }
    live.pop(); shipped.pop()
    return true
}

func matchStatements(_ live: TokWalk, _ shipped: TokWalk) -> Bool {
    while true {
        if live.done && shipped.done { return true }
        let left = live.peek()
        let right = shipped.peek()
        if left == "}" && right == "}" { return true }
        guard let left, let right else { return false }
        if left == "{" && right == "{" {
            live.pop(); shipped.pop()
            guard matchStatements(live, shipped) else { return false }
            guard live.peek() == "}", shipped.peek() == "}" else { return false }
            live.pop(); shipped.pop()
            continue
        }
        if left == "if" && right == "if" {
            guard matchIf(live, shipped) else { return false }
            continue
        }
        if left != right { return false }
        live.pop(); shipped.pop()
    }
}

let receivePublicationAnchor = ["if", "let", "publication", "=", "self", ".", "scopedPublication"]
let receivePickerAnchor = ["else", "if", "header", ".", "kind", "==", ".", "windowPicker"]
let expectedPickerCalls = [
    "receiveLoop onScopedPicker ( message , c , lockAtArrival , selected , foreground )",
    "receiveLoop onScopedPicker ( message , c , lockAtArrival , nil , client . pickerForeground ( ) )",
]

func rejectRouting() {
    pickerDriveError = "unrecognized control flow in receive routing; update the check"
}

func joinRouting(_ tokens: [String]) -> String {
    var out = ""
    var previous = ""
    for text in tokens {
        if !previous.isEmpty, text != "\n", previous != "\n",
           previous != ".", text != ".", previous != "?.", text != "?." {
            out.append(" ")
        }
        out.append(text)
        previous = text
    }
    return out
}

func takeRouteCondition(_ tokens: [SwiftSourceToken], _ index: inout Int) -> [String]? {
    let start = index
    var depth = 0
    while index < tokens.count {
        let token = tokens[index].text
        if depth == 0, token == "{" || token == "else" { break }
        if token == "(" || token == "[" || token == "{" { depth += 1 }
        else if token == ")" || token == "]" || token == "}" {
            depth -= 1
            if depth < 0 { return nil }
        }
        index += 1
    }
    guard index > start, index < tokens.count else { return nil }
    let end = tokens[index].text
    guard end == "{" || end == "else" else { return nil }
    return tokens[start..<index].map(\.text)
}

func matchRoute(_ live: [SwiftSourceToken], _ shipped: [SwiftSourceToken]) -> Bool {
    var i = 0
    var j = 0
    while i < live.count || j < shipped.count {
        if i < live.count, j < shipped.count, live[i].text == shipped[j].text,
           live[i].text == "if" || live[i].text == "guard" {
            i += 1
            j += 1
            guard let liveCond = takeRouteCondition(live, &i), let shipCond = takeRouteCondition(shipped, &j) else { return false }
            if liveCond != shipCond, !routingHoleGrammar(joinRouting(liveCond)) { return false }
            continue
        }
        guard i < live.count, j < shipped.count, live[i].text == shipped[j].text else { return false }
        i += 1
        j += 1
    }
    return true
}

func matchReceive(_ live: [SwiftSourceToken], _ shipped: [SwiftSourceToken]) -> Bool {
    let liveHits = swiftFindAll(live, receivePublicationAnchor)
    let shipHits = swiftFindAll(shipped, receivePublicationAnchor)
    guard liveHits.count == 1, shipHits.count == 1 else { return false }
    if live[..<liveHits[0]].map(\.text) != shipped[..<shipHits[0]].map(\.text) { return false }
    return matchRoute(Array(live[liveHits[0]...]), Array(shipped[shipHits[0]...]))
}

func pickerCalls(_ tokens: [SwiftSourceToken]) -> [String] {
    var out: [String] = []
    var i = 0
    while i + 1 < tokens.count {
        if tokens[i].text == "onScopedPicker", tokens[i + 1].text == "(" {
            let member = swiftMemberBody(tokens, containing: i)?.name ?? "-"
            if let close = swiftMatchingClose(tokens, open: i + 1) {
                out.append(member + " " + tokens[i...close].map(\.text).joined(separator: " "))
                i = close
            }
        }
        i += 1
    }
    return out
}

func blankSlice(_ source: String, _ blank: String, _ start: String.Index, _ end: String.Index) -> String {
    let chars = Array(blank)
    let a = source.distance(from: source.startIndex, to: start)
    let b = source.distance(from: source.startIndex, to: end)
    guard a >= 0, b <= chars.count, a <= b else { return "" }
    return String(chars[a..<b])
}

func driveScopedPicker(_ source: String, _ request: PickerRequest) -> [PickerCallbackRecord]? {
    pickerDriveError = ""
    let tokens = swiftSourceTokens(source)
    guard let route = swiftFindUnique(tokens, receivePublicationAnchor),
          let member = swiftMemberBody(tokens, containing: route), member.name == "receiveLoop",
          let picker = swiftFindUnique(tokens, receivePickerAnchor),
          picker > route, picker < member.close else {
        rejectRouting()
        return nil
    }
    var brace = picker
    while brace < tokens.count, tokens[brace].text != "{" { brace += 1 }
    guard brace < member.close, let pickerClose = swiftMatchingClose(tokens, open: brace), pickerClose <= member.close,
          let shippedText = try? String(contentsOfFile: "Tests/checks/virtual-desktop-mode/shipped-regions/receive-through-picker.swift", encoding: .utf8) else {
        rejectRouting()
        return nil
    }
    let span = Array(tokens[member.open...pickerClose])
    if !matchReceive(span, swiftSourceTokens(shippedText)) || pickerCalls(tokens) != expectedPickerCalls {
        rejectRouting()
        return nil
    }
    var after = pickerClose + 1
    while after <= member.close {
        if after + 1 < tokens.count, tokens[after].text == "onScopedPicker", tokens[after + 1].text == "(" {
            rejectRouting()
            return nil
        }
        after += 1
    }
    guard let cond = conditionBounds(tokens, route), tokens[cond.brace].text == "{" else {
        rejectRouting()
        return nil
    }
    let blank = swiftBlankComments(source, tokens)
    let condition = blankSlice(source, blank, tokens[cond.start].start, tokens[cond.end].end)
    let body = blankSlice(source, blank, tokens[cond.brace + 1].start, tokens[pickerClose].end)
    var bind: [String: PickerValue] = [:]
    guard let decision = evalClauses(condition, request, &bind) else {
        rejectRouting()
        return nil
    }
    if !decision { return [] }
    var records: [PickerCallbackRecord] = []
    guard execBlock(body, request, bind, &records, PickerDrive()) else {
        if pickerDriveError.isEmpty { rejectRouting() }
        return nil
    }
    return records
}

func conditionBounds(_ tokens: [SwiftSourceToken], _ ifAt: Int) -> (start: Int, end: Int, brace: Int)? {
    var i = ifAt + 1
    var depth = 0
    let start = i
    while i < tokens.count {
        let token = tokens[i].text
        if depth == 0, token == "{" { return i > start ? (start, i - 1, i) : nil }
        if token == "(" || token == "[" || token == "{" { depth += 1 }
        else if token == ")" || token == "]" || token == "}" {
            depth -= 1
            if depth < 0 { return nil }
        }
        i += 1
    }
    return nil
}

let receive = sourceText("Sources/SillHost/StreamServer.swift")
let picker = slice(coordinator, from: "private func handlePicker(", to: "private static func exactSource(")
check("a choice keeps its network foreground witness through actor dispatch and any picker task",
      receive.contains("if let foreground = client.pickerForeground(), let selected = modes.selected, selected.lockRevision == lockAtArrival.revision")
      && receive.contains("if permitted { onScopedPicker(message, c, lockAtArrival, selected, foreground) }")
      && receive.contains("onScopedPicker(message, c, lockAtArrival, nil, client.pickerForeground())")
      && coordinator.contains("arrived: arrived.reading, pickerForeground: foreground")
      && picker.contains("guard desktop == .scoped || foreground?() == true")
      && picker.contains("foreground: foreground")
      && !starting.contains("server.verifiedViewerForeground"))
let selectedRequest = PickerRequest(kind: "windowPicker", pinned: true, locked: false, hasModes: true, witness: true,
                                    lockMatches: true, activeMode: "windows", permits: true, hasCallback: true)
let legacyRequest = PickerRequest(kind: "windowPicker", pinned: true, locked: false, hasModes: false, witness: true,
                                  lockMatches: false, activeMode: "windows", permits: true, hasCallback: true)
let selectedPick = driveScopedPicker(receive, selectedRequest)
let selectedDriveError = pickerDriveError
let legacyPick = driveScopedPicker(receive, legacyRequest)
if selectedPick == nil || legacyPick == nil {
    let reason = selectedPick == nil && !selectedDriveError.isEmpty ? selectedDriveError : pickerDriveError
    print("FAIL picker drive \(reason)")
}
check("a selected-mode pick and a legacy window pick each record their selection and foreground witness",
      selectedPick?.count == 1 && selectedPick?.first?.passedSelection == true && selectedPick?.first?.foregroundWitness == true
      && legacyPick?.count == 1 && legacyPick?.first?.passedSelection == false && legacyPick?.first?.foregroundWitness == true)
let curtainEnd = slice(coordinator, from: "private func endVirtualDesktopCurtain(", to: "private func stopVirtualDesktop(")
check("an explicit viewer disconnect preserves the curtain before the socket closes",
      coordinator.contains("stopVirtualDesktop(reason: .viewerDisconnect, owner: virtualDesktopOwners[id])")
      && curtainEnd.contains("case .viewerDisconnect: cause = \"viewer.disconnect\"")
      && curtainEnd.contains("server.hasExplicitDisconnect"))
let captureLoss = slice(captureSource, from: "func stream(_ stream: SCStream, didStopWithError", to: "print(\"Capture stream stopped")
inOrder(captureLoss, ["stateLock.withLock", "guard stream === self.stream", "self.stream = nil",
                      "self.onFrame = nil", "self.onAttachedFrame = nil", "scopedUnavailable?(loss)"],
        "capture loss detaches callbacks under exact stream ownership before recovery runs")
check("a start does not publish the catalog through the generic sender", !starting.contains("sendVirtualDesktopCatalog("))
check("a start publishes the committed catalog once",
      starting.components(separatedBy: "publishCommittedVirtualDesktop(").count == 2)
inOrder(starting, [
    "try await startPipeline(",
    "let stagedCatalog = stagedVirtualDesktopCatalog()",
    "let catalogDelivery = virtualDesktopCatalogDelivery(to: connection, window: stagedCatalog)",
    "let contentsAllowed = virtualDesktopContentsAllowed(bundleID)",
    "let placedCrop = readVirtualDesktopCrop()",
    "virtualDesktopStill(fence, connection: connection)",
    "publishCommittedVirtualDesktop(",
], "a start reads and builds the catalog before its final ticket check, then publishes")
check("a start throw releases only that revision and reports denied",
      starting.contains("} catch {\n            releaseVirtualDesktopAcquisition(started.grant, owner: owner, revision: fence.revision)\n            return .denied("))
check("an inherited ticket still reports nothing for the start that was replaced",
      slice(coordinator, from: "private func consumeVirtualDesktop(", to: "private func startVirtualDesktop(").contains("return .inherited"))
check("a successor still inherits on the existing owner and connection",
      slice(coordinator, from: "private func adoptVirtualDesktopAttempt(", to: "private func settleVirtualDesktopPick(").contains("successorInheritsPick("))
check("stopping clears the committed catalog",
      slice(coordinator, from: "private func stopVirtualDesktop(", to: "private func releaseVirtualDesktopAcquisition(").contains(
        "virtualDesktopCommittedCatalog = (id: 0, local: .zero, title: \"\", app: \"\", bundle: \"\")"))
check("the owning start still detaches the predecessor callbacks under the capture lock",
      captureSource.contains("stateLock.withLock { () -> (owned: Bool, previous: SCStream?, scoped: Bool, ticket: UInt64) in")
      && captureSource.contains("reservation.detach(ticket, from: &self.stream, frame: &self.onFrame, attached: &self.onAttachedFrame)"))

if failed == 0 {
    print("virtual-desktop-mode: ok")
} else {
    print("virtual-desktop-mode: \(failed) failed")
    exit(1)
}
