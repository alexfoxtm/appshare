import CoreGraphics
import Foundation

func check(_ ok: Bool, _ what: String) {
    precondition(ok, what)
}

let frame = CGRect(x: 10, y: 20, width: 100, height: 50)
check(ScopedPopupClick.strictlyInside(CGPoint(x: 10.5, y: 20.5), frame), "a point just inside the minimum edges is inside")
check(ScopedPopupClick.strictlyInside(CGPoint(x: 60, y: 40), frame), "the centre is inside")
check(!ScopedPopupClick.strictlyInside(CGPoint(x: 10, y: 40), frame), "the minimum x edge is not strictly inside")
check(!ScopedPopupClick.strictlyInside(CGPoint(x: 110, y: 40), frame), "the maximum x edge is not strictly inside")
check(!ScopedPopupClick.strictlyInside(CGPoint(x: 50, y: 20), frame), "the minimum y edge is not strictly inside")
check(!ScopedPopupClick.strictlyInside(CGPoint(x: 50, y: 70), frame), "the maximum y edge is not strictly inside")
check(!ScopedPopupClick.strictlyInside(CGPoint(x: 9, y: 40), frame), "a point outside is refused")
check(!ScopedPopupClick.strictlyInside(CGPoint(x: CGFloat.nan, y: 40), frame), "a non-finite point is refused")
check(!ScopedPopupClick.strictlyInside(CGPoint(x: 50, y: 40), CGRect(x: 0, y: 0, width: 0, height: 10)), "a zero frame is refused")
let menuPoint = CGPoint(x: 60, y: 40)
check(ScopedPopupClick.coarseHitCoversTarget(role: "AXWebArea", frame: frame, at: menuPoint) { true },
      "an in-window menu can be clicked when the hit is only its document ancestor")
check(!ScopedPopupClick.coarseHitCoversTarget(role: "AXButton", frame: frame, at: menuPoint) { true }
      && !ScopedPopupClick.coarseHitCoversTarget(role: "AXWebArea", frame: frame, at: menuPoint) { false },
      "a concrete hit or an unrelated document cannot use the menu's old frame")

check(ScopedPopupClick.hasPopup(from: true), "a true popup flag counts")
check(!ScopedPopupClick.hasPopup(from: false), "a false popup flag does not")
check(ScopedPopupClick.hasPopup(from: "menu"), "aria-haspopup menu counts")
check(ScopedPopupClick.hasPopup(from: "AXMenu"), "an AX menu popup value counts")
check(!ScopedPopupClick.hasPopup(from: "none"), "haspopup none does not")
check(!ScopedPopupClick.hasPopup(from: "false"), "the string false does not")
check(!ScopedPopupClick.hasPopup(from: ""), "an empty popup value does not")
check(!ScopedPopupClick.hasPopup(from: nil), "a missing popup value does not")

check(ScopedPopupClick.roleIsProtected("AXSecureTextField", subrole: nil, protectedContent: nil), "a secure role is protected")
check(ScopedPopupClick.roleIsProtected("AXTextField", subrole: "AXSecureTextField", protectedContent: false), "a secure subrole is protected")
check(ScopedPopupClick.roleIsProtected("AXTextField", subrole: nil, protectedContent: true), "AXProtectedContent is protected")
check(ScopedPopupClick.roleIsProtected("AXPasswordField", subrole: nil, protectedContent: nil), "a password role is protected")
check(!ScopedPopupClick.roleIsProtected("AXPopUpButton", subrole: nil, protectedContent: false), "a popup button is not protected content")
check(!ScopedPopupClick.roleIsProtected(nil, subrole: nil, protectedContent: nil), "a missing role is not by itself protected")

func control(_ role: String, subrole: String? = nil, popup: Bool = false, web: Bool = false,
             before: Bool? = nil, after: Bool? = nil) -> ScopedPopupClick.Control {
    .init(role: role, subrole: subrole, hasPopup: popup, inWebTree: web, expandedBefore: before, expandedAfter: after)
}
check(ScopedPopupClick.prefersPointer(control("AXPopUpButton", web: true)), "a web popup button takes a pointer click")
check(ScopedPopupClick.prefersPointer(control("AXMenuItem", web: true)), "a web menu item takes a pointer click")
check(ScopedPopupClick.prefersPointer(control("AXMenuItemRadio", web: true)), "a web radio menu item takes a pointer click")
check(ScopedPopupClick.prefersPointer(control("AXRadioButton", web: true)), "a web radio button takes a pointer click")
check(ScopedPopupClick.prefersPointer(control("AXButton", popup: true, web: true)), "a web button with a popup takes a pointer click")
check(ScopedPopupClick.prefersPointer(control("AXMenuItemCheckbox", web: true)), "a web menu checkbox takes a pointer click")
check(ScopedPopupClick.prefersPointer(control("AXCheckBox", web: true)), "a web checkbox takes a pointer click")
check(ScopedPopupClick.prefersPointer(.init(role: "AXButton", subrole: nil, hasPopup: false, inWebTree: true, inWebMenu: true, expandedBefore: nil, expandedAfter: nil)),
      "a button inside a web menu/listbox/popover takes a pointer click")
