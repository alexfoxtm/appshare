import AppKit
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

let toolbarPath: [String?] = ["AXButton", "AXToolbar", "AXWindow"]
check(ScopedPopupClick.prefersChromeAXPress(control: control("AXButton"), press: .lists, pathRoles: toolbarPath),
      "a toolbar button that lists a press takes AXPress")
check(ScopedPopupClick.prefersChromeAXPress(control: control("AXButton"), press: .lists,
                                            pathRoles: ["AXButton", "AXTitleBar", "AXWindow"]),
      "a title-bar button that lists a press takes AXPress")
check(!ScopedPopupClick.prefersChromeAXPress(control: control("AXButton"), press: .lists, pathRoles: ["AXButton", "AXWindow"]),
      "a content button keeps its click")
check(!ScopedPopupClick.prefersChromeAXPress(control: control("AXButton", web: true), press: .lists, pathRoles: toolbarPath),
      "the same toolbar path in a web tree keeps its click")
check(!ScopedPopupClick.prefersChromeAXPress(control: control("AXCell"), press: .lacks, pathRoles: ["AXCell", "AXRow", "AXOutline"]),
      "a message-list row is unchanged")
check(!ScopedPopupClick.prefersChromeAXPress(control: control("AXButton"), press: .unread, pathRoles: toolbarPath),
      "an unread action list does not take the chrome press")

// Where a tap goes on its hit path, leaf first: the nearest press or pointer role; a row only when nothing takes it.
func route(_ lists: [ScopedPopupClick.ActionLookup], pointer: Set<Int> = [], press: Bool = true) -> (Int?, Int) {
    let routed = ScopedPopupClick.route(count: lists.count, press: press, lookup: { lists[$0] },
                                        pointerRole: { pointer.contains($0) })
    return (routed.routed, routed.lookups.count)
}
check(route([.lacks, .lacks, .lists], pointer: [0]) == (0, 1) && route([.lacks, .lists, .lists]) == (1, 2),
      "the innermost pointer role or press wins over a distant ancestor that offers a press")
check(route([.lacks, .lacks, .lacks, .lacks]) == (nil, 4) && route([.lacks, .unread], pointer: [1], press: false) == (nil, 2),
      "nothing taking the tap reads every action list for the row decision, and only a press takes a pointer role")
func routeHeld(_ lists: [ScopedPopupClick.ActionLookup], unreadable: Set<Int> = [],
               pointer: Set<Int> = []) -> (routed: Int?, held: Int?) {
    let found = ScopedPopupClick.route(count: lists.count, press: true, lookup: { lists[$0] },
                                       pointerRole: { pointer.contains($0) },
                                       popup: { unreadable.contains($0) ? .unreadable : .absent })
    return (found.routed, found.held)
}
let groupOverCell = routeHeld([.lacks, .lists], unreadable: [0])
let buttonOverCell = routeHeld([.unread, .lists], unreadable: [0])
let labelUnderButton = routeHeld([.lacks, .lists], unreadable: [0])
let labelUnderCheckbox = routeHeld([.lacks, .lacks], unreadable: [0], pointer: [1])
let cellListsUnreadable = routeHeld([.lists], unreadable: [0])
check(groupOverCell == (1, 0)
      && ScopedPopupClick.routedPress(routed: 1, held: groupOverCell.held, routedIsCell: true, routedTakesPress: false) == 0
      && buttonOverCell == (1, 0)
      && ScopedPopupClick.routedPress(routed: 1, held: buttonOverCell.held, routedIsCell: true, routedTakesPress: false) == 0,
      "a group or button whose popup read failed is pressed instead of the enclosing cell")
check(labelUnderButton == (1, 0)
      && ScopedPopupClick.routedPress(routed: 1, held: labelUnderButton.held, routedIsCell: false, routedTakesPress: false) == 1
      && labelUnderCheckbox == (1, 0)
      && ScopedPopupClick.routedPress(routed: 1, held: labelUnderCheckbox.held, routedIsCell: false, routedTakesPress: false) == 1,
      "a readable button or checkbox still handles its own label when that label's popup read failed")
check(cellListsUnreadable == (0, nil)
      && ScopedPopupClick.routedPress(routed: 0, held: nil, routedIsCell: true, routedTakesPress: false) == 0
      && ScopedPopupClick.routedPress(routed: 1, held: 0, routedIsCell: true, routedTakesPress: true) == 1,
      "a cell that lists the press keeps it, and a cell that takes its own press is not yielded")

// The scoped click limit (80 ms) is charged only by a tap the host can use.
var lastTap: TimeInterval = 10
let edgeTap = ScopedPopupClick.admit(x: 1.0, y: 0.5, now: 11, last: &lastTap, spacing: 0.08)
let afterEdge = lastTap
let interiorTap = ScopedPopupClick.admit(x: 0.999, y: 0.5, now: 11.05, last: &lastTap, spacing: 0.08)
check(!edgeTap && afterEdge == 10 && interiorTap && lastTap == 11.05,
      "a tap parked on the picture's edge is refused without charging the limit, so a usable tap 50 ms later lands")
let tooSoon = ScopedPopupClick.admit(x: 0.5, y: 0.5, now: 11.1, last: &lastTap, spacing: 0.08)
let refusedPoints = [(Double.nan, 0.5), (0.5, 1.0), (-0.01, 0.5), (0.5, .infinity)].filter {
    ScopedPopupClick.admit(x: $0.0, y: $0.1, now: 20, last: &lastTap, spacing: 0.08)
}
check(!tooSoon && refusedPoints.isEmpty && lastTap == 11.05,
      "usable taps closer than the limit are still dropped, and a non-finite or outside point is never admitted")
// A leading-edge point (0) is usable for some destinations; one the destination refuses as outside gives its charge back.
var leading: TimeInterval = 30
let leadingTap = ScopedPopupClick.admit(x: 0, y: 0.5, now: 31, last: &leading, spacing: 0.08)
ScopedPopupClick.refund(last: &leading, charged: 31, previous: 30)
let afterLeading = ScopedPopupClick.admit(x: 0.5, y: 0.5, now: 31.05, last: &leading, spacing: 0.08)
check(leadingTap && afterLeading && leading == 31.05,
      "a left-edge tap the row gate refuses as outside gives its charge back, so an interior tap 50 ms later lands")
ScopedPopupClick.refund(last: &leading, charged: 31, previous: 30)
let laterTooSoon = ScopedPopupClick.admit(x: 0.5, y: 0.5, now: 31.1, last: &leading, spacing: 0.08)
check(leading == 31.05 && !laterTooSoon,
      "a refund arriving after a newer tap was charged leaves that charge, so usable taps keep their spacing")

// A missing adapter is re-acquired only on the start's proof: two agreeing samples while the share stays current.
@MainActor func recovered(_ samples: [Int?], currentUntil reads: Int = .max) async -> (Int?, Int) {
    var taken = 0, checks = 0
    let found = await ScopedPopupClick.stableMatch(sample: { () -> Int? in
        defer { taken += 1 }
        return samples[taken]
    }, same: { $0 == $1 }, current: { checks += 1; return checks <= reads }, pause: {})
    return (found, taken)
}
let unidentified = await recovered([nil])
let identified = await recovered([7, 7])
check(unidentified == (nil, 1) && identified == (7, 2),
      "a tap while the window is still unidentified installs nothing, and two equal samples later recover it")
let changed = await recovered([7, 8])
let revokedDuringPause = await recovered([7, 7], currentUntil: 2)
check(changed == (nil, 2) && revokedDuringPause == (nil, 1),
      "a window that changed between samples, or a grant that ended during the pause, installs nothing")

// A native list row: AppKit's sidebar and message-list shapes, leaf first, without the window. Every element's action
// list was read and lacks a press unless a case says otherwise.
func rowSelection(_ roles: [String?], web: Bool = false, actions: [ScopedPopupClick.ActionLookup]? = nil,
                  cellPressIsBody: Bool = false) -> [Int]? {
    ScopedPopupClick.nativeRowSelection(roles: roles, actions: actions ?? roles.map { _ in .lacks }, web: web,
                                        cellPressIsBody: cellPressIsBody)
        .map { [$0.row, $0.container] }
}
check(rowSelection(["AXStaticText", "AXCell", "AXRow", "AXOutline", "AXScrollArea", "AXSplitGroup"]) == [2, 3],
      "a tap on an outline row's text selects that row in its outline")
check(rowSelection(["AXStaticText", "AXCell", "AXRow", "AXTable", "AXScrollArea", "AXSplitGroup"]) == [2, 3],
      "a tap on a table row's text selects that row in its table")
check(rowSelection(["AXImage", "AXRow", "AXTable"]) == [1, 2] && rowSelection(["AXRow", "AXOutline"]) == [0, 1]
      && rowSelection(["AXStaticText", "AXGroup", "AXCell", "AXRow", "AXTable"]) == [3, 4],
      "an icon in the row, a plain group in its cell, or the row itself selects the row")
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
check(rowSelection(["AXButton", "AXCell", "AXRow", "AXTable"], actions: [.unread, .lacks, .lacks, .lacks]) == nil,
      "a button in a row whose action list could not be read never selects its row")
check(rowSelection(["AXStaticText", "AXCell", "AXRow", "AXTable"], actions: [.lacks, .unread, .lacks, .lacks]) == nil
      && rowSelection(["AXStaticText", "AXCell", "AXRow", "AXTable"], actions: [.lacks, .lacks, .unread, .lacks]) == nil,
      "nor does plain text whose cell's or row's action list could not be read")
check(rowSelection(["AXStaticText", "AXCell", "AXRow", "AXTable"], actions: [.lacks, .lacks, .lacks, .unread]) == [2, 3],
      "the table's own action list does not decide the row")
check(rowSelection(["AXStaticText", "AXCell", "AXRow", "AXTable"], actions: [.lacks, .lacks]) == nil,
      "an action list never looked up does not count as read")
check(rowSelection(["AXButton", "AXCell", "AXRow", "AXTable"]) == nil
      && rowSelection(["AXCheckBox", "AXRow", "AXOutline"]) == nil
      && rowSelection(["AXTextField", "AXCell", "AXRow", "AXTable"]) == nil
      && rowSelection(["AXUnknown", "AXCell", "AXRow", "AXTable"]) == nil
      && rowSelection([nil, "AXCell", "AXRow", "AXTable"]) == nil,
      "a control in a row, an unknown element or an unread role is no row content, even without a press")
// Mail's sidebar: an outline row's own cell lists a press that can answer success without selecting the row.
let mailBody = ScopedPopupClick.cellPressIsBody(bundleID: "com.apple.mail")
check(mailBody
      && rowSelection(["AXStaticText", "AXCell", "AXRow", "AXOutline"], actions: [.lacks, .lists, .lacks],
                      cellPressIsBody: mailBody) == [2, 3]
      && rowSelection(["AXCell", "AXRow", "AXOutline"], actions: [.lists, .lacks], cellPressIsBody: mailBody) == [1, 2],
      "in Mail, a tap on an outline cell's text or on the cell itself, whose press the cell lists, selects its row")
check(!ScopedPopupClick.cellPressIsBody(bundleID: "com.example.notes") && !ScopedPopupClick.cellPressIsBody(bundleID: nil)
      && rowSelection(["AXStaticText", "AXCell", "AXRow", "AXOutline"], actions: [.lacks, .lists, .lacks]) == nil
      && rowSelection(["AXDisclosureTriangle", "AXCell", "AXRow", "AXOutline"], actions: [.lists, .lists, .lacks],
                      cellPressIsBody: true) == nil
      && rowSelection(["AXLink", "AXCell", "AXRow", "AXOutline"], actions: [.lacks, .lists, .lacks],
                      cellPressIsBody: true) == nil
      && rowSelection(["AXStaticText", "AXCell", "AXRow", "AXTable"], actions: [.lacks, .lists, .lacks],
                      cellPressIsBody: true) == nil
      && rowSelection(["AXStaticText", "AXGroup", "AXCell", "AXRow", "AXOutline"], actions: [.lacks, .lists, .lacks, .lacks],
                      cellPressIsBody: true) == nil
      && rowSelection(["AXCell", "AXRow", "AXOutline"], actions: [.unread, .lacks], cellPressIsBody: true) == nil
      && rowSelection(["AXCell", "AXRow", "AXOutline"], actions: [.lists, .lists], cellPressIsBody: true) == nil,
      "another app's cell press, a disclosure triangle, a link or a group that lists it, a table cell, an unread cell list or a row that lists the press keeps the press")
// A collection view item (NSCollectionView): plain content, the item group, its section list, the collection list.
let tileRoles: [String?] = ["AXStaticText", "AXGroup", "AXList", "AXList", "AXScrollArea"]
let tileSubroles: [String?] = [nil, nil, "AXSectionList", "AXCollectionList", nil]
check(ScopedPopupClick.nativeSelection(roles: tileRoles, subroles: tileSubroles, actions: tileRoles.map { _ in .lacks }, web: false)
      == .init(item: 1, container: 3, attribute: "AXSelectedChildren"),
      "a tap on a collection item's label selects that item in its collection")
check(ScopedPopupClick.nativeSelection(roles: ["AXButton", "AXGroup", "AXList", "AXList"], subroles: [nil, nil, "AXSectionList", "AXCollectionList"],
                                       actions: [.lacks, .lacks, .lacks, .lacks], web: false) == nil
      && ScopedPopupClick.nativeSelection(roles: ["AXList", "AXList"], subroles: ["AXSectionList", "AXCollectionList"],
                                          actions: [.lacks, .lacks], web: false) == nil
      && ScopedPopupClick.nativeSelection(roles: ["AXStaticText", "AXGroup", "AXList", "AXList"], subroles: [nil, nil, nil, nil],
                                          actions: [.lacks, .lacks, .lacks, .lacks], web: false) == nil
      && ScopedPopupClick.nativeSelection(roles: tileRoles, subroles: tileSubroles, actions: [.lacks, .unread, .lacks, .lacks], web: false) == nil,
      "a control in an item, the collection's blank area, any other group or list, or an unread action list selects nothing")
// The stock item's own action list answers AXError.failure: only that item, under tapped plain content, passes it.
let stockTile: [ScopedPopupClick.ActionLookup] = [.lacks, .failed, .lacks, .lacks, .lacks]
check(ScopedPopupClick.actionLookup(.failure, names: nil, action: "AXPress") == .failed
      && ScopedPopupClick.actionLookup(.cannotComplete, names: nil, action: "AXPress") == .unread
      && ScopedPopupClick.actionLookup(.invalidUIElement, names: nil, action: "AXPress") == .unread
      && ScopedPopupClick.nativeSelection(roles: tileRoles, subroles: tileSubroles, actions: stockTile, web: false)
          == .init(item: 1, container: 3, attribute: "AXSelectedChildren")
      && ScopedPopupClick.nativeSelection(roles: ["AXGroup", "AXList", "AXList"], subroles: [nil, "AXSectionList", "AXCollectionList"],
                                          actions: [.lacks, .lacks, .lacks], web: false)
          == .init(item: 0, container: 2, attribute: "AXSelectedChildren"),
      "a stock collection item whose own action list fails is selected through its tapped label; a hit on a readable item too")
check(ScopedPopupClick.nativeSelection(roles: tileRoles, subroles: tileSubroles, actions: [.failed, .failed, .lacks, .lacks, .lacks], web: false) == nil
      && ScopedPopupClick.nativeSelection(roles: ["AXGroup", "AXList", "AXList"], subroles: [nil, "AXSectionList", "AXCollectionList"],
                                          actions: [.failed, .lacks, .lacks], web: false) == nil
      && ScopedPopupClick.nativeSelection(roles: ["AXButton", "AXGroup", "AXList", "AXList"], subroles: [nil, nil, "AXSectionList", "AXCollectionList"],
                                          actions: [.failed, .failed, .lacks, .lacks], web: false) == nil
      && ScopedPopupClick.nativeSelection(roles: tileRoles, subroles: tileSubroles, actions: stockTile, web: true) == nil
      && ScopedPopupClick.nativeSelection(roles: ["AXStaticText", "AXGroup", "AXList", "AXList"], subroles: [nil, nil, "AXSectionList", nil],
                                          actions: stockTile, web: false) == nil
      && rowSelection(["AXStaticText", "AXCell", "AXRow", "AXTable"], actions: [.lacks, .lacks, .failed]) == nil
      && rowSelection(["AXStaticText", "AXCell", "AXRow", "AXTable"], actions: [.failed, .lacks, .lacks]) == nil,
      "a failed list on tapped content, on a bare item, on an embedded control, in web content, outside a collection, or "
          + "anywhere in a table row selects nothing")
check(ScopedPopupClick.nativeSelection(roles: tileRoles, subroles: tileSubroles, actions: [.lacks, .failed, .failed, .lacks, .lacks], web: false) == nil
      && ScopedPopupClick.nativeSelection(roles: tileRoles, subroles: tileSubroles, actions: [.lacks, .failed, .lacks, .unread, .lacks], web: false) == nil
      && ScopedPopupClick.nativeSelection(roles: tileRoles, subroles: tileSubroles, actions: [.lacks, .failed, .lists, .lacks, .lacks], web: false) == nil
      && ScopedPopupClick.nativeSelection(roles: tileRoles, subroles: tileSubroles, actions: [.lacks, .failed, .lacks, .lists, .lacks], web: false) == nil
      && ScopedPopupClick.nativeSelection(roles: tileRoles, subroles: tileSubroles, actions: [.lacks, .failed, .lacks], web: false) == nil,
      "a section or collection whose press was not read as absent keeps ordinary routing; the stock failure stays on the item")

// What a tap edits, and a compound editor's own button.
check(ScopedPopupClick.editorRole("AXSearchField") && ScopedPopupClick.editorRole("AXComboBox")
      && ScopedPopupClick.editorButtonTakesPress(role: "AXButton", enabled: true, press: .lists, editorRole: "AXComboBox", editorSubrole: nil)
      && ScopedPopupClick.editorButtonTakesPress(role: "AXButton", enabled: nil, press: .lists, editorRole: "AXSearchField", editorSubrole: "AXSearchField"),
      "a search field reporting its own role edits like a text field, and a combo box's arrow takes the press")
