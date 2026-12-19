import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import ObjectiveC

/// Policy for accessibility actions and verified clicks inside a scoped window.
///
/// Radix, Headless UI and other Electron menus open on `pointerdown`. `AXPress` can return
/// success and leave `AXExpanded` false. Chromium requires the existing HID tracking path for
/// that click.
///
/// Chromium and Electron render a Radix menu as a portal inside the same document, so the items
/// are descendants of the shared `AXWindow` (`AXMenu`, `AXGroup`, `AXMenuItem`). A later click
/// uses this same path. A menu that is a separate window is not the shared window, and the hit
/// check refuses it.
enum ScopedPopupClick {
    /// `findActionable` stops after this depth. 48-deep Electron trees still fit: a frame that
    /// misses the point is not descended into, and `ScopedAXPath` can prove a path of 64 elements
    /// (a node at depth 63).
    static let maxDepth = 63
    static let maxNodes = 300
    static let hitSlop: CGFloat = 2

    static func hasElectronRuntime(bundleID: String?, hasFramework: (String) -> Bool) -> Bool {
        hasFramework("Electron Framework.framework") || hasCodexRuntime(bundleID: bundleID, hasFramework: hasFramework)
    }

    static func hasCodexRuntime(bundleID: String?, hasFramework: (String) -> Bool) -> Bool {
        // The macOS Codex app can be displayed as ChatGPT and ships Electron under this name.
        bundleID == "com.openai.codex" && hasFramework("Codex Framework.framework")
    }

    static let pointerRoles: Set<String> = [
        "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXMenuItemRadio",
        "AXMenuItemCheckbox", "AXRadioButton", "AXCheckBox", "AXSwitch", "AXTab",
    ]
    static let webMenuContainers: Set<String> = [
        "AXMenu", "AXList", "AXPopover", "AXDialog", "AXApplicationDialog", "AXSheet", "AXListBox",
        "AXRadioGroup", "AXComboBox",
    ]

    /// Whether an ancestor role or subrole marks a web menu, popup, or pointer-driven option item
    /// (so an inner clickable `AXGroup` inside an `AXMenuItem` still routes through `pointerClick`).
    static func isWebMenuOrItemAncestor(role: String?, subrole: String?) -> Bool {
        for value in [role, subrole] {
            guard let value else { continue }
            if webMenuContainers.contains(value) || pointerRoles.contains(value) { return true }
        }
        return false
    }

    /// Pure state machine tracking a web popup trigger opened by this session.
    /// While the trigger stays inside the verified shared window and reports `AXExpanded == true`
    /// (within `maxAge`), taps inside the web document use the full 12-gate `pointerClick` so
    /// generic portal `AXGroup` rows (Base UI / Floating UI / Radix) select on the first tap.
    struct OpenPopup: Equatable {
        static let maxAge: TimeInterval = 60
        static let unexpandedTTL: TimeInterval = 12

        var openedAt: TimeInterval
        var consumedUnexpanded: Bool = false

        struct Verdict: Equatable {
            var active: Bool
            var keepArmed: Bool
        }

        mutating func evaluate(now: TimeInterval, triggerInWindow: Bool, expanded: Bool?) -> Verdict {
            guard triggerInWindow, now >= openedAt, now - openedAt <= Self.maxAge else {
                return Verdict(active: false, keepArmed: false)
            }
            if let expanded {
                return expanded ? Verdict(active: true, keepArmed: true) : Verdict(active: false, keepArmed: false)
            }
            if !consumedUnexpanded && now - openedAt <= Self.unexpandedTTL {
                consumedUnexpanded = true
                return Verdict(active: true, keepArmed: false)
            }
            return Verdict(active: false, keepArmed: false)
        }
    }

    /// Refusals that can occur transiently while a backgrounded app is activating and raising.
    static func isTransientActivationRefusal(_ refusal: Refusal, focusOnly: Bool = false) -> Bool {
        switch refusal {
        case .notFrontmost, .unfocused:
            return true
        case .occluded, .foreign:
            return !focusOnly
        default:
            return false
        }
    }

    static func admit(depth: Int, visited: Int, hasTime: Bool) -> Bool {
        hasTime && depth >= 0 && depth <= maxDepth && visited >= 0 && visited < maxNodes
    }

    /// A foreign owner or protected content ends the branch. Descendants are not actionable.
    static func branchAllowed(ownerMatches: Bool, unprotected: Bool) -> Bool {
        ownerMatches && unprotected
    }

    static func roleIsProtected(_ role: String?, subrole: String?, protectedContent: Bool?) -> Bool {
        if protectedContent == true { return true }
        for name in [role, subrole] {
            guard let normalized = name?.lowercased() else { continue }
            if normalized.contains("secure") || normalized.contains("password") || normalized.contains("protected") {
                return true
            }
        }
        return false
    }

    struct Control: Equatable {
        var role: String
        var subrole: String?
        var hasPopup: Bool
        var inWebTree: Bool
        var inWebMenu: Bool = false
        var inOpenPopup: Bool = false
        var expandedBefore: Bool?
        var expandedAfter: Bool?
    }

    static func isPopupTrigger(_ control: Control) -> Bool {
        control.role == "AXPopUpButton" || control.subrole == "AXPopUpButton"
            || control.role == "AXMenuButton" || control.subrole == "AXMenuButton"
            || control.hasPopup
    }

    /// Web and Electron controls that ignore `AXPress` and follow a real pointer click.
    static func prefersPointer(_ control: Control) -> Bool {
        guard control.inWebTree else { return false }
        if control.inWebMenu || control.inOpenPopup { return true }
        if pointerRoles.contains(control.role) { return true }
        if let subrole = control.subrole, pointerRoles.contains(subrole) { return true }
        return control.hasPopup
    }

    /// Web controls may handle pointer events even when AXPress is missing or has no effect.
    /// Deliver one pointer click only when the target is on the actual hit path.
    static func prefersExactWebClick(_ control: Control, onHitPath: Bool) -> Bool {
        onHitPath && control.inWebTree && !prefersPointer(control)
    }

    /// A native toolbar or title-bar item that lists AXPress. The private click is a titlebar click the item does not take.
    static func prefersChromeAXPress(control: Control, press: ActionLookup, pathRoles: [String?]) -> Bool {
        guard !control.inWebTree, press == .lists else { return false }
        // HIServices publishes kAXToolbarRole and no title-bar role constant. The role is AXTitleBar.
        return pathRoles.contains(kAXToolbarRole) || pathRoles.contains("AXTitleBar")
    }

    /// A popup trigger whose press left it collapsed. Absent `AXExpanded` is not proof.
    static func pressWasNoOp(_ control: Control) -> Bool {
        let trigger = control.role == "AXPopUpButton" || control.subrole == "AXPopUpButton" || control.hasPopup
        guard trigger else { return false }
        return control.expandedAfter == false && control.expandedBefore != true
    }

    static func hasPopup(from value: Any?) -> Bool {
        guard let value else { return false }
        if let flag = value as? Bool { return flag }
        if let text = value as? String {
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !name.isEmpty && name != "false" && name != "0" && name != "none"
        }
        if let number = value as? NSNumber { return number.intValue != 0 }
        return false
    }

    /// What one read of `AXHasPopup` established. Unsupported or absent is not a popup. A failed
    /// read established neither a popup nor its absence: it does not authorize a press, and the
    /// element is not plain row content, so the tap does not select the row behind it.
    enum PopupCapability: Equatable { case absent, present, unreadable }

    static func popupCapability(_ error: AXError, value: Any?) -> PopupCapability {
        switch error {
        case .success:
            return hasPopup(from: value) ? .present : .absent
        case .attributeUnsupported, .noValue:
            return .absent
        default:
            return .unreadable
        }
    }

    /// What an element's action list says about one action: it lists it, it was read and lacks it, or it could not
    /// be read (a busy app's timeout, an element gone). Only a read list can say an action is missing.
    /// What an element's action list says about an action. `failed` is Accessibility's generic `failure`, kept apart
    /// from other unread lists only so one proven shape can name it (`nativeItemSelection`'s item); everywhere else it
    /// is as unread, never an empty list.
    enum ActionLookup: Equatable { case lists, lacks, unread, failed }

    static func actionLookup(_ error: AXError, names: [String]?, action: String) -> ActionLookup {
        switch error {
        case .success:
            guard let names else { return .unread }
            return names.contains(action) ? .lists : .lacks
        case .noValue, .attributeUnsupported, .actionUnsupported: return .lacks
        case .failure: return .failed
        default: return .unread
        }
    }

    /// A known pointer role takes the press. So does a popup attribute that was read and is present.
    /// An unreadable read authorizes nothing. Unsupported or absent is not a popup.
    static func authorizesPress(role: String?, subrole: String?, popup: PopupCapability) -> Bool {
        if let role, pointerRoles.contains(role) { return true }
        if let subrole, pointerRoles.contains(subrole) { return true }
        return popup == .present
    }

    /// What the fresh hit counts toward row or item selection. A press control is not row content.
    /// An unreadable popup is not plain content either, so the tap does not select the row behind it.
    /// An action list that was read and lists the press stays listed: that is Mail's outline cell, whose
    /// press is the row body and was not authorized by the failed popup read.
    static func selectionLookup(authorizesPress: Bool, popup: PopupCapability, action: ActionLookup) -> ActionLookup {
        if authorizesPress { return .unread }
        if popup == .unreadable, action != .lists { return .unread }
        return action
    }

    /// What a row's own content may be: text, an image, its cell or a plain group. A control in a row (a button, a
    /// checkbox, a field) is never row content, even when its action list does not offer a press.
    static let plainRowContent: Set<String> = ["AXStaticText", "AXImage", "AXCell", "AXGroup"]

    /// A tap on a native list row that nothing on its verified hit path takes as a press. AppKit tables and outlines
    /// (a sidebar, a message list) expose no `AXPress` on their rows or cells: a click selects the row. `roles` are the
    /// hit path's roles, leaf first, without the window, and `actions` what each element's action list said about the
    /// tap's action. Returns the indices of the nearest row and of its table or outline, the row's parent on the same
    /// path, or nil: web content keeps its exact click, a hit outside a row selects nothing, and so does a hit on
    /// anything in the row that is not plain content, or whose action list (or the row's) could not be read, since an
    /// unread list may hide the control's own action.
    ///
    /// `cellPressIsBody` (only for an app whose outline cells are known to list a press a click on the row's body does
    /// not need, `cellPressIsBody(bundleID:)`): an outline row's own `AXCell`, directly in the row, whose action list
    /// was read and lists the press is still the row's body, so a tap on it or on the plain content in it selects the
    /// row. Nothing else changes: anything in the cell that lists the press or is not plain content (a disclosure
    /// triangle, a button, a checkbox, a link, an editor), a list not read, an unread role and every table row keep
    /// their earlier decision.
    static func nativeRowSelection(roles: [String?], actions: [ActionLookup], web: Bool,
                                   cellPressIsBody: Bool = false) -> (row: Int, container: Int)? {
        guard !web, let row = roles.firstIndex(of: "AXRow"), row + 1 < roles.count,
              let parent = roles[row + 1], parent == "AXTable" || parent == "AXOutline",
              actions.count > row,
              (0...row).allSatisfy({ index in
                  actions[index] == .lacks
                      || (cellPressIsBody && parent == "AXOutline" && index == row - 1 && roles[index] == "AXCell"
                          && actions[index] == .lists)
              }),
              roles[..<row].allSatisfy({ $0.map(plainRowContent.contains) == true }) else { return nil }
        return (row, row + 1)
    }

    /// The apps whose outline rows' own cells list a press that a click on the row's body does not need: Mail (its
    /// sidebar), whose cell press can answer success without selecting the row. Another app's cell press is its own.
    static func cellPressIsBody(bundleID: String?) -> Bool {
        bundleID == "com.apple.mail"
    }

    enum RowOutcome: Equatable {
        case accepted
        case refused(Refusal?, why: String)
        case unknown

        /// A fixed label for the log: no element, title or point.
        var label: String {
            switch self {
            case .accepted: return "accepted"
            case .refused(_, let why): return "refused-\(why)"
            case .unknown: return "unknown"
            }
        }
    }

    /// Which guard of `nativeRowSelection` (or the container's `AXSelectedRows` settable check)
    /// missed, as a fixed log label with no content. Nil when every guard holds.
    static func nativeRowMiss(roles: [String?], actions: [ActionLookup], settable: Bool?) -> String? {
        guard let row = roles.firstIndex(of: "AXRow"), row + 1 < roles.count,
              let parent = roles[row + 1], parent == "AXTable" || parent == "AXOutline" else {
            return "noRow"
        }
        if !roles[..<row].allSatisfy({ $0.map(plainRowContent.contains) == true }) {
            return "role"
        }
        for index in 0...row {
            guard index < actions.count else { return "action-unread" }
            switch actions[index] {
            case .lacks:
                continue
            case .unread:
                return "action-unread"
            case .failed:
                return "action-failed"
            case .lists:
                return "action-lists"
            }
        }
        switch settable {
        case nil:
            return "settable-nil"
        case false:
            return "settable-false"
        case true:
            return nil
        }
    }

    /// Whether a refused tap on a Mail message table retries native row selection with
    /// `AXEnhancedUserInterface` temporarily suspended. True only for the exact `noAction`
    /// condition on a Mail table, and reads `enhancedUI` only once all prior conditions hold.
    static func shouldRetryMailRowWithoutEnhancedUI(
        press: Bool,
        cellPressIsBody: Bool,
        routed: Int?,
        web: Bool,
        firstRowSelected: Bool,
        fallbackPressed: Bool,
        hasScroll: Bool,
        hasTime: Bool,
        notedPathRoles: [String?],
        enhancedUI: () -> Bool?
    ) -> Bool {
        guard press,
              cellPressIsBody,
              routed == nil,
              !web,
              !firstRowSelected,
              !fallbackPressed,
              !hasScroll,
              hasTime,
              notedPathRoles.contains("AXTable") else {
            return false
        }
        return enhancedUI() == true
    }