check(ScopedPopupClick.prefersPointer(control("AXMenuItem", subrole: "AXMenuItemRadio", web: true)), "a menu-item subrole takes a pointer click")
check(!ScopedPopupClick.prefersPointer(control("AXPopUpButton", web: false)), "a native popup button stays on AXPress first")
check(!ScopedPopupClick.prefersPointer(control("AXMenuItem", web: false)), "a native menu item stays on AXPress")
check(!ScopedPopupClick.prefersPointer(control("AXButton", web: true)), "an ordinary web button stays on AXPress")
check(ScopedPopupClick.pressWasNoOp(control("AXPopUpButton", before: false, after: false)), "a popup left collapsed was a no-op")
check(ScopedPopupClick.pressWasNoOp(control("AXButton", popup: true, before: nil, after: false)), "a popup that reads collapsed after the press was a no-op")
check(!ScopedPopupClick.pressWasNoOp(control("AXPopUpButton", before: false, after: true)), "a popup that expanded was not a no-op")
check(!ScopedPopupClick.pressWasNoOp(control("AXPopUpButton", before: true, after: false)), "a popup that collapsed had toggled")
check(!ScopedPopupClick.pressWasNoOp(control("AXPopUpButton", before: false, after: nil)), "a missing expanded value is not proof of a no-op")
check(!ScopedPopupClick.pressWasNoOp(control("AXMenuItem", before: false, after: false)), "a menu item is not a popup-trigger no-op")

// A native list row: AppKit's sidebar and message-list shapes, leaf first, without the window.
func rowSelection(_ roles: [String?], web: Bool = false) -> [Int]? {
    ScopedPopupClick.nativeRowSelection(roles: roles, web: web).map { [$0.row, $0.container] }
}
check(rowSelection(["AXStaticText", "AXCell", "AXRow", "AXOutline", "AXScrollArea", "AXSplitGroup"]) == [2, 3],
      "a tap on an outline row's text selects that row in its outline")
check(rowSelection(["AXStaticText", "AXCell", "AXRow", "AXTable", "AXScrollArea", "AXSplitGroup"]) == [2, 3],
      "a tap on a table row's text selects that row in its table")
check(rowSelection(["AXImage", "AXRow", "AXTable"]) == [1, 2] && rowSelection(["AXRow", "AXOutline"]) == [0, 1],
      "an icon in the row or the row itself selects the row")
check(rowSelection(["AXStaticText", "AXCell", "AXRow", "AXTable", "AXCell", "AXRow", "AXOutline"]) == [2, 3],
      "a table inside an outline row selects the inner row, the one tapped")
check(rowSelection(["AXStaticText", "AXCell", "AXRow", "AXOutline"], web: true) == nil,
      "a row in web content keeps its exact web click")
check(rowSelection(["AXSplitGroup"]) == nil && rowSelection(["AXScrollArea", "AXSplitGroup"]) == nil
      && rowSelection(["AXTable", "AXScrollArea"]) == nil && rowSelection(["AXButton", "AXToolbar"]) == nil,
      "a pane, a table's empty area or a toolbar selects no row")
check(rowSelection(["AXStaticText", "AXRow", "AXList"]) == nil && rowSelection(["AXCell", "AXRow"]) == nil
      && rowSelection(["AXCell", "AXRow", nil, "AXTable"]) == nil,
      "a row whose parent on the path is no table or outline, or unread, selects nothing")
check(ScopedPopupClick.rowSelection(wrote: true, exactlyTheRow: true) == .accepted
      && ScopedPopupClick.rowSelection(wrote: false, exactlyTheRow: true) == .accepted,
      "the container holding exactly the row confirms the tap, even after a slow write")
check(ScopedPopupClick.rowSelection(wrote: true, exactlyTheRow: false) == .refused
      && ScopedPopupClick.rowSelection(wrote: false, exactlyTheRow: false) == .refused,
      "a container that kept another selection refuses the tap")
check(ScopedPopupClick.rowSelection(wrote: true, exactlyTheRow: nil) == .accepted
      && ScopedPopupClick.rowSelection(wrote: false, exactlyTheRow: nil) == .unknown,
      "without a read-back, only a successful write is accepted, and a failed one claims nothing")

func passing() -> ScopedPopupClick.Gate {
    .init(allowsAction: true, trusted: true, secureInput: false, postEventAccess: true, launchMatches: true,
          frontmost: true, windowFocused: true, pointInside: true, uncovered: true, targetAtPoint: true,
          targetInWindow: true, unprotected: true, ownerMatches: true)
}
check(ScopedPopupClick.refusal(passing()) == nil, "every gate open allows the click")
var denied = passing(); denied.allowsAction = false
check(ScopedPopupClick.refusal(denied) == .denied, "a withdrawn grant refuses")
var untrusted = passing(); untrusted.trusted = false
check(ScopedPopupClick.refusal(untrusted) == .untrusted, "Accessibility off refuses")
var secure = passing(); secure.secureInput = true
check(ScopedPopupClick.refusal(secure) == .secureInput, "secure input refuses")
var noPost = passing(); noPost.postEventAccess = false
check(ScopedPopupClick.refusal(noPost) == .noPostAccess, "no permission to post events refuses")
var launched = passing(); launched.launchMatches = false
check(ScopedPopupClick.refusal(launched) == .launchMismatch, "a reused pid refuses")
var back = passing(); back.frontmost = false
check(ScopedPopupClick.refusal(back) == .notFrontmost, "a background app refuses")
var blur = passing(); blur.windowFocused = false
check(ScopedPopupClick.refusal(blur) == .unfocused, "an unfocused window refuses")
var outside = passing(); outside.pointInside = false
check(ScopedPopupClick.refusal(outside) == .outside, "a point outside the frame refuses")
var covered = passing(); covered.uncovered = false
check(ScopedPopupClick.refusal(covered) == .occluded, "a covered point refuses")
var foreign = passing(); foreign.ownerMatches = false; foreign.unprotected = false
check(ScopedPopupClick.refusal(foreign) == .foreign, "a foreign hit is foreign before it is protected")
var protectedHit = passing(); protectedHit.unprotected = false
check(ScopedPopupClick.refusal(protectedHit) == .protectedContent, "protected content under the point refuses")
var otherWindow = passing(); otherWindow.targetInWindow = false
check(ScopedPopupClick.refusal(otherWindow) == .notInWindow, "another window of the same app refuses")
var missed = passing(); missed.targetAtPoint = false
check(ScopedPopupClick.refusal(missed) == .missingTarget, "a different element under the point refuses")
var earlier = passing(); earlier.trusted = false; earlier.uncovered = false
check(ScopedPopupClick.refusal(earlier) == .untrusted, "an earlier gate wins over occlusion")