check(ScopedPopupClick.editsTextField(role: "AXTextField", subrole: nil, enabled: true,
                                      settableText: false, settableValue: false, settableRange: false, settableFocus: true)
      && ScopedPopupClick.editsTextField(role: "AXGroup", subrole: "AXSearchField", enabled: true,
                                         settableText: false, settableValue: false, settableRange: false, settableFocus: true)
      && ScopedPopupClick.recognizesEditor(role: "AXTextField", subrole: nil)
      && ScopedPopupClick.recognizesEditor(role: "AXGroup", subrole: "AXSearchField"),
      "an enabled text field that can take focus, including a search field that only reports that subrole, is edited")
check(!ScopedPopupClick.editsTextField(role: "AXTextField", subrole: nil, enabled: true,
                                       settableText: false, settableValue: false, settableRange: false, settableFocus: false)
      && !ScopedPopupClick.editsTextField(role: "AXButton", subrole: nil, enabled: true,
                                          settableText: false, settableValue: false, settableRange: false, settableFocus: true)
      && !ScopedPopupClick.editsTextField(role: "AXRow", subrole: nil, enabled: true,
                                          settableText: false, settableValue: false, settableRange: false, settableFocus: true)
      && !ScopedPopupClick.editsTextField(role: "AXTextField", subrole: "AXSecureTextField", enabled: true,
                                          settableText: false, settableValue: false, settableRange: false, settableFocus: true)
      && !ScopedPopupClick.editsTextField(role: "AXTextField", subrole: nil, enabled: false,
                                          settableText: true, settableValue: false, settableRange: false, settableFocus: true)
      && !ScopedPopupClick.recognizesEditor(role: "AXButton", subrole: "AXSearchField"),
      "a text field that cannot take focus, a button, a row, a secure field, or a disabled field is not edited")
check(!ScopedPopupClick.editorRole("AXButton") && !ScopedPopupClick.editorRole("AXStaticText")
      && !ScopedPopupClick.editorButtonTakesPress(role: "AXButton", enabled: false, press: .lists, editorRole: "AXComboBox", editorSubrole: nil)
      && !ScopedPopupClick.editorButtonTakesPress(role: "AXButton", enabled: true, press: .unread, editorRole: "AXComboBox", editorSubrole: nil)
      && !ScopedPopupClick.editorButtonTakesPress(role: "AXButton", enabled: true, press: .lists, editorRole: "AXTextField", editorSubrole: nil)
      && !ScopedPopupClick.editorButtonTakesPress(role: "AXStaticText", enabled: true, press: .lists, editorRole: "AXComboBox", editorSubrole: nil),
      "a button is no editor; a disabled or unread arrow, a button in a plain field, or the combo's text leaves the editor to edit")

// Path AXButton, AXGroup, AXGroup/AXSearchField. The button is not the element immediately before the editor.
check(ScopedPopupClick.editorPressIndex(
        roles: ["AXButton", "AXGroup", "AXGroup"], subroles: [nil, nil, nil],
        enabled: [true, nil, true], press: [.lists, .lacks, .lacks],
        editorRole: "AXGroup", editorSubrole: "AXSearchField") == 0
      && ScopedPopupClick.editorPressIndex(
        roles: ["AXButton"], subroles: [nil], enabled: [true], press: [.lists],
        editorRole: "AXComboBox", editorSubrole: nil) == 0
      && ScopedPopupClick.editorTap(pressIndex: 0, adapterCanSelect: false) == .press(0),
      "an enabled button that lists the press is pressed when groups sit between it and the search field")
check(ScopedPopupClick.editorPressIndex(
        roles: ["AXStaticText", "AXGroup"], subroles: [nil, nil], enabled: [true, true], press: [.lacks, .lacks],
        editorRole: "AXGroup", editorSubrole: "AXSearchField") == nil
      && ScopedPopupClick.editorPressIndex(
        roles: ["AXButton", "AXGroup"], subroles: [nil, nil], enabled: [false, true], press: [.lists, .lacks],
        editorRole: "AXSearchField", editorSubrole: nil) == nil
      && ScopedPopupClick.editorTap(pressIndex: nil, adapterCanSelect: true) == .select,
      "text in a search field is edited, and a disabled button does not take the press")
check(ScopedPopupClick.editorTap(pressIndex: nil, adapterCanSelect: false) == .verifiedClick,
      "a nil field adapter keeps the verified press or click and does not consume the tap")
check(!ScopedPopupClick.recognizesEditor(role: "AXRow", subrole: "AXSearchField")
      && !ScopedPopupClick.editsTextField(role: "AXRow", subrole: "AXSearchField", enabled: true,
                                          settableText: false, settableValue: false, settableRange: false, settableFocus: true)
      && !ScopedPopupClick.acceptsTyping(role: "AXRow", subrole: "AXSearchField", enabled: true,
                                         settableText: false, settableValue: false, settableRange: false, settableFocus: true)
      && !ScopedPopupClick.recognizesEditor(role: "AXScrollArea", subrole: "AXSearchField"),
      "a row or any other role is not an editor because its subrole is AXSearchField")
check(ScopedPopupClick.editsTextField(role: "AXTextField", subrole: nil, enabled: true,
                                      settableText: false, settableValue: false, settableRange: false, settableFocus: true)
      && !ScopedPopupClick.acceptsTyping(role: "AXTextField", subrole: nil, enabled: true,
                                         settableText: false, settableValue: false, settableRange: false, settableFocus: true)
      && ScopedPopupClick.focusHint(protected: false, recognizedEditor: true, takesText: false) == .none
      && ScopedPopupClick.focusHint(protected: false, recognizedEditor: true, takesText: true) == .text,
      "a focusable read-only text field can be focused and does not open the keyboard until it can take text")
check(!ScopedPopupClick.acceptsTyping(role: "AXTextField", subrole: "AXSecureTextField", enabled: true,
                                      settableText: false, settableValue: false, settableRange: false, settableFocus: true)
      && ScopedPopupClick.focusHint(protected: true, recognizedEditor: true, takesText: false) == .none
      && ScopedPopupClick.focusHint(protected: true, recognizedEditor: true, takesText: true) == .secure
      && ScopedPopupClick.focusHint(protected: true, recognizedEditor: false, takesText: false) == .secure,
      "a secure field that cannot already take text is not a keyboard editor; one that can is secure")
check(ScopedPopupClick.acceptsTyping(role: "AXTextField", subrole: nil, enabled: true,
                                     settableText: true, settableValue: false, settableRange: false, settableFocus: false,
                                     enabledOmitted: true)
      && !ScopedPopupClick.editsTextField(role: "AXTextField", subrole: nil, enabled: true,
                                          settableText: false, settableValue: false, settableRange: false, settableFocus: true,
                                          enabledOmitted: true)
      && !ScopedPopupClick.acceptsTyping(role: "AXTextField", subrole: nil, enabled: true,
                                         settableText: false, settableValue: false, settableRange: false, settableFocus: true,
                                         enabledOmitted: true),
      "an omitted AXEnabled counts only when a writable text attribute is present")
// The offscreen NSTextView tuple: AXTextArea, read-only value and selected text, settable range and
// focus, and AXEnabled omitted. appKitTextView is the host's presence read of AXSelectedTextRanges
// or AXSharedTextUIElements. The same flags without that presence stay a web editor.
check(!ScopedPopupClick.acceptsTyping(role: "AXTextArea", subrole: nil, enabled: true,
                                      settableText: false, settableValue: false,
                                      settableRange: true, settableFocus: true,
                                      enabledOmitted: true, appKitTextView: true)
      && !ScopedPopupClick.acceptsTyping(role: "AXTextArea", subrole: nil, enabled: true,
                                         settableText: false, settableValue: false,
                                         settableRange: true, settableFocus: true,
                                         appKitTextView: true)
      && ScopedPopupClick.acceptsTyping(role: "AXTextArea", subrole: nil, enabled: true,
                                        settableText: false, settableValue: false,
                                        settableRange: true, settableFocus: true,
                                        enabledOmitted: true, appKitTextView: false)
      && ScopedPopupClick.acceptsTyping(role: "AXTextField", subrole: nil, enabled: true,
                                        settableText: false, settableValue: false,
                                        settableRange: true, settableFocus: true),
      "executes acceptsTyping: a read-only AppKit text view does not take text; a web editor with range and focus does")
check(!ScopedPopupClick.editorNeedsButtonProbe(role: "AXTextArea", subrole: nil)
      && !ScopedPopupClick.editorNeedsButtonProbe(role: "AXTextField", subrole: nil)
      && ScopedPopupClick.editorNeedsButtonProbe(role: "AXComboBox", subrole: nil)
      && ScopedPopupClick.editorNeedsButtonProbe(role: "AXSearchField", subrole: nil)
      && ScopedPopupClick.editorNeedsButtonProbe(role: "AXGroup", subrole: "AXSearchField")
      && ScopedPopupClick.editorNeedsButtonProbe(role: "AXTextField", subrole: "AXSearchField")
      && ScopedPopupClick.editorTapAfterProbe(compound: false, finished: true, pressIndex: nil, adapterCanSelect: true) == .select
      && ScopedPopupClick.editorTapAfterProbe(compound: true, finished: false, pressIndex: nil, adapterCanSelect: true) == .withhold
      && ScopedPopupClick.editorTapAfterProbe(compound: true, finished: false, pressIndex: 0, adapterCanSelect: true) == .press(0)
      && ScopedPopupClick.editorTapAfterProbe(compound: true, finished: true, pressIndex: nil, adapterCanSelect: false) == .verifiedClick
      && ScopedPopupClick.editorTapAfterProbe(compound: true, finished: true, pressIndex: 0, adapterCanSelect: true) == .press(0),
      "executes editorNeedsButtonProbe and editorTapAfterProbe: a plain text area skips the button probe, an unfinished probe does not select the search field, and a button already identified is pressed")
let clearPrefix = ScopedPopupClick.editorProbe(
    complete: false, roles: ["AXButton", "AXGroup"], subroles: [nil, nil], enabled: [true, true],
    press: [.lists, .lacks], editorRole: "AXSearchField", editorSubrole: nil)
let clearDone = ScopedPopupClick.editorProbe(
    complete: true, roles: ["AXButton", "AXGroup", "AXGroup"], subroles: [nil, nil, nil],
    enabled: [true, true, true], press: [.lists, .lacks, .lacks],
    editorRole: "AXGroup", editorSubrole: "AXSearchField")
let unfinishedGroup = ScopedPopupClick.editorProbe(
    complete: false, roles: ["AXGroup"], subroles: [nil], enabled: [true], press: [.lacks],
    editorRole: "AXSearchField", editorSubrole: nil)
check(clearPrefix == .init(finished: false, pressIndex: 0)
      && ScopedPopupClick.editorTapAfterProbe(compound: true, finished: clearPrefix.finished,
                                              pressIndex: clearPrefix.pressIndex, adapterCanSelect: true) == .press(0)
      && clearDone == .init(finished: true, pressIndex: 0)
      && unfinishedGroup == .init(finished: false, pressIndex: nil)
      && ScopedPopupClick.editorTapAfterProbe(compound: true, finished: unfinishedGroup.finished,
                                              pressIndex: unfinishedGroup.pressIndex, adapterCanSelect: true) == .withhold,
      "executes editorProbe: a Clear button already read is pressed when the probe stops, and a prefix that has not found a button does not focus the search field")
check(ScopedPopupClick.fieldWalkStep(classified: true, isEditor: true, budgetRemains: false, tap: .select) == .use(.select)
      && ScopedPopupClick.fieldWalkStep(classified: true, isEditor: true, budgetRemains: false, tap: .verifiedClick) == .use(.verifiedClick)
      && ScopedPopupClick.fieldWalkStep(classified: true, isEditor: true, budgetRemains: false, tap: .withhold) == .use(.withhold)
      && ScopedPopupClick.fieldWalkStep(classified: false, isEditor: false, budgetRemains: true) == .stop
      && ScopedPopupClick.fieldWalkStep(classified: true, isEditor: false, budgetRemains: true) == .next
      && ScopedPopupClick.fieldWalkStep(classified: true, isEditor: false, budgetRemains: false) == .stop,
      "executes fieldWalkStep: marker reads that expire after a web text area is identified still select it or refuse it, and do not return with neither")
check(ScopedPopupClick.attributePresence(error: .success) == true
      && ScopedPopupClick.attributePresence(error: .attributeUnsupported) == false
      && ScopedPopupClick.attributePresence(error: .noValue) == false
      && ScopedPopupClick.attributePresence(error: .cannotComplete) == nil
      && ScopedPopupClick.appKitMarkersBlockTyping(selectedTextRanges: true, sharedTextUIElements: false)
      && ScopedPopupClick.appKitMarkersBlockTyping(selectedTextRanges: false, sharedTextUIElements: true)
      && !ScopedPopupClick.appKitMarkersBlockTyping(selectedTextRanges: false, sharedTextUIElements: false)
      && ScopedPopupClick.appKitMarkersBlockTyping(selectedTextRanges: nil, sharedTextUIElements: nil)
      && ScopedPopupClick.appKitMarkersBlockTyping(selectedTextRanges: nil, sharedTextUIElements: false)
      && !ScopedPopupClick.acceptsTyping(role: "AXTextArea", subrole: nil, enabled: true,
                                         settableText: false, settableValue: false,
                                         settableRange: true, settableFocus: true, enabledOmitted: true,
                                         appKitTextView: ScopedPopupClick.appKitMarkersBlockTyping(
                                            selectedTextRanges: nil, sharedTextUIElements: nil))
      && ScopedPopupClick.acceptsTyping(role: "AXTextArea", subrole: nil, enabled: true,
                                        settableText: false, settableValue: false,
                                        settableRange: true, settableFocus: true, enabledOmitted: true,
                                        appKitTextView: ScopedPopupClick.appKitMarkersBlockTyping(
                                            selectedTextRanges: false, sharedTextUIElements: false))
      && !ScopedPopupClick.acceptsTyping(role: "AXTextArea", subrole: nil, enabled: true,
                                         settableText: false, settableValue: false,
                                         settableRange: true, settableFocus: true, enabledOmitted: true,
                                         appKitTextView: ScopedPopupClick.appKitMarkersBlockTyping(
                                            selectedTextRanges: true, sharedTextUIElements: false)),
      "executes attributePresence, appKitMarkersBlockTyping and acceptsTyping: unknown markers are not absence and do not take text; both absent still allow a web editor; a present marker blocks")
check(ScopedPopupClick.verifiedClickIdentifiesEditor(clickSucceeded: true, sameElement: true)
      && !ScopedPopupClick.verifiedClickIdentifiesEditor(clickSucceeded: false, sameElement: true)
      && !ScopedPopupClick.verifiedClickIdentifiesEditor(clickSucceeded: true, sameElement: false),
      "executes verifiedClickIdentifiesEditor: the field is named only when that same element was clicked, including a deferred success, and a different control is not")

// A passive AXStaticText leaf inside a web AXTextArea has no press and no pointer role. The click
// lands on the leaf. The enclosing editor is named. An AXButton that is the dispatch target is not.
struct LeafFacts {
    var role: String
    var press: ScopedPopupClick.ActionLookup
    var pointer: Bool
    var enclosed: Bool
}
func namesEditor(_ facts: LeafFacts, succeeded: Bool, sameElement: Bool) -> Bool {
    ScopedPopupClick.verifiedClickIdentifiesEditor(
        clickSucceeded: succeeded, sameElement: sameElement,
        role: { facts.role }, press: { facts.press }, pointerRole: { facts.pointer },
        enclosedByEditor: { facts.enclosed })
}
let passiveLeaf = LeafFacts(role: "AXStaticText", press: .lacks, pointer: false, enclosed: true)
let actionableButton = LeafFacts(role: "AXButton", press: .lists, pointer: false, enclosed: true)
check(namesEditor(passiveLeaf, succeeded: true, sameElement: false)
      && namesEditor(passiveLeaf, succeeded: true, sameElement: false)
      && !namesEditor(passiveLeaf, succeeded: false, sameElement: false)
      && !namesEditor(LeafFacts(role: "AXStaticText", press: .lacks, pointer: false, enclosed: false),
                      succeeded: true, sameElement: false)
      && !namesEditor(LeafFacts(role: "AXStaticText", press: .lists, pointer: false, enclosed: true),
                      succeeded: true, sameElement: false)
      && !namesEditor(LeafFacts(role: "AXStaticText", press: .lacks, pointer: true, enclosed: true),
                      succeeded: true, sameElement: false),
      "executes verifiedClickIdentifiesEditor: passive text inside the editor names that editor, including when the click landed on the leaf")
check(!namesEditor(actionableButton, succeeded: true, sameElement: false)
      && !namesEditor(actionableButton, succeeded: true, sameElement: false)
      && !namesEditor(LeafFacts(role: "AXButton", press: .unread, pointer: true, enclosed: true),
                      succeeded: true, sameElement: false)
      && !namesEditor(LeafFacts(role: "AXButton", press: .lacks, pointer: false, enclosed: true),
                      succeeded: true, sameElement: false),
      "executes verifiedClickIdentifiesEditor: an independently actionable button does not name the enclosing editor, for an immediate or a deferred success")

// Evidence is captured from the verified hit. The success callback runs later and does not read.
// A reread under the original budget would be nil; that read is not an input here.
let passiveEvidence = ScopedPopupClick.verifiedEditorEvidence(
    sameElement: false, role: "AXStaticText", press: .lacks, pointerRole: false,
    pathRoles: ["AXStaticText", "AXGroup", "AXTextArea", "AXWebArea"],
    targetIndex: 0, editorIndex: 2)
let fieldEvidence = ScopedPopupClick.verifiedEditorEvidence(
    sameElement: true, role: nil, press: .unread, pointerRole: false,
    pathRoles: ["AXTextArea"], targetIndex: 0, editorIndex: 0)
func delayedSuccess(_ evidence: ScopedPopupClick.VerifiedEditorEvidence?, _ succeeded: Bool) -> Bool {
    ScopedPopupClick.verifiedEditorNamed(clickSucceeded: succeeded, evidence: evidence)
}
check(passiveEvidence.enclosedByEditor && !passiveEvidence.interveningButton
      && delayedSuccess(passiveEvidence, true)
      && delayedSuccess(passiveEvidence, true)
      && !delayedSuccess(passiveEvidence, false)
      && !delayedSuccess(nil, true)
      && delayedSuccess(fieldEvidence, true)
      && !delayedSuccess(fieldEvidence, false),
      "executes verifiedEditorEvidence and verifiedEditorNamed: a timely passive-text click and a successful delayed callback on an unchanged editor name that editor; a refused click names nothing; a direct click on the field names it")