    /// Reruns Mail table-row selection inside `suspend` (which disables `AXEnhancedUserInterface`
    /// and restores it on every exit). The retry only selects: if `route` now finds an element
    /// that takes the press, it refuses with `why=rowRetryRouted` and never presses it.
    static func retryMailRowWithoutEnhancedUI<Node>(
        suspend: (() -> RowOutcome?) -> RowOutcome?,
        allowsAction: @escaping () -> Bool,
        hitPath: @escaping () -> (nodes: [Node], web: Bool)?,
        lookup: @escaping (Node) -> ActionLookup,
        pointerRead: @escaping (Node) -> (takesPress: Bool, popup: PopupCapability),
        selectRow: @escaping (_ nodes: [Node], _ lookups: [ActionLookup], _ unreadablePopup: Node?) -> RowOutcome?
    ) -> RowOutcome? {
        suspend {
            guard allowsAction() else { return .unknown }
            guard let resolved = hitPath(), !resolved.web else { return nil }
            let nodes = resolved.nodes
            var popupReads: [Int: (takesPress: Bool, popup: PopupCapability)] = [:]
            func readPopup(_ index: Int) -> (takesPress: Bool, popup: PopupCapability) {
                if let cached = popupReads[index] { return cached }
                let read = pointerRead(nodes[index])
                popupReads[index] = read
                return read
            }
            let (routed, lookups, held) = route(
                count: nodes.count,
                press: true,
                lookup: { lookup(nodes[$0]) },
                pointerRole: { readPopup($0).takesPress },
                popup: { readPopup($0).popup }
            )
            if routed != nil {
                return .refused(nil, why: "rowRetryRouted")
            }
            let retained = held.map { nodes[$0] }
            return selectRow(nodes, lookups, retained)
        }
    }

    /// A tap on a native collection view item (AppKit's `NSCollectionView`) that nothing on its verified hit path
    /// takes as a press: a click selects the item. Only that exact shape, leaf first, without the window, with
    /// `subroles` alongside `roles`: plain item content, each with an action list read without a press, then the item
    /// `AXGroup`, its `AXList`/`AXSectionList`, and that list's `AXList`/`AXCollectionList`. The stock item's own action
    /// list answers Accessibility's generic failure (immediately, at any timeout). Only there, only below readable
    /// plain content that was tapped, and only in this shape, does that pass. The section and the collection must each
    /// have been read and lack the press: a failure, a timeout or a press on either keeps ordinary routing and is not
    /// item selection. The selection's write gate proves the rest (section and collection membership, a settable
    /// `AXSelectedChildren`, a fresh hit of the same leaf and section, and an exact read-back). A hit on the item
    /// itself needs its list read. Any other group or list, a control in the item, or content whose action list was
    /// not read selects nothing. Returns the item's index and the collection's, whose selected children are set.
    static func nativeItemSelection(roles: [String?], subroles: [String?], actions: [ActionLookup],
                                    web: Bool) -> (item: Int, collection: Int)? {
        guard !web, let section = subroles.firstIndex(of: "AXSectionList"), section >= 1,
              section + 1 < roles.count, section + 1 < subroles.count,
              roles[section - 1] == "AXGroup", roles[section] == "AXList",
              roles[section + 1] == "AXList", subroles[section + 1] == "AXCollectionList",
              actions.count > section + 1, actions[..<(section - 1)].allSatisfy({ $0 == .lacks }),
              actions[section - 1] == .lacks || (actions[section - 1] == .failed && section >= 2),
              actions[section] == .lacks, actions[section + 1] == .lacks,
              roles[..<(section - 1)].allSatisfy({ $0.map(plainRowContent.contains) == true }) else { return nil }
        return (section - 1, section + 1)
    }

    /// What a press on plain native content selects: the nearer of a table or outline row (its container's
    /// `AXSelectedRows`) and a collection view item (its collection's `AXSelectedChildren`), as indices on the path.
    struct NativeSelection: Equatable {
        let item: Int
        let container: Int
        let attribute: String
    }

    static func nativeSelection(roles: [String?], subroles: [String?], actions: [ActionLookup],
                                web: Bool, cellPressIsBody: Bool = false) -> NativeSelection? {
        let row = nativeRowSelection(roles: roles, actions: actions, web: web, cellPressIsBody: cellPressIsBody).map {
            NativeSelection(item: $0.row, container: $0.container, attribute: "AXSelectedRows")
        }
        let item = nativeItemSelection(roles: roles, subroles: subroles, actions: actions, web: web).map {
            NativeSelection(item: $0.item, container: $0.collection, attribute: "AXSelectedChildren")
        }
        guard let row, let item else { return row ?? item }
        return row.item <= item.item ? row : item
    }

    /// The roles a tap edits instead of pressing: a text field, a text area, a combo box and a search field that
    /// reports its own role (the focused keyboard's editors too). The element must still be enabled and writable.
    static func editorRole(_ role: String) -> Bool {
        ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
    }

    /// A text field the tap may edit: a text field, text area, combo box, search field, or the group
    /// around a search field. A button is never that field. A row, or any other role, is not one either,
    /// even when its subrole is `AXSearchField`.
    static func recognizesEditor(role: String, subrole: String?) -> Bool {
        if editorRole(role) { return true }
        return role == "AXGroup" && subrole == "AXSearchField"
    }

    /// Whether the element under the tap is edited instead of refused. An enabled text field that can take
    /// focus is edited even when its value is not writable until it is focused, so the tap can become a field
    /// target. That is provisional focus, not proof the control takes text (`acceptsTyping`). A button, a
    /// row, a disabled field, a secure field that cannot already take text, and a field whose `AXEnabled`
    /// was omitted and that has no writable text are not. This does not read the row, the cover, the row
    /// title, or the grant.
    static func editsTextField(role: String, subrole: String?, enabled: Bool,
                               settableText: Bool, settableValue: Bool,
                               settableRange: Bool, settableFocus: Bool,
                               enabledOmitted: Bool = false) -> Bool {
        guard recognizesEditor(role: role, subrole: subrole), enabled else { return false }
        if settableText || settableValue || (settableRange && settableFocus) { return true }
        if enabledOmitted { return false }
        if subrole == "AXSecureTextField" { return false }
        return settableFocus
    }

    /// Whether the focused control can take text. Focusability is not enough: a read-only field, a row
    /// wearing a search subrole, and a secure field that cannot already take text do not. An omitted
    /// `AXEnabled` still counts when a writable text attribute is present. A field that becomes writable
    /// after focus passes here and the keyboard may open; one that stays read-only does not.
    ///
    /// A settable selection range proves the selection can move. It proves typing only together with
    /// settable focus, and only when the element is not an AppKit text view. An offscreen `NSTextView`
    /// with `isEditable == false` and `isSelectable == true` reports `AXTextArea`, a read-only value,
    /// read-only selected text, and settable range and focus, and it also lists `AXSelectedTextRanges`
    /// and `AXSharedTextUIElements`. Rich web editors keep the range-and-focus allowance because they
    /// do not list those AppKit attributes (`appKitTextView` is that presence, read by the host).
    static func acceptsTyping(role: String, subrole: String?, enabled: Bool,
                              settableText: Bool, settableValue: Bool,
                              settableRange: Bool, settableFocus: Bool,
                              enabledOmitted: Bool = false, appKitTextView: Bool = false) -> Bool {
        guard recognizesEditor(role: role, subrole: subrole) else { return false }
        let rangeMeansTyping = settableRange && settableFocus && !appKitTextView
        let writable = settableText || settableValue || rangeMeansTyping
        if enabledOmitted { return writable }
        guard enabled, writable else { return false }
        if subrole == "AXSecureTextField" { return writable }
        return true
    }

    /// Whether one AppKit marker attribute is present. `.success` is present, whether or not it is
    /// settable. `attributeUnsupported` and `noValue` are absence. Any other error, including
    /// `.cannotComplete`, is unknown. Unknown is not absence.
    static func attributePresence(error: AXError) -> Bool? {
        switch error {
        case .success: return true
        case .attributeUnsupported, .noValue: return false
        default: return nil
        }
    }

    /// Whether the read-only range-and-focus pair must not count as typing. A readable present
    /// marker blocks. Unknown is not absence and blocks this sample. Only both markers genuinely
    /// absent leaves the path open, so a later sample that does read both as absent can still
    /// allow a web editor.
    static func appKitMarkersBlockTyping(selectedTextRanges: Bool?, sharedTextUIElements: Bool?) -> Bool {
        selectedTextRanges != false || sharedTextUIElements != false
    }

    /// What the focused-keyboard sampler may publish. `takesText` is `acceptsTyping`, not provisional
    /// focus. A protected field that cannot take text is not an editor. A protected container that is
    /// not itself an editor keeps the secure hint.
    enum FocusHint: Equatable { case text, secure, none }

    static func focusHint(protected: Bool, recognizedEditor: Bool, takesText: Bool) -> FocusHint {
        if takesText { return protected ? .secure : .text }
        if protected && recognizedEditor { return .none }
        if protected { return .secure }
        return .none
    }

    /// A compound editor's own button (a combo box's arrow, a search field's search or cancel button), directly
    /// inside the editor on the hit path: a press on it acts as a click on it does (the list opens) instead of
    /// focusing the editor, while a tap on the editor's text still edits. Only an enabled `AXButton` whose action
    /// list was read and lists the press, directly inside a combo box or a search field.
    static func editorButtonTakesPress(role: String?, enabled: Bool?, press: ActionLookup,
                                       editorRole: String?, editorSubrole: String?) -> Bool {
        role == "AXButton" && enabled != false && press == .lists
            && (editorRole == "AXComboBox" || editorRole == "AXSearchField" || editorSubrole == "AXSearchField")
    }

    /// The hit path, leaf first, ending at the editor. An enabled button that lists the press takes it
    /// when only plain groups sit between that button and a combo box or search field. The search field's
    /// own group is the editor, not one of those spacers. Nil focuses the editor instead.
    static func editorPressIndex(roles: [String?], subroles: [String?], enabled: [Bool?],
                                 press: [ActionLookup], editorRole: String?,
                                 editorSubrole: String?) -> Int? {
        guard editorNeedsButtonProbe(role: editorRole, subrole: editorSubrole) else { return nil }
        var index = roles.count - 1
        while index >= 0, roles[index] == "AXGroup" {
            let subrole = index < subroles.count ? subroles[index] : nil
            if subrole == "AXSearchField" { break }
            index -= 1
        }
        guard index >= 0, editorButtonTakesPress(
            role: roles[index], enabled: index < enabled.count ? enabled[index] : nil,
            press: index < press.count ? press[index] : .unread,
            editorRole: editorRole, editorSubrole: editorSubrole) else { return nil }
        return index
    }

    /// A combo box or a search field can have its own button between the leaf and the editor.
    /// A plain text field or text area does not, so the walk must not read those descendants.
    static func editorNeedsButtonProbe(role: String?, subrole: String?) -> Bool {
        role == "AXComboBox" || role == "AXSearchField" || subrole == "AXSearchField"
    }

    /// What a recognized editor does with the tap. A button on the path is pressed. Otherwise the field
    /// adapter selects it. When that adapter is nil, the app declined focused-element notifications and
    /// the tap keeps the verified press or click instead of being consumed.
    enum EditorTap: Equatable {
        case press(Int)
        case select
        case verifiedClick
        /// The probe stopped before it could confirm that no button is there.
        case withhold
    }

    /// What the field walk does with one candidate. An identified editor is used even when the
    /// budget expired while its markers were read: the tap still selects that field or refuses it.
    enum FieldWalk: Equatable {
        case use(EditorTap)
        case next
        case stop
    }

    static func editorTap(pressIndex: Int?, adapterCanSelect: Bool) -> EditorTap {
        if let pressIndex { return .press(pressIndex) }
        return adapterCanSelect ? .select : .verifiedClick
    }

    /// Descendants read leaf-first, possibly only a prefix. `complete` means every descendant was read.
    /// The index is `editorPressIndex` on those nodes. An incomplete walk keeps a button it has already
    /// identified. A nil index on that walk is not proof that the button is absent.
    /// An action list that came back `.unread` or `.failed` is unknown. Unknown is not a finished
    /// "no press", including an in-budget `.cannotComplete`, so the walk does not select the field.
    /// A listed press whose role is missing is the same: the probe cannot classify it, so it stays
    /// unfinished and does not select the field. `roleForEditorProbe` can supply the role already
    /// read for that element before this reread.
    struct EditorProbe: Equatable {
        var finished: Bool
        var pressIndex: Int?
    }

    /// A read list that says the action is present or absent. Anything else, including `.unread` from
    /// `.cannotComplete`, did not establish that the button is missing.
    static func actionListKnown(_ press: ActionLookup) -> Bool {
        press == .lists || press == .lacks
    }

    /// The known action list naming may reuse from reads of one element, oldest first.
    /// A known result that predates the latest unknown result is not reused. That unknown
    /// result includes the route's `.cannotComplete` and a failed prepare, both `.unread`.
    /// A known result after that unknown result is reused. Nil means naming still needs its
    /// one completion read. A sequence with no unknown result keeps its latest known result.
    static func reusableLeafPress(_ reads: [ActionLookup]) -> ActionLookup? {
        guard let unknown = reads.lastIndex(where: { !actionListKnown($0) }) else {
            return reads.last(where: actionListKnown)
        }
        return reads[reads.index(after: unknown)...].last(where: actionListKnown)
    }