let spot = CGPoint(x: 5, y: 5)
let over = ScopedPopupClick.Cover(rect: CGRect(x: 0, y: 0, width: 10, height: 10), alpha: 1)
check(ScopedPopupClick.occluded(spot, by: [over], unreadable: false), "a window above the point occludes it")
check(!ScopedPopupClick.occluded(spot, by: [.init(rect: over.rect, alpha: 0)], unreadable: false), "a fully transparent window does not occlude")
check(!ScopedPopupClick.occluded(spot, by: [.init(rect: CGRect(x: 20, y: 20, width: 8, height: 8), alpha: 1)], unreadable: false),
      "a window that misses the point does not occlude")
check(!ScopedPopupClick.occluded(CGPoint(x: 10, y: 5), by: [over], unreadable: false), "the far edge of a cover is outside it")
check(ScopedPopupClick.occluded(spot, by: [], unreadable: true), "an unreadable window list fails closed")
let visible = CGRect(x: 0, y: 30, width: 2560, height: 1370)
let dock = ScopedPopupClick.Cover(rect: CGRect(x: 0, y: 0, width: 2560, height: 1440), alpha: 1, owner: "Dock")
let menu = ScopedPopupClick.Cover(rect: CGRect(x: 0, y: 0, width: 2560, height: 30), alpha: 1, owner: "Window Server")
let other = ScopedPopupClick.Cover(rect: CGRect(x: 0, y: 0, width: 400, height: 300), alpha: 1, owner: "Safari")
check(!ScopedPopupClick.occluded(CGPoint(x: 100, y: 200), by: [dock, menu], unreadable: false, visibleFrames: [visible]),
      "the Dock's full-screen window and the menu bar do not cover a point in the visible frame")
check(ScopedPopupClick.occluded(CGPoint(x: 100, y: 10), by: [menu], unreadable: false, visibleFrames: [visible]),
      "the menu bar still covers a point in the menu bar")
check(ScopedPopupClick.occluded(CGPoint(x: 100, y: 200), by: [other], unreadable: false, visibleFrames: [visible]),
      "another app's window still covers a point in the visible frame")
check(ScopedPopupClick.occluded(CGPoint(x: 100, y: 200), by: [dock], unreadable: false),
      "without a visible frame the Dock window fails closed")
let exactCurtain = DarkenFacts.RaisedCurtain(windowID: 42, pid: 7)
let curtainCover = ScopedPopupClick.Cover(rect: CGRect(x: 0, y: 0, width: 400, height: 300), alpha: 1,
                                          owner: "AppShare", windowID: 42, pid: 7)
let settingsCover = ScopedPopupClick.Cover(rect: CGRect(x: 0, y: 0, width: 400, height: 300), alpha: 1,
                                           owner: "AppShare", windowID: 43, pid: 7)
let permissionCover = ScopedPopupClick.Cover(rect: CGRect(x: 0, y: 0, width: 400, height: 300), alpha: 1,
                                             owner: "UserNotificationCenter", windowID: 42, pid: 8)
check(!ScopedPopupClick.occluded(CGPoint(x: 100, y: 200), by: [curtainCover], unreadable: false, curtains: [exactCurtain]),
      "the exact raised curtain does not occlude the point")
check(ScopedPopupClick.occluded(CGPoint(x: 100, y: 200), by: [curtainCover, settingsCover], unreadable: false, curtains: [exactCurtain]),
      "a Settings window under the curtain still occludes the point")
check(ScopedPopupClick.occluded(CGPoint(x: 100, y: 200), by: [permissionCover], unreadable: false, curtains: [exactCurtain]),
      "a permission window with the curtain's id and another pid still occludes the point")

let notificationOverlay = ScopedPopupClick.Cover(rect: dock.rect, alpha: 1, owner: "Notification Center",
                                                windowID: 55, pid: 9, layer: 23, sharingState: 0)