// The label of an embedded web button. The button lacks AXPress or its list was not read, so the
// click lands on the label. The button sits between the label and the editor.
let labelEvidence = ScopedPopupClick.verifiedEditorEvidence(
    sameElement: false, role: "AXStaticText", press: .lacks, pointerRole: false,
    pathRoles: ["AXStaticText", "AXButton", "AXTextArea", "AXWebArea"],
    targetIndex: 0, editorIndex: 2)
let buttonTargets: [ScopedPopupClick.ActionLookup] = [.lists, .lacks, .unread]
check(labelEvidence.enclosedByEditor && labelEvidence.interveningButton
      && !delayedSuccess(labelEvidence, true)
      && buttonTargets.allSatisfy { press in
          let target = ScopedPopupClick.verifiedEditorEvidence(
              sameElement: false, role: "AXButton", press: press, pointerRole: false,
              pathRoles: ["AXButton", "AXTextArea", "AXWebArea"],
              targetIndex: 0, editorIndex: 1)
          return !delayedSuccess(target, true)
      },
      "executes verifiedEditorEvidence and verifiedEditorNamed: a button, including its label, does not name the enclosing editor; listed, absent, and unread AXPress on the button itself do not either")

// The router can choose an ancestor that lists AXPress while the pointer verifies the original leaf.
// Naming uses that verified leaf. Dispatch stays on the routed index.
let buttonLabelPress: [ScopedPopupClick.ActionLookup] = [.lacks, .lacks, .lists, .lacks]
let (buttonLabelRouted, _, _) = ScopedPopupClick.route(
    count: buttonLabelPress.count, press: true, lookup: { buttonLabelPress[$0] },
    pointerRole: { _ in false }, popup: { _ in .absent })
let buttonLabelRoles = ["AXStaticText", "AXButton", "AXTextArea", "AXWebArea"]
let buttonLabelNaming = ScopedPopupClick.exactPointerClickNaming(
    roles: buttonLabelRoles, press: buttonLabelPress, pointerRole: [false, false, false, false],
    routedIndex: buttonLabelRouted ?? -1, verifiedHitIndex: 0, verifiedHitOnPath: true, editorIndex: 2)
let routedAsEditor = ScopedPopupClick.verifiedEditorEvidence(
    sameElement: true, role: "AXTextArea", press: .lists, pointerRole: false,
    pathRoles: buttonLabelRoles, targetIndex: 2, editorIndex: 2)
let passiveGroupPress: [ScopedPopupClick.ActionLookup] = [.lacks, .lacks, .lists, .lacks]
let (passiveGroupRouted, _, _) = ScopedPopupClick.route(
    count: passiveGroupPress.count, press: true, lookup: { passiveGroupPress[$0] },
    pointerRole: { _ in false }, popup: { _ in .absent })
let passiveGroupNaming = ScopedPopupClick.exactPointerClickNaming(
    roles: ["AXStaticText", "AXTextArea", "AXGroup", "AXWebArea"],
    press: passiveGroupPress, pointerRole: [false, false, false, false],
    routedIndex: passiveGroupRouted ?? -1, verifiedHitIndex: 0, verifiedHitOnPath: true, editorIndex: 1)
// The verified hit is the editor. The route chooses the button that lists AXPress and wraps it.
// That list is not evidence the button owns the tap, so the field is named. A click dispatched
// to the field still is. A button that does not list the press is kept when the hit is the editor.
let wrappedFieldRoles = ["AXTextArea", "AXButton", "AXWebArea"]
let wrappedFieldPress: [ScopedPopupClick.ActionLookup] = [.lacks, .lists, .lacks]
let wrappedFieldPointer: (Int) -> Bool = {
    ScopedPopupClick.authorizesPress(role: wrappedFieldRoles[$0], subrole: nil, popup: .absent)
}
let wrappedFieldRouted = ScopedPopupClick.route(
    count: wrappedFieldPress.count, press: true, lookup: { wrappedFieldPress[$0] },
    pointerRole: wrappedFieldPointer, popup: { _ in .absent })
let wrappedFieldNaming = ScopedPopupClick.exactPointerClickNaming(
    roles: wrappedFieldRoles, press: wrappedFieldPress, pointerRole: [false, false, false],
    routedIndex: wrappedFieldRouted.routed ?? -1, verifiedHitIndex: 0, verifiedHitOnPath: true,
    editorIndex: 0)
let fieldHitLacks: [ScopedPopupClick.ActionLookup] = [.lacks, .lacks, .lacks]
let fieldHitLacksRouted = ScopedPopupClick.route(
    count: fieldHitLacks.count, press: true, lookup: { fieldHitLacks[$0] },
    pointerRole: wrappedFieldPointer, popup: { _ in .absent })
let fieldHitLacksTarget = ScopedPopupClick.verifiedWebClickTarget(
    roles: wrappedFieldRoles, routed: fieldHitLacksRouted.routed, hitIndex: 0, editorIndex: 0,
    pointerRole: wrappedFieldPointer, popup: { _ in .absent })
let fieldHitLacksNaming = ScopedPopupClick.exactPointerClickNaming(
    roles: wrappedFieldRoles, press: fieldHitLacks, pointerRole: [false, false, false],
    routedIndex: fieldHitLacksTarget, verifiedHitIndex: 0, verifiedHitOnPath: true, editorIndex: 0)
let directFieldNaming = ScopedPopupClick.exactPointerClickNaming(
    roles: ["AXTextArea", "AXWebArea"], press: [.lists, .lacks], pointerRole: [false, false],
    routedIndex: 0, verifiedHitIndex: 0, verifiedHitOnPath: true, editorIndex: 0)
let fallbackFieldNaming = ScopedPopupClick.exactPointerClickNaming(
    roles: ["AXTextArea", "AXWebArea"], press: [.lists, .lacks], pointerRole: [false, false],
    routedIndex: 0, verifiedHitIndex: 0, verifiedHitOnPath: false, editorIndex: 0)
check(buttonLabelRouted == 2 && buttonLabelNaming.dispatchIndex == 2
      && buttonLabelNaming.evidence.interveningButton
      && ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: routedAsEditor)
      && !ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: buttonLabelNaming.evidence)
      && passiveGroupRouted == 2 && passiveGroupNaming.dispatchIndex == 2
      && !passiveGroupNaming.evidence.interveningButton
      && passiveGroupNaming.evidence.routedRole == "AXGroup"
      && ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: passiveGroupNaming.evidence)
      && wrappedFieldRouted.routed == 1 && wrappedFieldNaming.dispatchIndex == 1
      && wrappedFieldNaming.evidence.sameElement && wrappedFieldNaming.evidence.routedRole == "AXButton"
      && !wrappedFieldNaming.evidence.buttonOwnsTap
      && ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: wrappedFieldNaming.evidence)
      && fieldHitLacksRouted.routed == nil && fieldHitLacksTarget == 1
      && fieldHitLacksNaming.dispatchIndex == 1
      && fieldHitLacksNaming.evidence.buttonOwnsTap
      && !ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: fieldHitLacksNaming.evidence)
      && ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: directFieldNaming.evidence)
      && directFieldNaming.dispatchIndex == 0
      && ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: fallbackFieldNaming.evidence)
      && !ScopedPopupClick.verifiedEditorNamed(clickSucceeded: false, evidence: directFieldNaming.evidence),
      "executes route, verifiedWebClickTarget, exactPointerClickNaming and verifiedEditorNamed: an exact click names from the verified hit, keeps the routed target for dispatch, blocks on an intervening button, names passive text with no button, names the field when a listed wrapping button does not own the tap, keeps a non-listing wrapping button without naming, and still names a click dispatched to the field")

// The leaf and the text area lack AXPress. The outer button is an ordinary AXButton: no pointer
// subrole and no popup. Production derives pointer capability from the role, the subrole, or a
// popup, and plain AXButton does not qualify. A list that lacks AXPress, or .cannotComplete,
// leaves route with nothing. The verified web click still goes to that button, and the editor
// is not named. A listed press stays on the same button. A popup on the button is a real
// pointer capability, so route itself chooses it for every list state.
let outerRoles = ["AXStaticText", "AXTextArea", "AXButton", "AXWebArea"]
let cannotComplete = ScopedPopupClick.actionLookup(.cannotComplete, names: nil, action: "AXPress")
let outerPresses: [ScopedPopupClick.ActionLookup] = [.lists, .lacks, cannotComplete]
func outerAttributes(_ popup: ScopedPopupClick.PopupCapability) -> (pointer: (Int) -> Bool, popup: (Int) -> ScopedPopupClick.PopupCapability) {
    let capability: (Int) -> ScopedPopupClick.PopupCapability = { $0 == 2 ? popup : .absent }
    let pointer: (Int) -> Bool = {
        ScopedPopupClick.authorizesPress(role: outerRoles[$0], subrole: nil, popup: capability($0))
    }
    return (pointer, capability)
}
check(!ScopedPopupClick.pointerRoles.contains("AXButton")
      && !ScopedPopupClick.authorizesPress(role: "AXButton", subrole: nil, popup: .absent)
      && cannotComplete == .unread
      && outerPresses.allSatisfy { buttonPress in
          let press: [ScopedPopupClick.ActionLookup] = [.lacks, .lacks, buttonPress, .lacks]
          let attributes = outerAttributes(.absent)
          let found = ScopedPopupClick.route(count: press.count, press: true, lookup: { press[$0] },
                                             pointerRole: attributes.pointer, popup: attributes.popup)
          let target = ScopedPopupClick.verifiedWebClickTarget(
              roles: outerRoles, routed: found.routed, hitIndex: 0, editorIndex: 1,
              pointerRole: attributes.pointer, popup: attributes.popup)
          let naming = ScopedPopupClick.exactPointerClickNaming(
              roles: outerRoles, press: press, pointerRole: outerRoles.map { _ in false },
              routedIndex: target, verifiedHitIndex: 0, verifiedHitOnPath: true, editorIndex: 1)
          let listed = buttonPress == .lists
          return (listed ? found.routed == 2 : found.routed == nil)
              && target == 2 && naming.dispatchIndex == 2
              && naming.evidence.role == "AXStaticText" && naming.evidence.routedRole == "AXButton"
              && !naming.evidence.interveningButton && naming.evidence.press == .lacks
              && !ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: naming.evidence)
      }
      && outerPresses.allSatisfy { buttonPress in
          let press: [ScopedPopupClick.ActionLookup] = [.lacks, .lacks, buttonPress, .lacks]
          let attributes = outerAttributes(.present)
          let found = ScopedPopupClick.route(count: press.count, press: true, lookup: { press[$0] },
                                             pointerRole: attributes.pointer, popup: attributes.popup)
          let naming = ScopedPopupClick.exactPointerClickNaming(
              roles: outerRoles, press: press, pointerRole: outerRoles.map { _ in false },
              routedIndex: found.routed ?? -1, verifiedHitIndex: 0, verifiedHitOnPath: true, editorIndex: 1)
          return found.routed == 2 && naming.dispatchIndex == 2
              && naming.evidence.routedRole == "AXButton"
              && !ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: naming.evidence)
      },
      "executes route, verifiedWebClickTarget, exactPointerClickNaming and verifiedEditorNamed: an ordinary outer button, with its real role and no popup, is the web-click target and does not name the editor when its list is present, absent, or .cannotComplete; a popup still routes there for each of those lists")
let areaPress: [ScopedPopupClick.ActionLookup] = [.lacks, .lists, .lacks]
let areaRouted = ScopedPopupClick.route(count: areaPress.count, press: true, lookup: { areaPress[$0] },
                                        pointerRole: { _ in false }, popup: { _ in .absent })
let areaNaming = ScopedPopupClick.exactPointerClickNaming(
    roles: ["AXStaticText", "AXTextArea", "AXWebArea"], press: areaPress,
    pointerRole: [false, false, false], routedIndex: areaRouted.routed ?? -1,
    verifiedHitIndex: 0, verifiedHitOnPath: true, editorIndex: 1)
check(areaRouted.routed == 1 && areaNaming.dispatchIndex == 1
      && areaNaming.evidence.routedRole == "AXTextArea"
      && ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: areaNaming.evidence),
      "executes route, exactPointerClickNaming and verifiedEditorNamed: a routed text area keeps the verified-leaf check and names the editor")

// Synthetic readers and an injected press sink. Pointer capability is the production reader.
// The sink records the click target. Naming and the keyboard refresh are the production decisions.
let editorSurface = CGRect(x: 10, y: 10, width: 80, height: 24)
let buttonAffordance = CGRect(x: 0, y: 0, width: 120, height: 40)
let onSurface = CGPoint(x: 20, y: 18)
let onAffordance = CGPoint(x: 2, y: 2)
struct WebTap {
    var target: Int
    var named: Bool
    var reads: [Int]
    var routed: Int?
    var refresh: Bool
}
func webTap(_ roles: [String], _ press: [ScopedPopupClick.ActionLookup], editor: Int, hit: Int = 0,
            popup: ScopedPopupClick.PopupCapability = .absent, popupAt: Int? = nil,
            point: CGPoint? = nil, editorFrame: CGRect? = nil, buttonFrame: CGRect? = nil,
            sink: (Int) -> Void) -> WebTap {
    var reads = [Int](repeating: 0, count: roles.count)
    let capability: (Int) -> ScopedPopupClick.PopupCapability = { $0 == popupAt ? popup : .absent }
    let pointer: (Int) -> Bool = {
        ScopedPopupClick.authorizesPress(role: roles[$0], subrole: nil, popup: capability($0))
    }
    let found = ScopedPopupClick.route(count: roles.count, press: true, lookup: {
        reads[$0] += 1
        return press[$0]
    }, pointerRole: pointer, popup: capability)
    let afterRoute = reads
    let target = ScopedPopupClick.verifiedWebClickTarget(
        roles: roles, routed: found.routed, hitIndex: hit, editorIndex: editor,
        pointerRole: pointer, popup: capability, point: point, editorFrame: editorFrame,
        elementFrame: buttonFrame.map { rect in { index in index == editor + 1 ? rect : nil } })
    precondition(reads == afterRoute, "choosing the click target reads no further action list")
    sink(target)
    let naming = ScopedPopupClick.exactPointerClickNaming(
        roles: roles, press: press, pointerRole: roles.map { _ in false },
        routedIndex: target, verifiedHitIndex: hit, verifiedHitOnPath: true, editorIndex: editor,
        point: point, editorFrame: editorFrame, buttonFrame: buttonFrame)
    // The host callback. The fresh path is the one the final hit already read. An unchanged
    // wrapper is not a new button. This is the decision that reopens the keyboard.
    let changed = ScopedPopupClick.verifiedEditorRelationshipChanged(
        captured: naming.evidence, freshRoles: roles.map { $0 as String? },
        freshLeafIndex: hit, freshEditorIndex: editor, freshRoutedIndex: target)
    let named = ScopedPopupClick.finalHitNamesEditor(
        clickSucceeded: true, evidence: naming.evidence, relationshipChanged: changed)
    return WebTap(target: target, named: named, reads: reads, routed: found.routed,
                  refresh: ScopedPopupClick.editorKeyboardRefresh(identifiedEditor: named, refused: false))
}
var pressSink: [Int] = []
let wrapped = ["AXTextArea", "AXButton", "AXWebArea"]
let lacksTap = webTap(wrapped, [.lacks, .lacks, .lacks], editor: 0, sink: { pressSink.append($0) })
let unreadTap = webTap(wrapped, [.lacks, cannotComplete, .lacks], editor: 0, sink: { pressSink.append($0) })
let surfaceTap = webTap(wrapped, [.lacks, .lacks, .lacks], editor: 0, point: onSurface,
                        editorFrame: editorSurface, buttonFrame: buttonAffordance,
                        sink: { pressSink.append($0) })
let listedTap = webTap(wrapped, [.lacks, .lists, .lacks], editor: 0, point: onSurface,
                       editorFrame: editorSurface, buttonFrame: buttonAffordance,
                       sink: { pressSink.append($0) })
let listedChrome = webTap(wrapped, [.lacks, .lists, .lacks], editor: 0, point: onAffordance,
                          editorFrame: editorSurface, buttonFrame: buttonAffordance,
                          sink: { pressSink.append($0) })
let fieldLists = webTap(wrapped, [.lists, .lists, .lacks], editor: 0, sink: { pressSink.append($0) })
let outerPopupUnknown = webTap(["AXStaticText", "AXTextArea", "AXButton", "AXWebArea"],
                               [.lacks, .lacks, .lacks, .lacks], editor: 1,
                               popup: .unreadable, popupAt: 2, sink: { pressSink.append($0) })
let outerGroup = webTap(["AXStaticText", "AXTextArea", "AXButton", "AXGroup", "AXWebArea"],
                        [.lacks, .lacks, .lacks, .lists, .lacks], editor: 1,
                        sink: { pressSink.append($0) })
check(!ScopedPopupClick.authorizesPress(role: "AXButton", subrole: nil, popup: .absent)
      && !ScopedPopupClick.authorizesPress(role: "AXButton", subrole: nil, popup: .unreadable)
      && !ScopedPopupClick.pointerRoles.contains("AXButton")
      && lacksTap.routed == nil && lacksTap.target == 1 && !lacksTap.named && !lacksTap.refresh
      && lacksTap.reads == [1, 1, 1]
      && unreadTap.routed == nil && unreadTap.target == 1 && !unreadTap.named && !unreadTap.refresh
      && unreadTap.reads == [1, 1, 1]
      && surfaceTap.target == 0 && surfaceTap.named && surfaceTap.refresh
      && listedTap.routed == 1 && listedTap.target == 1 && listedTap.named && listedTap.refresh
      && listedChrome.target == 1 && !listedChrome.named && !listedChrome.refresh
      && fieldLists.routed == 0 && fieldLists.target == 0 && fieldLists.named && fieldLists.refresh
      && outerPopupUnknown.routed == nil && outerPopupUnknown.target == 2 && !outerPopupUnknown.named
      && !outerPopupUnknown.refresh && outerPopupUnknown.reads == [1, 1, 1, 1]
      && outerGroup.routed == 3 && outerGroup.target == 2 && !outerGroup.named && !outerGroup.refresh
      && outerGroup.reads == [1, 1, 1, 1, 0]
      && pressSink == [1, 1, 0, 1, 1, 0, 2, 2],
      "executes authorizesPress, route, verifiedWebClickTarget, exactPointerClickNaming, verifiedEditorRelationshipChanged, finalHitNamesEditor and editorKeyboardRefresh: a non-listing wrapping button is the click and does not name the editor; the editable surface names editor 0; a listed ancestor may take the click and still names the field unless the point is on the button; a field that lists AXPress names itself; an unreadable popup and a later listing group keep button 2 and do not name; the press sink is the click targets; no second action list is read")