    static func editorProbe(complete: Bool, roles: [String?], subroles: [String?], enabled: [Bool?],
                            press: [ActionLookup], editorRole: String?, editorSubrole: String?) -> EditorProbe {
        let index = editorPressIndex(roles: roles, subroles: subroles, enabled: enabled, press: press,
                                     editorRole: editorRole, editorSubrole: editorSubrole)
        let known = press.allSatisfy(actionListKnown)
        // A listed press with no role cannot be told from a button. That probe is not finished,
        // so the search field is not selected.
        let classifiable = press.indices.allSatisfy { offset in
            press[offset] != .lists || (offset < roles.count && roles[offset] != nil)
        }
        return EditorProbe(finished: complete && known && classifiable, pressIndex: index)
    }

    /// The role a compound probe classifies. A reread that returned a role wins. A failed reread
    /// reuses the role already read for this same element. Nil only when neither read has a role.
    static func roleForEditorProbe(reread: String?, known: String?) -> String? {
        reread ?? known
    }

    /// One descendant of a compound editor. Each read starts only while time remains. The action list
    /// is kept once it has returned: a deadline that falls after that return does not discard it.
    static func takeEditorDescendant(
        hasTime: () -> Bool,
        readRole: () -> String?,
        readSubrole: () -> String?,
        readEnabled: () -> Bool?,
        readActions: () -> ActionLookup
    ) -> (role: String?, subrole: String?, enabled: Bool?, press: ActionLookup)? {
        guard hasTime() else { return nil }
        let role = readRole()
        guard hasTime() else { return nil }
        let subrole = readSubrole()
        guard hasTime() else { return nil }
        let enabled = readEnabled()
        guard hasTime() else { return nil }
        let press = readActions()
        return (role, subrole, enabled, press)
    }

    /// The button probe. `actions` is the action-list reader. A list that already returned is recorded
    /// even when the clock is then past the deadline. An unknown list keeps the probe unfinished.
    static func editorDescendantProbe<Node>(
        count: Int,
        hasTime: () -> Bool,
        node: (Int) -> Node,
        role: (Node) -> String?,
        subrole: (Node) -> String?,
        enabled: (Node) -> Bool?,
        actions: (Node) -> ActionLookup,
        editorRole: String?,
        editorSubrole: String?
    ) -> EditorProbe {
        var roles: [String?] = []
        var subroles: [String?] = []
        var enabledFlags: [Bool?] = []
        var press: [ActionLookup] = []
        for index in 0..<count {
            let item = node(index)
            guard let read = takeEditorDescendant(
                hasTime: hasTime,
                readRole: { role(item) },
                readSubrole: { subrole(item) },
                readEnabled: { enabled(item) },
                readActions: { actions(item) }
            ) else { break }
            roles.append(read.role)
            subroles.append(read.subrole)
            enabledFlags.append(read.enabled)
            press.append(read.press)
        }
        return editorProbe(complete: roles.count == count, roles: roles, subroles: subroles,
                           enabled: enabledFlags, press: press, editorRole: editorRole, editorSubrole: editorSubrole)
    }

    /// A press index only chooses the element. It is not the AXPress. A native Clear still needs time
    /// for that press unless the action list that named the button already returned. Neither result
    /// selects the search field. `dispatchNativePress` is the boundary that performs the press.
    static func nativePressProceeds(pressIndex: Int?, listReturned: Bool, budgetRemains: Bool) -> EditorTap {
        guard let pressIndex else { return .withhold }
        if listReturned || budgetRemains { return .press(pressIndex) }
        return .withhold
    }

    /// The native press at the dispatch boundary. `listReturned` means the complete probe returned
    /// the action list that named the button. A prefix only identified it. The preparation deadline
    /// is read after `granted` returns, because that check can use up the original budget. A
    /// completed list keeps the original budget when the deadline still holds, and gets one fresh
    /// bound when the deadline ran out before preparation, including when it ran out inside the
    /// grant. A prefix keeps the original deadline and never takes the fresh bound. A lost grant,
    /// or a preparation that fails for another reason, does not press. An expired prefix calls
    /// neither prepare nor `perform`. The result is how many presses ran. Neither outcome selects
    /// the search field.
    static func dispatchNativePress(
        listReturned: Bool,
        budgetRemains: () -> Bool,
        granted: () -> Bool,
        prepareWithinOriginalBudget: () -> Bool,
        prepareFreshBound: () -> Bool,
        perform: () -> Void
    ) -> Int {
        guard listReturned || budgetRemains() else { return 0 }
        guard granted() else { return 0 }
        let prepared: Bool
        if listReturned && !budgetRemains() {
            prepared = prepareFreshBound()
        } else {
            prepared = prepareWithinOriginalBudget()
        }
        guard prepared else { return 0 }
        perform()
        return 1
    }

    /// The passive leaf's action list for naming. A carried result that already lists or lacks the
    /// action is kept. `intervening` is a known result that landed after an unknown route read
    /// (`reusableLeafPress`); a success from before that unknown read is not passed here and is
    /// not treated as the completion read. That later success is kept and is not repeated. An
    /// unknown list is read once more while time remains. The value returned here is what the
    /// success callback captures. That callback does not read again. An unknown list, including
    /// a reread that stays unknown, does not name the editor.
    static func leafPressForNaming(
        carried: ActionLookup?,
        intervening: ActionLookup?,
        hasTime: () -> Bool,
        reread: () -> ActionLookup
    ) -> ActionLookup {
        if let carried, actionListKnown(carried) { return carried }
        if let intervening, actionListKnown(intervening) { return intervening }
        guard carried != nil, hasTime() else { return carried ?? .unread }
        return reread()
    }

    /// The button probe's result once the editor is already identified. A plain text field skips the
    /// probe and focuses. A button already identified is pressed, including when the budget ends
    /// before the rest of the walk. An unfinished probe that has not confirmed the button absent
    /// does not focus the search field.
    static func editorTapAfterProbe(compound: Bool, finished: Bool, pressIndex: Int?,
                                    adapterCanSelect: Bool) -> EditorTap {
        if compound, let pressIndex { return .press(pressIndex) }
        if compound, !finished { return .withhold }
        return editorTap(pressIndex: nil, adapterCanSelect: adapterCanSelect)
    }

    /// A plain text field or text area skips the descendant probe. A button already recorded on the
    /// verified path is routed before that field is selected. This reads no descendant. Nil keeps
    /// the select: a plain field with no such button, and a compound editor, whose own probe already
    /// decided. A search field with no recorded button still selects.
    static func recordedButtonBeforeEditorSelect(plainEditor: Bool, roles: [String?], editorIndex: Int) -> Int? {
        guard plainEditor, editorIndex > 0, editorIndex <= roles.count else { return nil }
        return roles[..<editorIndex].firstIndex(of: "AXButton")
    }

    /// Marker reads can use up the budget after the field is already classified. An identified editor
    /// is still selected or refused. A walk that classified nothing stops. A non-editor keeps walking
    /// only while the budget remains.
    static func fieldWalkStep(classified: Bool, isEditor: Bool, budgetRemains: Bool,
                              tap: EditorTap? = nil) -> FieldWalk {
        guard classified else { return .stop }
        if isEditor {
            guard let tap else { return .stop }
            return .use(tap)
        }
        return budgetRemains ? .next : .stop
    }

    /// Evidence taken from the verified hit, before the click. The success callback uses this and
    /// does not read the leaf again, so a click whose verification outlasts the original budget
    /// still names an unchanged editor.
    struct VerifiedEditorEvidence: Equatable {
        var sameElement: Bool
        var role: String?
        var press: ActionLookup
        var pointerRole: Bool
        var enclosedByEditor: Bool
        /// An `AXButton` strictly between the clicked leaf and the editor. The button's own label
        /// is that case. The leaf itself being a button is `role`, not this flag.
        var interveningButton: Bool
        /// The role of the element action dispatch clicks. A button here suppresses naming even
        /// when the verified leaf is a different element, once that button owns the tap. Nil when
        /// the caller did not carry one.
        var routedRole: String?
        /// The dispatch target is a wrapping button and the point is its affordance, not the
        /// editable surface. A listed button does not own a hit that stayed on the field unless
        /// the point says so. A button that does not list the press does, unless the point is
        /// inside the editor frame.
        var buttonOwnsTap: Bool = false
    }

    /// The leaf-to-editor facts from roles already read on the verified path. `targetIndex` and
    /// `editorIndex` are indexes into `pathRoles`, leaf first. A button between them blocks naming.
    /// `routedRole` is the dispatch target. An `AXButton` there blocks naming when `buttonOwnsTap`
    /// is set, and it blocks a different leaf either way.
    static func verifiedEditorEvidence(
        sameElement: Bool,
        role: String?,
        press: ActionLookup,
        pointerRole: Bool,
        pathRoles: [String?],
        targetIndex: Int?,
        editorIndex: Int?,
        routedRole: String? = nil,
        buttonOwnsTap: Bool = false
    ) -> VerifiedEditorEvidence {
        let enclosed: Bool
        let intervening: Bool
        if let targetIndex, let editorIndex,
           (0..<pathRoles.count).contains(targetIndex),
           (0..<pathRoles.count).contains(editorIndex),
           targetIndex < editorIndex {
            enclosed = true
            intervening = pathRoles[(targetIndex + 1)..<editorIndex].contains { $0 == "AXButton" }
        } else {
            enclosed = false
            intervening = false
        }
        return VerifiedEditorEvidence(
            sameElement: sameElement, role: role, press: press, pointerRole: pointerRole,
            enclosedByEditor: enclosed, interveningButton: intervening, routedRole: routedRole,
            buttonOwnsTap: buttonOwnsTap)
    }

    /// An exact pointer click names from the verified hit when that hit is on the path used for
    /// naming. Action dispatch stays on the routed target. A hit that is not on that path keeps the
    /// routed target, so a click resolved directly onto the field still names that field.
    static func namesFromVerifiedHit(exactPointerClick: Bool, verifiedHitOnPath: Bool) -> Bool {
        exactPointerClick && verifiedHitOnPath
    }

    /// Naming evidence for an exact pointer click, and the index action dispatch keeps.
    struct ExactPointerNaming: Equatable {
        var dispatchIndex: Int
        var evidence: VerifiedEditorEvidence
    }

    static func exactPointerClickNaming(
        roles: [String?],
        press: [ActionLookup],
        pointerRole: [Bool],
        routedIndex: Int,
        verifiedHitIndex: Int,
        verifiedHitOnPath: Bool,
        editorIndex: Int,
        point: CGPoint? = nil,
        editorFrame: CGRect? = nil,
        buttonFrame: CGRect? = nil,
        received: ApplicationSurface? = nil
    ) -> ExactPointerNaming {
        let subject = namesFromVerifiedHit(exactPointerClick: true, verifiedHitOnPath: verifiedHitOnPath)
            ? verifiedHitIndex : routedIndex
        let routedRole = (0..<roles.count).contains(routedIndex) ? roles[routedIndex] : nil
        let listsPress = routedRole == "AXButton" && press.indices.contains(routedIndex)
            && press[routedIndex] == .lists
        let ownsTap = routedRole == "AXButton" && wrappingButtonOwnsTap(
            listsPress: listsPress, point: point, editorFrame: editorFrame, buttonFrame: buttonFrame,
            received: received)
        let evidence = verifiedEditorEvidence(
            sameElement: subject == editorIndex,
            role: subject < roles.count ? roles[subject] : nil,
            press: subject < press.count ? press[subject] : .unread,
            pointerRole: subject < pointerRole.count && pointerRole[subject],
            pathRoles: roles,
            targetIndex: subject,
            editorIndex: editorIndex,
            routedRole: routedRole,
            buttonOwnsTap: ownsTap)
        return ExactPointerNaming(dispatchIndex: routedIndex, evidence: evidence)
    }

    /// The success callback. It names the editor only from evidence captured with the verified hit.
    /// A timely click and a delayed success on an unchanged editor share it. A refused click, or a
    /// callback with no captured evidence, names nothing.
    static func verifiedEditorNamed(clickSucceeded: Bool, evidence: VerifiedEditorEvidence?) -> Bool {
        guard let evidence else { return false }
        return verifiedClickIdentifiesEditor(
            clickSucceeded: clickSucceeded,
            sameElement: evidence.sameElement,
            role: { evidence.role },
            press: { evidence.press },
            pointerRole: { evidence.pointerRole },
            enclosedByEditor: { evidence.enclosedByEditor },
            interveningButton: { evidence.interveningButton },
            routedRole: { evidence.routedRole },
            buttonOwnsTap: { evidence.buttonOwnsTap })
    }

    /// The final hit compared with the evidence captured before the click. `freshRoles` is the
    /// path already read at that hit, leaf first. No action list is read. Naming is suppressed
    /// when the editor no longer encloses the leaf the same way, when an intervening button
    /// appeared or disappeared, or when the verified leaf or the dispatch target newly reads as
    /// `AXButton`. An existing wrapper was already `AXButton` at capture. That role is not a new
    /// relationship, so the captured ownership decision still names a field the button does not
    /// own. A role that was not a button and now is one is tested before the same-element
    /// shortcut. An unchanged field role keeps the captured relationship. No action list is read.
    static func verifiedEditorRelationshipChanged(
        captured: VerifiedEditorEvidence,
        freshRoles: [String?],
        freshLeafIndex: Int?,
        freshEditorIndex: Int?,
        freshRoutedIndex: Int? = nil
    ) -> Bool {
        func becameButton(_ index: Int?, capturedRole: String?) -> Bool {
            guard let index, freshRoles.indices.contains(index) else { return false }
            return freshRoles[index] == "AXButton" && capturedRole != "AXButton"
        }
        // The leaf's captured role is `role`. The dispatch target's is `routedRole`.
        if becameButton(freshLeafIndex, capturedRole: captured.role)
            || becameButton(freshRoutedIndex, capturedRole: captured.routedRole) {
            return true
        }
        if captured.sameElement { return false }
        let fresh = verifiedEditorEvidence(
            sameElement: false,
            role: captured.role,
            press: captured.press,
            pointerRole: captured.pointerRole,
            pathRoles: freshRoles,
            targetIndex: freshLeafIndex,
            editorIndex: freshEditorIndex,
            routedRole: captured.routedRole)
        return fresh.enclosedByEditor != captured.enclosedByEditor
            || fresh.interveningButton != captured.interveningButton
    }