let notificationBundle = (id: "com.apple.notificationcenterui", path: "/System/Library/CoreServices/NotificationCenter.app")
func notificationOccludes(_ covers: [ScopedPopupClick.Cover], ownerID: String? = notificationBundle.id,
                          ownerPath: String = notificationBundle.path, hit: Int?) -> Bool {
    ScopedPopupClick.occluded(CGPoint(x: 100, y: 200), by: covers, unreadable: false, visibleFrames: [visible]) { cover in
        cover.isNonblockingNotificationCenter(sharedWindowID: 261, displayFrames: [dock.rect],
                                               runningBundle: { $0 == 9 ? (ownerID, ownerPath) : nil },
                                               mouseDownWindow: { hit })
    }
}
check(!notificationOccludes([dock, notificationOverlay], hit: 261),
      "the fullscreen system Notification Center overlay passes through to the exact shared window")
var partialDisplay = notificationOverlay
partialDisplay.rect.origin.x += 1
var wrongLayer = notificationOverlay
wrongLayer.layer = 24
var unknownSharing = notificationOverlay
unknownSharing.sharingState = nil
check(notificationOccludes([partialDisplay], hit: 261)
      && notificationOccludes([wrongLayer], hit: 261)
      && notificationOccludes([unknownSharing], hit: 261)
      && notificationOccludes([notificationOverlay], ownerID: "test.spoof", hit: 261)
      && notificationOccludes([notificationOverlay], ownerPath: "/Applications/NotificationCenter.app", hit: 261)
      && [nil, 0, 55, 262].allSatisfy { notificationOccludes([notificationOverlay], hit: $0) }
      && notificationOccludes([notificationOverlay, other], hit: 261),
      "unproved geometry, metadata, ownership or destination and a separate foreign cover still refuse")

check(ScopedPopupClick.maxDepth >= 48, "the walk reaches depth 48 and beyond")
check(ScopedPopupClick.maxNodes == 300, "the node budget stays 300")
check(ScopedPopupClick.admit(depth: 48, visited: 48, hasTime: true), "depth 48 is inside the budget")
check(ScopedPopupClick.admit(depth: 63, visited: 299, hasTime: true), "the last allowed node is admitted")
check(!ScopedPopupClick.admit(depth: 64, visited: 0, hasTime: true), "depth 64 is past the path proof")
check(!ScopedPopupClick.admit(depth: 10, visited: 300, hasTime: true), "the 301st node is not admitted")
check(!ScopedPopupClick.admit(depth: 10, visited: 0, hasTime: false), "a spent time budget stops the walk")
check(ScopedPopupClick.branchAllowed(ownerMatches: true, unprotected: true), "an owned unprotected node can be searched")
check(!ScopedPopupClick.branchAllowed(ownerMatches: false, unprotected: true), "a foreign node ends the branch")
check(!ScopedPopupClick.branchAllowed(ownerMatches: true, unprotected: false), "protected content ends the branch")

func chain(depth: Int, pressAt: Int, protectedAt: Int? = nil, foreignAt: Int? = nil) -> ScopedPopupClick.SearchNode {
    func node(_ level: Int) -> ScopedPopupClick.SearchNode {
        let leaf = level == depth
        return .init(id: level, ownerMatches: foreignAt != level, unprotected: protectedAt != level,
                     supportsPress: level == pressAt,
                     frame: leaf ? CGRect(x: 0, y: 0, width: 8, height: 8) : CGRect(x: 0, y: 0, width: 400, height: 300),
                     children: level < depth ? [node(level + 1)] : [])
    }
    return node(0)
}
let point = CGPoint(x: 4, y: 4)
check(ScopedPopupClick.findPressable(at: point, in: chain(depth: 48, pressAt: 48))?.id == 48, "a control at depth 48 is found")
check(ScopedPopupClick.findPressable(at: point, in: chain(depth: 63, pressAt: 63))?.id == 63, "a control at depth 63 is found")
check(ScopedPopupClick.findPressable(at: point, in: chain(depth: 64, pressAt: 64)) == nil, "a control at depth 64 is past the walk")
check(ScopedPopupClick.findPressable(at: point, in: chain(depth: 31, pressAt: 31, protectedAt: 10)) == nil,
      "protected content blocks its descendants")
check(ScopedPopupClick.findPressable(at: point, in: chain(depth: 31, pressAt: 31, foreignAt: 4)) == nil,
      "a foreign owner blocks its descendants")
check(ScopedPopupClick.findPressable(at: point, in: chain(depth: 4, pressAt: 0)) == nil, "the window root is never the target")

let large = ScopedPopupClick.SearchNode(id: 1, ownerMatches: true, unprotected: true, supportsPress: true,
                                        frame: CGRect(x: 0, y: 0, width: 80, height: 40),
                                        children: [.init(id: 2, ownerMatches: true, unprotected: true, supportsPress: true,
                                                         frame: CGRect(x: 0, y: 0, width: 8, height: 8), children: [])])
let sized = ScopedPopupClick.SearchNode(id: 0, ownerMatches: true, unprotected: true, supportsPress: false,
                                        frame: CGRect(x: 0, y: 0, width: 400, height: 300), children: [large])
check(ScopedPopupClick.findPressable(at: point, in: sized)?.id == 2, "the smaller control under the point wins")

let hidden = ScopedPopupClick.SearchNode(
    id: 1, ownerMatches: true, unprotected: false, supportsPress: false,
    frame: CGRect(x: 0, y: 0, width: 40, height: 40),
    children: [.init(id: 2, ownerMatches: true, unprotected: true, supportsPress: true,
                     frame: CGRect(x: 0, y: 0, width: 8, height: 8), children: [])])