// The button is painted inside the editor. Its AX frame contains (68, 50) and not (38, 50).
// The editor frame contains both. Ownership is that button frame, read before the field is named.
// Lacks and .cannotComplete share it. The point outside the editor stays on the button.
let narrowEditor = CGRect(x: 20, y: 25, width: 60, height: 50)
let narrowButton = CGRect(x: 60, y: 40, width: 16, height: 20)
let onPaintedButton = CGPoint(x: 68, y: 50)
let onEditable = CGPoint(x: 38, y: 50)
let outsideEditor = CGPoint(x: 15, y: 50)
func narrowTap(_ press: ScopedPopupClick.ActionLookup, _ point: CGPoint) -> WebTap {
    webTap(wrapped, [.lacks, press, .lacks], editor: 0, point: point,
           editorFrame: narrowEditor, buttonFrame: narrowButton, sink: { pressSink.append($0) })
}
let paintedLacks = narrowTap(.lacks, onPaintedButton)
let editableLacks = narrowTap(.lacks, onEditable)
let outsideLacks = narrowTap(.lacks, outsideEditor)
let paintedUnread = narrowTap(cannotComplete, onPaintedButton)
let editableUnread = narrowTap(cannotComplete, onEditable)
let outsideUnread = narrowTap(cannotComplete, outsideEditor)
let paintedListed = narrowTap(.lists, onPaintedButton)
let editableListed = narrowTap(.lists, onEditable)
let outsideListed = narrowTap(.lists, outsideEditor)
let selfPress = webTap(wrapped, [.lists, .lists, .lacks], editor: 0, point: onEditable,
                       editorFrame: narrowEditor, buttonFrame: narrowButton,
                       sink: { pressSink.append($0) })
// A broad wrapper contains both in-editor points. The application's views report which
// surface received the point. (68, 50) is the button on the right layout and the field on the left.
let broadButton = CGRect(x: 10, y: 15, width: 80, height: 70)
func paintedApplication<T>(_ control: CGRect, _ body: () -> T) -> T {
    ScopedPopupClick.ApplicationHit.install()
    let client = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    let field = NSTextField(frame: NSRect(x: 20, y: 25, width: 60, height: 50))
    let button = NSButton(frame: control)
    client.addSubview(field)
    client.addSubview(button)
    let result = body()
    button.removeFromSuperview()
    field.removeFromSuperview()
    return result
}
let broadInside = paintedApplication(narrowButton) {
    webTap(wrapped, [.lacks, .lacks, .lacks], editor: 0, point: onPaintedButton,
           editorFrame: narrowEditor, buttonFrame: broadButton, sink: { pressSink.append($0) })
}
// The listed field re-tap, again, after the retry reads the same roles. A leaf that newly
// becomes a button still withholds the name. Both decisions are the host callback.
let listedCapture = ScopedPopupClick.exactPointerClickNaming(
    roles: wrapped, press: [.lacks, .lists, .lacks], pointerRole: [false, false, false],
    routedIndex: editableListed.target, verifiedHitIndex: 0, verifiedHitOnPath: true, editorIndex: 0,
    point: onEditable, editorFrame: narrowEditor, buttonFrame: narrowButton).evidence
let listedRetrySame = ScopedPopupClick.verifiedEditorRelationshipChanged(
    captured: listedCapture, freshRoles: wrapped.map { $0 as String? },
    freshLeafIndex: 0, freshEditorIndex: 0, freshRoutedIndex: editableListed.target)
let listedRetryChanged = ScopedPopupClick.verifiedEditorRelationshipChanged(
    captured: listedCapture,
    freshRoles: ["AXButton", "AXButton", "AXWebArea"],
    freshLeafIndex: 0, freshEditorIndex: 1, freshRoutedIndex: editableListed.target)
check(paintedLacks.target == 1 && !paintedLacks.named && !paintedLacks.refresh && paintedLacks.reads == [1, 1, 1]
      && editableLacks.target == 0 && editableLacks.named && editableLacks.refresh && editableLacks.reads == [1, 1, 1]
      && outsideLacks.target == 1 && !outsideLacks.named && !outsideLacks.refresh
      && paintedUnread.target == 1 && !paintedUnread.named && !paintedUnread.refresh && paintedUnread.reads == [1, 1, 1]
      && editableUnread.target == 0 && editableUnread.named && editableUnread.refresh
      && outsideUnread.target == 1 && !outsideUnread.named && !outsideUnread.refresh
      && paintedListed.target == 1 && !paintedListed.named && !paintedListed.refresh && paintedListed.reads == [1, 1, 0]
      && editableListed.target == 1 && editableListed.named && editableListed.refresh && editableListed.reads == [1, 1, 0]
      && !listedRetrySame
      && ScopedPopupClick.finalHitNamesEditor(clickSucceeded: true, evidence: listedCapture,
                                             relationshipChanged: listedRetrySame)
      && outsideListed.target == 1
      && selfPress.target == 0 && selfPress.named && selfPress.refresh && selfPress.reads == [1, 0, 0]
      && broadInside.target == 1 && !broadInside.named && !broadInside.refresh
      && listedRetryChanged
      && !ScopedPopupClick.finalHitNamesEditor(clickSucceeded: true, evidence: listedCapture,
                                              relationshipChanged: listedRetryChanged)
      && Array(pressSink.suffix(11)) == [1, 0, 1, 1, 0, 1, 1, 1, 1, 0, 1],
      "executes route, verifiedWebClickTarget, exactPointerClickNaming, verifiedEditorRelationshipChanged, finalHitNamesEditor and editorKeyboardRefresh: a button painted inside the editor takes its own point and does not name the field for a missing or unreadable press; the editable surface names editor 0; the point outside the editor stays on button 1; a listed re-tap of the field names it immediately, and a leaf that becomes a button does not; a field that lists AXPress names itself; a reported button surface at (68, 50) does not name the field")

func broadTap(_ press: ScopedPopupClick.ActionLookup, _ point: CGPoint) -> WebTap {
    webTap(wrapped, [.lacks, press, .lacks], editor: 0, point: point,
           editorFrame: narrowEditor, buttonFrame: broadButton,
           sink: { pressSink.append($0) })
}
let (broadFieldLacks, broadFieldUnread, broadFieldListed, broadChromeUnread, broadChromeListed) = paintedApplication(narrowButton) {
    (
        broadTap(.lacks, onEditable),
        broadTap(cannotComplete, onEditable),
        broadTap(.lists, onEditable),
        broadTap(cannotComplete, onPaintedButton),
        broadTap(.lists, onPaintedButton)
    )
}
let keptPainted = ScopedPopupClick.buttonOwnershipAfterFrameRead(
    kept: true, listsPress: true, point: onPaintedButton, editorFrame: narrowEditor, buttonFrame: nil)
let keptField = ScopedPopupClick.buttonOwnershipAfterFrameRead(
    kept: false, listsPress: false, point: onEditable, editorFrame: narrowEditor, buttonFrame: nil)
let movedOntoTap = ScopedPopupClick.buttonOwnershipAfterFrameRead(
    kept: false, listsPress: true, point: onPaintedButton, editorFrame: narrowEditor, buttonFrame: narrowButton)
let heldClear = ScopedPopupClick.buttonOwnershipAfterFrameRead(
    kept: false, listsPress: true, point: onPaintedButton, editorFrame: narrowEditor,
    buttonFrame: CGRect(x: 25, y: 40, width: 16, height: 20))
check(broadFieldLacks.target == 0 && broadFieldLacks.named && broadFieldLacks.refresh && broadFieldLacks.reads == [1, 1, 1]
      && broadFieldUnread.target == 0 && broadFieldUnread.named && broadFieldUnread.refresh && broadFieldUnread.reads == [1, 1, 1]
      && broadFieldListed.target == 1 && broadFieldListed.named && broadFieldListed.refresh && broadFieldListed.reads == [1, 1, 0]
      && broadChromeUnread.target == 1 && !broadChromeUnread.named && !broadChromeUnread.refresh && broadChromeUnread.reads == [1, 1, 1]
      && broadChromeListed.target == 1 && !broadChromeListed.named && !broadChromeListed.refresh && broadChromeListed.reads == [1, 1, 0]
      && keptPainted && !keptField && movedOntoTap && !heldClear,
      "executes verifiedWebClickTarget, wrappingButtonOwnsTap, buttonOwnershipAfterFrameRead and finalHitNamesEditor: a wrapper names editor 0 at (38, 50) when the application reports the field and names nothing at (68, 50) when it reports the button; a failed frame read keeps the earlier ownership; a button that moves onto the point owns it and one that stays clear does not")

// The same accessibility frames. The report is the only difference between the two painted
// positions. No report leaves (68, 50) on the field. A reported button at (38, 50) does not.
func layoutTap(_ press: ScopedPopupClick.ActionLookup, _ point: CGPoint) -> WebTap {
    webTap(wrapped, [.lacks, press, .lacks], editor: 0, point: point,
           editorFrame: narrowEditor, buttonFrame: broadButton,
           sink: { _ in })
}
let unreportedField = layoutTap(.lacks, onPaintedButton)
let leftPaint = CGRect(x: 30, y: 40, width: 16, height: 20)
let (leftFieldLacks, leftFieldUnread, leftFieldListed, leftButtonLacks, leftButtonUnread, leftButtonListed) = paintedApplication(leftPaint) {
    (
        layoutTap(.lacks, onPaintedButton),
        layoutTap(cannotComplete, onPaintedButton),
        layoutTap(.lists, onPaintedButton),
        layoutTap(.lacks, onEditable),
        layoutTap(cannotComplete, onEditable),
        layoutTap(.lists, onEditable)
    )
}
check(unreportedField.target == 0 && unreportedField.named && unreportedField.refresh
      && leftFieldLacks.target == 0 && leftFieldLacks.named && leftFieldLacks.reads == [1, 1, 1]
      && leftFieldUnread.target == 0 && leftFieldUnread.named && leftFieldUnread.reads == [1, 1, 1]
      && leftFieldListed.target == 1 && leftFieldListed.named && leftFieldListed.reads == [1, 1, 0]
      && leftButtonLacks.target == 1 && !leftButtonLacks.named && !leftButtonLacks.refresh
      && leftButtonLacks.reads == [1, 1, 1]
      && leftButtonUnread.target == 1 && !leftButtonUnread.named && leftButtonUnread.reads == [1, 1, 1]
      && leftButtonListed.target == 1 && !leftButtonListed.named && leftButtonListed.reads == [1, 1, 0],
      "executes verifiedWebClickTarget, wrappingButtonOwnsTap and finalHitNamesEditor: without a report (68, 50) names editor 0; a field report there names editor 0 for every list; a button report at (38, 50) names nothing")

// Group 3 lists AXPress and has a popup. Route returns before the pointer reader runs for 3.
// The empty cache is not a false result. The reader runs once, the click stays on 3, and the
// popup path accepts a replaced label because the group prefers a pointer. A group whose list
// lacks AXPress is already a pointer and still clicks 3. Neither case reads an action list again.
func popupRoute(_ groupPress: ScopedPopupClick.ActionLookup) -> (target: Int, actions: [Int], pointerOnGroup: Int, trigger: Bool, named: Bool) {
    let roles = ["AXStaticText", "AXTextArea", "AXButton", "AXGroup", "AXWebArea"]
    let press: [ScopedPopupClick.ActionLookup] = [.lacks, .lacks, .lacks, groupPress, .lacks]
    var actions = [Int](repeating: 0, count: 5)
    var pointerOnGroup = 0
    var cache: [Int: Bool] = [:]
    func capability(_ index: Int) -> ScopedPopupClick.PopupCapability {
        index == 3 ? .present : .absent
    }
    func readPointer(_ index: Int) -> Bool {
        if index == 3 { pointerOnGroup += 1 }
        let takes = ScopedPopupClick.authorizesPress(role: roles[index], subrole: nil, popup: capability(index))
        cache[index] = takes
        return takes
    }
    let found = ScopedPopupClick.route(count: roles.count, press: true, lookup: {
        actions[$0] += 1
        return press[$0]
    }, pointerRole: { readPointer($0) }, popup: { capability($0) })
    let beforeGroup = pointerOnGroup
    let target = ScopedPopupClick.verifiedWebClickTarget(
        roles: roles, routed: found.routed, hitIndex: 0, editorIndex: 1,
        pointerRole: { index in
            ScopedPopupClick.takesPressBeforeReplacement(cached: cache[index]) { readPointer(index) }
        },
        popup: { index in
            ScopedPopupClick.takesPressBeforeReplacement(cached: cache[index]) { readPointer(index) }
            return capability(index)
        })
    precondition(actions == [1, 1, 1, 1, 0], "the popup route does not read another action list")
    let control = ScopedPopupClick.Control(role: "AXGroup", subrole: nil, hasPopup: true, inWebTree: true)
    let trigger = target == 3 && ScopedPopupClick.isPopupTrigger(control)
        && ScopedPopupClick.prefersPointer(control)
        && !ScopedPopupClick.prefersExactWebClick(control, onHitPath: true)
    // The group prefers a pointer, so exact-leaf verification does not run. The name is taken
    // from the dispatch target. The host callback is the one that would reopen the keyboard.
    let naming = ScopedPopupClick.exactPointerClickNaming(
        roles: roles, press: press,
        pointerRole: roles.indices.map {
            ScopedPopupClick.authorizesPress(role: roles[$0], subrole: nil, popup: capability($0))
        },
        routedIndex: target, verifiedHitIndex: 0, verifiedHitOnPath: false, editorIndex: 1)
    let changed = ScopedPopupClick.verifiedEditorRelationshipChanged(
        captured: naming.evidence, freshRoles: roles.map { $0 as String? },
        freshLeafIndex: target, freshEditorIndex: 1, freshRoutedIndex: target)
    let named = ScopedPopupClick.finalHitNamesEditor(
        clickSucceeded: true, evidence: naming.evidence, relationshipChanged: changed)
    return (target, actions, pointerOnGroup - beforeGroup, trigger, named)
}
let popupListed = popupRoute(.lists)
let popupListedAgain = popupRoute(.lists)
let popupLacks = popupRoute(.lacks)
let popupLacksAgain = popupRoute(.lacks)
pressSink.append(popupListed.target)
pressSink.append(popupListedAgain.target)
pressSink.append(popupLacks.target)
pressSink.append(popupLacksAgain.target)
check(popupListed.target == 3 && popupListed.trigger && !popupListed.named
      && popupListed.actions == [1, 1, 1, 1, 0] && popupListed.pointerOnGroup == 1
      && popupListedAgain.target == 3 && popupListedAgain.trigger && !popupListedAgain.named
      && popupListedAgain.pointerOnGroup == 1
      && popupLacks.target == 3 && popupLacks.trigger && !popupLacks.named && popupLacks.pointerOnGroup == 0
      && popupLacksAgain.target == 3 && popupLacksAgain.trigger && !popupLacksAgain.named
      && Array(pressSink.suffix(4)) == [3, 3, 3, 3],
      "executes route, takesPressBeforeReplacement, authorizesPress, verifiedWebClickTarget, prefersPointer, isPopupTrigger, exactPointerClickNaming and finalHitNamesEditor: a listing popup group is read for pointer capability once and each label posts once to trigger 3 without naming the editor; a group whose list lacks AXPress still clicks 3, with no second action-list read")

// The route's .cannotComplete stays unread until one completion read, while time remains.
// The callback uses the captured value and does not read again.
var recoveredReads = 0
let recoveredPress = ScopedPopupClick.leafPressForNaming(
    carried: .unread, intervening: nil, hasTime: { true },
    reread: { recoveredReads += 1; return .lacks })
let recoveredEvidence = ScopedPopupClick.verifiedEditorEvidence(
    sameElement: false, role: "AXStaticText", press: recoveredPress, pointerRole: false,
    pathRoles: ["AXStaticText", "AXTextArea", "AXWebArea"], targetIndex: 0, editorIndex: 1)
let unreadEvidence = ScopedPopupClick.verifiedEditorEvidence(
    sameElement: false, role: "AXStaticText", press: .unread, pointerRole: false,
    pathRoles: ["AXStaticText", "AXTextArea", "AXWebArea"], targetIndex: 0, editorIndex: 1)
var unknownReads = 0
let stillUnknown = ScopedPopupClick.leafPressForNaming(
    carried: .unread, intervening: nil, hasTime: { true },
    reread: { unknownReads += 1; return .unread })
var lateReads = 0
let tooLate = ScopedPopupClick.leafPressForNaming(
    carried: .unread, intervening: nil, hasTime: { false },
    reread: { lateReads += 1; return .lacks })
var carriedReads = 0
let carriedPress = ScopedPopupClick.leafPressForNaming(
    carried: .unread, intervening: .lacks, hasTime: { true },
    reread: { carriedReads += 1; return .unread })
var keptReads = 0
let keptPress = ScopedPopupClick.leafPressForNaming(
    carried: .lacks, intervening: nil, hasTime: { true },
    reread: { keptReads += 1; return .unread })
let knownNow = ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: passiveEvidence)
let knownAfterDelay = ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: passiveEvidence)
check(recoveredReads == 1 && recoveredPress == .lacks
      && ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: recoveredEvidence)
      && knownNow && knownAfterDelay
      && !ScopedPopupClick.verifiedEditorNamed(clickSucceeded: false, evidence: recoveredEvidence)
      && !ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: unreadEvidence)
      && unknownReads == 1 && stillUnknown == .unread
      && !ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: ScopedPopupClick.verifiedEditorEvidence(
          sameElement: false, role: "AXStaticText", press: stillUnknown, pointerRole: false,
          pathRoles: ["AXStaticText", "AXTextArea", "AXWebArea"], targetIndex: 0, editorIndex: 1))
      && tooLate == .unread && lateReads == 0
      && carriedPress == .lacks && carriedReads == 0
      && keptPress == .lacks && keptReads == 0,
      "executes leafPressForNaming and verifiedEditorNamed: an unread passive leaf is completed once while time remains and the captured .lacks names the editor immediately and after the delay; an unknown list, a late list, and a refused click name nothing")