    /// The success callback. A relationship that changed at the final hit names nothing.
    /// Otherwise the captured evidence decides. This does not read an action list.
    static func finalHitNamesEditor(
        clickSucceeded: Bool,
        evidence: VerifiedEditorEvidence?,
        relationshipChanged: Bool
    ) -> Bool {
        guard !relationshipChanged else { return false }
        return verifiedEditorNamed(clickSucceeded: clickSucceeded, evidence: evidence)
    }

    /// A verified click names its field when the click landed on that element, and when it landed on
    /// passive text that belongs to the element. An independently actionable button does not name the
    /// enclosing editor. A button between the leaf and the editor does not either, including that
    /// button's label. A click routed to a button does not name a different leaf. It names the
    /// field it wraps only when that button does not own the tap: the hits stayed on the field and
    /// the point is not on the button's affordance. A button that lists `AXPress` needs that
    /// point evidence before its role suppresses the field. A later frame read can find that the
    /// enclosing button owns the point even when the first dispatch target was the editor.
    /// Immediate and deferred successes share that rule. A refused click names nothing. The
    /// readers use evidence already captured. They do not read an action list.
    static func verifiedClickIdentifiesEditor(
        clickSucceeded: Bool,
        sameElement: Bool,
        role: () -> String? = { nil },
        press: () -> ActionLookup = { .unread },
        pointerRole: () -> Bool = { false },
        enclosedByEditor: () -> Bool = { false },
        interveningButton: () -> Bool = { false },
        routedRole: () -> String? = { nil },
        buttonOwnsTap: () -> Bool = { false }
    ) -> Bool {
        guard clickSucceeded else { return false }
        if buttonOwnsTap() { return false }
        let readRole = role()
        if readRole == "AXButton" { return false }
        // A different leaf under a button is the button's label. The field itself is named unless
        // the wrapping button owns this point.
        if routedRole() == "AXButton", !sameElement || buttonOwnsTap() { return false }
        if sameElement { return true }
        guard readRole == "AXStaticText", press() == .lacks, !pointerRole(),
              enclosedByEditor(), !interveningButton() else { return false }
        return true
    }

    /// A release reopens the focused editor's keyboard only when this tap identified that editor.
    /// A refusal, including an unconfirmed tap, does not, even when the point lies in the editor's frame.
    static func editorKeyboardRefresh(identifiedEditor: Bool, refused: Bool) -> Bool {
        identifiedEditor && !refused
    }

    enum RowSelection: Equatable { case accepted, refused, unknown }

    /// What the container's selection, read before the write, allows: exactly the row already (the click's whole
    /// effect, nothing to write), something else (write it), or nothing readable (no write: the tap is not confirmed).
    enum RowStep: Equatable { case alreadySelected, write, unread }

    static func rowStep(before exactlyTheRow: Bool?) -> RowStep {
        guard let exactlyTheRow else { return .unread }
        return exactlyTheRow ? .alreadySelected : .write
    }

    /// Whether two selection reads are the same list. Nil when either read failed.
    static func sameSelection<Element>(start: [Element]?, now: [Element]?,
                                       same: (Element, Element) -> Bool) -> Bool? {
        guard let start, let now else { return nil }
        guard start.count == now.count else { return false }
        return zip(start, now).allSatisfy(same)
    }

    /// What the setter may do after the fresh hit. The selection read at the start is compared with the
    /// selection read immediately before the write. A selection that changed, and is not already the tapped
    /// row, is not written. An unreadable read is not written. The tapped row already selected is not written
    /// again.
    enum RowCommit: Equatable { case write, alreadySelected, withhold }

    static func rowCommit(nowReadable: Bool, matchesStart: Bool, exactlyTapped: Bool) -> RowCommit {
        if !nowReadable { return .withhold }
        if exactlyTapped { return .alreadySelected }
        if matchesStart { return .write }
        return .withhold
    }

    /// The cover query taken inside the fresh hit still gates the write. The cover is read again
    /// immediately before the setter. Either cover blocks it. A later clear result does not erase a
    /// cover already seen, and a panel that appears between the two reads is not written under.
    /// The bounds observed by that final query have to be the granted frame. A window that moved
    /// after the grant check is not written, even when the old point is still inside the new bounds.
    static func rowCoverBeforeWrite(coverInsideHit: Bool, coverImmediatelyBeforeSetter: Bool,
                                    observedBounds: CGRect?, grantedFrame: CGRect) -> Bool {
        guard let observedBounds, observedBounds == grantedFrame else { return false }
        return coverInsideHit && coverImmediatelyBeforeSetter
    }

    /// What a row selection's read-back after the write says. Only a read-back is proof: the container holds exactly
    /// the row (accepted, even after a slow write), or something else (the app kept its selection, for a header row
    /// say: refused). Without one the write is neither accepted nor refused, whatever the write returned, and it is
    /// never written again.
    static func rowSelection(after exactlyTheRow: Bool?) -> RowSelection {
        guard let exactlyTheRow else { return .unknown }
        return exactlyTheRow ? .accepted : .refused
    }

    /// The row (or collection item) the tap resolved is still what the tap selects: on a fresh hit path (leaf first,
    /// without the window, with each element's `roles`, `subroles` and `actions` read again, a pointer role counted
    /// as taking the press, which no selection accepts), the decision (`nativeSelection`, with the tap's own
    /// `cellPressIsBody`) lands on that same row with that same table or outline as its parent, or on that same item
    /// in that same collection. A collection also passes `leaf` and `section`: the hit has to be that same leaf in
    /// that same section. A recycled item group whose tapped child was replaced, or the same group now under another
    /// section, is not the tapped item. The stock item lists `AXIdentifier` and `AXIndex`; neither value was shown to
    /// stay with the represented item when a view is reused, so they are not read as its identity. The caller has
    /// already required this path to reach the same window. A control or anything else that is not plain row content
    /// appearing over the row since the tap, an element now offering the press, an action list that cannot be read
    /// or web content stops it, as it would the tap itself. Mail's direct-cell body passes `cell`, the outline
    /// row's own cell from the original tap: the fresh path has to show that same cell directly under that same
    /// row. A replacement cell, or the bare row with the cell gone, is not that tap. Another plain text leaf whose
    /// parent is still that cell is. A row that was not reached through that cell passes no cell.
    /// `unreadablePopup` is the element whose popup read failed on the original tap. The fresh path has to still
    /// contain that same element. Plain text that replaces it, even in the same cell, is not that tap. Nil when no
    /// such read failed, so another plain text leaf in the same cell still selects the row.
    /// What the tapped row's title read established before the fresh hit. A value is compared.
    /// `absent` is a completed read with no title, and the compare is skipped. `failed` is a timeout
    /// or any other unread result: that is not an absent title, and the row is not selected.
    enum TitleRead: Equatable {
        case text(String)
        case absent
        case failed
    }

    static func titleRead(error: AXError, value: String?) -> TitleRead {
        switch error {
        case .success:
            guard let value else { return .failed }
            return .text(value)
        case .attributeUnsupported, .noValue:
            return .absent
        default:
            return .failed
        }
    }

    /// `title` is the tapped row's own title, read before the tap resolved, and `name` reads a fresh element's
    /// title. An Accessibility object can be reused for another item while staying the same object, so a title
    /// that was read has to stay with it: a fresh row whose title differs, or cannot be read, is not the tapped
    /// row. A failed initial read is not a missing title and does not select the row. A genuinely absent title
    /// still skips the compare.
    static func rowStillHit<Node>(path: [Node], roles: [String?], subroles: [String?] = [], actions: [ActionLookup],
                                  web: Bool, cellPressIsBody: Bool = false, row: Node, container: Node,
                                  leaf: Node? = nil, section: Node? = nil, cell: Node? = nil,
                                  unreadablePopup: Node? = nil, title: TitleRead = .absent,
                                  name: ((Node) -> String?)? = nil,
                                  same: (Node, Node) -> Bool) -> Bool {
        guard let found = nativeSelection(roles: roles, subroles: subroles, actions: actions, web: web,
                                          cellPressIsBody: cellPressIsBody),
              found.item < path.count, found.container < path.count,
              same(path[found.item], row), same(path[found.container], container) else { return false }
        switch title {
        case .failed:
            return false
        case .absent:
            break
        case .text(let rowName):
            guard let name, name(path[found.item]) == rowName else { return false }
        }
        if let leaf {
            guard same(path[0], leaf) else { return false }
        }
        if let section {
            let at = found.item + 1
            guard at < path.count, same(path[at], section) else { return false }
        }
        if let cell {
            let at = found.item - 1
            guard at >= 0, same(path[at], cell) else { return false }
        }
        if let unreadablePopup {
            guard path.contains(where: { same($0, unreadablePopup) }) else { return false }
        }
        return true
    }

    /// A listed action stops `route` before the pointer reader runs for that element.
    /// `cached` is that read when it already ran. Nil means it has not run. A missing read is
    /// not a false result: the caller reads the routed control before an ordinary button
    /// replaces the route. This does not read an action list.
    static func takesPressBeforeReplacement(cached: Bool?, read: () -> Bool) -> Bool {
        cached ?? read()
    }

    /// Where a tap goes on its verified hit path, leaf first: the nearest element whose action list lists the
    /// action, or, for a press, the nearest pointer role (a popup, menu, radio, checkbox or tab control, or one that
    /// has a popup), whichever is nearer, so an inner control wins over a distant ancestor that offers the action.
    /// `lookups` is what each element's action list said up to there (all of them when nothing takes the tap): a
    /// native row is selected only when nothing does (`nativeRowSelection`).
    /// `held` is the nearest element whose popup read failed and whose action list did not list the press. That
    /// result stays with the tap: an enclosing cell is not pressed in its place (`routedPress`), and a row is not
    /// selected once the element is gone (`rowStillHit`). A readable checkbox or button still stops the walk.
    /// `popup` defaults to absent, so a caller that only knows roles and action lists is unchanged.
    static func route(count: Int, press: Bool, lookup: (Int) -> ActionLookup,
                      pointerRole: (Int) -> Bool,
                      popup: (Int) -> PopupCapability = { _ in .absent }) -> (routed: Int?, lookups: [ActionLookup], held: Int?) {
        ApplicationHit.install()
        var lookups: [ActionLookup] = []
        var held: Int?
        for index in 0..<max(0, count) {
            let found = lookup(index)
            lookups.append(found)
            if found == .lists || (press && pointerRole(index)) { return (index, lookups, held) }
            if press, held == nil, popup(index) == .unreadable { held = index }
        }
        return (nil, lookups, held)
    }

    /// The point is on the editable surface when it lies in the editor's frame. A missing frame is
    /// not that surface. A wrapping button may contain the same point. A button painted inside
    /// the editor is a different frame and is decided by `paintedButtonOwnsPoint`.
    static func pointOnEditableSurface(_ point: CGPoint?, _ editorFrame: CGRect?) -> Bool {
        guard let point, let editorFrame,
              editorFrame.width > 0, editorFrame.height > 0,
              editorFrame.width.isFinite, editorFrame.height.isFinite,
              point.x.isFinite, point.y.isFinite else { return false }
        return editorFrame.contains(point)
    }

    /// Which surface received the point. The receiving application reports it. A wrapping
    /// accessibility frame does not. The host does not invent the control's rectangle.
    enum ApplicationSurface: Equatable {
        case button
        case field
    }

    /// The application's report for the original point. Nil leaves an in-editor point on the
    /// field. The press sink does not supply this value. The host reads it from the view that
    /// contains the point: a button drawn over the field, or the field itself. A wrapping
    /// accessibility frame is not that view.
    enum ApplicationHit {
        /// The shared window's frame, in screen coordinates, while the host is deciding a tap.
        /// A root view of exactly that frame is the application. Nil matches any root that
        /// contains the point and holds both a field and a button.
        static var window: CGRect?
        /// The selected application. Zero reads views in this process. Any other pid is that
        /// application's own window. A window of this process is not evidence for it.
        static var owner: pid_t = 0

        static func install() {
            ApplicationViewTracker.shared.install()
        }

        static func surface(at point: CGPoint?) -> ApplicationSurface? {
            guard let point, point.x.isFinite, point.y.isFinite else { return nil }
            if owner > 0, owner != getpid() {
                return SelectedWindowSurface.surface(pid: owner, point: point, window: window)
            }
            install()
            return ApplicationViewTracker.shared.surface(at: point, window: window)
        }
    }

    /// The field and button of the selected application. They are not views of this process.
    /// `AXUIElementCopyAttributeValue` is loaded by name so a stand-in for that symbol in a
    /// test still reaches the application that owns `pid`.
    private enum SelectedWindowSurface {
        private typealias CreateFn = @convention(c) (pid_t) -> UnsafeMutableRawPointer?
        private typealias CopyFn = @convention(c) (CFTypeRef, CFString, UnsafeMutablePointer<CFTypeRef?>) -> AXError
        private typealias TimeoutFn = @convention(c) (CFTypeRef, Float) -> AXError

        private static let api: (create: CreateFn, copy: CopyFn, timeout: TimeoutFn)? = {
            let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/HIServices.framework/Versions/A/HIServices", RTLD_LAZY)
            func load<T>(_ name: String) -> T? {
                guard let symbol = dlsym(handle, name) ?? dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
                return unsafeBitCast(symbol, to: T.self)
            }
            guard let create: CreateFn = load("AXUIElementCreateApplication"),
                  let copy: CopyFn = load("AXUIElementCopyAttributeValue"),
                  let timeout: TimeoutFn = load("AXUIElementSetMessagingTimeout") else { return nil }
            return (create, copy, timeout)
        }()