let sibling = ScopedPopupClick.SearchNode(id: 3, ownerMatches: true, unprotected: true, supportsPress: true,
                                          frame: CGRect(x: 0, y: 0, width: 12, height: 12), children: [])
let split = ScopedPopupClick.SearchNode(id: 0, ownerMatches: true, unprotected: true, supportsPress: false,
                                        frame: CGRect(x: 0, y: 0, width: 400, height: 300), children: [hidden, sibling])
check(ScopedPopupClick.findPressable(at: point, in: split)?.id == 3, "a protected branch does not hide a later sibling")
let foreignChild = ScopedPopupClick.SearchNode(
    id: 1, ownerMatches: false, unprotected: true, supportsPress: true,
    frame: CGRect(x: 0, y: 0, width: 20, height: 20),
    children: [.init(id: 2, ownerMatches: true, unprotected: true, supportsPress: true,
                     frame: CGRect(x: 0, y: 0, width: 8, height: 8), children: [])])
let foreignSplit = ScopedPopupClick.SearchNode(id: 0, ownerMatches: true, unprotected: true, supportsPress: false,
                                               frame: CGRect(x: 0, y: 0, width: 400, height: 300),
                                               children: [foreignChild, sibling])
check(ScopedPopupClick.findPressable(at: point, in: foreignSplit)?.id == 3, "a foreign branch does not hide a later sibling")

func wide(count: Int, pressIndex: Int) -> ScopedPopupClick.SearchNode {
    let children = (0..<count).map { index in
        ScopedPopupClick.SearchNode(id: index + 1, ownerMatches: true, unprotected: true, supportsPress: index == pressIndex,
                                    frame: index == pressIndex ? CGRect(x: 0, y: 0, width: 6, height: 6)
                                        : CGRect(x: 500, y: 500, width: 6, height: 6),
                                    children: [])
    }
    return .init(id: 0, ownerMatches: true, unprotected: true, supportsPress: false,
                 frame: CGRect(x: 0, y: 0, width: 800, height: 600), children: children)
}
check(ScopedPopupClick.findPressable(at: point, in: wide(count: 300, pressIndex: 298))?.id == 299,
      "the last node inside the budget is found")
check(ScopedPopupClick.findPressable(at: point, in: wide(count: 300, pressIndex: 299)) == nil,
      "a node past the budget is not found")
check(ScopedPopupClick.findPressable(at: point, in: chain(depth: 8, pressAt: 8), hasTime: { $0 < 1 }) == nil,
      "a spent time budget finds nothing past the root")

let slop = ScopedPopupClick.SearchNode(id: 1, ownerMatches: true, unprotected: true, supportsPress: true,
                                       frame: CGRect(x: 10, y: 10, width: 10, height: 10), children: [])
let slopRoot = ScopedPopupClick.SearchNode(id: 0, ownerMatches: true, unprotected: true, supportsPress: false,
                                           frame: CGRect(x: 0, y: 0, width: 80, height: 80), children: [slop])
check(ScopedPopupClick.findPressable(at: CGPoint(x: 8, y: 15), in: slopRoot)?.id == 1, "two points of slop still hit")
check(ScopedPopupClick.findPressable(at: CGPoint(x: 7, y: 15), in: slopRoot) == nil, "past the slop misses")

let webGroup = control("AXGroup", web: true)
let leftDisplay = CGRect(x: -100, y: 0, width: 100, height: 100)
var clickSteps: [String] = []
let postedGroup = ScopedPopupClick.postAfterLeadIn(leadIn: { clickSteps.append("approach") },
    canPress: { clickSteps.append("verify"); return true }, press: { clickSteps.append("click") })
check([webGroup, control("AXWebArea", web: true), control("AXStaticText", web: true),
       control("AXCell", web: true), control("AXButton", web: true)].allSatisfy {
           ScopedPopupClick.prefersExactWebClick($0, onHitPath: true)
       }
      && ScopedPopupClick.isTransientActivationRefusal(.unfocused, focusOnly: true)
      && ScopedPopupClick.leadInPoint(to: CGPoint(x: -50, y: 30), within: leftDisplay) == CGPoint(x: -51, y: 30)
      && postedGroup && clickSteps == ["approach", "verify", "click"],
      "a web hit posts once after verification regardless of role or host app")
var hitIsCurrent = true
var postedAfterReplacement = false
let acceptedReplacement = ScopedPopupClick.postAfterLeadIn(leadIn: { hitIsCurrent = false },
    canPress: { hitIsCurrent }, press: { postedAfterReplacement = true })
check(!ScopedPopupClick.prefersExactWebClick(webGroup, onHitPath: false)
      && !ScopedPopupClick.prefersExactWebClick(control("AXGroup", web: false), onHitPath: true)
      && !ScopedPopupClick.prefersExactWebClick(control("AXMenuItem", web: true), onHitPath: true)
      && ScopedPopupClick.prefersPointer(control("AXMenuItem", web: true))
      && !ScopedPopupClick.isTransientActivationRefusal(.occluded, focusOnly: true)
      && !ScopedPopupClick.isTransientActivationRefusal(.foreign, focusOnly: true)
      && !acceptedReplacement && !postedAfterReplacement,
      "native and menu routes stay distinct and a changed web hit refuses mouse-down")