// The compound probe reads the leaf, then the route reads it again. A known probe result that
// predates the route's unknown result is not the completion read. The next read is that one
// completion. .lacks then .unread then .lists clicks the group and names nothing. The reverse,
// .lists then .unread then .lacks, clicks the group and names the search field.
func compoundLeaf(_ script: [ScopedPopupClick.ActionLookup]) -> (press: ScopedPopupClick.ActionLookup, reads: Int, names: Bool, routed: Int?) {
    var taken: [ScopedPopupClick.ActionLookup] = []
    func take() -> ScopedPopupClick.ActionLookup {
        let value = script[taken.count]
        taken.append(value)
        return value
    }
    let probe = ScopedPopupClick.editorDescendantProbe(
        count: 1, hasTime: { true }, node: { _ in 0 },
        role: { _ in "AXStaticText" }, subrole: { _ in nil }, enabled: { _ in true },
        actions: { _ in take() }, editorRole: "AXSearchField", editorSubrole: nil)
    precondition(probe.finished && probe.pressIndex == nil, "the static-text probe is not a button")
    let ancestors: [ScopedPopupClick.ActionLookup] = [.lacks, .lacks, .lists, .lacks]
    let found = ScopedPopupClick.route(count: ancestors.count, press: true, lookup: { index in
        index == 0 ? take() : ancestors[index]
    }, pointerRole: { _ in false }, popup: { _ in .absent })
    let reusable = ScopedPopupClick.reusableLeafPress(taken)
    var completion = 0
    let press = ScopedPopupClick.leafPressForNaming(
        carried: found.lookups.first, intervening: reusable, hasTime: { true },
        reread: { completion += 1; return take() })
    let evidence = ScopedPopupClick.verifiedEditorEvidence(
        sameElement: false, role: "AXStaticText", press: press, pointerRole: false,
        pathRoles: ["AXStaticText", "AXSearchField", "AXGroup", "AXWebArea"],
        targetIndex: 0, editorIndex: 1, routedRole: "AXGroup")
    let names = ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: evidence)
    precondition(found.routed == 2 && reusable == nil && completion == 1 && taken.count == 3
                 && press != script[0], "the pre-route read is not the completion read")
    return (press, completion, names, found.routed)
}
let actionableLeaf = compoundLeaf([.lacks, .unread, .lists])
let passiveAfterUnknown = compoundLeaf([.lists, .unread, .lacks])
check(actionableLeaf.routed == 2 && actionableLeaf.reads == 1 && actionableLeaf.press == .lists
      && !actionableLeaf.names
      && passiveAfterUnknown.routed == 2 && passiveAfterUnknown.reads == 1
      && passiveAfterUnknown.press == .lacks && passiveAfterUnknown.names,
      "executes editorDescendantProbe, route, reusableLeafPress, leafPressForNaming and verifiedEditorNamed: .lacks then .unread then .lists clicks the group and names nothing; .lists then .unread then .lacks clicks the group and names the search field")
var afterUnknownReads = 0
let afterUnknown = ScopedPopupClick.reusableLeafPress([.lacks, .unread, .lacks])
let afterUnknownPress = ScopedPopupClick.leafPressForNaming(
    carried: .unread, intervening: afterUnknown, hasTime: { true },
    reread: { afterUnknownReads += 1; return .lists })
check(ScopedPopupClick.reusableLeafPress([.lacks, .unread]) == nil
      && ScopedPopupClick.reusableLeafPress([.lists, .unread]) == nil
      && ScopedPopupClick.reusableLeafPress([.lacks]) == .lacks
      && ScopedPopupClick.reusableLeafPress([.lists, .lacks]) == .lacks
      && afterUnknown == .lacks && afterUnknownReads == 0 && afterUnknownPress == .lacks,
      "executes reusableLeafPress and leafPressForNaming: a success before the unknown route read is dropped, including a failed prepare's .unread; a success after that unknown read is reused and is not read again")

// Group 2 lists the press. After the refusal and before the retry, a button appears between the
// leaf and the text area. The leaf, editor, group and point stay. The final hit compares roles
// already read. A changed button relationship does not name. An unchanged path still does.
// Neither comparison reads an action list.
let retryRoles = ["AXStaticText", "AXTextArea", "AXGroup", "AXWebArea"]
let retryPress: [ScopedPopupClick.ActionLookup] = [.lacks, .lacks, .lists, .lacks]
let retryRouted = ScopedPopupClick.route(count: retryPress.count, press: true, lookup: { retryPress[$0] },
                                        pointerRole: { _ in false }, popup: { _ in .absent })
let retryEvidence = ScopedPopupClick.verifiedEditorEvidence(
    sameElement: false, role: "AXStaticText", press: .lacks, pointerRole: false,
    pathRoles: retryRoles, targetIndex: 0, editorIndex: 1, routedRole: "AXGroup")
let retryUnchanged = ScopedPopupClick.verifiedEditorRelationshipChanged(
    captured: retryEvidence, freshRoles: retryRoles, freshLeafIndex: 0, freshEditorIndex: 1,
    freshRoutedIndex: 2)
let retryChangedRoles = ["AXStaticText", "AXButton", "AXTextArea", "AXGroup", "AXWebArea"]
let retryChanged = ScopedPopupClick.verifiedEditorRelationshipChanged(
    captured: retryEvidence, freshRoles: retryChangedRoles, freshLeafIndex: 0, freshEditorIndex: 2,
    freshRoutedIndex: 3)
let leafBecameButton = ScopedPopupClick.verifiedEditorRelationshipChanged(
    captured: retryEvidence,
    freshRoles: ["AXButton", "AXTextArea", "AXGroup", "AXWebArea"],
    freshLeafIndex: 0, freshEditorIndex: 1, freshRoutedIndex: 2)
let targetBecameButton = ScopedPopupClick.verifiedEditorRelationshipChanged(
    captured: retryEvidence,
    freshRoles: ["AXStaticText", "AXTextArea", "AXButton", "AXWebArea"],
    freshLeafIndex: 0, freshEditorIndex: 1, freshRoutedIndex: 2)
let fieldEvidenceUnchanged = ScopedPopupClick.verifiedEditorRelationshipChanged(
    captured: fieldEvidence, freshRoles: ["AXButton", "AXTextArea"], freshLeafIndex: 1, freshEditorIndex: 1)
check(retryRouted.routed == 2
      && ScopedPopupClick.verifiedEditorNamed(clickSucceeded: true, evidence: retryEvidence)
      && !retryUnchanged
      && ScopedPopupClick.finalHitNamesEditor(clickSucceeded: true, evidence: retryEvidence,
                                             relationshipChanged: retryUnchanged)
      && retryChanged
      && !ScopedPopupClick.finalHitNamesEditor(clickSucceeded: true, evidence: retryEvidence,
                                              relationshipChanged: retryChanged)
      && leafBecameButton
      && !ScopedPopupClick.finalHitNamesEditor(clickSucceeded: true, evidence: retryEvidence,
                                              relationshipChanged: leafBecameButton)
      && targetBecameButton
      && !ScopedPopupClick.finalHitNamesEditor(clickSucceeded: true, evidence: retryEvidence,
                                              relationshipChanged: targetBecameButton)
      && !ScopedPopupClick.finalHitNamesEditor(clickSucceeded: false, evidence: retryEvidence,
                                              relationshipChanged: false)
      && !fieldEvidenceUnchanged
      && ScopedPopupClick.finalHitNamesEditor(clickSucceeded: true, evidence: fieldEvidence,
                                             relationshipChanged: fieldEvidenceUnchanged),
      "executes route, verifiedEditorEvidence, verifiedEditorRelationshipChanged and finalHitNamesEditor: a retry whose path gains a button, or whose leaf or dispatch target finally reads as a button, clicks and does not name the editor; an unchanged path still names it; a click on the field itself still names that field; no action list is read")

func countedGroupRoute() -> [Int] {
    var reads = [Int](repeating: 0, count: 4)
    let press: [ScopedPopupClick.ActionLookup] = [.lacks, .lacks, .lists, .lacks]
    let roles = ["AXStaticText", "AXTextArea", "AXGroup", "AXWebArea"]
    let pointer: (Int) -> Bool = {
        ScopedPopupClick.authorizesPress(role: roles[$0], subrole: nil, popup: .absent)
    }
    let found = ScopedPopupClick.route(count: press.count, press: true, lookup: {
        reads[$0] += 1
        return press[$0]
    }, pointerRole: pointer, popup: { _ in .absent })
    precondition(found.routed == 2 && !pointer(2), "the group route stays on 2")
    return reads
}
let sameHitField = ScopedPopupClick.verifiedEditorEvidence(
    sameElement: true, role: "AXTextArea", press: .lacks, pointerRole: false,
    pathRoles: ["AXTextArea", "AXGroup", "AXGroup", "AXWebArea"],
    targetIndex: 0, editorIndex: 0, routedRole: "AXGroup")
let sameHitBecameButton = ScopedPopupClick.verifiedEditorRelationshipChanged(
    captured: sameHitField,
    freshRoles: ["AXTextArea", "AXGroup", "AXButton", "AXWebArea"],
    freshLeafIndex: 0, freshEditorIndex: 0, freshRoutedIndex: 2)
let sameHitUnchanged = ScopedPopupClick.verifiedEditorRelationshipChanged(
    captured: sameHitField,
    freshRoles: ["AXTextArea", "AXGroup", "AXGroup", "AXWebArea"],
    freshLeafIndex: 0, freshEditorIndex: 0, freshRoutedIndex: 2)
let sameHitNamesButton = ScopedPopupClick.finalHitNamesEditor(
    clickSucceeded: true, evidence: sameHitField, relationshipChanged: sameHitBecameButton)
let sameHitNamesField = ScopedPopupClick.finalHitNamesEditor(
    clickSucceeded: true, evidence: sameHitField, relationshipChanged: sameHitUnchanged)
check(countedGroupRoute() == [1, 1, 1, 0] && countedGroupRoute() == [1, 1, 1, 0]
      && countedGroupRoute() == [1, 1, 1, 0] && countedGroupRoute() == [1, 1, 1, 0]
      && leafBecameButton && targetBecameButton && retryChanged && !retryUnchanged
      && sameHitBecameButton && !sameHitNamesButton
      && !ScopedPopupClick.editorKeyboardRefresh(identifiedEditor: sameHitNamesButton, refused: false)
      && !sameHitUnchanged && sameHitNamesField
      && ScopedPopupClick.editorKeyboardRefresh(identifiedEditor: sameHitNamesField, refused: false),
      "executes route, verifiedEditorRelationshipChanged, finalHitNamesEditor and editorKeyboardRefresh: each distinct-hit role change reads actions once on 0, 1 and 2 and not on the web area; a fresh button role on the same hit is tested before the same-element return and does not name editor 0; an unchanged field role still names it; no further action list is read")

struct ProbeNode {
    var role: String
    var press: ScopedPopupClick.ActionLookup
}
func probeNodes(_ nodes: [ProbeNode], hasTime: () -> Bool, actions: (ProbeNode) -> ScopedPopupClick.ActionLookup) -> ScopedPopupClick.EditorProbe {
    ScopedPopupClick.editorDescendantProbe(
        count: nodes.count, hasTime: hasTime, node: { nodes[$0] },
        role: { $0.role }, subrole: { _ in nil }, enabled: { _ in true }, actions: actions,
        editorRole: "AXSearchField", editorSubrole: nil)
}
func probeTap(_ probe: ScopedPopupClick.EditorProbe, adapter: Bool = true) -> ScopedPopupClick.EditorTap {
    ScopedPopupClick.editorTapAfterProbe(
        compound: true, finished: probe.finished, pressIndex: probe.pressIndex, adapterCanSelect: adapter)
}
var textOpen = true
let returnedText = probeNodes([ProbeNode(role: "AXStaticText", press: .lacks)], hasTime: { textOpen }) { node in
    textOpen = false
    return node.press
}
check(!textOpen && returnedText.finished && returnedText.pressIndex == nil && probeTap(returnedText) == .select
      && ScopedPopupClick.recordedButtonBeforeEditorSelect(
          plainEditor: false, roles: ["AXStaticText", "AXSearchField"], editorIndex: 1) == nil,
      "executes editorDescendantProbe: an action list that already returned with no AXPress is kept after the deadline and selects the search field")
check(ScopedPopupClick.recordedButtonBeforeEditorSelect(
        plainEditor: true, roles: ["AXStaticText", "AXButton", "AXTextArea", "AXWebArea"], editorIndex: 2) == 1
      && !ScopedPopupClick.editorNeedsButtonProbe(role: "AXTextArea", subrole: nil)
      && ScopedPopupClick.editorTapAfterProbe(compound: false, finished: true, pressIndex: nil, adapterCanSelect: true) == .select
      && ScopedPopupClick.recordedButtonBeforeEditorSelect(
          plainEditor: true, roles: ["AXStaticText", "AXTextArea", "AXWebArea"], editorIndex: 1) == nil
      && ScopedPopupClick.recordedButtonBeforeEditorSelect(
          plainEditor: false, roles: ["AXStaticText", "AXButton", "AXSearchField"], editorIndex: 2) == nil,
      "executes recordedButtonBeforeEditorSelect: a plain text area routes a button already recorded on the path before select, and a plain field or search field with no such button may still select")
var clearOpen = true
let returnedClear = probeNodes([ProbeNode(role: "AXButton", press: .lists)], hasTime: { clearOpen }) { node in
    clearOpen = false
    return node.press
}
var clearPresses = 0
var clearFresh = 0
var clearOriginal = 0
let clearDispatch = ScopedPopupClick.dispatchNativePress(
    listReturned: returnedClear.finished, budgetRemains: { clearOpen }, granted: { true },
    prepareWithinOriginalBudget: { clearOriginal += 1; return true },
    prepareFreshBound: { clearFresh += 1; return true },
    perform: { clearPresses += 1 })
check(!clearOpen && returnedClear.finished && returnedClear.pressIndex == 0
      && probeTap(returnedClear) == .press(0) && probeTap(returnedClear) != .select
      && clearDispatch == 1 && clearPresses == 1 && clearFresh == 1 && clearOriginal == 0,
      "executes editorDescendantProbe and dispatchNativePress: a completed Clear list at the deadline yields one fresh, grant-checked press and does not select the search field")
var clearStays = true
let readyClear = probeNodes([ProbeNode(role: "AXButton", press: .lists)], hasTime: { clearStays }) { node in node.press }
check(clearStays && probeTap(readyClear) == .press(0),
      "executes editorDescendantProbe: a readable Clear with time remaining still presses that button")
var dropped = false
let interrupted = probeNodes([ProbeNode(role: "AXStaticText", press: .lacks)], hasTime: { false }) { _ in
    dropped = true
    return .lacks
}
check(!dropped && !interrupted.finished && interrupted.pressIndex == nil && probeTap(interrupted) == .withhold,
      "executes editorDescendantProbe: a probe interrupted before its action list returns does not select the search field")
let unknown = ScopedPopupClick.actionLookup(.cannotComplete, names: nil, action: "AXPress")
var cannotCompleteBudget = true
let unknownClear = probeNodes([ProbeNode(role: "AXButton", press: unknown)], hasTime: { cannotCompleteBudget }) { _ in
    cannotCompleteBudget = true
    return unknown
}
check(cannotCompleteBudget && unknown == .unread && !unknownClear.finished && unknownClear.pressIndex == nil
      && probeTap(unknownClear) == .withhold && probeTap(unknownClear) != .select,
      "executes editorDescendantProbe: an in-budget .cannotComplete is unknown and does not select the search field")
var prefixChecks = 0
let routedPrefix = probeNodes(
    [ProbeNode(role: "AXButton", press: .lists), ProbeNode(role: "AXGroup", press: .lacks)],
    hasTime: {
        prefixChecks += 1
        return prefixChecks <= 4
    }) { $0.press }
let routed = probeTap(routedPrefix)
var prefixPresses = 0
var prefixFresh = 0
var prefixOriginal = 0
let prefixDispatch = ScopedPopupClick.dispatchNativePress(
    listReturned: routedPrefix.finished, budgetRemains: { false }, granted: { true },
    prepareWithinOriginalBudget: { prefixOriginal += 1; return true },
    prepareFreshBound: { prefixFresh += 1; return true },
    perform: { prefixPresses += 1 })
var livePrefixPresses = 0
let livePrefix = ScopedPopupClick.dispatchNativePress(
    listReturned: false, budgetRemains: { true }, granted: { true },
    prepareWithinOriginalBudget: { return true },
    prepareFreshBound: { return false },
    perform: { livePrefixPresses += 1 })
var deniedPresses = 0
let deniedPress = ScopedPopupClick.dispatchNativePress(
    listReturned: true, budgetRemains: { false }, granted: { false },
    prepareWithinOriginalBudget: { return true },
    prepareFreshBound: { return true },
    perform: { deniedPresses += 1 })
check(routedPrefix.pressIndex == 0 && !routedPrefix.finished && routed == .press(0) && routed != .select
      && ScopedPopupClick.nativePressProceeds(pressIndex: 0, listReturned: false, budgetRemains: true) == .press(0)
      && ScopedPopupClick.nativePressProceeds(pressIndex: 0, listReturned: false, budgetRemains: false) == .withhold
      && ScopedPopupClick.nativePressProceeds(pressIndex: 0, listReturned: true, budgetRemains: false) == .press(0)
      && ScopedPopupClick.nativePressProceeds(pressIndex: nil, listReturned: false, budgetRemains: true) == .withhold
      && prefixDispatch == 0 && prefixPresses == 0 && prefixFresh == 0 && prefixOriginal == 0
      && livePrefix == 1 && livePrefixPresses == 1
      && deniedPress == 0 && deniedPresses == 0,
      "executes editorDescendantProbe, nativePressProceeds and dispatchNativePress: an expired prefix yields zero presses, a prefix with time yields one original-budget press, a grant failure yields zero, and none of them selects the search field")
var grantBudget = true
var grantOriginal = 0
var grantFresh = 0
var grantPresses = 0
let grantExpiry = ScopedPopupClick.dispatchNativePress(
    listReturned: true, budgetRemains: { grantBudget },
    granted: { grantBudget = false; return true },
    prepareWithinOriginalBudget: { grantOriginal += 1; return false },
    prepareFreshBound: { grantFresh += 1; return true },
    perform: { grantPresses += 1 })