        static func surface(pid: pid_t, point: CGPoint, window: CGRect?) -> ApplicationSurface? {
            guard let api, let app = owned(api.create(pid)) else { return nil }
            _ = api.timeout(app, 0.2)
            let list = elements(app, kAXWindowsAttribute)
            guard let chosen = choose(list, window: window, copy: api.copy) else { return nil }
            let mapped = CGPoint(x: point.x + chosen.frame.minX - (window?.minX ?? chosen.frame.minX),
                                 y: point.y + chosen.frame.minY - (window?.minY ?? chosen.frame.minY))
            let controls = controlsContaining(mapped, under: chosen.element, copy: api.copy)
            let buttons = controls.filter { isButton($0.role) }
            let fields = controls.filter { isField($0.role) }
            // A button whose own frame contains the point, and does not contain the field, is the
            // control that was painted there. A frame that contains the field is only a wrapper.
            // When the point is inside that field, the paint decides: an expanded frame of a
            // second button must not cover the open pixel between the two.
            let wrapped = fields.filter { field in
                buttons.contains { $0.frame.contains(field.frame) }
            }
            if !wrapped.isEmpty {
                let frames = wrapped.map(\.frame)
                let paint = PaintedControl.contains(chosen.element, window: chosen.frame, point: mapped,
                                                    fields: frames, editors: wrapped.map(\.element),
                                                    buttons: buttonFrames(under: chosen.element, copy: api.copy, fields: frames))
                return paint ? .button : .field
            }
            if !buttons.isEmpty { return .button }
            if !fields.isEmpty { return .field }
            return nil
        }

        /// Frames of buttons that do not contain a field. A frame that contains a field only wraps
        /// it. The walk still enters a button, so a nested button keeps its own frame, and a button
        /// that misses the point is still recorded.
        private static func buttonFrames(under root: CFTypeRef, copy: CopyFn, fields: [CGRect]) -> [CGRect] {
            var frames: [CGRect] = []
            func walk(_ element: CFTypeRef, _ depth: Int) {
                guard depth < 8 else { return }
                if let kind = role(of: element, copy: copy) {
                    if isField(kind) { return }
                    if isButton(kind), let rect = frame(of: element, copy: copy),
                       !fields.contains(where: { rect.contains($0) }) {
                        frames.append(rect)
                    }
                }
                for child in elements(element, kAXChildrenAttribute, copy: copy) {
                    walk(child, depth + 1)
                }
            }
            walk(root, 0)
            return frames
        }

        /// Buttons and fields whose frames contain `point`. Children that miss the point do not
        /// spend the 24-child budget, so a control that follows them is still visited. At most 24
        /// children that contain the point are descended into.
        private static func controlsContaining(_ point: CGPoint, under root: CFTypeRef, copy: CopyFn) -> [(role: String, frame: CGRect, element: CFTypeRef)] {
            var found: [(role: String, frame: CGRect, element: CFTypeRef)] = []
            var visits = 0
            func walk(_ element: CFTypeRef, _ depth: Int) {
                guard depth < 8, visits < 80 else { return }
                visits += 1
                let rect = frame(of: element, copy: copy)
                if let rect, !rect.contains(point) { return }
                if let rect, let role = role(of: element, copy: copy), isButton(role) || isField(role) {
                    found.append((role, rect, element))
                }
                var accepted = 0
                for child in elements(element, kAXChildrenAttribute, copy: copy) {
                    if let childFrame = frame(of: child, copy: copy), !childFrame.contains(point) { continue }
                    accepted += 1
                    if accepted > 24 { break }
                    walk(child, depth + 1)
                }
            }
            walk(root, 0)
            return found
        }

        private static func isButton(_ role: String) -> Bool {
            role == "AXButton" || role == "AXPopUpButton" || role == "AXMenuButton"
        }

        private static func isField(_ role: String) -> Bool {
            role == "AXTextField" || role == "AXTextArea" || role == "AXSearchField" || role == "AXComboBox"
        }

        /// The control drawn in the selected window. A wrapping accessibility frame contains the
        /// field and is not this control. The field's own frame, read from that application, is
        /// the editable surface. Paint with nothing inside it is a character when it is as close
        /// to the field color as any other such paint on a line the characters occupy, and a
        /// control when other paint on that line is closer or the paint misses those lines. Paint
        /// with a pixel inside it is the control when a color meets the field on two sides that
        /// do not share an edge, or when a color stays inside one other color. When every such
        /// color also has a corner against the field, the control is the extent of those corners.
        /// Field color between paint is the control when both sides belong to one button frame,
        /// on either axis. Paint in no such frame is one group. This does not invent the control's
        /// frame and does not read an action list.
        private enum PaintedControl {
            private typealias GetWindowFn = @convention(c) (CFTypeRef, UnsafeMutablePointer<UInt32>) -> AXError
            private typealias CreateImageFn = @convention(c) (CGRect, CGWindowListOption.RawValue, CGWindowID, CGWindowImageOption.RawValue) -> CGImage?
            private typealias ParameterFn = @convention(c) (CFTypeRef, CFString, CFTypeRef, UnsafeMutablePointer<CFTypeRef?>) -> AXError

            private static let getWindow: GetWindowFn? = load("AXUIElementGetWindow") ?? load("_AXUIElementGetWindow")
            private static let createImage: CreateImageFn? = load("CGWindowListCreateImage")
            private static let copyParameterized: ParameterFn? = {
                let handle = dlopen("/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/HIServices.framework/Versions/A/HIServices", RTLD_LAZY)
                guard let symbol = dlsym(handle, "AXUIElementCopyParameterizedAttributeValue")
                    ?? dlsym(UnsafeMutableRawPointer(bitPattern: -2), "AXUIElementCopyParameterizedAttributeValue") else { return nil }
                return unsafeBitCast(symbol, to: ParameterFn.self)
            }()

            private static func load<T>(_ name: String) -> T? {
                let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY)
                guard let symbol = dlsym(handle, name) ?? dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
                return unsafeBitCast(symbol, to: T.self)
            }

            static func contains(_ element: CFTypeRef, window: CGRect, point: CGPoint, fields: [CGRect], editors: [CFTypeRef], buttons: [CGRect]) -> Bool {
                guard window.width > 0, window.height > 0, !fields.isEmpty else { return false }
                guard point.x >= window.minX, point.y >= window.minY,
                      point.x <= window.maxX, point.y <= window.maxY else { return false }
                guard let image = capture(element), image.width > 1, image.height > 1,
                      let bytes = image.dataProvider?.data, let pointer = CFDataGetBytePtr(bytes) else { return false }
                return painted(pointer, image: image, window: window, point: point, fields: fields,
                               writing: textBounds(of: editors), buttons: buttons)
            }

            private static func capture(_ element: CFTypeRef) -> CGImage? {
                guard let getWindow, let createImage else { return nil }
                var identifier: UInt32 = 0
                guard getWindow(element, &identifier) == .success, identifier != 0 else { return nil }
                let options = CGWindowImageOption.boundsIgnoreFraming.rawValue
                    | CGWindowImageOption.bestResolution.rawValue
                    | CGWindowImageOption.shouldBeOpaque.rawValue
                return createImage(.null, CGWindowListOption.optionIncludingWindow.rawValue, identifier, options)
            }

            /// Image rows and accessibility frames both start at the top of the window.
            private static func imagePoint(_ point: CGPoint, window: CGRect, width: Int, height: Int) -> CGPoint {
                let sx = CGFloat(width) / window.width
                let sy = CGFloat(height) / window.height
                return CGPoint(x: (point.x - window.minX) * sx,
                               y: (point.y - window.minY) * sy)
            }

            private static func imageFrame(_ frame: CGRect, window: CGRect, width: Int, height: Int) -> CGRect {
                let sx = CGFloat(width) / window.width
                let sy = CGFloat(height) / window.height
                return CGRect(x: (frame.minX - window.minX) * sx,
                              y: (frame.minY - window.minY) * sy,
                              width: frame.width * sx,
                              height: frame.height * sy)
            }

            private static func color(_ pointer: UnsafePointer<UInt8>, at index: Int, step: Int) -> UInt32 {
                let blue = UInt32(pointer[index])
                let green = step > 1 ? UInt32(pointer[index + 1]) : 0
                let red = step > 2 ? UInt32(pointer[index + 2]) : 0
                return blue | (green << 8) | (red << 16)
            }

            /// The bounds of each character the field reports. An empty field draws nothing. A
            /// zero-width character still occupies its line. The bounds use the same screen space
            /// as the field frame.
            private static func textBounds(of editors: [CFTypeRef]) -> [CGRect] {
                guard let copy = api?.copy, let copyParameterized else { return [] }
                var bounds: [CGRect] = []
                for editor in editors {
                    guard let raw = attribute(editor, kAXNumberOfCharactersAttribute as CFString, copy: copy) else { continue }
                    let count: Int
                    if let value = raw as? Int {
                        count = value
                    } else if let number = raw as? NSNumber {
                        count = number.intValue
                    } else {
                        continue
                    }
                    guard count > 0 else { continue }
                    for index in 0..<count {
                        var range = CFRange(location: index, length: 1)
                        guard let parameter = AXValueCreate(.cfRange, &range) else { continue }
                        var value: CFTypeRef?
                        guard copyParameterized(editor, kAXBoundsForRangeParameterizedAttribute as CFString, parameter, &value) == .success,
                              let value, CFGetTypeID(value) == AXValueGetTypeID() else { continue }
                        var rect = CGRect.zero
                        guard AXValueGetValue(unsafeBitCast(value, to: AXValue.self), .cgRect, &rect),
                              rect.origin.x.isFinite, rect.origin.y.isFinite,
                              rect.width.isFinite, rect.height.isFinite, rect.height > 0 else { continue }
                        bounds.append(rect)
                    }
                }
                return bounds
            }