check(ScopedPopupClick.hasElectronRuntime(bundleID: "com.openai.codex") { $0 == "Codex Framework.framework" }
      && ScopedPopupClick.hasElectronRuntime(bundleID: "test.editor") { $0 == "Electron Framework.framework" },
      "both the Codex runtime and the standard Electron framework enable the Electron AX path")
check(!ScopedPopupClick.hasElectronRuntime(bundleID: "test.other") { $0 == "Codex Framework.framework" }
      && !ScopedPopupClick.hasElectronRuntime(bundleID: "com.openai.codex") { _ in false },
      "renamed runtime detection requires both the Codex bundle ID and its framework")

let actions = try! String(contentsOfFile: "Sources/SillHost/ScopedAXActions.swift", encoding: .utf8)
check(actions.contains("ScopedPopupClick.admit"), "findActionable uses the shared depth budget")
check(actions.contains("ScopedPopupClick.branchAllowed"), "findActionable rejects foreign and protected branches")
check(!actions.contains("guard exactLeaf != nil else { return true }")
      && actions.contains("access: ScopedAXAccess(), exactLeaf: exactLeaf"),
      "menu clicks also recheck the live hit after pointer movement")
check(actions.contains("ScopedPopupClick.prefersPointer"), "web popup controls take the pointer path")
check(actions.contains("let exactWebFallback = press && postPointerEvents && web.saw && !candidates.isEmpty")
      && actions.contains("pressTarget(hit, along: path, exactHit: true)"),
      "live web hits with no AX action use the exact hit route in the shared dispatcher")
check(actions.contains("ScopedPopupClick.pressWasNoOp"), "a collapsed popup falls back after AXPress")
check(actions.contains("access.supports(action, on: $0) || (press && ScopedAXAccess.pointerRole"),
      "innermost pointerRole wins over a distant ancestor that exposes AXPress")
check(!actions.contains("depth <= 16"), "the depth-16 cap is gone")
check(!actions.contains("visited < 300"), "the node cap is the shared budget, not a second literal")
let coordinator = try! String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift", encoding: .utf8)
check(coordinator.contains("windowID: share.window.windowID"), "the share passes its window id")
check(coordinator.contains("launched: share.launched"), "the share passes the process launch")

check(ScopedPopupClick.webMenuContainers.contains("AXApplicationDialog"), "Radix dialog popovers count as web menu containers")
check(ScopedPopupClick.webMenuContainers.contains("AXDialog"), "dialog popovers count as web menu containers")
check(ScopedPopupClick.isTransientActivationRefusal(.notFrontmost), "notFrontmost is a transient activation refusal")
check(ScopedPopupClick.isTransientActivationRefusal(.unfocused), "unfocused is a transient activation refusal")
check(ScopedPopupClick.isTransientActivationRefusal(.occluded), "occluded is a transient activation refusal")
check(ScopedPopupClick.isTransientActivationRefusal(.foreign), "foreign is a transient activation refusal")
check(!ScopedPopupClick.isTransientActivationRefusal(.protectedContent), "protectedContent is never retried")
check(!ScopedPopupClick.isTransientActivationRefusal(.outside), "outside is never retried")
check(!ScopedPopupClick.isTransientActivationRefusal(.denied), "denied is never retried")

check(ScopedPopupClick.isWebMenuOrItemAncestor(role: "AXMenuItem", subrole: nil), "AXMenuItem ancestor marks an inner group as menu/item")
check(ScopedPopupClick.isWebMenuOrItemAncestor(role: "AXRadioGroup", subrole: nil), "AXRadioGroup ancestor marks an inner group as menu/item")
check(!ScopedPopupClick.isWebMenuOrItemAncestor(role: "AXGroup", subrole: nil), "plain AXGroup ancestor does not mark menu/item")

check(ScopedPopupClick.prefersPointer(.init(role: "AXGroup", subrole: nil, hasPopup: false, inWebTree: true, inWebMenu: false, inOpenPopup: true)),
      "AXGroup inside an open web popup takes a pointer click")
check(!ScopedPopupClick.prefersPointer(.init(role: "AXGroup", subrole: nil, hasPopup: false, inWebTree: false, inWebMenu: false, inOpenPopup: true)),
      "native AXGroup stays on AXPress even when inOpenPopup is true")
check(!ScopedPopupClick.prefersPointer(.init(role: "AXGroup", subrole: nil, hasPopup: false, inWebTree: true, inWebMenu: false, inOpenPopup: false)),
      "ordinary web AXGroup outside a menu/popup stays on AXPress")

var openState = ScopedPopupClick.OpenPopup(openedAt: 100)
check(openState.evaluate(now: 105, triggerInWindow: true, expanded: true) == .init(active: true, keepArmed: true),
      "expanded trigger keeps popup armed")
check(openState.evaluate(now: 106, triggerInWindow: true, expanded: false) == .init(active: false, keepArmed: false),
      "collapsed trigger disarms popup")
check(openState.evaluate(now: 106, triggerInWindow: false, expanded: true) == .init(active: false, keepArmed: false),
      "missing trigger disarms popup")
check(openState.evaluate(now: 161, triggerInWindow: true, expanded: true) == .init(active: false, keepArmed: false),
      "past maxAge disarms popup")
var fallbackState = ScopedPopupClick.OpenPopup(openedAt: 100)
check(fallbackState.evaluate(now: 105, triggerInWindow: true, expanded: nil) == .init(active: true, keepArmed: false),
      "absent AXExpanded allows one tap within TTL then disarms")