var prefixDuringGrant = true
var prefixDuringOriginal = 0
var prefixDuringFresh = 0
var prefixDuringPresses = 0
let prefixDuring = ScopedPopupClick.dispatchNativePress(
    listReturned: false, budgetRemains: { prefixDuringGrant },
    granted: { prefixDuringGrant = false; return true },
    prepareWithinOriginalBudget: { prefixDuringOriginal += 1; return false },
    prepareFreshBound: { prefixDuringFresh += 1; return true },
    perform: { prefixDuringPresses += 1 })
var errorOriginal = 0
var errorFresh = 0
var errorPresses = 0
let preparationError = ScopedPopupClick.dispatchNativePress(
    listReturned: true, budgetRemains: { true }, granted: { true },
    prepareWithinOriginalBudget: { errorOriginal += 1; return false },
    prepareFreshBound: { errorFresh += 1; return true },
    perform: { errorPresses += 1 })
check(grantExpiry == 1 && grantPresses == 1 && grantFresh == 1 && grantOriginal == 0
      && probeTap(returnedClear) == .press(0) && probeTap(returnedClear) != .select
      && prefixDuring == 0 && prefixDuringPresses == 0 && prefixDuringFresh == 0 && prefixDuringOriginal == 1
      && preparationError == 0 && errorPresses == 0 && errorOriginal == 1 && errorFresh == 0,
      "executes dispatchNativePress: a completed list whose deadline expires inside the grant gets one fresh press and does not select the search field; a prefix keeps the original deadline; a preparation error does not press")

var missingRoleClock = true
let missingRole = ScopedPopupClick.editorDescendantProbe(
    count: 1, hasTime: { missingRoleClock }, node: { _ in 0 },
    role: { _ in ScopedPopupClick.roleForEditorProbe(reread: nil, known: nil) },
    subrole: { _ in nil }, enabled: { _ in true },
    actions: { _ in
        missingRoleClock = false
        return .lists
    },
    editorRole: "AXSearchField", editorSubrole: nil)
var reusedClock = true
let reusedRole = ScopedPopupClick.editorDescendantProbe(
    count: 1, hasTime: { reusedClock }, node: { _ in 0 },
    role: { _ in ScopedPopupClick.roleForEditorProbe(reread: nil, known: "AXButton") },
    subrole: { _ in nil }, enabled: { _ in true },
    actions: { _ in
        reusedClock = false
        return .lists
    },
    editorRole: "AXSearchField", editorSubrole: nil)
var reusedPresses = 0
let reusedDispatch = ScopedPopupClick.dispatchNativePress(
    listReturned: reusedRole.finished, budgetRemains: { reusedClock }, granted: { true },
    prepareWithinOriginalBudget: { return false },
    prepareFreshBound: { return true },
    perform: { reusedPresses += 1 })
check(ScopedPopupClick.roleForEditorProbe(reread: nil, known: "AXButton") == "AXButton"
      && ScopedPopupClick.roleForEditorProbe(reread: "AXStaticText", known: "AXButton") == "AXStaticText"
      && ScopedPopupClick.roleForEditorProbe(reread: nil, known: nil) == nil
      && !missingRoleClock && !missingRole.finished && missingRole.pressIndex == nil
      && probeTap(missingRole) == .withhold && probeTap(missingRole) != .select
      && !reusedClock && reusedRole.finished && reusedRole.pressIndex == 0
      && probeTap(reusedRole) == .press(0) && probeTap(reusedRole) != .select
      && reusedDispatch == 1 && reusedPresses == 1,
      "executes roleForEditorProbe, editorDescendantProbe and dispatchNativePress: a failed role reread with no known role does not select the search field; a known AXButton is reused and its completed list presses once")
check(ScopedPopupClick.editorKeyboardRefresh(identifiedEditor: true, refused: false)
      && !ScopedPopupClick.editorKeyboardRefresh(identifiedEditor: false, refused: true)
      && !ScopedPopupClick.editorKeyboardRefresh(identifiedEditor: true, refused: true)
      && !ScopedPopupClick.editorKeyboardRefresh(identifiedEditor: false, refused: false),
      "a refused tap does not reopen the keyboard, and a tap reopens it only when it identified the editor")

check(ScopedPopupClick.actionLookup(.success, names: ["AXPress", "AXShowMenu"], action: "AXPress") == .lists
      && ScopedPopupClick.actionLookup(.success, names: ["AXShowMenu"], action: "AXPress") == .lacks
      && ScopedPopupClick.actionLookup(.success, names: [], action: "AXPress") == .lacks,
      "a read action list lists or lacks the action")
check(ScopedPopupClick.actionLookup(.noValue, names: nil, action: "AXPress") == .lacks
      && ScopedPopupClick.actionLookup(.actionUnsupported, names: nil, action: "AXPress") == .lacks
      && ScopedPopupClick.actionLookup(.attributeUnsupported, names: nil, action: "AXPress") == .lacks,
      "an element with no actions lacks it")
check(ScopedPopupClick.actionLookup(.cannotComplete, names: nil, action: "AXPress") == .unread
      && ScopedPopupClick.actionLookup(.invalidUIElement, names: nil, action: "AXPress") == .unread
      && ScopedPopupClick.actionLookup(.failure, names: nil, action: "AXPress") == .failed
      && ScopedPopupClick.actionLookup(.notImplemented, names: nil, action: "AXPress") == .unread
      && ScopedPopupClick.actionLookup(.success, names: nil, action: "AXPress") == .unread,
      "a timeout, a gone element, a failure or an unreadable reply is not a missing action")

check(ScopedPopupClick.rowStep(before: true) == .alreadySelected, "a row already the only selection is not written again")
check(ScopedPopupClick.rowStep(before: false) == .write, "another readable selection is written")
check(ScopedPopupClick.rowStep(before: nil) == .unread, "an unreadable selection is not written blind")
check(ScopedPopupClick.sameSelection(start: ["B"], now: ["B"], same: ==) == true
      && ScopedPopupClick.sameSelection(start: ["B"], now: ["C"], same: ==) == false
      && ScopedPopupClick.sameSelection(start: ["B"], now: nil, same: ==) == nil
      && ScopedPopupClick.rowCommit(nowReadable: true, matchesStart: false, exactlyTapped: false) == .withhold
      && ScopedPopupClick.rowCommit(nowReadable: true, matchesStart: true, exactlyTapped: false) == .write
      && ScopedPopupClick.rowCommit(nowReadable: true, matchesStart: false, exactlyTapped: true) == .alreadySelected
      && ScopedPopupClick.rowCommit(nowReadable: false, matchesStart: false, exactlyTapped: false) == .withhold,
      "a selection that changed from the one read at the start, and is not already the tapped row, is not written")
let grantedFrame = CGRect(x: 10, y: 20, width: 400, height: 300)
let movedFrame = CGRect(x: 10, y: 44, width: 400, height: 300)
check(ScopedPopupClick.rowCoverBeforeWrite(coverInsideHit: true, coverImmediatelyBeforeSetter: true,
                                           observedBounds: grantedFrame, grantedFrame: grantedFrame)
      && !ScopedPopupClick.rowCoverBeforeWrite(coverInsideHit: true, coverImmediatelyBeforeSetter: false,
                                              observedBounds: grantedFrame, grantedFrame: grantedFrame)
      && !ScopedPopupClick.rowCoverBeforeWrite(coverInsideHit: false, coverImmediatelyBeforeSetter: true,
                                              observedBounds: grantedFrame, grantedFrame: grantedFrame)
      && !ScopedPopupClick.rowCoverBeforeWrite(coverInsideHit: true, coverImmediatelyBeforeSetter: true,
                                              observedBounds: movedFrame, grantedFrame: grantedFrame)
      && !ScopedPopupClick.rowCoverBeforeWrite(coverInsideHit: true, coverImmediatelyBeforeSetter: true,
                                              observedBounds: nil, grantedFrame: grantedFrame),
      "executes rowCoverBeforeWrite: both covers gate the write, and a window that moved, or bounds that were not read, does not")
check(ScopedPopupClick.titleRead(error: .cannotComplete, value: nil) == .failed
      && ScopedPopupClick.titleRead(error: .failure, value: nil) == .failed
      && ScopedPopupClick.titleRead(error: .success, value: nil) == .failed
      && ScopedPopupClick.titleRead(error: .noValue, value: nil) == .absent
      && ScopedPopupClick.titleRead(error: .attributeUnsupported, value: nil) == .absent
      && ScopedPopupClick.titleRead(error: .success, value: "Inbox") == .text("Inbox"),
      "a failed title read is not an absent title")
check(ScopedPopupClick.rowSelection(after: true) == .accepted,
      "the container holding exactly the row confirms the tap, even after a slow write")
check(ScopedPopupClick.rowSelection(after: false) == .refused, "a container that kept another selection refuses the tap")
check(ScopedPopupClick.rowSelection(after: nil) == .unknown,
      "without a read-back the write is neither confirmed nor refused, whatever it returned")

// The fresh hit before the write: leaf first, without the window, roles and action lists read again.
func stillHit(_ path: [String], roles: [String?]? = nil, actions: [ScopedPopupClick.ActionLookup]? = nil,
              web: Bool = false) -> Bool {
    let roles = roles ?? path.map { node -> String? in
        node.hasPrefix("row") ? "AXRow" : ["text": "AXStaticText", "cell": "AXCell", "table": "AXTable",
                                           "outline": "AXOutline", "button": "AXButton"][node] ?? "AXGroup"
    }
    return ScopedPopupClick.rowStillHit(path: path, roles: roles, actions: actions ?? path.map { _ in .lacks }, web: web,
                                        row: "row 1", container: "table", same: ==)
}
check(stillHit(["text", "cell", "row 1", "table", "scroll"]),
      "the same row in the same table under the point, through plain content, may be selected")
func titledHit(_ title: ScopedPopupClick.TitleRead, fresh: String?) -> Bool {
    ScopedPopupClick.rowStillHit(
        path: ["text", "cell", "row 1", "table"],
        roles: ["AXStaticText", "AXCell", "AXRow", "AXTable"],
        actions: [.lacks, .lacks, .lacks, .lacks], web: false,
        row: "row 1", container: "table", title: title, name: { _ in fresh }, same: ==)
}
check(!titledHit(.failed, fresh: "Archive") && !titledHit(.text("Inbox"), fresh: "Archive")
      && !titledHit(.text("Inbox"), fresh: nil)
      && titledHit(.text("Inbox"), fresh: "Inbox") && titledHit(.absent, fresh: "Archive"),
      "a failed title read does not select a recycled row; a title that was read must match; an absent title skips the compare")
check(!stillHit(["button", "neighbor"]), "a cover over the row since the tap stops it")
check(!stillHit(["text", "cell", "row 2", "table"]), "another row under the point stops it")
check(!stillHit(["text", "cell", "row 1", "outline"]) && !stillHit(["row 1"]),
      "the row under another parent, or with none, stops it")
check(!stillHit(["button", "cell", "row 1", "table"])
      && !stillHit(["text", "cell", "row 1", "table"], actions: [.lists, .lacks, .lacks, .lacks])
      && !stillHit(["text", "cell", "row 1", "table"], actions: [.lacks, .unread, .lacks, .lacks])
      && !stillHit(["text", "cell", "row 1", "table"], web: true),
      "a button that appeared in the row since the tap, content now offering a press or a pointer control, an unreadable action list or web content stops it")
func collectionStill(leaf: String = "leaf", item: String = "item", section: String = "section",
                     collection: String = "collection",
                     actions: [ScopedPopupClick.ActionLookup] = [.lacks, .failed, .lacks, .lacks]) -> Bool {
    ScopedPopupClick.rowStillHit(
        path: [leaf, item, section, collection],
        roles: ["AXStaticText", "AXGroup", "AXList", "AXList"],
        subroles: [nil, nil, "AXSectionList", "AXCollectionList"],
        actions: actions, web: false, row: "item", container: "collection", leaf: "leaf", section: "section", same: ==)
}
check(collectionStill(), "the same leaf, item, section and collection may still be selected")
check(!collectionStill(leaf: "replacement") && !collectionStill(section: "other section")
      && !collectionStill(item: "other item") && !collectionStill(collection: "other collection"),
      "a reused item group under a replacement leaf, or another section, item or collection, is not the tapped item")
check(!collectionStill(actions: [.lacks, .failed, .lists, .lacks])
      && !collectionStill(actions: [.lacks, .failed, .lacks, .unread]),
      "a section that lists a press, or a collection whose action list was not read, is not item content")
func mailCellStill(_ path: [String], cell: String = "cell",
                   actions: [ScopedPopupClick.ActionLookup]? = nil) -> Bool {
    let roles = path.map { node -> String? in
        ["text": "AXStaticText", "other text": "AXStaticText", "cell": "AXCell", "other cell": "AXCell",
         "row": "AXRow", "outline": "AXOutline"][node]
    }
    return ScopedPopupClick.rowStillHit(path: path, roles: roles, actions: actions ?? path.map { _ in .lacks },
                                        web: false, cellPressIsBody: true, row: "row", container: "outline",
                                        cell: cell, same: ==)
}
check(mailCellStill(["text", "cell", "row", "outline"])
      && mailCellStill(["other text", "cell", "row", "outline"])
      && mailCellStill(["cell", "row", "outline"], actions: [.lists, .lacks, .lacks]),
      "the same Mail cell directly under the row, or another plain text leaf in it, may be selected")
check(!mailCellStill(["other cell", "row", "outline"], actions: [.lists, .lacks, .lacks])
      && !mailCellStill(["text", "other cell", "row", "outline"], actions: [.lacks, .lists, .lacks, .lacks])
      && !mailCellStill(["row", "outline"]),
      "a replacement cell, or the bare row, is not the original Mail cell")
check(!ScopedPopupClick.rowStillHit(
        path: ["replacement", "cell", "row", "outline"],
        roles: ["AXStaticText", "AXCell", "AXRow", "AXOutline"],
        actions: [.lacks, .lists, .lacks], web: false, cellPressIsBody: true,
        row: "row", container: "outline", cell: "cell", unreadablePopup: "group", same: ==)
      && ScopedPopupClick.rowStillHit(
        path: ["other text", "cell", "row", "outline"],
        roles: ["AXStaticText", "AXCell", "AXRow", "AXOutline"],
        actions: [.lacks, .lists, .lacks], web: false, cellPressIsBody: true,
        row: "row", container: "outline", cell: "cell", same: ==)
      && ScopedPopupClick.rowStillHit(
        path: ["group", "cell", "row", "outline"],
        roles: ["AXGroup", "AXCell", "AXRow", "AXOutline"],
        actions: [.lacks, .lists, .lacks], web: false, cellPressIsBody: true,
        row: "row", container: "outline", cell: "cell", unreadablePopup: "group", same: ==),
      "plain text that replaces an element whose popup read failed does not select the row, and the same element still on the path does")
check(ScopedPopupClick.popupCapability(.success, value: true) == .present
      && ScopedPopupClick.popupCapability(.success, value: false) == .absent
      && ScopedPopupClick.popupCapability(.success, value: "none") == .absent
      && ScopedPopupClick.popupCapability(.attributeUnsupported, value: nil) == .absent
      && ScopedPopupClick.popupCapability(.noValue, value: nil) == .absent
      && ScopedPopupClick.popupCapability(.cannotComplete, value: nil) == .unreadable
      && ScopedPopupClick.popupCapability(.failure, value: nil) == .unreadable,
      "an unreadable popup capability is not a known absence")
check(!ScopedPopupClick.authorizesPress(role: "AXGroup", subrole: nil, popup: .unreadable)
      && !ScopedPopupClick.authorizesPress(role: "AXCell", subrole: nil, popup: .unreadable)
      && !ScopedPopupClick.authorizesPress(role: "AXStaticText", subrole: nil, popup: .absent)
      && ScopedPopupClick.authorizesPress(role: "AXCheckBox", subrole: nil, popup: .unreadable)
      && ScopedPopupClick.authorizesPress(role: "AXGroup", subrole: nil, popup: .present)
      && ScopedPopupClick.selectionLookup(authorizesPress: false, popup: .unreadable, action: .lacks) == .unread
      && ScopedPopupClick.selectionLookup(authorizesPress: false, popup: .unreadable, action: .failed) == .unread
      && ScopedPopupClick.selectionLookup(authorizesPress: false, popup: .unreadable, action: .lists) == .lists
      && ScopedPopupClick.selectionLookup(authorizesPress: false, popup: .absent, action: .lacks) == .lacks
      && ScopedPopupClick.selectionLookup(authorizesPress: false, popup: .absent, action: .failed) == .failed
      && ScopedPopupClick.selectionLookup(authorizesPress: true, popup: .absent, action: .lists) == .unread,
      "an unreadable popup authorizes no press and is not plain row content, while a listed press stays the Mail cell")
func rowGate(allowsAction: Bool = true, secureInput: Bool = false, launchMatches: Bool = true, focused: Bool = true,
             justFocused: Bool = false, inside: Bool = true, uncovered: Bool = true,
             hit: ScopedPopupClick.Hit = .init(ownerMatches: true, unprotected: true, inWindow: true, coversTarget: true))
    -> ScopedPopupClick.Refusal? {
    ScopedPopupClick.refusal(ScopedPopupClick.rowWriteGate(
        allowsAction: allowsAction, trusted: true, secureInput: secureInput, launchMatches: launchMatches,
        windowFocused: focused, justFocused: justFocused, pointInside: inside, uncovered: uncovered, hit: hit))
}
check(rowGate() == nil, "a row write passes with everything current, and asks for no event-posting access")
check(rowGate(allowsAction: false) == .denied, "a revoked grant stops the write")
check(rowGate(secureInput: true) == .secureInput, "secure input stops it")
check(rowGate(launchMatches: false) == .launchMismatch, "another launch of the app stops it")
check(rowGate(focused: false) == .unfocused, "a window that lost focus since the tap stops it")
check(rowGate(focused: false, justFocused: true) == nil, "a window this tap has just focused need not be focused yet")
check(rowGate(inside: false) == .outside, "a point outside the live frame stops it")
check(rowGate(uncovered: false) == .occluded, "a window covering the point since the tap, of the same app too, stops it")
check(rowGate(hit: .init(ownerMatches: false, unprotected: false, inWindow: false, coversTarget: false)) == .foreign,
      "another app's element at the point stops it")