            private static func painted(_ pointer: UnsafePointer<UInt8>, image: CGImage, window: CGRect,
                                        point: CGPoint, fields: [CGRect], writing: [CGRect], buttons: [CGRect]) -> Bool {
                let width = image.width
                let height = image.height
                let stride = image.bytesPerRow
                let step = max(1, image.bitsPerPixel / 8)
                guard step >= 3, stride >= width * step else { return false }
                let pixel = imagePoint(point, window: window, width: width, height: height)
                let px = Int(pixel.x.rounded())
                let py = Int(pixel.y.rounded())
                guard px >= 0, py >= 0, px < width, py < height else { return false }
                let directions = [(-1, 0), (1, 0), (0, -1), (0, 1)]
                let lines = writing.map { imageFrame($0, window: window, width: width, height: height) }
                let regions = buttons.map { imageFrame($0, window: window, width: width, height: height) }
                for field in fields {
                    guard field.width > 0, field.height > 0, field.contains(point) else { continue }
                    let area = imageFrame(field, window: window, width: width, height: height)
                    let x0 = max(0, Int(area.minX.rounded(.down)))
                    let y0 = max(0, Int(area.minY.rounded(.down)))
                    let x1 = min(width, Int(area.maxX.rounded(.up)))
                    let y1 = min(height, Int(area.maxY.rounded(.up)))
                    guard x1 - x0 > 1, y1 - y0 > 1, px >= x0, px < x1, py >= y0, py < y1 else { continue }
                    var counts: [UInt32: Int] = [:]
                    for y in y0..<y1 {
                        for x in x0..<x1 {
                            counts[color(pointer, at: y * stride + x * step, step: step), default: 0] += 1
                        }
                    }
                    guard let surface = counts.max(by: { $0.value < $1.value })?.key else { continue }
                    let span = (x1 - x0) * (y1 - y0)
                    let spanWidth = x1 - x0
                    var seen = [Bool](repeating: false, count: span)
                    var member = [Bool](repeating: false, count: span)
                    var control = [Int](repeating: 0, count: span)
                    func offset(_ x: Int, _ y: Int) -> Int { (y - y0) * spanWidth + (x - x0) }
                    func sample(_ x: Int, _ y: Int) -> UInt32 {
                        color(pointer, at: y * stride + x * step, step: step)
                    }
                    func inside(_ x: Int, _ y: Int) -> Bool {
                        x >= x0 && y >= y0 && x < x1 && y < y1 && member[offset(x, y)]
                    }
                    func column(_ index: Int) -> Int { x0 + index % spanWidth }
                    func row(_ index: Int) -> Int { y0 + index / spanWidth }
                    /// The field, or the outside of the field, meets this side of a pixel.
                    func exposed(_ x: Int, _ y: Int) -> Bool {
                        x < x0 || y < y0 || x >= x1 || y >= y1 || sample(x, y) == surface
                    }
                    func corner(_ x: Int, _ y: Int) -> Bool {
                        let north = exposed(x, y - 1), south = exposed(x, y + 1)
                        let west = exposed(x - 1, y), east = exposed(x + 1, y)
                        return (north && west) || (north && east) || (south && west) || (south && east)
                    }
                    func apart(_ paint: UInt32) -> Int {
                        abs(Int(paint & 0xff) - Int(surface & 0xff))
                            + abs(Int((paint >> 8) & 0xff) - Int((surface >> 8) & 0xff))
                            + abs(Int((paint >> 16) & 0xff) - Int((surface >> 16) & 0xff))
                    }
                    var bands: [(Int, Int)] = []
                    for line in lines {
                        let top = max(y0, Int(line.minY.rounded(.down)))
                        let bottom = min(y1, Int(line.maxY.rounded(.up)))
                        if top < bottom { bands.append((top, bottom)) }
                    }
                    var parts: [[Int]] = []
                    var openPart: [Bool] = []
                    for y in y0..<y1 {
                        for x in x0..<x1 {
                            let start = offset(x, y)
                            guard sample(x, y) != surface, !seen[start] else { continue }
                            var stack = [(x, y)]
                            seen[start] = true
                            var indexes: [Int] = []
                            while let (cx, cy) = stack.popLast() {
                                indexes.append(offset(cx, cy))
                                for (dx, dy) in directions {
                                    let nx = cx + dx, ny = cy + dy
                                    guard nx >= x0, ny >= y0, nx < x1, ny < y1 else { continue }
                                    let next = offset(nx, ny)
                                    guard sample(nx, ny) != surface, !seen[next] else { continue }
                                    seen[next] = true
                                    stack.append((nx, ny))
                                }
                            }
                            let filled = Set(indexes)
                            let interior = indexes.contains { index in
                                let lx = column(index), ly = row(index)
                                return directions.allSatisfy { dx, dy in
                                    let nx = lx + dx, ny = ly + dy
                                    return nx >= x0 && ny >= y0 && nx < x1 && ny < y1 && filled.contains(offset(nx, ny))
                                }
                            }
                            parts.append(indexes)
                            openPart.append(!interior)
                        }
                    }
                    func onLine(_ indexes: [Int], _ band: (Int, Int)) -> Bool {
                        indexes.contains { row($0) >= band.0 && row($0) < band.1 }
                    }
                    func closest(_ indexes: [Int], _ band: (Int, Int)) -> Int {
                        var best = Int.max
                        for index in indexes where row(index) >= band.0 && row(index) < band.1 {
                            best = min(best, apart(sample(column(index), row(index))))
                        }
                        return best
                    }
                    /// Paint with nothing inside it is a character when no other such paint on its
                    /// character lines is closer to the field color. A tie stays a character.
                    func character(_ ordinal: Int) -> Bool {
                        let indexes = parts[ordinal]
                        let touched = bands.filter { onLine(indexes, $0) }
                        guard !touched.isEmpty else { return false }
                        for band in touched {
                            let mine = closest(indexes, band)
                            for other in openPart.indices where openPart[other] && other != ordinal && onLine(parts[other], band) {
                                if closest(parts[other], band) < mine { return false }
                            }
                        }
                        return true
                    }
                    let unframed = regions.count + 1
                    var partOf = [Int](repeating: -1, count: span)
                    var ownsPart = [Bool](repeating: false, count: parts.count)
                    /// A button frame names the control under its center. Paint at that same
                    /// distance shares the frame. A padded frame therefore does not take a
                    /// neighboring control, and paint in no frame stays one group.
                    var claimed: [Set<Int>] = []
                    func covered(_ x: Int, _ y: Int) -> Set<Int> {
                        let ordinal = partOf[offset(x, y)]
                        var hits: Set<Int> = []
                        for (index, owners) in claimed.enumerated() where owners.contains(ordinal) {
                            hits.insert(index + 1)
                        }
                        if hits.isEmpty { hits.insert(unframed) }
                        return hits
                    }
                    var nextControl = 0
                    for ordinal in parts.indices {
                        let indexes = parts[ordinal]
                        var owns = false
                        var owning: [UInt32] = []
                        if openPart[ordinal] {
                            owns = !character(ordinal)
                        } else {
                            for index in indexes { member[index] = true }
                            var buckets: [UInt32: [Int]] = [:]
                            for index in indexes {
                                buckets[sample(column(index), row(index)), default: []].append(index)
                            }
                            for (paint, cells) in buckets {
                                var west = false, east = false, north = false, south = false
                                var exit: UInt32?
                                var oneExit = true
                                var thick = false
                                for index in cells {
                                    let lx = column(index), ly = row(index)
                                    var surrounded = true
                                    for (dx, dy) in directions {
                                        let nx = lx + dx, ny = ly + dy
                                        let same = inside(nx, ny) && sample(nx, ny) == paint
                                        if !same { surrounded = false }
                                        if same { continue }
                                        if inside(nx, ny) {
                                            let other = sample(nx, ny)
                                            if let exit, exit != other { oneExit = false } else { exit = other }
                                            continue
                                        }
                                        if dx < 0 { west = true }
                                        if dx > 0 { east = true }
                                        if dy < 0 { north = true }
                                        if dy > 0 { south = true }
                                    }
                                    if surrounded { thick = true }
                                }
                                let enclosed = !west && !east && !north && !south && exit != nil && oneExit
                                if (thick && ((west && east) || (north && south))) || enclosed {
                                    owns = true
                                    owning.append(paint)
                                }
                            }
                            for index in indexes { member[index] = false }
                        }
                        guard owns else { continue }
                        var chosen = indexes
                        if !openPart[ordinal] {
                            var box: (Int, Int, Int, Int)?
                            var restrict = true
                            for paint in owning {
                                var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
                                var found = false
                                for index in indexes {
                                    let lx = column(index), ly = row(index)
                                    guard sample(lx, ly) == paint, corner(lx, ly) else { continue }
                                    found = true
                                    minX = min(minX, lx)
                                    minY = min(minY, ly)
                                    maxX = max(maxX, lx)
                                    maxY = max(maxY, ly)
                                }
                                if !found { restrict = false; break }
                                if let current = box {
                                    box = (min(current.0, minX), min(current.1, minY), max(current.2, maxX), max(current.3, maxY))
                                } else {
                                    box = (minX, minY, maxX, maxY)
                                }
                            }
                            if restrict, let box {
                                chosen = indexes.filter {
                                    let lx = column($0), ly = row($0)
                                    return lx >= box.0 && ly >= box.1 && lx <= box.2 && ly <= box.3
                                }
                            }
                        }
                        nextControl += 1
                        let id = nextControl
                        ownsPart[ordinal] = true
                        for index in chosen {
                            control[index] = id
                            partOf[index] = ordinal
                        }
                        if chosen.contains(offset(px, py)) { return true }
                    }
                    claimed = regions.map { region in
                        guard region.width > 0, region.height > 0 else { return Set<Int>() }
                        var best = CGFloat.greatestFiniteMagnitude
                        var which = Set<Int>()
                        for ordinal in parts.indices where ownsPart[ordinal] {
                            for index in parts[ordinal] {
                                let x = CGFloat(column(index)) + 0.5
                                let y = CGFloat(row(index)) + 0.5
                                guard region.intersects(CGRect(x: x - 0.5, y: y - 0.5, width: 1, height: 1)) else { continue }
                                let dist = (x - region.midX) * (x - region.midX) + (y - region.midY) * (y - region.midY)
                                if dist < best {
                                    best = dist
                                    which = [ordinal]
                                } else if dist == best {
                                    which.insert(ordinal)
                                }
                            }
                        }
                        return which
                    }
                    if sample(px, py) == surface {
                        func side(_ dx: Int, _ dy: Int) -> Set<Int>? {
                            var x = px + dx, y = py + dy
                            while x >= x0 && y >= y0 && x < x1 && y < y1 {
                                if sample(x, y) != surface {
                                    guard control[offset(x, y)] != 0 else { return nil }
                                    return covered(x, y)
                                }
                                x += dx
                                y += dy
                            }
                            return nil
                        }
                        let west = side(-1, 0), east = side(1, 0)
                        let north = side(0, -1), south = side(0, 1)
                        if let west, let east, !west.intersection(east).isEmpty { return true }
                        if let north, let south, !north.intersection(south).isEmpty { return true }
                    }
                }
                return false
            }
        }

        private static func owned(_ raw: UnsafeMutableRawPointer?) -> CFTypeRef? {
            guard let raw else { return nil }
            return Unmanaged<CFTypeRef>.fromOpaque(raw).takeRetainedValue()
        }

        private static func attribute(_ element: CFTypeRef, _ name: CFString, copy: CopyFn) -> CFTypeRef? {
            var value: CFTypeRef?
            guard copy(element, name, &value) == .success else { return nil }
            return value
        }

        private static func role(of element: CFTypeRef, copy: CopyFn) -> String? {
            attribute(element, kAXRoleAttribute as CFString, copy: copy) as? String
        }

        private static func frame(of element: CFTypeRef, copy: CopyFn) -> CGRect? {
            guard let position = attribute(element, kAXPositionAttribute as CFString, copy: copy),
                  CFGetTypeID(position) == AXValueGetTypeID(),
                  let sizeValue = attribute(element, kAXSizeAttribute as CFString, copy: copy),
                  CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
            var origin = CGPoint.zero
            var size = CGSize.zero
            guard AXValueGetValue(unsafeBitCast(position, to: AXValue.self), .cgPoint, &origin),
                  AXValueGetValue(unsafeBitCast(sizeValue, to: AXValue.self), .cgSize, &size),
                  size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
            return CGRect(origin: origin, size: size)
        }

        private static func elements(_ element: CFTypeRef, _ name: String, copy: CopyFn? = nil) -> [CFTypeRef] {
            let read = copy ?? api?.copy
            guard let read, let value = attribute(element, name as CFString, copy: read),
                  CFGetTypeID(value) == CFArrayGetTypeID() else { return [] }
            return value as? [CFTypeRef] ?? []
        }