check(fallbackState.evaluate(now: 106, triggerInWindow: true, expanded: nil) == .init(active: false, keepArmed: false),
      "second tap with absent AXExpanded is disarmed")
var staleFallback = ScopedPopupClick.OpenPopup(openedAt: 100)
check(staleFallback.evaluate(now: 120, triggerInWindow: true, expanded: nil) == .init(active: false, keepArmed: false),
      "absent AXExpanded past unexpandedTTL is disarmed")

check(actions.contains("inOpenPopup"), "ScopedAXActions tracks open web popup state")
check(actions.contains("ancestors=\\(trail"), "ax.press logs ancestor summary")
check(actions.components(separatedBy: "ScopedPopupClickPoster.click").count == 2,
      "ScopedPopupClickPoster.click is called from a single gated site")
let posterSrc = try! String(contentsOfFile: "Sources/SillHost/ScopedPopupClick.swift", encoding: .utf8)
let commentAt = posterSrc.range(of: "Posts a real HID-level left click")
let posterAt = posterSrc.range(of: "enum ScopedPopupClickPoster")
let hidAt = posterSrc.range(of: "enum AppShareOwnHID")
check(commentAt != nil && posterAt != nil && hidAt != nil
      && commentAt!.lowerBound > hidAt!.upperBound && commentAt!.upperBound <= posterAt!.lowerBound,
      "the poster doc comment sits on ScopedPopupClickPoster")

print("Scoped popup click: depth \(ScopedPopupClick.maxDepth) within \(ScopedPopupClick.maxNodes) nodes; pointer gates refuse occlusion, foreign hits, and protected content.")

let bundledAgent = CatalogWindows.Window(title: "", appName: "Fixture", bundleID: "test.fixture.panel",
                                         pid: 2042, layer: 0, width: 200, height: 200)
var unbundled = bundledAgent
unbundled.bundleID = nil
check(CatalogWindows.lists(bundledAgent, ownPID: 2043), "an untitled bundled fixture can be shared")
check(!CatalogWindows.lists(unbundled, ownPID: 2043), "an untitled unbundled fixture stays out")
for flag: Any in [true, NSNumber(value: 1), "1", "true", " YES "] {
    check(ScopedPopupClick.isAgent(from: flag), "a truthy LSUIElement value marks an agent")
}
for flag: Any in [false, NSNumber(value: 0), "false", "0", "no", "unexpected"] {
    check(!ScopedPopupClick.isAgent(from: flag), "a false or unrecognized LSUIElement value refuses")
}
check(!ScopedPopupClick.isAgent(from: nil), "an absent LSUIElement value refuses")
for bundleID in [nil, ""] as [String?] {
    check(!ScopedPopupClick.permitsPanelRouting(bundleID: bundleID, accessory: true, agent: true, floatingWindow: true),
          "panel routing requires a bundle ID")
}
check(ScopedPopupClick.permitsPanelRouting(bundleID: bundledAgent.bundleID, accessory: true, agent: false, floatingWindow: false),
      "an accessory can use panel routing")
check(ScopedPopupClick.permitsPanelRouting(bundleID: bundledAgent.bundleID, accessory: false, agent: false, floatingWindow: true),
      "an AX floating window can use panel routing")
check(ScopedPopupClick.uniqueWindow(bundleID: bundledAgent.bundleID, windowID: 812, sameFrameIDs: [812],
                                   candidates: ["AX window"]) == "AX window", "a unique untitled geometry match succeeds")
for (bundleID, ids, windows) in [(nil, [812], ["AX window"]), (bundledAgent.bundleID, [812, 813], ["AX window"]),
                                 (bundledAgent.bundleID, [812], ["first AX window", "second AX window"]),
                                 (bundledAgent.bundleID, [813], ["AX window"])] as [(String?, [CGWindowID?], [String])] {
    check(ScopedPopupClick.uniqueWindow(bundleID: bundleID, windowID: 812, sameFrameIDs: ids, candidates: windows) == nil,
          "unbundled, ambiguous and foreign untitled matches refuse")
}
let eligible = ScopedPopupClick.permitsPanelRouting(bundleID: bundledAgent.bundleID, accessory: false,
                                                   agent: true, floatingWindow: false)
let regular = ScopedPopupClick.permitsPanelRouting(bundleID: bundledAgent.bundleID, accessory: false,
                                                  agent: false, floatingWindow: false)
let panelGate = ScopedPopupClick.Gate(allowsAction: true, trusted: true, secureInput: false,
                                    postEventAccess: true, launchMatches: true, frontmost: false,
                                    windowFocused: false, pointInside: true, uncovered: true,
                                    targetAtPoint: true, targetInWindow: true, unprotected: true, ownerMatches: true)
check(eligible && ScopedPopupClick.panelRefusal(panelGate, eligible: eligible) == nil,
      "a verified agent point admits clicks and wheel events without workspace focus")
check(!regular && ScopedPopupClick.panelRefusal(panelGate, eligible: regular) == .notFrontmost,
      "a regular background app still requires workspace focus")