check(rowGate(hit: .init(ownerMatches: true, unprotected: false, inWindow: false, coversTarget: false)) == .protectedContent,
      "protected content at the point stops it")
check(rowGate(hit: .init(ownerMatches: true, unprotected: true, inWindow: false, coversTarget: false)) == .notInWindow,
      "a path that no longer reaches the shared window stops it")
check(rowGate(hit: .init(ownerMatches: true, unprotected: true, inWindow: true, coversTarget: false)) == .missingTarget,
      "a changed row or container stops it")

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
let focusFrame = CGRect(x: 10, y: 10, width: 40, height: 20)
let oneOutside = CGPoint(x: 9, y: 20)
let focusField = ScopedPopupClick.SearchNode(id: 1, ownerMatches: true, unprotected: true, supportsPress: false,
                                             frame: focusFrame, children: [], editor: .focusOnly)
let focusRoot = ScopedPopupClick.SearchNode(id: 0, ownerMatches: true, unprotected: true, supportsPress: false,
                                            frame: CGRect(x: 0, y: 0, width: 200, height: 200), children: [focusField])
let writableField = ScopedPopupClick.SearchNode(id: 1, ownerMatches: true, unprotected: true, supportsPress: false,
                                                frame: focusFrame, children: [], editor: .writable)
let writableRoot = ScopedPopupClick.SearchNode(id: 0, ownerMatches: true, unprotected: true, supportsPress: false,
                                               frame: CGRect(x: 0, y: 0, width: 200, height: 200), children: [writableField])
check(ScopedPopupClick.findPressable(at: oneOutside, in: focusRoot) == nil
      && ScopedPopupClick.findPressable(at: CGPoint(x: 12, y: 20), in: focusRoot)?.id == 1
      && !ScopedPopupClick.fallbackHit(point: oneOutside, frame: focusFrame, press: false, editor: .focusOnly)
      && ScopedPopupClick.fallbackHit(point: CGPoint(x: 12, y: 20), frame: focusFrame, press: false, editor: .focusOnly),
      "a point one point outside a focus-only field is not edited; a point inside its real frame is")
check(ScopedPopupClick.findPressable(at: oneOutside, in: writableRoot)?.id == 1
      && ScopedPopupClick.fallbackHit(point: oneOutside, frame: focusFrame, press: false, editor: .writable)
      && ScopedPopupClick.findPressable(at: CGPoint(x: 7, y: 20), in: writableRoot) == nil,
      "a writable control keeps the two-point slop")
let pressableFocus = ScopedPopupClick.SearchNode(id: 1, ownerMatches: true, unprotected: true, supportsPress: true,
                                                 frame: focusFrame, children: [], editor: .focusOnly)
let pressableRoot = ScopedPopupClick.SearchNode(id: 0, ownerMatches: true, unprotected: true, supportsPress: false,
                                                frame: CGRect(x: 0, y: 0, width: 200, height: 200), children: [pressableFocus])
check(ScopedPopupClick.findPressable(at: oneOutside, in: pressableRoot)?.id == 1
      && !ScopedPopupClick.pressDiscoveredEditor(editor: .focusOnly, pointInsideFrame: false)
      && ScopedPopupClick.pressDiscoveredEditor(editor: .focusOnly, pointInsideFrame: true)
      && ScopedPopupClick.pressDiscoveredEditor(editor: .writable, pointInsideFrame: false)
      && ScopedPopupClick.pressDiscoveredEditor(editor: .none, pointInsideFrame: false)
      && !ScopedPopupClick.pressClassifiedFallback(searched: .focusOnly, searchedInside: false,
                                                   classified: nil, classifiedInside: nil)
      && ScopedPopupClick.pressClassifiedFallback(searched: .writable, searchedInside: false,
                                                  classified: nil, classifiedInside: nil)
      && ScopedPopupClick.pressClassifiedFallback(searched: .none, searchedInside: false,
                                                  classified: nil, classifiedInside: nil)
      && !ScopedPopupClick.pressClassifiedFallback(searched: .focusOnly, searchedInside: false,
                                                   classified: .focusOnly, classifiedInside: false)
      && ScopedPopupClick.pressClassifiedFallback(searched: .focusOnly, searchedInside: false,
                                                  classified: .writable, classifiedInside: false)
      && ScopedPopupClick.fallbackEditorIdentified(editor: .writable)
      && ScopedPopupClick.fallbackEditorIdentified(editor: .focusOnly)
      && !ScopedPopupClick.fallbackEditorIdentified(editor: .none),
      "executes pressDiscoveredEditor, pressClassifiedFallback and fallbackEditorIdentified: a failed second classification of a focus-only field outside its frame is not pressed; a writable control keeps the slop; the pressed fallback field is named")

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
check(actions.contains("cell: directCell") && actions.contains("popupCapability"),
      "the fresh Mail hit keeps its direct cell, and a failed popup read is not treated as absent")
check(actions.contains("ScopedPopupClick.admit"), "findActionable uses the shared depth budget")
check(actions.contains("ScopedPopupClick.fallbackHit"),
      "findActionable calls fallbackHit, so a focus-only field needs its real frame; this file check does not execute the AX reader")
check(actions.contains("pressClassifiedFallback(")
      && actions.contains("searched: fallback.editor")
      && actions.contains("fallbackEditorIdentified(")
      && actions.contains("verifiedEditor = element"),
      "the fallback press calls pressClassifiedFallback and records that field before pressTarget; this file check does not execute the AX reader")
check(actions.contains("ScopedPopupClick.editorTap")
      && actions.contains("editorNeedsButtonProbe(role: kind.role, subrole: kind.subrole)")
      && actions.contains("editorRole: kind.role, editorSubrole: kind.subrole")
      && actions.contains("editorTapAfterProbe")
      && actions.contains("ScopedPopupClick.editorDescendantProbe(")
      && actions.contains("fieldWalkStep(")
      && !actions.contains("access.readString(editor, kAXRoleAttribute)"),
      "the tap reuses the role editorKind already read, keeps a partial button probe, and does not probe a plain text area; this file check does not execute the AX reader")
check(actions.contains("finalHitNamesEditor(") && actions.contains("verifiedEditorEvidence")
      && actions.contains("verifiedEditorRelationshipChanged(")
      && actions.contains("deliverVerifiedEditor") && actions.contains("finishPointerClick")
      && actions.contains("captureVerifiedEditorEvidence")
      && actions.contains("namesFromVerifiedHit(")
      && actions.contains("leafPressForNaming(")
      && actions.contains("reusableLeafPress(")
      && actions.contains("actionNotes.note(node, .unread)")
      && actions.contains("routedRole:")
      && actions.contains("recordedButtonBeforeEditorSelect(")
      && actions.contains("dispatchNativePress") && actions.contains("prepareFreshBound")
      && actions.contains("budgetRemains: { access.hasTime }")
      && actions.contains("roleForEditorProbe")
      && actions.contains("listReturned: editorPressListReturned")
      && !actions.contains("listReturned: true"),
      "the success callback uses evidence captured before the click, and a completed list reaches dispatchNativePress; this file check does not execute those functions")
check(actions.contains("AXSelectedTextRanges") && actions.contains("AXSharedTextUIElements")
      && actions.contains("appKitTextView: appKitTextView")
      && actions.contains("appKitMarkersBlockTyping(")
      && actions.contains("attributePresence(error: error)"),
      "editorKind passes marker presence through appKitMarkersBlockTyping into acceptsTyping; this file check does not execute the AX reader. The executed decision is attributePresence, appKitMarkersBlockTyping and acceptsTyping")
check(actions.contains("ScopedPopupClick.rowCommit") && actions.contains("rowCoverBeforeWrite")
      && actions.contains("observedBounds: reading.bounds") && actions.contains("grantedFrame: frame")
      && actions.contains("titleRead"),
      "the row write calls rowCommit and rowCoverBeforeWrite with the final query's bounds; this file check does not execute the AX reader")
let keyboard = try! String(contentsOfFile: "Sources/SillHost/ScopedFocusedKeyboard.swift", encoding: .utf8)
check(keyboard.contains("ScopedPopupClick.focusHint") && keyboard.contains("takesText: found.takesText"),
      "the keyboard hint calls focusHint with takesText; this file check does not execute the AX reader")
check(actions.contains("ScopedPopupClick.branchAllowed"), "findActionable rejects foreign and protected branches")
check(!actions.contains("guard exactLeaf != nil else { return true }")
      && actions.contains("access: ScopedAXAccess(), exactLeaf: exactLeaf"),
      "menu clicks also recheck the live hit after pointer movement")
check(actions.contains("ScopedPopupClick.prefersPointer"), "web popup controls take the pointer path")
check(actions.contains("let exactWebFallback = press && postPointerEvents && web.saw && !candidates.isEmpty")
      && actions.contains("pressTarget(hit, along: path, exactHit: true,"),
      "live web hits with no AX action use the exact hit route in the shared dispatcher")
check(actions.contains("func webClick(routedIndex:") && actions.contains("wrappingButtonOwnsTap(")
      && actions.contains("buttonOwnsTap: ownsTap") && actions.contains("buttonOwnsTap: decision.owns")
      && actions.contains("takesPressBeforeReplacement(")
      && actions.contains("elementFrame: { readFrame($0) }")
      && actions.contains("access.frame(of: nodes[index])"),
      "the shared dispatcher reuses the route's reads, reads a missing pointer capability before replacing a route, carries the button frame and button ownership into naming, and does not add an action-list lookup")
check(actions.contains("ScopedPopupClick.pressWasNoOp"), "a collapsed popup falls back after AXPress")
check(!actions.contains("depth <= 16"), "the depth-16 cap is gone")
check(!actions.contains("visited < 300"), "the node cap is the shared budget, not a second literal")
let coordinator = try! String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift", encoding: .utf8)
check(coordinator.contains("ScopedPopupClick.editorKeyboardRefresh") && coordinator.contains("identifiesEditor: reopen")
      && coordinator.contains("editor: tappedElement"),
      "a release tells the sampler to reopen the keyboard only when editorKeyboardRefresh says this tap identified the editor, and it passes that editor; this file check does not execute the sampler")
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
let commentAt = posterSrc.range(of: "Posts the verified click. Web tracking posts a HID-level click")
let posterAt = posterSrc.range(of: "enum ScopedPopupClickPoster")
let hidAt = posterSrc.range(of: "enum AppShareOwnHID")
check(commentAt != nil && posterAt != nil && hidAt != nil
      && commentAt!.lowerBound > hidAt!.upperBound && commentAt!.upperBound <= posterAt!.lowerBound,
      "the poster doc comment sits on ScopedPopupClickPoster")

// A native click is posted at the session tap, at the verified screen point with the shared
// window's fields: Finder and TextEdit drop every event addressed to their process. The pointer
// goes back home after it unless the user has moved it or holds a button.
let clickFrame = CGRect(x: 200, y: 300, width: 400, height: 332)
let clickPoint = CGPoint(x: 300, y: 400)
let nativeClick = ScopedPopupClickPoster.nativeEvents(button: .left, count: 2, at: clickPoint,
                                                     windowID: 812, source: nil)
check(nativeClick.count == 2 && nativeClick.map(\.type) == [.leftMouseDown, .leftMouseUp],
      "a native click is a down and its up")
check(nativeClick.allSatisfy { $0.getIntegerValueField(.mouseEventWindowUnderMousePointer) == 812
      && $0.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent) == 812 },
      "each native event names the shared window")
check(nativeClick.allSatisfy { $0.location == clickPoint },
      "the native click goes at the verified screen point")
check(nativeClick.allSatisfy { $0.getIntegerValueField(.mouseEventClickState) == 2 },
      "the up carries the down's click count")
var activationSteps: [String] = []
check(ScopedPopupClickPoster.activateThenPost(activate: { activationSteps.append("raise") },
                                             canPress: { activationSteps.append("check"); return true },
                                             post: { activationSteps.append("post"); return true })
      && activationSteps == ["raise", "check", "post"],
      "the window is raised and activated before the click is posted")
activationSteps = []
check(!ScopedPopupClickPoster.activateThenPost(activate: { activationSteps.append("raise") },
                                              canPress: { activationSteps.append("check"); return false },
                                              post: { activationSteps.append("post"); return true })
      && activationSteps == ["raise", "check"],
      "a click refused after activation posts nothing")
let rightClick = ScopedPopupClickPoster.nativeEvents(button: .right, count: 1, at: clickPoint,
                                                    windowID: 812, source: nil)
check(rightClick.map(\.type) == [.rightMouseDown, .rightMouseUp]
      && rightClick.allSatisfy { $0.getIntegerValueField(.mouseEventButtonNumber) == 1 },
      "a right click is the right button's down and up")
check(ScopedPopupClickPoster.pointerHomeAfterClick(home: CGPoint(x: 10, y: 10), clicked: clickPoint,
                                                  current: clickPoint, buttonsDown: false)
      == CGPoint(x: 10, y: 10),
      "the pointer goes home after the click")
check(ScopedPopupClickPoster.pointerHomeAfterClick(home: CGPoint(x: 10, y: 10), clicked: clickPoint,
                                                  current: CGPoint(x: 500, y: 500), buttonsDown: false) == nil,
      "a pointer the user moved stays where the user put it")
check(ScopedPopupClickPoster.pointerHomeAfterClick(home: CGPoint(x: 10, y: 10), clicked: clickPoint,
                                                  current: clickPoint, buttonsDown: true) == nil,
      "a held button keeps the pointer")
check(ScopedPopupClickPoster.pointerHomeAfterClick(home: clickPoint, clicked: clickPoint,
                                                  current: clickPoint, buttonsDown: false) == nil,
      "a click at the pointer's own place does not move it")
check(posterSrc.contains("event.post(tap: .cgSessionEventTap)")
      && !posterSrc.contains(".postToPid("),
      "a native click goes to the session tap, not the app's process")
check(posterSrc.contains("pointerHomeAfterClick(home: home, clicked: point, current: current")
      && posterSrc.contains("ScopedWheelScroll.warp(to: restore"),
      "the click puts the pointer back")
if let clickStart = actions.range(of: "private func pointerClick"),
   let clickEnd = actions.range(of: "private func pointerRefusal") {
    let body = actions[clickStart.lowerBound..<clickEnd.lowerBound]
    check(body.contains("activate: {") && body.contains("WindowSizer.focusPickedWindow"),
          "a native click raises its window at the post site")
    check(body.contains("buttonsDown: ScopedWheelHit.buttonsDown"),
          "a native click knows whether a button is held")
}
check(actions.contains("let refusal = nativeClickRefusal") && actions.contains("report(refusal)")
      && actions.contains("nativeClickRefusal = nil"),
      "a dropped native click is reported once instead of vanishing")
check(actions.contains("reportOnExhaustion: nativeClickRefusal")
      && actions.contains("report(refusal ?? nativeClickRefusal)")
      && actions.contains("if let reportOnExhaustion"),
      "a dropped click on a collapsed popup is reported after its retries")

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