        private static func choose(_ list: [CFTypeRef], window: CGRect?, copy: CopyFn) -> (element: CFTypeRef, frame: CGRect)? {
            let framed = list.compactMap { element -> (element: CFTypeRef, frame: CGRect)? in
                guard let rect = frame(of: element, copy: copy) else { return nil }
                return (element, rect)
            }
            guard let window else { return framed.first }
            let close: (CGFloat, CGFloat) -> Bool = { abs($0 - $1) <= 4 }
            if let exact = framed.first(where: {
                close($0.frame.minX, window.minX) && close($0.frame.minY, window.minY)
                    && close($0.frame.width, window.width) && close($0.frame.height, window.height)
            }) { return exact }
            return framed
                .filter { close($0.frame.width, window.width) && close($0.frame.height, window.height) }
                .min { lhs, rhs in
                    hypot(lhs.frame.minX - window.minX, lhs.frame.minY - window.minY)
                        < hypot(rhs.frame.minX - window.minX, rhs.frame.minY - window.minY)
                }
        }
    }

    /// Views the application added in this process. `addSubview` records each root. A later
    /// hit test uses the frames the application has now, including a control that moved.
    private final class WeakView {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    private final class ApplicationViewTracker {
        static let shared = ApplicationViewTracker()
        /// Newest root last. An earlier hierarchy can still be alive; the application that
        /// just added a view is the one under the point.
        private var order: [WeakView] = []
        private var installed = false
        private var implementation: IMP?

        func install() {
            guard !installed else { return }
            let cls: AnyClass = NSView.self
            let selector = #selector(NSView.addSubview(_:))
            guard let method = class_getInstanceMethod(cls, selector) else { return }
            let original = method_getImplementation(method)
            typealias Add = @convention(c) (AnyObject, Selector, NSView) -> Void
            let block: @convention(block) (AnyObject, NSView) -> Void = { object, child in
                unsafeBitCast(original, to: Add.self)(object, selector, child)
                guard let view = object as? NSView else { return }
                var root = view
                while let parent = root.superview { root = parent }
                ApplicationViewTracker.shared.note(root)
            }
            let added = imp_implementationWithBlock(block)
            implementation = added
            method_setImplementation(method, added)
            installed = true
        }

        func note(_ root: NSView) {
            order.removeAll { $0.view == nil || $0.view === root }
            order.append(WeakView(root))
        }

        func surface(at point: CGPoint, window: CGRect?) -> ApplicationSurface? {
            if let reported = hitWindow(at: point, window: window) { return reported }
            let matches = order.compactMap(\.view).filter { root in
                guard root.superview == nil, root.window == nil, containsFieldAndButton(root) else { return false }
                if let window { return root.frame == window }
                return root.frame.contains(point)
            }
            guard let root = matches.last, let hit = root.hitTest(point) else { return nil }
            return kind(of: hit)
        }

        private func hitWindow(at point: CGPoint, window: CGRect?) -> ApplicationSurface? {
            guard NSApp != nil else { return nil }
            for candidate in NSApp.windows {
                if let window {
                    guard candidate.frame == window else { continue }
                } else if !candidate.frame.contains(point) {
                    continue
                }
                let local = candidate.convertPoint(fromScreen: point)
                guard let content = candidate.contentView, let hit = content.hitTest(local),
                      containsFieldAndButton(content) else { continue }
                if let kind = kind(of: hit) { return kind }
            }
            return nil
        }

        private func containsFieldAndButton(_ root: NSView) -> Bool {
            var field = false
            var button = false
            func walk(_ view: NSView, _ depth: Int) {
                if view is NSButton { button = true }
                if view is NSTextField { field = true }
                guard depth < 8, !(field && button) else { return }
                for child in view.subviews { walk(child, depth + 1) }
            }
            walk(root, 0)
            return field && button
        }

        private func kind(of view: NSView) -> ApplicationSurface? {
            var node: NSView? = view
            var field = false
            while let current = node {
                if current is NSButton { return .button }
                if current is NSTextField { field = true }
                node = current.superview
            }
            return field ? .field : nil
        }
    }

    /// The button is painted inside the editor when its frame lies inside the editor and is not
    /// the editor's own frame. A wrapper that contains the editor is not this frame. A missing
    /// frame is not a painted button.
    static func paintedButtonOwnsPoint(point: CGPoint?, editorFrame: CGRect?, buttonFrame: CGRect?) -> Bool {
        guard let point, let buttonFrame, let editorFrame,
              buttonFrame.width > 0, buttonFrame.height > 0,
              buttonFrame.width.isFinite, buttonFrame.height.isFinite,
              editorFrame.width > 0, editorFrame.height > 0,
              editorFrame.width.isFinite, editorFrame.height.isFinite,
              point.x.isFinite, point.y.isFinite,
              editorFrame.contains(buttonFrame), !buttonFrame.contains(editorFrame),
              buttonFrame.contains(point) else { return false }
        return true
    }

    /// The painted control owns the point when its own frame contains it. A wrapper that
    /// contains the editor owns an in-editor point only when the application reports the
    /// button. No report leaves that point on the field. This does not construct a rectangle.
    static func buttonOwnsPaintedPoint(point: CGPoint?, editorFrame: CGRect?, buttonFrame: CGRect?,
                                       received: ApplicationSurface? = nil) -> Bool {
        if paintedButtonOwnsPoint(point: point, editorFrame: editorFrame, buttonFrame: buttonFrame) {
            return true
        }
        guard let point, let editorFrame, let buttonFrame,
              buttonFrame.contains(editorFrame), !editorFrame.contains(buttonFrame),
              pointOnEditableSurface(point, editorFrame) else { return false }
        let surface = received ?? ApplicationHit.surface(at: point)
        return surface == .button
    }

    /// Whether the wrapping button, not the field, owns this tap. A painted control inside the
    /// editor owns a point in its frame. A wrapper owns an in-editor point only when the
    /// application reports the button. Any other point inside the editor frame is the editable
    /// surface. A point inside the button frame and outside the editor is the button's
    /// affordance. With no frame, a button that lists `AXPress` does not own a hit that stayed
    /// on the field. A button that does not list the press is the preserved affordance.
    static func wrappingButtonOwnsTap(listsPress: Bool, point: CGPoint?, editorFrame: CGRect?,
                                      buttonFrame: CGRect?,
                                      received: ApplicationSurface? = nil) -> Bool {
        if buttonOwnsPaintedPoint(point: point, editorFrame: editorFrame, buttonFrame: buttonFrame,
                                  received: received) {
            return true
        }
        if pointOnEditableSurface(point, editorFrame) { return false }
        if let point, let buttonFrame,
           buttonFrame.width > 0, buttonFrame.height > 0,
           buttonFrame.width.isFinite, buttonFrame.height.isFinite,
           point.x.isFinite, point.y.isFinite, buttonFrame.contains(point) { return true }
        return !listsPress
    }

    /// Ownership after a frame read at the verified click. A failed read, including
    /// `.cannotComplete` for the size, keeps the decision the successful read already made.
    /// A successful read uses the frame it returned. This does not read an action list.
    static func buttonOwnershipAfterFrameRead(kept: Bool, listsPress: Bool, point: CGPoint?,
                                              editorFrame: CGRect?, buttonFrame: CGRect?,
                                              received: ApplicationSurface? = nil) -> Bool {
        guard let buttonFrame else { return kept }
        return wrappingButtonOwnsTap(listsPress: listsPress, point: point,
                                     editorFrame: editorFrame, buttonFrame: buttonFrame,
                                     received: received)
    }

    /// The nearest ordinary `AXButton` strictly after the editor and strictly before `limit`.
    /// Plain `AXButton` is not a pointer role. A popup read as present is a pointer and is not
    /// ordinary. Absent and unreadable popups keep the known button role. `pointerRole` and
    /// `popup` are values already read. This does not read an action list.
    static func ordinaryEnclosingButton(roles: [String?], editorIndex: Int, limit: Int,
                                        pointerRole: (Int) -> Bool,
                                        popup: (Int) -> PopupCapability) -> Int? {
        let end = min(limit, roles.count)
        guard editorIndex >= 0, editorIndex + 1 < end else { return nil }
        for index in (editorIndex + 1)..<end {
            guard roles[index] == "AXButton", !pointerRole(index), popup(index) != .present else { continue }
            return index
        }
        return nil
    }

    /// Where a verified web click goes. `roles` is the hit path, leaf first, without the window.
    /// Plain `AXButton` is not a pointer role, and a list that lacks `AXPress` or came back
    /// `.cannotComplete` does not make it one. `pointerRole` and `popup` are the attributes
    /// already read. An ordinary button that encloses the editor takes the click, including when
    /// the hit is that editor and when a more distant non-pointer route would have won. A point
    /// inside the editor frame keeps the route, or the editor when the route found nothing,
    /// unless a painted control contains the point. That frame is read from `elementFrame`.
    /// A wrapping frame does not invent a control. The application report in `received` selects
    /// the button when it says the button received the point. A pointer route is kept. No such
    /// button keeps the verified hit.
    static func verifiedWebClickTarget(roles: [String?], routed: Int?, hitIndex: Int, editorIndex: Int?,
                                       pointerRole: (Int) -> Bool,
                                       popup: (Int) -> PopupCapability,
                                       point: CGPoint? = nil,
                                       editorFrame: CGRect? = nil,
                                       elementFrame: ((Int) -> CGRect?)? = nil,
                                       received: ApplicationSurface? = nil) -> Int {
        if let editorIndex, hitIndex == editorIndex, pointOnEditableSurface(point, editorFrame) {
            if routed.map(pointerRole) != true, let elementFrame,
               let painted = ordinaryEnclosingButton(roles: roles, editorIndex: editorIndex,
                                                    limit: roles.count, pointerRole: pointerRole,
                                                    popup: popup),
               buttonOwnsPaintedPoint(point: point, editorFrame: editorFrame,
                                      buttonFrame: elementFrame(painted), received: received) {
                return painted
            }
            return routed ?? hitIndex
        }
        if let routed {
            if !pointerRole(routed), let editorIndex,
               let button = ordinaryEnclosingButton(roles: roles, editorIndex: editorIndex, limit: routed,
                                                    pointerRole: pointerRole, popup: popup) {
                return button
            }
            return routed
        }
        if let editorIndex,
           let button = ordinaryEnclosingButton(roles: roles, editorIndex: editorIndex, limit: roles.count,
                                                pointerRole: pointerRole, popup: popup) {
            return button
        }
        return hitIndex
    }

    /// The element a press runs on once `route` has stopped. An enclosing cell that does not itself take the press
    /// yields to the earlier element whose popup read failed. A cell that takes the press, and any target that is
    /// not that cell, keeps the routed element, so a readable checkbox or button still handles its own label.
    /// `routedCellOrUnknown` is that yield without the Mail gate. The caller sets it when the routed role is
    /// `AXCell`, or when the role is unknown and no successful read has already established a non-cell role.
    /// A role already read as `AXButton` or `AXCheckBox` is not discarded by a later failure, so this stays
    /// false and the routed control keeps the press. `routedCellTakesPress` says whether that possible cell
    /// takes its own press.
    static func routedPress(routed: Int, held: Int?, routedIsCell: Bool, routedTakesPress: Bool,
                            routedCellOrUnknown: Bool = false,
                            routedCellTakesPress: Bool = false) -> Int {
        if routedIsCell, !routedTakesPress, let held, held < routed { return held }
        if routedCellOrUnknown, !routedCellTakesPress, let held, held < routed { return held }
        return routed
    }

    /// The proof a missing scoped adapter is re-acquired on, the same one a share's start takes: two samples of the
    /// exact window match, a pause apart, that agree, each read only while the share is still current. A missing,
    /// changed or late sample gives nothing, and a later tap tries again.
    @MainActor
    static func stableMatch<Element>(sample: () -> Element?, same: (Element, Element) -> Bool,
                                     current: () -> Bool, pause: () async -> Void) async -> Element? {
        guard current(), let first = sample(), current() else { return nil }
        await pause()
        guard current(), let second = sample(), current(), same(first, second) else { return nil }
        return second
    }

    /// A scoped tap or wheel point the host can act on: finite and inside the half-open picture on both axes (a
    /// point at 1.0 is past the last pixel).
    static func usablePoint(x: Double, y: Double) -> Bool {
        x.isFinite && y.isFinite && (0..<1).contains(x) && (0..<1).contains(y)
    }

    /// The scoped input rate limit. Only an event it admits moves `last`: a point the host cannot use is refused
    /// first, so it never delays the next usable tap, while usable events keep their spacing.
    static func admit(x: Double, y: Double, now: TimeInterval, last: inout TimeInterval,
                      spacing: TimeInterval) -> Bool {
        guard usablePoint(x: x, y: y), now - last >= spacing else { return false }
        last = now
        return true
    }

    /// A charged tap the destination then refused because its point is outside what it may act on (the strict frame:
    /// a point at 0 maps onto the window's leading edge) gives its charge back, so it does not delay the next usable
    /// tap; only while no later tap has been charged since, so the limit between usable taps holds.
    static func refund(last: inout TimeInterval, charged: TimeInterval, previous: TimeInterval) {
        if last == charged { last = previous }
    }

    /// The gate a row selection passes immediately before its write, or before accepting a row already selected:
    /// the pointer gate's checks that apply to one Accessibility write into the shared window. No event is posted, so
    /// posting access is not asked; the window must be focused unless this tap has just focused it (activation
    /// completes asynchronously, and the write goes to the verified container either way).
    static func rowWriteGate(allowsAction: Bool, trusted: Bool, secureInput: Bool, launchMatches: Bool,
                             windowFocused: Bool, justFocused: Bool, pointInside: Bool, uncovered: Bool,
                             hit: Hit) -> Gate {
        Gate(allowsAction: allowsAction, trusted: trusted, secureInput: secureInput, postEventAccess: true,
             launchMatches: launchMatches, frontmost: true, windowFocused: windowFocused || justFocused,
             pointInside: pointInside, uncovered: uncovered, targetAtPoint: hit.coversTarget,
             targetInWindow: hit.inWindow, unprotected: hit.unprotected, ownerMatches: hit.ownerMatches)
    }

    /// Not on the frame's edge. `CGRect.contains` includes the minimum edges.
    static func strictlyInside(_ point: CGPoint, _ frame: CGRect) -> Bool {
        guard frame.width > 0, frame.height > 0, frame.width.isFinite, frame.height.isFinite,
              point.x.isFinite, point.y.isFinite, frame.minX.isFinite, frame.minY.isFinite else { return false }
        return point.x > frame.minX && point.x < frame.maxX && point.y > frame.minY && point.y < frame.maxY
    }

    static func leadInPoint(to point: CGPoint, within frame: CGRect) -> CGPoint? {
        let left = CGPoint(x: point.x - 1, y: point.y)
        if strictlyInside(left, frame) { return left }
        let right = CGPoint(x: point.x + 1, y: point.y)
        return strictlyInside(right, frame) ? right : nil
    }

    /// Some web portals expose their item frame but hit-test as the containing document or menu.
    /// A distinct control's hit cannot be overridden by the previous target's geometry.
    static func coarseHitCoversTarget(role: String?, frame: CGRect?, at point: CGPoint,
                                      hitIsAncestor: () -> Bool) -> Bool {
        guard role == "AXWebArea" || role == "AXMenu", let frame, !frame.isEmpty, !frame.isInfinite,
              frame.insetBy(dx: -hitSlop, dy: -hitSlop).contains(point) else { return false }
        return hitIsAncestor()
    }

    static func postAfterLeadIn(leadIn: () -> Void, canPress: () -> Bool, press: () -> Void) -> Bool {
        leadIn()
        guard canPress() else { return false }
        press()
        return true
    }

    struct Cover: Equatable {
        var rect: CGRect
        var alpha: Double
        var owner: String?
        var windowID: UInt32
        var pid: Int32?
        var layer: Int?
        var sharingState: UInt32?
        init(rect: CGRect, alpha: Double, owner: String? = nil, windowID: UInt32 = 0, pid: Int32? = nil,
             layer: Int? = nil, sharingState: UInt32? = nil) {
            self.rect = rect
            self.alpha = alpha
            self.owner = owner
            self.windowID = windowID
            self.pid = pid
            self.layer = layer
            self.sharingState = sharingState
        }

        func isNonblockingNotificationCenter(
            sharedWindowID: CGWindowID, displayFrames: @autoclosure () -> [CGRect],
            runningBundle: (Int32) -> (id: String?, path: String)?,
            mouseDownWindow: () -> Int?
        ) -> Bool {
            // The fullscreen, non-shareable layer 23 window can appear above apps even
            // when mouse-down passes through it. Require the exact live destination.
            guard windowID != 0, sharedWindowID != 0, let pid, pid > 0,
                  layer == 23, sharingState == CGWindowSharingType.none.rawValue,
                  displayFrames().contains(rect),
                  let bundle = runningBundle(pid), bundle.id == "com.apple.notificationcenterui",
                  bundle.path == "/System/Library/CoreServices/NotificationCenter.app" else { return false }
            return mouseDownWindow() == Int(sharedWindowID)
        }
    }

    /// Menu bar, cursor and the Dock's full-screen hit window. They sit above every window in
    /// `optionOnScreenAboveWindow`, but a point in a display's visible frame is not under them.
    static let systemChromeOwners: Set<String> = ["Dock", "Window Server"]

    /// A window above the shared window covers `point`. An unreadable list fails closed.
    /// Dock and Window Server chrome do not cover a point that is already in a visible frame.
    static func occluded(_ point: CGPoint, by covers: [Cover], unreadable: Bool, visibleFrames: [CGRect] = [],
                         curtains: [DarkenFacts.RaisedCurtain] = [],
                         nonblockingNotificationCenter: (Cover) -> Bool = { _ in false }) -> Bool {
        if unreadable || !point.x.isFinite || !point.y.isFinite { return true }
        let inVisible = visibleFrames.contains { $0.width > 0 && $0.height > 0 && $0.contains(point) }
        return covers.contains { cover in
            guard cover.alpha > 0, cover.rect.contains(point) else { return false }
            if DarkenFacts.isExactRaisedCurtain(windowID: cover.windowID, pid: cover.pid, curtains: curtains) { return false }
            if inVisible, let owner = cover.owner, systemChromeOwners.contains(owner) { return false }
            return !nonblockingNotificationCenter(cover)
        }
    }

    enum Refusal: String, Equatable {
        case denied
        case untrusted
        case secureInput
        case noPostAccess
        case launchMismatch
        case notFrontmost
        case unfocused
        case outside
        case occluded
        case foreign
        case protectedContent
        case notInWindow
        case missingTarget
    }

    struct Hit: Equatable {
        var ownerMatches: Bool
        var unprotected: Bool
        var inWindow: Bool
        var coversTarget: Bool
    }

    struct Gate: Equatable {
        var allowsAction: Bool
        var trusted: Bool
        var secureInput: Bool
        var postEventAccess: Bool
        var launchMatches: Bool
        var frontmost: Bool
        var windowFocused: Bool
        var pointInside: Bool
        var uncovered: Bool
        var targetAtPoint: Bool
        var targetInWindow: Bool
        var unprotected: Bool
        var ownerMatches: Bool
    }

    static func isAgent(from value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        guard let string = value as? String else { return false }
        return ["1", "true", "yes"].contains(string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func uniqueWindow<Element>(bundleID: String?, windowID: CGWindowID,
                                      sameFrameIDs: [CGWindowID?], candidates: [Element]) -> Element? {
        guard bundleID?.isEmpty == false, sameFrameIDs == [windowID], candidates.count == 1 else { return nil }
        return candidates.first
    }

    static func permitsPanelRouting(bundleID: String?, accessory: Bool, agent: Bool, floatingWindow: Bool,
                                    noAXWindows: Bool = false) -> Bool {
        bundleID?.isEmpty == false && (accessory || agent || floatingWindow || noAXWindows)
    }

    static func panelRefusal(_ gate: Gate, eligible: Bool) -> Refusal? {
        var panel = gate
        panel.frontmost = gate.frontmost || eligible
        panel.windowFocused = gate.windowFocused || eligible
        return refusal(panel)
    }

    static func refusal(_ gate: Gate) -> Refusal? {
        if !gate.allowsAction { return .denied }
        if !gate.trusted { return .untrusted }
        if gate.secureInput { return .secureInput }
        if !gate.postEventAccess { return .noPostAccess }
        if !gate.launchMatches { return .launchMismatch }
        if !gate.frontmost { return .notFrontmost }
        if !gate.windowFocused { return .unfocused }
        if !gate.pointInside { return .outside }
        if !gate.uncovered { return .occluded }
        if !gate.ownerMatches { return .foreign }
        if !gate.unprotected { return .protectedContent }
        if !gate.targetInWindow { return .notInWindow }
        if !gate.targetAtPoint { return .missingTarget }
        return nil
    }

    /// How a fallback target relates to text. `writable` already takes text and keeps the two-point slop.
    /// `focusOnly` can take focus before its value is writable, and the point has to lie in the real frame.
    enum EditorHit: Equatable { case none, writable, focusOnly }

    /// Whether a fallback element may take a native press. A focus-only field one point outside its frame
    /// can still be the search hit because of the two-point slop, and that candidate is not pressed.
    /// A writable control, and anything that is not an editor, keeps the slop the search already applied.
    static func pressDiscoveredEditor(editor: EditorHit, pointInsideFrame: Bool) -> Bool {
        editor != .focusOnly || pointInsideFrame
    }

    /// The second classification is `classified`. Nil means that read did not finish: the search
    /// hit's own editor and frame stand, so a failed read is not an ordinary control. A focus-only
    /// field outside its frame is not pressed. A writable control keeps the two-point slop.
    static func pressClassifiedFallback(searched: EditorHit, searchedInside: Bool,
                                        classified: EditorHit?, classifiedInside: Bool?) -> Bool {
        if let classified, let classifiedInside {
            return pressDiscoveredEditor(editor: classified, pointInsideFrame: classifiedInside)
        }
        return pressDiscoveredEditor(editor: searched, pointInsideFrame: searchedInside)
    }

    /// The geometric fallback names the field it is about to press. A control that is not an editor
    /// does not become one because the search passed through a field.
    static func fallbackEditorIdentified(editor: EditorHit) -> Bool {
        editor == .writable || editor == .focusOnly
    }

    /// Whether `findActionable` may choose this frame. Descendants are still searched through the slop.
    /// A pressable control and a control that already takes text keep that slop. A focus-only field does
    /// not: a point outside its real frame is not edited through that path.
    static func fallbackHit(point: CGPoint, frame: CGRect, press: Bool, editor: EditorHit) -> Bool {
        guard frame.width > 0, frame.height > 0, frame.width.isFinite, frame.height.isFinite,
              point.x.isFinite, point.y.isFinite else { return false }
        if editor == .focusOnly && !press { return frame.contains(point) }
        guard press || editor == .writable else { return false }
        return frame.insetBy(dx: -hitSlop, dy: -hitSlop).contains(point)
    }

    struct SearchNode {
        var id: Int
        var ownerMatches: Bool
        var unprotected: Bool
        var supportsPress: Bool
        var frame: CGRect?
        var children: [SearchNode]
        var editor: EditorHit = .none
    }

    /// The smallest pressable node under `point`. Same budget and pruning as `findActionable`:
    /// depth, node count, time, a frame that misses the point, a foreign owner, protected content.
    /// The root itself is never the target. A focus-only field uses `fallbackHit`.
    static func findPressable(at point: CGPoint, in root: SearchNode, hasTime: (Int) -> Bool = { _ in true }) -> SearchNode? {
        var best: (node: SearchNode, area: CGFloat)?
        var visited = 0
        func usable(_ rect: CGRect?) -> CGRect? {
            guard let rect, rect.width > 0, rect.height > 0,
                  rect.width.isFinite, rect.height.isFinite else { return nil }
            return rect
        }
        func walk(_ node: SearchNode, depth: Int) {
            guard admit(depth: depth, visited: visited, hasTime: hasTime(visited)) else { return }
            visited += 1
            guard branchAllowed(ownerMatches: node.ownerMatches, unprotected: node.unprotected) else { return }
            if let rect = usable(node.frame) {
                guard rect.insetBy(dx: -hitSlop, dy: -hitSlop).contains(point) else { return }
                if depth > 0, fallbackHit(point: point, frame: rect, press: node.supportsPress, editor: node.editor) {
                    let area = rect.width * rect.height
                    if best == nil || area < best!.area { best = (node, area) }
                }
            }
            for child in node.children {
                guard admit(depth: depth + 1, visited: visited, hasTime: hasTime(visited)) else { return }
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 0)
        return best?.node
    }
}

/// The popup click shares the HID idle clock with the user's mouse. A mouse event dated inside
/// the click window is ours only while the cursor is still on the click. In that case the
/// user's pre-click time stands for the mouse class.
enum AppShareOwnHID {
    struct Click: Equatable {
        var userMouseAt: TimeInterval
        var t0: TimeInterval
        var t1: TimeInterval
        var point: CGPoint
    }

    private(set) static var click: Click?

    static func userMouseTime(age: TimeInterval, now: TimeInterval) -> TimeInterval {
        guard age.isFinite, now.isFinite else { return -.infinity }
        return now - age
    }

    static func record(userMouseAt: TimeInterval, from t0: TimeInterval, to t1: TimeInterval, at point: CGPoint) {
        click = Click(userMouseAt: userMouseAt, t0: t0, t1: t1, point: point)
    }

    /// The mouse-class age, with this click taken out when the cursor has not left its point. While the
    /// wheel holds the pointer parked, `cursor` is that lease's home: the warp moved it, not the user.
    static func adjust(mouseAge: TimeInterval, now: TimeInterval, cursor: CGPoint?) -> TimeInterval {
        guard let click, mouseAge.isFinite, now.isFinite else { return mouseAge }
        let dated = now - mouseAge
        guard dated >= click.t0, dated <= click.t1 + ScopedWheelScroll.clickSlack,
              let cursor, ScopedWheelScroll.near(cursor, click.point, slop: ScopedWheelScroll.anchorSlop)
        else { return mouseAge }
        let userAge = now - click.userMouseAt
        guard userAge.isFinite, userAge >= 0 else { return mouseAge }
        return userAge
    }
}

/// Posts the verified click. Web tracking posts a HID-level click so Chromium sees pointerdown.
/// A native click goes to the session tap, where the window server routes it to the window under
/// the point. Finder and TextEdit drop every event addressed to their process, even an `NSEvent`
/// that carries the window number, so `postToPid` never reached them. The pointer is put back
/// after the click.
enum ScopedPopupClickPoster {
    /// Raise and activate the window before posting: a window that is not key or frontmost drops
    /// the click. The check runs after activation, which is what can change its answer.
    static func activateThenPost(activate: () -> Void, canPress: () -> Bool, post: () -> Bool) -> Bool {
        activate()
        guard canPress() else { return false }
        return post()
    }

    /// The down and up of a native click at the verified point, their window fields set. The
    /// window server assigns the window at the session tap; the fields name the shared one.
    static func nativeEvents(button: CGMouseButton, count: Int64, at point: CGPoint,
                             windowID: UInt32, source: CGEventSource?) -> [CGEvent] {
        let right = button == .right
        func event(_ type: CGEventType) -> CGEvent? {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                      mouseCursorPosition: point, mouseButton: button) else { return nil }
            event.flags = []
            event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button.rawValue))
            event.setIntegerValueField(.mouseEventClickState, value: count)
            event.setIntegerValueField(.mouseEventNumber, value: 0)
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(windowID))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(windowID))
            return event
        }
        return [event(right ? .rightMouseDown : .leftMouseDown),
                event(right ? .rightMouseUp : .leftMouseUp)].compactMap { $0 }
    }

    /// Where to put the pointer back after a click: home only when the click moved it, it is still
    /// where the click left it, and no button is down. Nil leaves it: the user has it now.
    static func pointerHomeAfterClick(home: CGPoint?, clicked: CGPoint, current: CGPoint?,
                                      buttonsDown: Bool) -> CGPoint? {
        guard let home, let current, !buttonsDown,
              ScopedWheelScroll.near(current, clicked, slop: ScopedWheelScroll.strandSlop),
              !ScopedWheelScroll.near(home, clicked, slop: ScopedWheelScroll.strandSlop) else { return nil }
        return home
    }

    static func click(pid: pid_t, windowID: UInt32, at point: CGPoint, within frame: CGRect,
                      button: CGMouseButton, count: Int64, webTracking: Bool, canPress: () -> Bool,
                      buttonsDown: () -> Bool = { false },
                      activate: () -> Void = {}) -> Bool {
        guard pid > 0, windowID > 0 else { return false }
        let right = button == .right
        if !webTracking {
            return activateThenPost(activate: activate, canPress: canPress) {
                guard let source = CGEventSource(stateID: .hidSystemState) else { return false }
                source.localEventsSuppressionInterval = ScopedWheelScroll.warpSuppression
                let home = CGEvent(source: nil)?.location
                let events = nativeEvents(button: button, count: count, at: point,
                                          windowID: windowID, source: source)
                guard events.count == 2 else { return false }
                for event in events { event.post(tap: .cgSessionEventTap) }
                let current = CGEvent(source: nil)?.location
                if let restore = pointerHomeAfterClick(home: home, clicked: point, current: current,
                                                       buttonsDown: buttonsDown()) {
                    _ = ScopedWheelScroll.warp(to: restore, source: source)
                }
                return true
            }
        }
        guard let source = CGEventSource(stateID: .hidSystemState) else { return false }
        source.localEventsSuppressionInterval = 0
        func event(_ type: CGEventType, at pos: CGPoint, clickState: Int64? = nil) -> CGEvent? {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                      mouseCursorPosition: pos, mouseButton: button) else { return nil }
            // Clear modifier flags so Radix (which ignores ctrlKey/metaKey clicks) never rejects it.
            event.flags = []
            event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button.rawValue))
            if let clickState {
                event.setIntegerValueField(.mouseEventClickState, value: clickState)
            }
            event.setIntegerValueField(.mouseEventNumber, value: 0)
            return event
        }
        // Allocate both events before posting so a down always has its matching up.
        guard let down = event(right ? .rightMouseDown : .leftMouseDown, at: point, clickState: count),
              let up = event(right ? .rightMouseUp : .leftMouseUp, at: point, clickState: count) else { return false }

        // Chromium drops PID-targeted clicks on Radix menus. A HID mouse move establishes
        // tracking at the target before the down/up pair.
        let t0 = ProcessInfo.processInfo.systemUptime
        let userMouseAt = AppShareOwnHID.userMouseTime(age: ScopedWheelScroll.mouseAge(age: { type in
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: type)
        }, now: t0, cursor: CGEvent(source: nil)?.location), now: t0)
        defer { AppShareOwnHID.record(userMouseAt: userMouseAt, from: t0, to: ProcessInfo.processInfo.systemUptime, at: point) }
        func post(_ event: CGEvent) {
            event.timestamp = CGEventTimestamp(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
            event.post(tap: .cghidEventTap)
        }
        // Do NOT call CGWarpMouseCursorPosition here: macOS's warp arms a 250 ms local-event
        // suppression timer that drops subsequent HID clicks and turns mouseMoved into a zero-delta
        // no-op. Posting a 1 pt lead-in mouseMoved to .cghidEventTap moves the cursor naturally and
        // guarantees Chromium/Radix receives a real non-zero pointermove + pointerenter before down.
        return ScopedPopupClick.postAfterLeadIn(leadIn: {
            if let approach = ScopedPopupClick.leadInPoint(to: point, within: frame),
               let move = event(.mouseMoved, at: approach) {
                post(move)
                Thread.sleep(forTimeInterval: 0.008)
            }
            if let move = event(.mouseMoved, at: point) { post(move) }
            Thread.sleep(forTimeInterval: 0.022)
        }, canPress: canPress, press: {
            post(down)
            Thread.sleep(forTimeInterval: 0.032)
            post(up)
        })
    }
}