var refusedPanel = panelGate
refusedPanel.uncovered = false
check(ScopedPopupClick.panelRefusal(refusedPanel, eligible: eligible) == .occluded, "a covered panel refuses")
refusedPanel = panelGate
refusedPanel.ownerMatches = false
check(ScopedPopupClick.panelRefusal(refusedPanel, eligible: eligible) == .foreign, "a foreign AX hit refuses")
refusedPanel = panelGate
refusedPanel.unprotected = false
check(ScopedPopupClick.panelRefusal(refusedPanel, eligible: eligible) == .protectedContent, "protected content refuses")
for (key, reason) in [(\ScopedPopupClick.Gate.secureInput, ScopedPopupClick.Refusal.secureInput),
                      (\.launchMatches, .launchMismatch), (\.pointInside, .outside), (\.allowsAction, .denied)] {
    var blocked = panelGate
    blocked[keyPath: key].toggle()
    check(ScopedPopupClick.panelRefusal(blocked, eligible: eligible) == reason, "panel routing preserves \(reason)")
}
let panelPoint = CGPoint(x: 40, y: 45)
var captured: [CGEventType] = []
func capturePanelEvent(_ event: CGEvent, _ tap: CGEventTapLocation) {
    check(tap == .cgSessionEventTap && event.location == panelPoint, "panel input uses the scoped session point")
    if event.type == .scrollWheel {
        check(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -7, "panel scroll preserves the vertical delta")
    }
    captured.append(event.type)
}
var panelTargets: [CGEventField] = []
func recordPanelTarget(_ event: CGEvent, _ field: CGEventField, _ value: Int64) {
    check(value == 812, "panel input identifies the granted CG window")
    panelTargets.append(field)
}
var remainder = CGPoint.zero
check(ScopedPanelPointer.scrollWheel(dx: 0.004, dy: -0.008, frame: frame, remainder: &remainder) == nil,
      "a sub-point packet waits for more movement")
check(ScopedPanelPointer.scrollWheel(dx: 0.004, dy: -0.008, frame: frame, remainder: &remainder) == nil,
      "the remainder stays pending until it reaches a whole pixel")
let accumulated = ScopedPanelPointer.scrollWheel(dx: 0.004, dy: -0.008, frame: frame, remainder: &remainder)
check(accumulated?.wheel1 == -1 && accumulated?.wheel2 == 1, "fractional movement accumulates independently on both axes")
var verticalWheel = ScopedWheelScroll.PostedWheel.horizontal(0)
verticalWheel.wheel1 = -7
for input: ScopedPanelPointer.Input in [.click(.left), .click(.right), .scroll(verticalWheel)] {
    check(ScopedPanelPointer.post(input, gate: panelGate, eligible: eligible, windowID: 812,
                                          at: panelPoint, stillAllowed: { true }, setWindowField: recordPanelTarget, send: capturePanelEvent),
          "the eligible fixture can post")
    check(!ScopedPanelPointer.post(input, gate: refusedPanel, eligible: eligible, windowID: 812,
                                           at: panelPoint, stillAllowed: { true }, setWindowField: recordPanelTarget, send: capturePanelEvent),
          "blocked input posts nothing")
    for (route, allowed) in [(false, true), (true, false)] {
        check(!ScopedPanelPointer.post(input, gate: passing(), eligible: route, windowID: 812, at: panelPoint,
                                       stillAllowed: { allowed }, setWindowField: recordPanelTarget, send: capturePanelEvent),
              "an ineligible route or a revoked final check dispatches nothing")
    }
}
check(captured == [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .scrollWheel], "click and scroll produce only the expected events")
check(panelTargets == Array(repeating: [.mouseEventWindowUnderMousePointer,
                                       .mouseEventWindowUnderMousePointerThatCanHandleThisEvent], count: 5).flatMap { $0 },
      "both window fields are set on every posted event")
let idleSnapshot = ScopedWheelScroll.Snapshot(windows: [], liveFrame: frame)
check(ScopedPanelPointer.canPlacePointer(localIdle: 2, snapshot: idleSnapshot, frame: frame), "an idle Mac admits placement")
check(!ScopedPanelPointer.canPlacePointer(localIdle: 0, snapshot: idleSnapshot, frame: frame), "recent Mac input refuses placement")

var menuSnapshot = idleSnapshot
menuSnapshot.windows = [.init(id: 900, layer: ScopedWheelScroll.popupLayer, alpha: 1,
                              bounds: CGRect(x: 130, y: 20, width: 50, height: 30), onScreen: true, owner: "Fixture")]
check(!ScopedPanelPointer.canPlacePointer(localIdle: 2, snapshot: menuSnapshot, frame: frame),
      "an open menu elsewhere on screen refuses placement")

let home = CGPoint(x: 5, y: 5)
let fractional = CGPoint(x: panelPoint.x + 0.7, y: panelPoint.y + 0.5)
for (readback, revoke, expectPost) in [(fractional, false, true), (fractional, true, false),
                                      (CGPoint(x: panelPoint.x + 1.4, y: panelPoint.y), false, false)] {
    var cursor = home
    var moves: [CGPoint] = []
    let posted = ScopedPanelPointer.withPointer(at: panelPoint, in: frame, pointer: { cursor }, buttonsDown: { false },
                                                canPost: { _ in !revoke || moves.isEmpty }, warp: { target in
        moves.append(target)
        cursor = target == panelPoint ? readback : target
        return true
    }, post: { position in
        check(position == fractional, "the posted position uses the claimed readback")
        return true
    })
    check(posted == expectPost && moves == [panelPoint, home], "placement restores home after a post or a refusal")
}
print("Scoped panel fixture passed.")