// Mail message-row plain retry: trigger gate, nativeRowMiss labels, and injected suspend/reader behavior.
do {
    let tablePath: [String?] = ["AXStaticText", "AXCell", "AXRow", "AXTable", "AXScrollArea"]
    var enhancedReads = 0
    let triggers = ScopedPopupClick.shouldRetryMailRowWithoutEnhancedUI(
        press: true, cellPressIsBody: true, routed: nil, web: false,
        firstRowSelected: false, fallbackPressed: false, hasScroll: false,
        hasTime: true, notedPathRoles: tablePath,
        enhancedUI: { enhancedReads += 1; return true }
    )
    check(triggers && enhancedReads == 1, "Mail table noAction with enhanced UI on triggers retry with one read")

    func checkNoTrigger(
        _ name: String,
        press: Bool = true,
        cellPressIsBody: Bool = true,
        routed: Int? = nil,
        web: Bool = false,
        firstRowSelected: Bool = false,
        fallbackPressed: Bool = false,
        hasScroll: Bool = false,
        hasTime: Bool = true,
        notedPathRoles: [String?] = tablePath,
        enhanced: Bool? = true,
        expectRead: Bool = false
    ) {
        var reads = 0
        let result = ScopedPopupClick.shouldRetryMailRowWithoutEnhancedUI(
            press: press, cellPressIsBody: cellPressIsBody, routed: routed, web: web,
            firstRowSelected: firstRowSelected, fallbackPressed: fallbackPressed, hasScroll: hasScroll,
            hasTime: hasTime, notedPathRoles: notedPathRoles,
            enhancedUI: { reads += 1; return enhanced }
        )
        check(!result, "Mail row retry trigger is false for \(name)")
        check(reads == (expectRead ? 1 : 0), "Mail row retry trigger enhancedUI read count for \(name)")
    }

    checkNoTrigger("non-press", press: false)
    checkNoTrigger("non-Mail", cellPressIsBody: false)
    checkNoTrigger("routed", routed: 0)
    checkNoTrigger("web", web: true)
    checkNoTrigger("first selectNativeRow succeeded", firstRowSelected: true)
    checkNoTrigger("findActionable pressed", fallbackPressed: true)
    checkNoTrigger("scroll", hasScroll: true)
    checkNoTrigger("no time left", hasTime: false)
    checkNoTrigger("outline path without AXTable", notedPathRoles: ["AXStaticText", "AXCell", "AXRow", "AXOutline"])
    checkNoTrigger("reading pane without AXTable", notedPathRoles: ["AXStaticText", "AXGroup", nil])
    checkNoTrigger("enhanced UI already off", enhanced: false, expectRead: true)
    checkNoTrigger("enhanced UI unreadable", enhanced: nil, expectRead: true)

    let validRoles: [String?] = ["AXStaticText", "AXCell", "AXRow", "AXTable"]
    let validActions: [ScopedPopupClick.ActionLookup] = [.lacks, .lacks, .lacks]

    check(ScopedPopupClick.nativeRowMiss(roles: validRoles, actions: validActions, settable: true) == nil,
          "nativeRowMiss is nil when table row guards hold")
    check(ScopedPopupClick.nativeRowMiss(roles: ["AXRow", "AXOutline"], actions: [.lacks], settable: true) == nil,
          "nativeRowMiss is nil when bare outline row guards hold")
    check(ScopedPopupClick.nativeRowMiss(roles: ["AXStaticText", "AXGroup", "AXTable"], actions: validActions, settable: true) == "noRow",
          "nativeRowMiss reports noRow when AXRow is absent")
    check(ScopedPopupClick.nativeRowMiss(roles: ["AXStaticText", "AXRow"], actions: [.lacks, .lacks], settable: true) == "noRow",
          "nativeRowMiss reports noRow when AXRow has no parent")
    check(ScopedPopupClick.nativeRowMiss(roles: ["AXStaticText", "AXRow", nil], actions: [.lacks, .lacks], settable: true) == "noRow",
          "nativeRowMiss reports noRow when AXRow parent role is unread")
    check(ScopedPopupClick.nativeRowMiss(roles: ["AXStaticText", "AXRow", "AXGroup", "AXTable"], actions: validActions, settable: true) == "noRow",
          "nativeRowMiss reports noRow when AXRow parent is not AXTable or AXOutline")
    check(ScopedPopupClick.nativeRowMiss(roles: ["AXStaticText", "AXButton", "AXRow", "AXTable"], actions: validActions, settable: true) == "role",
          "nativeRowMiss reports role for non-plain content inside row")
    check(ScopedPopupClick.nativeRowMiss(roles: ["AXStaticText", nil, "AXRow", "AXTable"], actions: validActions, settable: true) == "role",
          "nativeRowMiss reports role for unread role inside row")
    check(ScopedPopupClick.nativeRowMiss(roles: validRoles, actions: [.lacks, .unread, .lacks], settable: true) == "action-unread",
          "nativeRowMiss reports action-unread for unread action list")
    check(ScopedPopupClick.nativeRowMiss(roles: validRoles, actions: [.lacks, .lacks], settable: true) == "action-unread",
          "nativeRowMiss reports action-unread when actions array ends before row")
    check(ScopedPopupClick.nativeRowMiss(roles: validRoles, actions: [.lacks, .failed, .lacks], settable: true) == "action-failed",
          "nativeRowMiss reports action-failed for failed action list")
    check(ScopedPopupClick.nativeRowMiss(roles: validRoles, actions: [.lacks, .lists, .lacks], settable: true) == "action-lists",
          "nativeRowMiss reports action-lists for listed press action")
    check(ScopedPopupClick.nativeRowMiss(roles: validRoles, actions: validActions, settable: nil) == "settable-nil",
          "nativeRowMiss reports settable-nil when AXSelectedRows settable is unread")
    check(ScopedPopupClick.nativeRowMiss(roles: validRoles, actions: validActions, settable: false) == "settable-false",
          "nativeRowMiss reports settable-false when AXSelectedRows is not settable")

    struct FakeNode: Equatable {
        var id: Int
        var role: String?
        var action: ScopedPopupClick.ActionLookup = .lacks
        var takesPress: Bool = false
        var popup: ScopedPopupClick.PopupCapability = .absent
    }

    let plainNodes = [
        FakeNode(id: 1, role: "AXStaticText"),
        FakeNode(id: 2, role: "AXCell"),
        FakeNode(id: 3, role: "AXRow"),
        FakeNode(id: 4, role: "AXTable"),
    ]

    func runFakeRetry(
        allowsAction: Bool = true,
        hitPath: (nodes: [FakeNode], web: Bool)? = (plainNodes, false),
        uncovered: Bool = true,
        coverBeforeSetter: Bool = true,
        overrideSelect: ((_ nodes: [FakeNode], _ lookups: [ScopedPopupClick.ActionLookup], _ held: FakeNode?) -> ScopedPopupClick.RowOutcome?)? = nil
    ) -> (outcome: ScopedPopupClick.RowOutcome?, enhancedRestored: Bool, suspendedDuringBody: Bool,
          selectCalled: Bool, pressDispatched: Bool, wroteSelection: Bool, heldSeen: FakeNode?,
          pointerReadCounts: [Int: Int]) {
        var enhancedUI = true
        var suspendedDuringBody = false
        var selectCalled = false
        let pressDispatched = false
        var wroteSelection = false
        var heldSeen: FakeNode?
        var pointerReadCounts: [Int: Int] = [:]

        let outcome = ScopedPopupClick.retryMailRowWithoutEnhancedUI(
            suspend: { body in
                check(enhancedUI, "enhanced UI starts enabled before suspend")
                enhancedUI = false
                let result = body()
                enhancedUI = true
                return result
            },
            allowsAction: {
                if !enhancedUI { suspendedDuringBody = true }
                return allowsAction
            },
            hitPath: { () -> (nodes: [FakeNode], web: Bool)? in
                check(!enhancedUI, "hitPath runs while enhanced UI is suspended")
                return hitPath
            },
            lookup: { (node: FakeNode) in
                check(!enhancedUI, "lookup runs while enhanced UI is suspended")
                return node.action
            },
            pointerRead: { (node: FakeNode) in
                check(!enhancedUI, "pointerRead runs while enhanced UI is suspended")
                pointerReadCounts[node.id, default: 0] += 1
                return (node.takesPress, node.popup)
            },
            selectRow: { nodes, lookups, unreadablePopup in
                check(!enhancedUI, "selectRow runs while enhanced UI is suspended")
                selectCalled = true
                heldSeen = unreadablePopup
                if let overrideSelect {
                    return overrideSelect(nodes, lookups, unreadablePopup)
                }
                let roles = nodes.map(\.role)
                guard let found = ScopedPopupClick.nativeSelection(
                    roles: roles, subroles: Array(repeating: nil, count: roles.count),
                    actions: lookups, web: false, cellPressIsBody: true
                ) else { return nil }
                let rowHit = ScopedPopupClick.Hit(
                    ownerMatches: true, unprotected: true, inWindow: true,
                    coversTarget: ScopedPopupClick.rowStillHit(
                        path: nodes, roles: roles, actions: lookups, web: false,
                        cellPressIsBody: true, row: nodes[found.item], container: nodes[found.container],
                        unreadablePopup: unreadablePopup, same: ==
                    )
                )
                let gate = ScopedPopupClick.rowWriteGate(
                    allowsAction: allowsAction, trusted: true, secureInput: false,
                    launchMatches: true, windowFocused: true, justFocused: false,
                    pointInside: true, uncovered: uncovered, hit: rowHit
                )
                if let refusal = ScopedPopupClick.refusal(gate) {
                    return refusal == .denied ? .unknown : .refused(refusal, why: "rowStale")
                }
                let granted = CGRect(x: 0, y: 0, width: 400, height: 600)
                guard ScopedPopupClick.rowCoverBeforeWrite(
                    coverInsideHit: uncovered, coverImmediatelyBeforeSetter: coverBeforeSetter,
                    observedBounds: granted, grantedFrame: granted
                ) else {
                    return .refused(nil, why: "rowCover")
                }
                wroteSelection = true
                return .accepted
            }
        )
        return (outcome, enhancedUI, suspendedDuringBody, selectCalled, pressDispatched,
                wroteSelection, heldSeen, pointerReadCounts)
    }

    let accepted = runFakeRetry()
    check(accepted.outcome == .accepted && accepted.outcome?.label == "accepted",
          "plain retry accepts a valid uncovered Mail table row")
    check(accepted.suspendedDuringBody && accepted.enhancedRestored && accepted.selectCalled && accepted.wroteSelection && !accepted.pressDispatched,
          "plain retry suspends, selects, never presses, and restores enhanced UI")
    check(accepted.pointerReadCounts.values.allSatisfy { $0 <= 1 },
          "plain retry caches pointerRead per node")

    var listedNodes = plainNodes
    listedNodes[1].action = .lists
    let routedByAction = runFakeRetry(hitPath: (listedNodes, false))
    check(routedByAction.outcome == .refused(nil, why: "rowRetryRouted")
          && routedByAction.outcome?.label == "refused-rowRetryRouted",
          "retry refuses with rowRetryRouted when an element now lists AXPress")
    check(routedByAction.enhancedRestored && !routedByAction.selectCalled && !routedByAction.pressDispatched && !routedByAction.wroteSelection,
          "routed action on retry never presses, never writes selection, and restores enhanced UI")

    var pointerNodes = plainNodes
    pointerNodes[0].takesPress = true
    pointerNodes[0].popup = .present
    let routedByPointer = runFakeRetry(hitPath: (pointerNodes, false))
    check(routedByPointer.outcome == .refused(nil, why: "rowRetryRouted"),
          "retry refuses with rowRetryRouted when an element now has a pointer role")
    check(routedByPointer.enhancedRestored && !routedByPointer.selectCalled && !routedByPointer.pressDispatched,
          "routed pointer role on retry never presses and restores enhanced UI")

    let covered = runFakeRetry(uncovered: false)
    check(covered.outcome == .refused(.occluded, why: "rowStale")
          && covered.outcome?.label == "refused-rowStale",
          "retry refuses a covered point via the row write gate")
    check(covered.enhancedRestored && !covered.wroteSelection && !covered.pressDispatched,
          "covered point on retry writes nothing and restores enhanced UI")

    let lateCover = runFakeRetry(uncovered: true, coverBeforeSetter: false)
    check(lateCover.outcome == .refused(nil, why: "rowCover")
          && lateCover.outcome?.label == "refused-rowCover",
          "retry refuses a point covered right before the setter")
    check(lateCover.enhancedRestored && !lateCover.wroteSelection,
          "late cover on retry writes nothing and restores enhanced UI")

    let revoked = runFakeRetry(allowsAction: false)
    check(revoked.outcome == .unknown && revoked.outcome?.label == "unknown"
          && revoked.enhancedRestored && !revoked.selectCalled,
          "revoked grant on retry returns unknown and restores enhanced UI")

    let missedHit = runFakeRetry(hitPath: nil)
    check(missedHit.outcome == nil && missedHit.enhancedRestored && !missedHit.selectCalled,
          "failed hit/path on retry returns nil and restores enhanced UI")

    let webHit = runFakeRetry(hitPath: (plainNodes, true))
    check(webHit.outcome == nil && webHit.enhancedRestored && !webHit.selectCalled,
          "web hit on retry returns nil and restores enhanced UI")

    let stillNil = runFakeRetry(overrideSelect: { _, _, _ in nil })
    check(stillNil.outcome == nil && stillNil.enhancedRestored && stillNil.selectCalled,
          "nil from selectRow returns nil and restores enhanced UI")

    let rowUnread = runFakeRetry(overrideSelect: { _, _, _ in .refused(nil, why: "rowUnread") })
    check(rowUnread.outcome == .refused(nil, why: "rowUnread") && rowUnread.enhancedRestored,
          "rowUnread refusal on retry restores enhanced UI")

    var heldPopupNodes = plainNodes
    heldPopupNodes[0].popup = .unreadable
    let heldResult = runFakeRetry(hitPath: (heldPopupNodes, false), overrideSelect: { _, _, held in
        check(held == heldPopupNodes[0], "unreadable popup element is forwarded to selectRow")
        return .accepted
    })
    check(heldResult.outcome == .accepted && heldResult.heldSeen == heldPopupNodes[0] && heldResult.enhancedRestored,
          "held unreadable popup is preserved through retry and enhanced UI is restored")

    // Focused-click order, read from apply's straight-line tail. A message row is not an editor
    // and is not routed, so only this tail runs. Nested pressTarget posts stay outside it.
    let earlyGate = "if verifiedEditor == nil, !cellPressIsBody, postNativeClick()"
    let scrollGate = "guard let scroll, access.hasTime else"
    let earlyAt = actions.range(of: earlyGate)
    let scrollAt = actions.range(of: scrollGate)
    check(earlyAt != nil && scrollAt != nil && earlyAt!.lowerBound < scrollAt!.lowerBound,
          "apply keeps the focused-click tail from the early private gate through the scroll fallback")
    let tail = String(actions[earlyAt!.lowerBound..<scrollAt!.lowerBound])
    enum FocusedSite: String {
        case earlyNonMail
        case lateNonMail
        case retry
        case mailPostIfUnhandled
    }
    var sites: [FocusedSite] = []
    for raw in tail.split(separator: "\n") {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.contains("shouldRetryMailRowWithoutEnhancedUI(") {
            sites.append(.retry)
        } else if line.contains("postNativeClick()") {
            if line.contains("verifiedEditor == nil") && line.contains("!cellPressIsBody") {
                sites.append(.earlyNonMail)
            } else if line.contains("!cellPressIsBody") {
                sites.append(.lateNonMail)
            } else if line.contains("cellPressIsBody") && line.contains("!mailRowHandled") {
                sites.append(.mailPostIfUnhandled)
            } else {
                sites.append(.earlyNonMail)
                check(false, "unexpected private post on the focused-row tail: \(line)")
            }
        }
    }
    check(sites == [.earlyNonMail, .lateNonMail, .retry, .mailPostIfUnhandled],
          "focused tail order is non-Mail early post, non-Mail late post, Mail retry, then one Mail post")
    if let refusedAt = tail.range(of: "case .refused(let refusal, let why):"),
       let mailPostAt = tail.range(of: "if cellPressIsBody, !mailRowHandled, postNativeClick()"),
       let refusedHandled = tail.range(of: "mailRowHandled = true", range: refusedAt.upperBound..<tail.endIndex) {
        check(refusedHandled.lowerBound < mailPostAt.lowerBound
              && actions.contains("refusal == .occluded ? .tapBlocked"),
              "a covered Mail row reports tapBlocked and is handled before the private post")
    } else {
        check(false, "a covered Mail row reports tapBlocked and is handled before the private post")
    }
    check(tail.contains("row.cellBody") && tail.contains("considerCell"),
          "the sidebar cell path stays ahead of the Mail retry")
    check(actions.contains("\"com.apple.mail\""), "Mail stays in enhancedUIBundles")
    if let retryStart = posterSrc.range(of: "static func retryMailRowWithoutEnhancedUI"),
       let retryEnd = posterSrc.range(of: "static func nativeItemSelection") {
        let retryBody = posterSrc[retryStart.lowerBound..<retryEnd.lowerBound]
        check(!retryBody.contains("CGEvent") && !retryBody.contains("postToPid") && !retryBody.contains("postNativeClick"),
              "the Mail row retry stays select-only")
    } else {
        check(false, "the Mail row retry function is present and select-only")
    }

    func focusedClickTrace(mailBody: Bool, retryHandles: Bool) -> [String] {
        var trace: [String] = []
        var done = false
        for site in sites {
            if done { break }
            switch site {
            case .earlyNonMail, .lateNonMail:
                if !mailBody {
                    trace.append("privatePost")
                    done = true
                }
            case .retry:
                if mailBody {
                    trace.append("retry")
                    if retryHandles { done = true }
                }
            case .mailPostIfUnhandled:
                if mailBody {
                    trace.append("privatePost")
                    done = true
                }
            }
        }
        return trace
    }

    let mailIsBody = ScopedPopupClick.cellPressIsBody(bundleID: "com.apple.mail")
    let safariIsBody = ScopedPopupClick.cellPressIsBody(bundleID: "com.apple.Safari")
    check(mailIsBody && !safariIsBody, "Mail is the cell-body app and Safari is not")
    check(focusedClickTrace(mailBody: mailIsBody, retryHandles: true) == ["retry"],
          "focused Mail message-row tap runs the existing retry before any private post")
    check(focusedClickTrace(mailBody: mailIsBody, retryHandles: false) == ["retry", "privatePost"],
          "a Mail retry that does not handle the tap posts one private click after the retry")
    check(focusedClickTrace(mailBody: safariIsBody, retryHandles: true) == ["privatePost"],
          "a focused Safari click still takes the private post and returns before the Mail retry")
}
print("Mail row plain retry checks passed.")

func swiftBody(_ source: String, signature: String) -> String? {
    guard let sig = source.range(of: signature),
          let open = source[sig.upperBound...].firstIndex(of: "{") else { return nil }
    var depth = 0
    var index = open
    while index < source.endIndex {
        let ch = source[index]
        if ch == "{" { depth += 1 }
        if ch == "}" {
            depth -= 1
            if depth == 0 { return String(source[sig.lowerBound...index]) }
        }
        index = source.index(after: index)
    }
    return nil
}

guard let pressBody = swiftBody(actions, signature: "func pressTarget("),
      let chromeCall = pressBody.range(of: "prefersChromeAXPress("),
      let nativePost = pressBody.range(of: "postNativeClick()"),
      let chromeReturn = pressBody.range(of: "if chromePress { return }"),
      let noOpFallback = pressBody.range(of: "pressWasNoOp") else {
    check(false, "pressTarget calls prefersChromeAXPress before postNativeClick and returns before pressWasNoOp")
    fatalError("chrome press call site missing")
}
check(chromeCall.lowerBound < nativePost.lowerBound,
      "pressTarget calls prefersChromeAXPress before postNativeClick")
guard let cachedRoles = pressBody.range(of: "let pathRoles = chain.map { access.roleNotes.role(of: $0) }") else {
    check(false, "pressTarget reads chrome roles from the role cache before the private click")
    fatalError("chrome role cache read missing")
}
check(cachedRoles.lowerBound < chromeCall.lowerBound && chromeCall.lowerBound < nativePost.lowerBound,
      "pressTarget reads chrome roles from the role cache before the private click")
check(chromeReturn.lowerBound < noOpFallback.lowerBound,
      "a chrome press returns before the pressWasNoOp click")
guard let predicateBody = swiftBody(posterSrc, signature: "static func prefersChromeAXPress(") else {
    check(false, "prefersChromeAXPress is present")
    fatalError("chrome press predicate missing")
}
check(!predicateBody.contains("bundleID") && !predicateBody.contains("bundleIdentifier")
      && !predicateBody.contains("com.apple"),
      "the chrome press predicate names no bundle identifier")
let diff = Process()
diff.executableURL = URL(fileURLWithPath: "/usr/bin/git")
diff.arguments = ["diff", "--name-only", "HEAD"]
let diffOut = Pipe()
diff.standardOutput = diffOut
diff.standardError = Pipe()
try! diff.run()
diff.waitUntilExit()
let diffNames = String(data: diffOut.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
let captureOrFit = ["StreamFit.swift", "HEVCDisplayView.swift", "InputOverlay.swift",
                    "StreamScreen.swift", "WindowCapture.swift", "StreamCoordinator.swift"]
check(diff.terminationStatus == 0
      && captureOrFit.allSatisfy { name in !diffNames.contains(name) },
      "no capture or fit file is in the diff")
print("Chrome toolbar press checks passed.")
