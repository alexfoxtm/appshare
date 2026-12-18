import AppKit
import ApplicationServices
import Carbon
import os
import StreamProtocol

/// Delivers scoped clicks and wheels once the exact foreground window and hit are verified.
/// Accessibility actions, scroll targets and row selection remain available through the
/// proven path to the shared window. Chromium uses its existing HID tracking path for web clicks.
@MainActor
final class ScopedAXActions {
    private let window: AXUIElement
    private let app: AXUIElement
    private let pid: pid_t
    private let windowID: CGWindowID
    private let launched: WindowOwnerLaunch
    /// The window's frame the viewer's points map into: rebound when AppShare refits the window
    /// (StreamCoordinator.refitScopedShare) to the bounds read back from the window server.
    var frame: CGRect
    let fieldEditor: ScopedFieldEditor<AXUIElement>?
    /// Kind 203's inline edits for the field `fieldEditor` binds (InlineFieldEditor).
    let inlineEditor: InlineFieldEditor<AXUIElement>?
    private var pendingPopupRetry: Task<Void, Never>?
    private var openPopup: (trigger: AXUIElement, state: ScopedPopupClick.OpenPopup)?
    private let popupLog = Logger(subsystem: "dev.appshare.mac", category: "popup")
    /// The synthetic host exercises the Accessibility routes with pointer posts disabled.
    var postPointerEvents = true
    /// The shared app's outline cells list a press that a click on the row's body does not need (Mail's sidebar,
    /// `ScopedPopupClick.cellPressIsBody(bundleID:)`): a tap on such a cell's plain body selects its row instead.
    var cellPressIsBody = false
    weak var pointerWatch: PointerWatch?
    private var lastClick: (button: CGMouseButton, point: CGPoint, time: TimeInterval, count: Int64)?
    private let wheelSource = CGEventSource(stateID: .privateState)
    private var wheel = WheelGesture()
    private var wheelTimeout: Task<Void, Never>?

    init(window: AXUIElement, pid: pid_t, windowID: CGWindowID, launched: WindowOwnerLaunch, frame: CGRect) {
        self.window = window
        self.pid = pid
        self.windowID = windowID
        self.launched = launched
        self.frame = frame
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        self.app = app
        fieldEditor = .observing(window: window, app: app, pid: pid)
        if let fieldEditor, let process = NSRunningApplication(processIdentifier: pid) {
            let inline = InlineFieldEditor<AXUIElement>.accessibility(process: process, fieldEditor: fieldEditor)
            fieldEditor.onBound = { [weak inline] field, epoch, fieldTap in inline?.bind(field, epoch: epoch, fieldTap: fieldTap) }
            fieldEditor.onCleared = { [weak inline] in inline?.revoke() }
            inlineEditor = inline
        } else {
            inlineEditor = nil
        }
    }

    private static let enhancedUIBundles: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "com.google.Chrome.beta",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "company.thebrowser.Browser",
        "org.chromium.Chromium",
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.apple.mail",
    ]

    private static func hasFramework(_ name: String, in process: NSRunningApplication) -> Bool {
        guard let bundle = process.bundleURL else { return false }
        let path = bundle.appendingPathComponent("Contents/Frameworks", isDirectory: true)
            .appendingPathComponent(name).path
        return FileManager.default.fileExists(atPath: path)
    }

    static func enableManualAccessibility(for process: NSRunningApplication, allowsAction: () -> Bool) {
        guard allowsAction() else { return }
        let hasElectron = ScopedPopupClick.hasElectronRuntime(bundleID: process.bundleIdentifier) {
            hasFramework($0, in: process)
        }
        let hasChromium = hasFramework("Chromium Embedded Framework.framework", in: process)
            || hasFramework("Google Chrome Framework.framework", in: process)
        let isWebHost = hasElectron || hasChromium ||
            process.bundleIdentifier.map { enhancedUIBundles.contains($0) } == true
        guard isWebHost else { return }
        let app = AXUIElementCreateApplication(process.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.12)
        if hasElectron {
            // Electron documents a direct AX setter and does not require the attribute to be listed.
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        // Chrome, Chromium, WebKit/Safari and Electron materialize web-content accessibility trees
        // when AXEnhancedUserInterface is enabled.
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    func apply(_ event: InputEvent, fieldTap: String? = nil, beforeClick: (() -> Void)? = nil,
               onAccepted: () -> Void = {}, onRefused: @escaping (SessionCheck.Code) -> Void = { _ in },
               onOutside: @escaping () -> Void = {}, allowsAction: @escaping () -> Bool,
               onEditor: @escaping (AXUIElement) -> Void = { _ in }) {
        let x: Double, y: Double, action: String
        var scroll: Double?
        var selectsField = false
        switch event {
        case .pointer(.leftUp, let px, let py, _):
            (x, y, action) = (px, py, kAXPressAction)
            selectsField = true
        case .pointer(.rightUp, let px, let py, _):
            (x, y, action) = (px, py, kAXShowMenuAction)
        case .scroll(let px, let py, let dx, let dy):
            guard dx.isFinite, dy.isFinite, abs(dx) <= 1, abs(dy) <= 1,
                  abs(dy) >= abs(dx), dy != 0 else { return }
            (x, y, action) = (px, py, dy > 0 ? "AXScrollUpByPage" : "AXScrollDownByPage")
            scroll = dy > 0 ? -0.12 : 0.12
        default:
            return
        }
        guard x.isFinite, y.isFinite, (0..<1).contains(x), (0..<1).contains(y) else { return }
        func report(_ refusal: ScopedPopupClick.Refusal? = nil, why: String? = nil) {
            // Nothing was done, because the point is outside what the gate may act on.
            if refusal == .outside { onOutside() }
            guard selectsField, allowsAction() else { return }
            let code: SessionCheck.Code = refusal == .occluded ? .tapBlocked : .tapUnconfirmed
            // A fixed branch label only (no element, title or point), so refused taps can be counted by branch.
            popupLog.notice("tap.refused code=\(code.rawValue, privacy: .public) why=\(why ?? refusal?.rawValue ?? "pointer", privacy: .public)")
            onRefused(code)
        }
        pendingPopupRetry?.cancel()
        pendingPopupRetry = nil
        var justFocusedWindow = false
        if selectsField, allowsAction(), !WindowSizer.isFocused(window, pid: pid),
           let process = NSRunningApplication(processIdentifier: pid) {
            WindowSizer.focusPickedWindow(window, app: process, allowsAction: allowsAction)
            justFocusedWindow = true
        }
        guard allowsAction() else { return }
        // The application's views are recorded from here on. A control created before this tap
        // is still hit-tested when its root was already recorded.
        ScopedPopupClick.ApplicationHit.install()
        // Take the click baseline after our own raise, before the target can change the order.
        beforeClick?()
        let point = CGPoint(x: frame.minX + x * frame.width, y: frame.minY + y * frame.height)
        if case .scroll(_, _, let dx, let dy) = event,
           postWheel(at: point, dx: dx, dy: dy, allowsAction: allowsAction) {
            onAccepted()
            return
        }
        let access = ScopedAXAccess()
        let web = ScopedAXAccess.WebSeen()
        var hit: AXUIElement?
        guard access.prepare(app),
              AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success,
              let hit, let path = access.path(from: hit, through: window, pid: pid, web: web) else {
            if selectsField { fieldEditor?.clear() }
            report(why: "path")
            return
        }
        let candidates = path.dropLast()
        let previousFocused = selectsField ? access.element(app, kAXFocusedUIElementAttribute) : nil
        let press = action == (kAXPressAction as String)
        if action == (kAXShowMenuAction as String),
           pointerClick(window, at: point, button: .right, webTracking: web.saw,
                        exactLeaf: hit, allowsAction: allowsAction) == nil {
            onAccepted()
            return
        }
        var attemptedNativeClick = false
        var nativeClickRefusal: ScopedPopupClick.Refusal?
        func postNativeClick() -> Bool {
            guard press, !web.saw, !attemptedNativeClick else { return false }
            attemptedNativeClick = true
            if let refusal = pointerClick(window, at: point, webTracking: false, exactLeaf: hit,
                                          allowsAction: allowsAction) {
                // Kept for the press fallback: if that also does nothing, the device is told.
                nativeClickRefusal = refusal
                return false
            }
            nativeClickRefusal = nil
            onAccepted()
            return true
        }
        func notePopupClickOutcome(target: AXUIElement, control: ScopedPopupClick.Control) {
            if ScopedPopupClick.isPopupTrigger(control) {
                if control.expandedBefore == true {
                    openPopup = nil
                } else {
                    openPopup = (trigger: target, state: ScopedPopupClick.OpenPopup(openedAt: ProcessInfo.processInfo.systemUptime))
                }
            }
        }
        func evaluateOpenPopup(using access: ScopedAXAccess) -> Bool {
            guard var current = openPopup else { return false }
            let inWindow = access.path(from: current.trigger, through: window, pid: pid) != nil
            let expanded = inWindow ? access.flag(current.trigger, "AXExpanded") : nil
            let verdict = current.state.evaluate(now: ProcessInfo.processInfo.systemUptime,
                                                 triggerInWindow: inWindow, expanded: expanded)
            openPopup = verdict.keepArmed ? (trigger: current.trigger, state: current.state) : nil
            return verdict.active
        }
        // The field a verified click identified, and the leaf-to-editor evidence captured before
        // that click. The success callback reads the evidence, including a success that lands after
        // this call has returned. It does not read the leaf again. A button on the path, including
        // the button's label, does not name the enclosing editor. Dispatch onto a button does not
        // either when that button owns the tap. A hit that stays on the field is named unless the
        // point is the button's affordance. A refused click names nothing.
        // The final hit compares roles already read, including the verified leaf and the dispatch
        // target. A role that newly becomes a button suppresses naming. An existing wrapper does
        // not. Ownership is read again from the button frame at that hit. A failed size read keeps
        // the decision captured with the target. Neither comparison reads an action list.
        var verifiedEditor: AXUIElement?
        var verifiedEvidence: ScopedPopupClick.VerifiedEditorEvidence?
        var namingLeaf: AXUIElement?
        var namingDispatch: AXUIElement?
        var namingEditorFrame: CGRect?
        var namingListsPress = false
        var namingEnclosingButton: AXUIElement?
        var freshRelationshipChanged = false
        func captureVerifiedEditorEvidence(target: AXUIElement, path: [AXUIElement],
                                           dispatch: AXUIElement,
                                           knownPress: ScopedPopupClick.ActionLookup?,
                                           knownPointer: Bool?,
                                           routedRole: String?,
                                           buttonOwnsTap: Bool = false) {
            freshRelationshipChanged = false
            guard let verifiedEditor else {
                verifiedEvidence = nil
                namingLeaf = nil
                namingDispatch = nil
                return
            }
            namingLeaf = target
            namingDispatch = dispatch
            let same = CFEqual(target, verifiedEditor)
            let press: ScopedPopupClick.ActionLookup
            let pointer: Bool
            if same {
                press = .unread
                pointer = false
            } else if let knownPress {
                press = knownPress
                pointer = knownPointer ?? false
            } else {
                // No carried read. Do not treat the target as passive text.
                press = .unread
                pointer = true
            }
            verifiedEvidence = ScopedPopupClick.verifiedEditorEvidence(
                sameElement: same,
                role: access.roleNotes.role(of: target),
                press: press,
                pointerRole: pointer,
                pathRoles: path.map { access.roleNotes.role(of: $0) },
                targetIndex: path.firstIndex(where: { CFEqual($0, target) }),
                editorIndex: path.firstIndex(where: { CFEqual($0, verifiedEditor) }),
                routedRole: routedRole,
                buttonOwnsTap: buttonOwnsTap)
        }
        func noteFreshNamingPath(roles: [String?], path: [AXUIElement]) {
            guard var evidence = verifiedEvidence, let editor = verifiedEditor, let namingLeaf else { return }
            let leafIndex = path.firstIndex(where: { CFEqual($0, namingLeaf) })
            let editorIndex = path.firstIndex(where: { CFEqual($0, editor) })
            let routedIndex = namingDispatch.flatMap { dispatch in
                path.firstIndex(where: { CFEqual($0, dispatch) })
            }
            freshRelationshipChanged = ScopedPopupClick.verifiedEditorRelationshipChanged(
                captured: evidence, freshRoles: roles,
                freshLeafIndex: leafIndex, freshEditorIndex: editorIndex,
                freshRoutedIndex: routedIndex)
            // The button may have moved under the original point since the target was chosen.
            // A failed frame read keeps that choice. This does not read an action list.
            // An editor dispatch still rereads the enclosing button seen during routing.
            guard !freshRelationshipChanged else { return }
            let reader = ScopedAXAccess()
            let button: AXUIElement?
            if let dispatch = namingDispatch, let routedIndex,
               roles.indices.contains(routedIndex), roles[routedIndex] == "AXButton" {
                button = dispatch
            } else {
                button = namingEnclosingButton
            }
            guard let button, let readButton = reader.frame(of: button) else { return }
            let readEditor = reader.frame(of: editor)
            // The button may have moved since the target was chosen. Read the view that
            // contains the point now, in this window, and name nothing when it is the button.
            let savedWindow = ScopedPopupClick.ApplicationHit.window
            let savedOwner = ScopedPopupClick.ApplicationHit.owner
            ScopedPopupClick.ApplicationHit.window = frame
            ScopedPopupClick.ApplicationHit.owner = pid
            let received = ScopedPopupClick.ApplicationHit.surface(at: point)
            evidence.buttonOwnsTap = ScopedPopupClick.buttonOwnershipAfterFrameRead(
                kept: evidence.buttonOwnsTap, listsPress: namingListsPress, point: point,
                editorFrame: readEditor ?? namingEditorFrame, buttonFrame: readButton,
                received: received)
            ScopedPopupClick.ApplicationHit.window = savedWindow
            ScopedPopupClick.ApplicationHit.owner = savedOwner
            verifiedEvidence = evidence
        }
        func deliverVerifiedEditor(succeeded: Bool) {
            guard let verifiedEditor else { return }
            guard ScopedPopupClick.finalHitNamesEditor(
                clickSucceeded: succeeded, evidence: verifiedEvidence,
                relationshipChanged: freshRelationshipChanged) else { return }
            onEditor(verifiedEditor)
        }
        func finishPointerClick(target: AXUIElement, control: ScopedPopupClick.Control, exactLeaf: AXUIElement?) {
            notePopupClickOutcome(target: target, control: control)
            if exactLeaf != nil {
                fieldEditor?.adoptFocusedAfterPress(previous: previousFocused, fieldTap: fieldTap, allowsAction: allowsAction)
            }
            deliverVerifiedEditor(succeeded: true)
        }
        /// `reportOnExhaustion`: the refusal to tell the device when every retry is used up and
        /// there is no exact leaf to report instead. Nil keeps the Accessibility press fallback.
        func schedulePointerRetry(for target: AXUIElement, control: ScopedPopupClick.Control,
                                  exactLeaf: AXUIElement? = nil,
                                  reportOnExhaustion: ScopedPopupClick.Refusal? = nil) {
            pendingPopupRetry?.cancel()
            pendingPopupRetry = Task { @MainActor [weak self] in
                guard let self else { return }
                var waitedForFocus = true
                var lastRefusal: ScopedPopupClick.Refusal?
                for attempt in 0..<10 {
                    try? await Task.sleep(for: .milliseconds(attempt == 0 ? 45 : 35))
                    guard !Task.isCancelled, allowsAction() else { return }
                    if !WindowSizer.isFocused(self.window, pid: self.pid),
                       let process = NSRunningApplication(processIdentifier: self.pid) {
                        WindowSizer.focusPickedWindow(self.window, app: process, allowsAction: allowsAction)
                        waitedForFocus = true
                        continue
                    }
                    if waitedForFocus {
                        // Give Electron/Chromium one brief turn after becoming key so
                        // RenderWidgetHostViewCocoa accepts the click instead of swallowing it.
                        waitedForFocus = false
                        try? await Task.sleep(for: .milliseconds(45))
                        guard !Task.isCancelled, allowsAction() else { return }
                    }
                    let refusal = self.pointerClick(target, at: point, inOpenPopup: control.inOpenPopup,
                                                    exactLeaf: exactLeaf, allowsAction: allowsAction,
                                                    noteFreshPath: noteFreshNamingPath)
                    if refusal == nil {
                        finishPointerClick(target: target, control: control, exactLeaf: exactLeaf)
                        return
                    }
                    if refusal == .denied || refusal == .missingTarget {
                        report(refusal)
                        return
                    }
                    lastRefusal = refusal
                    if let refusal, !ScopedPopupClick.isTransientActivationRefusal(refusal, focusOnly: exactLeaf != nil) {
                        self.popupLog.notice("popup.retryStop refusal=\(refusal.rawValue, privacy: .public)")
                        break
                    }
                }
                guard !Task.isCancelled, allowsAction() else { return }
                if let reportOnExhaustion {
                    report(reportOnExhaustion)
                    return
                }
                guard exactLeaf == nil else { report(lastRefusal); return }
                let retryAccess = ScopedAXAccess()
                guard retryAccess.prepare(target) else { return }
                _ = AXUIElementPerformAction(target, action as CFString)
            }
        }
        // Set only when a stored non-cell role kept the routed element. Press preparation
        // reads that element again; a change to a cell that does not take the press is sent
        // to this held control instead. A timed-out read leaves the descriptor role empty.
        // That empty role uses the last successful role already noted for this same element
        // on this tap. A button or checkbox note stays the press target. Popup and subrole
        // are the reads already in the descriptor; this consults no AX attribute.
        var heldForStaleRole: AXUIElement?
        func pressTarget(_ target: AXUIElement, along chain: [AXUIElement], exactHit: Bool = false,
                         listReturned: Bool = false,
                         knownPress: ScopedPopupClick.ActionLookup? = nil,
                         knownPointer: Bool? = nil,
                         hitPress: ScopedPopupClick.ActionLookup? = nil,
                         hitPointer: Bool? = nil,
                         buttonOwnsTap: Bool = false) {
            let staleHeld = heldForStaleRole
            heldForStaleRole = nil
            guard allowsAction() else { return }
            let onHitPath = path.contains { CFEqual($0, target) }
            var control = access.popupControl(target, along: chain, knownWeb: onHitPath && web.saw)
            let roleForRedirect = control.role.isEmpty ? (access.roleNotes.role(of: target) ?? "") : control.role
            if let staleHeld, press, !CFEqual(staleHeld, target),
               roleForRedirect == (kAXCellRole as String),
               !ScopedPopupClick.authorizesPress(role: roleForRedirect, subrole: control.subrole,
                                                 popup: control.hasPopup ? .present : .absent) {
                pressTarget(staleHeld, along: chain, exactHit: exactHit)
                return
            }
            if press, control.inWebTree, !ScopedPopupClick.prefersPointer(control) {
                control.inOpenPopup = evaluateOpenPopup(using: access)
            } else if press, control.inWebTree, ScopedPopupClick.isPopupTrigger(control), openPopup != nil {
                _ = evaluateOpenPopup(using: access)
            }
            // An exact pointer click names from the verified hit on this path. Action dispatch
            // stays on `target`. The route's own known list is kept. A known list from before an
            // unknown route read, including a failed prepare, is not. A known list read after that
            // unknown result is kept. Otherwise one completion read runs while time remains. The
            // callback below uses that captured result. It does not read the leaf again. The
            // dispatch target's role is carried. That role suppresses the field only when the
            // button owns the tap.
            let exactWebClick = press && postPointerEvents
                && (exactHit || ScopedPopupClick.prefersExactWebClick(control, onHitPath: onHitPath))
            let evidenceElement = ScopedPopupClick.namesFromVerifiedHit(
                exactPointerClick: exactWebClick,
                verifiedHitOnPath: chain.contains { CFEqual($0, hit) }) ? hit : target
            let namingDifferentHit = !CFEqual(evidenceElement, target)
            let carriedPress = namingDifferentHit ? hitPress : knownPress
            let carriedPointer = namingDifferentHit ? hitPointer : knownPointer
            let resolvedPress: ScopedPopupClick.ActionLookup? = {
                guard verifiedEditor != nil, let carriedPress else { return carriedPress }
                return ScopedPopupClick.leafPressForNaming(
                    carried: carriedPress,
                    intervening: access.knownAction(on: evidenceElement),
                    hasTime: { access.hasTime },
                    reread: { access.actionLookup(action, on: evidenceElement) })
            }()
            captureVerifiedEditorEvidence(target: evidenceElement, path: chain,
                                         dispatch: target,
                                         knownPress: resolvedPress, knownPointer: carriedPointer,
                                         routedRole: roleForRedirect.isEmpty ? nil : roleForRedirect,
                                         buttonOwnsTap: buttonOwnsTap)
            // Roles already noted on this tap. The press is the one the route or findActionable already read.
            let pathRoles = chain.map { access.roleNotes.role(of: $0) }
            let chromePress = knownPress.map { press in
                ScopedPopupClick.prefersChromeAXPress(control: control, press: press, pathRoles: pathRoles)
            } ?? false
            if !chromePress, postNativeClick() {
                fieldEditor?.adoptFocusedAfterPress(previous: previousFocused, fieldTap: fieldTap, allowsAction: allowsAction)
                deliverVerifiedEditor(succeeded: true)
                return
            }
            let exactLeaf = exactWebClick ? hit : nil
            if press, exactWebClick || ScopedPopupClick.prefersPointer(control) {
                if justFocusedWindow {
                    onAccepted()
                    schedulePointerRetry(for: target, control: control,
                                             exactLeaf: exactLeaf)
                    return
                }
                let refusal = pointerClick(target, at: point, inOpenPopup: control.inOpenPopup,
                                           exactLeaf: exactLeaf, allowsAction: allowsAction,
                                           noteFreshPath: noteFreshNamingPath)
                if refusal == nil {
                    onAccepted()
                    finishPointerClick(target: target, control: control, exactLeaf: exactLeaf)
                    return
                }
                if let refusal, ScopedPopupClick.isTransientActivationRefusal(refusal, focusOnly: exactWebClick) {
                    if let process = NSRunningApplication(processIdentifier: pid) {
                        WindowSizer.focusPickedWindow(window, app: process, allowsAction: allowsAction)
                    }
                    onAccepted()
                    schedulePointerRetry(for: target, control: control,
                                             exactLeaf: exactLeaf)
                    return
                }
                if exactWebClick || refusal == .denied || refusal == .missingTarget {
                    report(refusal)
                    return
                }
            }
            var status: AXError = .failure
            let performed = ScopedPopupClick.dispatchNativePress(
                listReturned: listReturned,
                budgetRemains: { access.hasTime },
                granted: allowsAction,
                prepareWithinOriginalBudget: { access.prepare(target) },
                prepareFreshBound: {
                    ScopedAXAccess(deadline: ProcessInfo.processInfo.systemUptime + 0.025).prepare(target)
                },
                perform: {
                    status = AXUIElementPerformAction(target, action as CFString)
                })
            guard performed == 1 else {
                if press, let refusal = nativeClickRefusal {
                    nativeClickRefusal = nil
                    report(refusal)
                }
                return
            }
            if press {
                let trail = access.ancestorSummary(target, along: chain, limit: 6)
                popupLog.notice("ax.press status=\(status.rawValue) role=\(control.role, privacy: .public) sub=\(control.subrole ?? "-", privacy: .public) web=\(control.inWebTree) menu=\(control.inWebMenu) popup=\(control.hasPopup) open=\(control.inOpenPopup) pt=(\(Int(point.x)),\(Int(point.y))) ancestors=\(trail, privacy: .public)")
            }
            if status == .success { onAccepted() }
            if selectsField, status == .success {
                fieldEditor?.adoptFocusedAfterPress(previous: previousFocused, fieldTap: fieldTap, allowsAction: allowsAction)
            }
            deliverVerifiedEditor(succeeded: status == .success)
            // The chrome press already ran. A later click would land on the titlebar.
            if chromePress { return }
            guard press else { return }
            var after = control
            after.expandedAfter = access.flag(target, "AXExpanded")
            if after.expandedAfter == true, ScopedPopupClick.isPopupTrigger(control) {
                openPopup = (trigger: target, state: ScopedPopupClick.OpenPopup(openedAt: ProcessInfo.processInfo.systemUptime))
                return
            }
            guard ScopedPopupClick.pressWasNoOp(after) else {
                // Neither the window click nor the Accessibility press did anything: the device
                // gets the click's refusal instead of a tap that silently vanished.
                if status != .success, let refusal = nativeClickRefusal {
                    nativeClickRefusal = nil
                    report(refusal)
                }
                return
            }
            let refusal = pointerClick(target, at: point, inOpenPopup: control.inOpenPopup,
                                       allowsAction: allowsAction, noteFreshPath: noteFreshNamingPath)
            if refusal == nil {
                if status != .success { onAccepted() }
                notePopupClickOutcome(target: target, control: control)
                deliverVerifiedEditor(succeeded: true)
                return
            }
            if let refusal, ScopedPopupClick.isTransientActivationRefusal(refusal) {
                if let process = NSRunningApplication(processIdentifier: pid) {
                    WindowSizer.focusPickedWindow(window, app: process, allowsAction: allowsAction)
                }
                if status != .success { onAccepted() }
                // The retries are the last attempt at this collapsed popup: if they never land,
                // the dropped window click is what the device is told.
                schedulePointerRetry(for: target, control: control, reportOnExhaustion: nativeClickRefusal)
                return
            }
            // Neither the fallback click nor the Accessibility press did anything.
            report(refusal ?? nativeClickRefusal)
        }
        if selectsField {
            fieldWalk: for (offset, field) in candidates.enumerated() {
                let kind = ScopedAXAccess.editorKind(field, prepare: access.prepare)
                // Marker reads can expire the budget after the field is identified. The tap is still
                // selected or refused. It is not dropped on the way out of the classification.
                var editorPressListReturned = false
                let tap: ScopedPopupClick.EditorTap?
                if let kind, kind.takesText || kind.provisionalFocus {
                    let choice = editorTap(for: kind, before: offset, in: candidates, access: access, action: action)
                    tap = choice.tap
                    editorPressListReturned = choice.listReturned
                } else {
                    tap = nil
                }
                switch ScopedPopupClick.fieldWalkStep(classified: kind != nil, isEditor: tap != nil,
                                                      budgetRemains: access.hasTime, tap: tap) {
                case .stop:
                    fieldEditor?.clear()
                    return
                case .next:
                    continue
                case .use(let chosen):
                    // A combo box's arrow or a search field's button takes the press, including when plain
                    // groups sit between that button and the editor. The editor's text still edits.
                    // The role and subrole are the ones this walk already read. Descendant reads run only
                    // for a compound editor. An unfinished probe does not focus the search field.
                    switch chosen {
                    case .press(let index):
                        fieldEditor?.clear()
                        // `editorPressListReturned` is the complete probe, not a prefix that only
                        // identified the button. A completed list still presses after the original
                        // budget. An expired prefix does not. Neither path selects the field.
                        guard case .press(let index) = ScopedPopupClick.nativePressProceeds(
                            pressIndex: index, listReturned: editorPressListReturned,
                            budgetRemains: access.hasTime) else { return }
                        pressTarget(candidates[candidates.startIndex + index], along: Array(path),
                                    listReturned: editorPressListReturned)
                        return
                    case .select:
                        // A plain text area skips the descendant probe. A button already recorded
                        // on this path is routed before the adapter selects the field. No new
                        // descendant read. A path with no such button still selects.
                        if let kind,
                           let button = ScopedPopupClick.recordedButtonBeforeEditorSelect(
                            plainEditor: !ScopedPopupClick.editorNeedsButtonProbe(role: kind.role, subrole: kind.subrole),
                            roles: candidates.map { access.roleNotes.role(of: $0) },
                            editorIndex: offset) {
                            fieldEditor?.clear()
                            pressTarget(candidates[candidates.startIndex + button], along: Array(path))
                            return
                        }
                        guard allowsAction() else { return }
                        if postNativeClick() {
                            fieldEditor?.clear()
                            let previous = previousFocused.flatMap { CFEqual($0, field) ? nil : $0 }
                            fieldEditor?.adoptFocusedAfterPress(previous: previous, fieldTap: fieldTap, allowsAction: allowsAction)
                            onEditor(field)
                        } else {
                            onAccepted()
                            onEditor(field)
                            fieldEditor?.select(field, fieldTap: fieldTap, allowsAction: allowsAction)
                        }
                        return
                    case .verifiedClick:
                        // The app declined focused-element notifications. Do not consume the tap.
                        // The field is named when the verified click succeeds, including a deferred success.
                        verifiedEditor = field
                        break fieldWalk
                    case .withhold:
                        fieldEditor?.clear()
                        return
                    }
                }
            }
            fieldEditor?.clear()
        }
        // A focused Mail window used to post here and return. A message row lists no AXPress, so
        // that private click never sets AXSelectedRows. Mail runs the plain-row retry first.
        if verifiedEditor == nil, !cellPressIsBody, postNativeClick() {
            fieldEditor?.adoptFocusedAfterPress(previous: previousFocused, fieldTap: fieldTap, allowsAction: allowsAction)
            return
        }

        // What each element's action list said, kept for the row decision: an unread list is not a missing action.
        // One popup read per element: the route and the cell check share it, so a failed read is not asked twice.
        let nodes = Array(candidates)
        var popupReads: [Int: (takesPress: Bool, popup: ScopedPopupClick.PopupCapability)] = [:]
        func popupRead(_ index: Int) -> (takesPress: Bool, popup: ScopedPopupClick.PopupCapability) {
            if let cached = popupReads[index] { return cached }
            let read = ScopedAXAccess.pointerRead(nodes[index], prepare: access.prepare)
            popupReads[index] = read
            return read
        }
        let (routed, lookups, held) = ScopedPopupClick.route(
            count: nodes.count, press: press, lookup: { access.actionLookup(action, on: nodes[$0]) },
            pointerRole: { popupRead($0).takesPress },
            popup: { popupRead($0).popup })
        let retained = held.map { nodes[$0] }
        // Roles, action lists and popup reads above are reused. A nearer ordinary button replaces a
        // distant non-pointer route, and a hit on the editor still finds the button that wraps it.
        // The editor frame is the editable surface. This does not read another action list.
        func webClick(routedIndex: Int?, hitIndex: Int) -> (index: Int, owns: Bool) {
            let roles = nodes.map { access.roleNotes.role(of: $0) }
            let editorIndex = verifiedEditor.flatMap { editor in
                nodes.firstIndex(where: { CFEqual($0, editor) })
            }
            let editorFrame = editorIndex.flatMap { access.frame(of: nodes[$0]) }
            namingEditorFrame = editorFrame
            // A listed action returns before the pointer reader runs. An empty cache entry is not
            // a false result. Read that control before an ordinary button replaces the route.
            // The action list is already known. This read is the pointer capability.
            func ensuredPointer(_ index: Int) -> (takesPress: Bool, popup: ScopedPopupClick.PopupCapability) {
                let cached = popupReads[index]
                let takes = ScopedPopupClick.takesPressBeforeReplacement(cached: cached?.takesPress) {
                    popupRead(index).takesPress
                }
                return (takes, popupReads[index]?.popup ?? .absent)
            }
            // The first successful frame stays with the target. A later `.cannotComplete` size
            // read returns that frame instead of dropping the ownership it established.
            var readFrames: [Int: CGRect] = [:]
            func readFrame(_ index: Int) -> CGRect? {
                if let rect = access.frame(of: nodes[index]) {
                    readFrames[index] = rect
                    return rect
                }
                return readFrames[index]
            }
            namingEnclosingButton = nil
            if let editorIndex, hitIndex == editorIndex,
               let button = ScopedPopupClick.ordinaryEnclosingButton(
                roles: roles, editorIndex: editorIndex, limit: roles.count,
                pointerRole: { ensuredPointer($0).takesPress },
                popup: { ensuredPointer($0).popup }) {
                namingEnclosingButton = nodes[button]
            }
            // The accessibility frames do not say which control was painted under the point.
            // Ask the application, in this window, before choosing the target.
            let savedWindow = ScopedPopupClick.ApplicationHit.window
            let savedOwner = ScopedPopupClick.ApplicationHit.owner
            ScopedPopupClick.ApplicationHit.window = frame
            ScopedPopupClick.ApplicationHit.owner = pid
            defer {
                ScopedPopupClick.ApplicationHit.window = savedWindow
                ScopedPopupClick.ApplicationHit.owner = savedOwner
            }
            let received = ScopedPopupClick.ApplicationHit.surface(at: point)
            let index = ScopedPopupClick.verifiedWebClickTarget(
                roles: roles, routed: routedIndex, hitIndex: hitIndex, editorIndex: editorIndex,
                pointerRole: { ensuredPointer($0).takesPress },
                popup: { ensuredPointer($0).popup },
                point: point, editorFrame: editorFrame,
                elementFrame: { readFrame($0) },
                received: received)
            guard let editorIndex, hitIndex == editorIndex,
                  roles.indices.contains(index), roles[index] == "AXButton" else { return (index, false) }
            let lists = index < lookups.count && lookups[index] == .lists
            namingListsPress = lists
            let owns = ScopedPopupClick.wrappingButtonOwnsTap(
                listsPress: lists, point: point, editorFrame: editorFrame,
                buttonFrame: readFrame(index),
                received: received)
            return (index, owns)
        }
        if let routed {
            // An outline row's own cell that lists a press its app may answer without selecting the row (Mail's
            // sidebar): a tap on the cell's plain body selects the row as a click does, through the row gate and an
            // exact read-back, instead of pressing it. Exactly one of the two runs. A pointer control, anything in the
            // cell that takes the press itself, and a row whose selection cannot be set keep the press.
            // The role and popup reads stay behind the same conditions as before, so a non-cell target is not read again.
            let considerCell = press && !web.saw && cellPressIsBody && routed + 1 < nodes.count
            let routedIsCell = considerCell
                && access.readString(nodes[routed], kAXRoleAttribute) == (kAXCellRole as String)
            let routedTakesPress = routedIsCell && popupRead(routed).takesPress
            if routedIsCell, !routedTakesPress,
               let selected = selectNativeRow(on: candidates,
                                              lookups: lookups + [access.actionLookup(action, on: nodes[routed + 1])],
                                              at: point, justFocused: justFocusedWindow, access: access,
                                              allowsAction: allowsAction, bodyCell: routed,
                                              unreadablePopup: retained) {
                popupLog.notice("row.cellBody outcome=\(selected.label, privacy: .public)")
                switch selected {
                case .accepted: onAccepted()
                case .refused(let refusal, let why): report(refusal, why: why)
                case .unknown: break
                }
                return
            }
            // An enclosing cell that does not take the press yields to the element whose popup read failed.
            // The path already read this target's role. A non-cell role from that read, or from a later
            // success, is kept: a timeout must not turn a button or checkbox into a possible cell, and
            // the popup lookup runs only while the target is still a cell or an unknown role. A cell
            // whose role read fails, with no button or checkbox evidence, still yields. A cell that
            // takes its own press, and a readable button, checkbox, or group, keep the routed target.
            // That choice is not a second role lookup. Press preparation reads the role for its own
            // control. A successful AXCell from that read, or an empty read whose last noted role
            // for this element is AXCell, is reconciled before dispatch.
            let considerYield = press && !web.saw && (held.map({ $0 < routed }) ?? false)
                && routed + 1 < nodes.count
            let yieldRole: String? = considerYield ? access.roleForCellYield(nodes[routed]) : "__nonCell__"
            let yieldIsCellOrUnknown = considerYield
                && (yieldRole == nil || yieldRole == (kAXCellRole as String))
            let yieldTakesPress = yieldIsCellOrUnknown && popupRead(routed).takesPress
            let pressed = ScopedPopupClick.routedPress(routed: routed, held: held, routedIsCell: routedIsCell,
                                                       routedTakesPress: routedTakesPress,
                                                       routedCellOrUnknown: yieldIsCellOrUnknown,
                                                       routedCellTakesPress: yieldTakesPress)
            heldForStaleRole = considerYield && pressed == routed
                && yieldRole != nil && yieldRole != (kAXCellRole as String) ? retained : nil
            let leafIndex = nodes.firstIndex(where: { CFEqual($0, hit) })
            let hitIndex = leafIndex ?? 0
            let clicked: Int
            let ownsTap: Bool
            if press, web.saw {
                let decision = webClick(routedIndex: pressed, hitIndex: hitIndex)
                clicked = nodes.indices.contains(decision.index) ? decision.index : pressed
                ownsTap = decision.owns
            } else {
                clicked = pressed
                ownsTap = false
            }
            pressTarget(nodes[clicked], along: Array(path),
                        knownPress: clicked < lookups.count ? lookups[clicked] : nil,
                        knownPointer: popupReads[clicked]?.takesPress,
                        hitPress: leafIndex.flatMap { $0 < lookups.count ? lookups[$0] : nil },
                        hitPointer: leafIndex.flatMap { popupReads[$0]?.takesPress },
                        buttonOwnsTap: ownsTap)
            return
        }
        // A native table or outline row (a sidebar, a message list) or collection item has no press: a click selects it.
        var firstRowMiss: String?
        if press, !web.saw, let selected = selectNativeRow(on: candidates, lookups: lookups, at: point,
                                                           justFocused: justFocusedWindow, access: access,
                                                           allowsAction: allowsAction, unreadablePopup: retained,
                                                           onMiss: { firstRowMiss = $0 }) {
            switch selected {
            case .accepted: onAccepted()
            case .refused(let refusal, let why): report(refusal, why: why)
            case .unknown: break
            }
            return
        }
        let exactWebFallback = press && postPointerEvents && web.saw && !candidates.isEmpty
        if scroll == nil, access.hasTime,
           let fallback = access.findActionable(at: point, action: action, in: window, pid: pid,
                                                allowEditor: selectsField, allowPointerRole: press) {
            let element = fallback.element
            var classified: ScopedPopupClick.EditorHit?
            var classifiedInside: Bool?
            if selectsField, let found = ScopedAXAccess.editorKind(element, prepare: access.prepare) {
                if found.takesText || found.provisionalFocus {
                    let hit: ScopedPopupClick.EditorHit = found.takesText ? .writable : .focusOnly
                    // A missing frame is not proof that a focus-only field contains the point.
                    var inside = hit != .focusOnly
                    if let rect = access.frame(of: element) {
                        inside = rect.contains(point)
                        let allowed = ScopedPopupClick.fallbackHit(point: point, frame: rect, press: false, editor: hit)
                        if allowed, case .select = ScopedPopupClick.editorTap(pressIndex: nil, adapterCanSelect: fieldEditor != nil) {
                            guard allowsAction() else { return }
                            onAccepted()
                            onEditor(element)
                            fieldEditor?.select(element, fieldTap: fieldTap, allowsAction: allowsAction)
                            return
                        }
                    } else if hit == .focusOnly {
                        inside = false
                    }
                    classified = hit
                    classifiedInside = inside
                } else {
                    // The read finished and said this is not a text editor: EditorHit.none, not
                    // Optional.none, which pressClassifiedFallback reserves for an unfinished read.
                    classified = ScopedPopupClick.EditorHit.none
                    classifiedInside = true
                }
            }
            // A failed second classification keeps the search hit. A focus-only field one point
            // outside its frame is not pressed. A writable control keeps the slop.
            if ScopedPopupClick.pressClassifiedFallback(
                searched: fallback.editor, searchedInside: fallback.pointInsideFrame,
                classified: classified, classifiedInside: classifiedInside), !exactWebFallback {
                // No field adapter: the press or click on this same field names it when it succeeds.
                if ScopedPopupClick.fallbackEditorIdentified(editor: classified ?? fallback.editor) {
                    verifiedEditor = element
                }
                guard let chain = access.path(from: element, through: window, pid: pid) else { return }
                // The search already read the action list. A listed press is .lists; an unread list is still a listed find.
                pressTarget(element, along: chain, knownPress: access.knownAction(on: element) ?? .lists)
                return
            }
        }
        // A web app can handle a pointer event on the actual hit without advertising AXPress.
        // Keep the bounded editor lookup first because the AX hit can be a coarse document node.
        // An ordinary button that encloses the editor takes that click, including a button whose
        // popup read did not finish and a button wrapped around the hit editor. Plain AXButton is
        // not a pointer role, and a list that lacks AXPress or could not be read does not make it
        // one. The attributes are the ones route already read. A point inside the editor frame
        // stays on that editor unless a painted button contains it, or the application reports
        // that the button received the point.
        if exactWebFallback {
            let hitIndex = nodes.firstIndex(where: { CFEqual($0, hit) }) ?? 0
            let decision = webClick(routedIndex: nil, hitIndex: hitIndex)
            let webTarget = decision.index
            if webTarget != hitIndex, nodes.indices.contains(webTarget) {
                pressTarget(nodes[webTarget], along: path, exactHit: true,
                            knownPress: webTarget < lookups.count ? lookups[webTarget] : nil,
                            knownPointer: popupReads[webTarget]?.takesPress,
                            hitPress: hitIndex < lookups.count ? lookups[hitIndex] : nil,
                            hitPointer: popupReads[hitIndex]?.takesPress,
                            buttonOwnsTap: decision.owns)
            } else {
                pressTarget(hit, along: path, exactHit: true,
                            knownPress: lookups.first, knownPointer: popupReads[0]?.takesPress,
                            buttonOwnsTap: decision.owns)
            }
            return
        }
        if !cellPressIsBody, postNativeClick() {
            fieldEditor?.adoptFocusedAfterPress(previous: previousFocused, fieldTap: fieldTap, allowsAction: allowsAction)
            return
        }
        var mailRowHandled = false
        if ScopedPopupClick.shouldRetryMailRowWithoutEnhancedUI(
            press: press,
            cellPressIsBody: cellPressIsBody,
            routed: routed,
            web: web.saw,
            firstRowSelected: false,
            fallbackPressed: false,
            hasScroll: scroll != nil,
            hasTime: access.hasTime,
            notedPathRoles: nodes.map { access.roleNotes.role(of: $0) },
            enhancedUI: { access.flag(app, "AXEnhancedUserInterface") }
        ) {
            popupLog.notice("row.shape miss=\(firstRowMiss ?? "noRow", privacy: .public)")
            let outcome = selectMailRowWithEnhancedUISuspended(at: point, justFocused: justFocusedWindow,
                                                               allowsAction: allowsAction)
            popupLog.notice("row.plainRetry outcome=\(outcome?.label ?? "none", privacy: .public)")
            switch outcome {
            case .accepted:
                onAccepted()
                mailRowHandled = true
            case .refused(let refusal, let why):
                report(refusal, why: why)
                mailRowHandled = true
            case .unknown:
                mailRowHandled = true
            case nil:
                break
            }
        }
        if cellPressIsBody, !mailRowHandled, postNativeClick() {
            fieldEditor?.adoptFocusedAfterPress(previous: previousFocused, fieldTap: fieldTap, allowsAction: allowsAction)
            return
        }
        if mailRowHandled { return }
        guard let scroll, access.hasTime else { report(why: access.hasTime ? "noAction" : "budget"); return }
        for candidate in candidates {
            guard access.hasTime else { return }
            guard let bar = access.element(candidate, kAXVerticalScrollBarAttribute) else { continue }
            // A referenced scrollbar need not be on the hit path. Prove that it belongs to
            // the same branch by checking its path to this already validated ancestor.
            guard access.path(from: bar, through: candidate, pid: pid) != nil, allowsAction() else { return }
            onAccepted()
            access.scroll(bar, by: scroll, allowsAction: allowsAction)
            return
        }
    }

    typealias RowOutcome = ScopedPopupClick.RowOutcome

    private func selectMailRowWithEnhancedUISuspended(
        at point: CGPoint,
        justFocused: Bool,
        allowsAction: @escaping () -> Bool
    ) -> RowOutcome? {
        var retryAccess: ScopedAXAccess?
        return ScopedPopupClick.retryMailRowWithoutEnhancedUI(
            suspend: { body in
                WindowSizer.withEnhancedUISuspended(pid: pid, restoreAfter: true, body)
            },
            allowsAction: allowsAction,
            hitPath: { () -> (nodes: [AXUIElement], web: Bool)? in
                let fresh = ScopedAXAccess()
                retryAccess = fresh
                let web = ScopedAXAccess.WebSeen()
                var hit: AXUIElement?
                guard fresh.prepare(self.app),
                      AXUIElementCopyElementAtPosition(self.app, Float(point.x), Float(point.y), &hit) == .success,
                      let hit,
                      let path = fresh.path(from: hit, through: self.window, pid: self.pid, web: web) else {
                    return nil
                }
                return (nodes: Array(path.dropLast()), web: web.saw)
            },
            lookup: { (node: AXUIElement) in
                guard let fresh = retryAccess else { return .unread }
                return fresh.actionLookup(kAXPressAction, on: node)
            },
            pointerRead: { (node: AXUIElement) in
                guard let fresh = retryAccess else { return (false, .absent) }
                return ScopedAXAccess.pointerRead(node, prepare: fresh.prepare)
            },
            selectRow: { nodes, lookups, unreadablePopup in
                guard let fresh = retryAccess else { return nil }
                return self.selectNativeRow(
                    on: nodes[...],
                    lookups: lookups,
                    at: point,
                    justFocused: justFocused,
                    access: fresh,
                    allowsAction: allowsAction,
                    unreadablePopup: unreadablePopup
                )
            }
        )
    }

    /// The tap for an editor the walk already classified, and whether the complete probe returned
    /// the action list. A plain text field or text area does not read its descendants. A combo box
    /// or search field does, and it reuses the role this walk already read. A button already read
    /// is pressed even when a later descendant runs out of time. An unfinished probe that has not
    /// found that button does not focus the search field. `listReturned` is that complete probe.
    private struct EditorChoice {
        var tap: ScopedPopupClick.EditorTap
        var listReturned: Bool
    }

    private func editorTap(for kind: ScopedAXAccess.EditorClassification, before offset: Int,
                           in candidates: ArraySlice<AXUIElement>, access: ScopedAXAccess,
                           action: String) -> EditorChoice {
        let compound = ScopedPopupClick.editorNeedsButtonProbe(role: kind.role, subrole: kind.subrole)
        let probe = compound
            ? editorPressProbe(before: offset, in: candidates, access: access, action: action,
                               editorRole: kind.role, editorSubrole: kind.subrole)
            : ScopedPopupClick.EditorProbe(finished: true, pressIndex: nil)
        return EditorChoice(
            tap: ScopedPopupClick.editorTapAfterProbe(
                compound: compound, finished: probe.finished, pressIndex: probe.pressIndex,
                adapterCanSelect: fieldEditor != nil),
            listReturned: probe.finished)
    }

    /// The button a combo box or search field must press. The index is into `candidates`, leaf first.
    /// A read that already returned is kept, including the action list: the clock check after that
    /// return does not discard a Clear button or a static-text child. An unknown list, including an
    /// in-budget `.cannotComplete`, does not count as a finished absence. `editorRole` and
    /// `editorSubrole` are the classification already read.
    private func editorPressProbe(before offset: Int, in candidates: ArraySlice<AXUIElement>,
                                  access: ScopedAXAccess, action: String,
                                  editorRole: String?, editorSubrole: String?) -> ScopedPopupClick.EditorProbe {
        ScopedPopupClick.editorDescendantProbe(
            count: offset,
            hasTime: { access.hasTime },
            node: { candidates[candidates.startIndex + $0] },
            role: {
                ScopedPopupClick.roleForEditorProbe(
                    reread: access.readString($0, kAXRoleAttribute),
                    known: access.roleNotes.role(of: $0))
            },
            subrole: { access.readString($0, kAXSubroleAttribute) },
            enabled: { access.flag($0, kAXEnabledAttribute) },
            actions: { access.actionLookup(action, on: $0) },
            editorRole: editorRole,
            editorSubrole: editorSubrole)
    }

    /// A left tap on a native table or outline row, or on a collection view item, that nothing on the verified hit
    /// path took as a press (`ScopedPopupClick.nativeSelection`: plain content whose action lists were read). The
    /// row's table or outline (its parent on that path) or the item's collection (through its section) is set to
    /// exactly that row or item through Accessibility, as a click selects it (`AXSelectedRows`,
    /// `AXSelectedChildren`). The container's selection is read first: exactly the row is the click's whole effect,
    /// and an unreadable one is not written blind. Immediately before the write, or before accepting the row already
    /// selected, the row must still be what the tap reaches (`rowRefusal`). A collection item also has to be the same
    /// leaf in the same section (`rowStillHit`). Its section and collection membership, and that selected children
    /// are still settable, are read before that fresh hit, so a cover or a control that appears during those reads is
    /// still seen. The fresh hit asks the app for the element, reads the grant and the window, then asks once
    /// more and classifies only that second element, so a checkbox or cover that appears during those queries is
    /// the element the write is about. The first answer is not classified. Immediately before the setter the
    /// selection is read again: if it is no longer the selection read at the start, and it is not already the
    /// tapped row, nothing is written. The cover is read again at that same boundary. A change after those
    /// last reads still reaches the setter on its own call. The grant is checked
    /// again immediately before the write and does not undo it. Accepting a row or item reads that selection once after the fresh hit,
    /// checks the grant, and reads it once more. Only a stable exact singleton accepts, and the grant is checked
    /// again after that second read: the shared window can move during it, and a selection that changed to another
    /// row is not reported as accepted. Each of
    /// these is its own Accessibility call: the checks narrow the interval, they are not one transaction with the
    /// app, and a write that already started is not undone. Only an exact read-back accepts
    /// (`ScopedPopupClick.rowSelection`). Nil when the hit is on no such row or item or the container's selection
    /// cannot be set: the tap goes on as before. `bodyCell`, the index of a cell whose press was routed here
    /// (`cellPressIsBody`), must be the selected row's own cell, and the fresh hit has to show that same cell.
    /// `unreadablePopup` is the element whose popup read failed. The fresh hit has to still contain it.
    private func selectNativeRow(on candidates: ArraySlice<AXUIElement>, lookups: [ScopedPopupClick.ActionLookup],
                                 at point: CGPoint, justFocused: Bool, access: ScopedAXAccess,
                                 allowsAction: () -> Bool, bodyCell: Int? = nil,
                                 unreadablePopup: AXUIElement? = nil,
                                 onMiss: ((String?) -> Void)? = nil) -> RowOutcome? {
        let nodes = Array(candidates)
        guard let shape = selectionShape(nodes, access: access) else { return nil }
        guard let found = ScopedPopupClick.nativeSelection(roles: shape.roles, subroles: shape.subroles,
                                                           actions: lookups, web: false,
                                                           cellPressIsBody: cellPressIsBody),
              bodyCell.map({ found.item == $0 + 1 && found.attribute == kAXSelectedRowsAttribute }) ?? true else {
            onMiss?(ScopedPopupClick.nativeRowMiss(roles: shape.roles, actions: lookups, settable: nil))
            return nil
        }
        let row = nodes[found.item], container = nodes[found.container], attribute = found.attribute
        let collectionItem = attribute == kAXSelectedChildrenAttribute
        let itemLeaf: AXUIElement? = collectionItem ? nodes[0] : nil
        let itemSection: AXUIElement? = collectionItem ? nodes[found.item + 1] : nil
        // A view can be reused for another item while keeping its AX object. Its title is read once here and
        // compared on the fresh hit, so a reused row that now names another mailbox is not selected.
        // A failed read is not an absent title: that row is not selected. A genuinely absent title still
        // skips the compare.
        let title = access.titleRead(row)
        // Mail's outline body was routed through this cell. The fresh hit has to show the same one.
        // An ordinary row, a table cell and a collection item have none.
        let directCell: AXUIElement? = bodyCell.map { nodes[$0] }
        let canSet = ScopedAXAccess.settable(container, attribute, prepare: access.prepare)
        guard canSet == true else {
            onMiss?(ScopedPopupClick.nativeRowMiss(roles: shape.roles, actions: lookups, settable: canSet))
            return nil
        }
        func exactlyTheRow(_ value: CFTypeRef?) -> Bool? {
            (value as? [AXUIElement]).map { $0.count == 1 && CFEqual($0[0], row) }
        }
        func refusalNow() -> ScopedPopupClick.Refusal? {
            rowRefusal(row: row, container: container, at: point, justFocused: justFocused,
                       allowsAction: allowsAction, leaf: itemLeaf, section: itemSection, cell: directCell,
                       unreadablePopup: unreadablePopup, title: title)
        }
        // The selection read after the fresh hit, the grant, then the same read once more, then the grant
        // again. A single exact singleton can be stale by the time the grant has been checked, so acceptance
        // needs two reads that still agree. The shared window can move during the second read, so that read
        // returning the same row is not acceptance until the grant still holds. A mismatch or an unreadable
        // selection is not acceptance. The grant check does not undo a write.
        func confirmed() -> RowOutcome {
            switch ScopedPopupClick.rowSelection(after: exactlyTheRow(access.read(container, attribute))) {
            case .accepted: break
            case .refused: return .refused(nil, why: "row")
            case .unknown: return .unknown
            }
            guard allowsAction() else { return .unknown }
            switch ScopedPopupClick.rowSelection(after: exactlyTheRow(access.read(container, attribute))) {
            case .accepted:
                guard allowsAction() else { return .unknown }
                return .accepted
            case .refused: return .refused(nil, why: "row")
            case .unknown: return .unknown
            }
        }
        let initialValue = access.read(container, attribute)
        let initialRows = initialValue as? [AXUIElement]
        switch ScopedPopupClick.rowStep(before: exactlyTheRow(initialValue)) {
        case .unread:
            return .refused(nil, why: "rowUnread")
        case .alreadySelected:
            if let refusal = refusalNow() {
                return refusal == .denied ? .unknown : .refused(refusal, why: "rowStale")
            }
            // The first read can be stale by the time the fresh hit returns. Nothing is written only when
            // this row or item is still the only selection, and the grant still holds.
            return confirmed()
        case .write:
            break
        }
        guard allowsAction(), access.prepare(container) else { return .unknown }
        // A collection item: its section and collection list it as their children, read before the final hit, and
        // the collection's selected children are still settable. A grant lost during those reads selects nothing.
        if collectionItem, let section = itemSection {
            func lists(_ parent: AXUIElement, _ child: AXUIElement) -> Bool {
                (access.read(parent, kAXChildrenAttribute) as? [AXUIElement])?.contains { CFEqual($0, child) } == true
            }
            guard lists(section, row), lists(container, section),
                  ScopedAXAccess.settable(container, attribute, prepare: access.prepare) == true, allowsAction() else {
                return .refused(nil, why: "itemStale")
            }
        }
        if let refusal = refusalNow() {
            return refusal == .denied ? .unknown : .refused(refusal, why: "rowStale")
        }
        guard allowsAction() else { return .unknown }
        // The selection read at the start can be stale by the time the fresh hit returns. A selection
        // that is no longer that one, and is not already the tapped row, is not written.
        let currentValue = access.read(container, attribute)
        let currentRows = currentValue as? [AXUIElement]
        let matchesStart = ScopedPopupClick.sameSelection(start: initialRows, now: currentRows, same: { CFEqual($0, $1) })
        switch ScopedPopupClick.rowCommit(nowReadable: currentRows != nil, matchesStart: matchesStart == true,
                                          exactlyTapped: exactlyTheRow(currentValue) == true) {
        case .withhold:
            return .refused(nil, why: "rowChanged")
        case .alreadySelected:
            return confirmed()
        case .write:
            break
        }
        guard allowsAction() else { return .unknown }
        // The cover taken inside the fresh hit already gated this write. Read it again as the last
        // check before the setter, and compare the bounds that query observed with the granted frame.
        // A window that moved by a row can still contain the old point, over a different row.
        let reading = coverReading(point)
        guard ScopedPopupClick.rowCoverBeforeWrite(coverInsideHit: true,
                                                   coverImmediatelyBeforeSetter: reading.uncovered,
                                                   observedBounds: reading.bounds,
                                                   grantedFrame: frame) else {
            return .refused(nil, why: "rowCover")
        }
        _ = AXUIElementSetAttributeValue(container, attribute as CFString, [row] as CFArray)
        // The read-back and the grant are separate calls from the write. A grant that no longer holds
        // is not acceptance, and this does not undo the write.
        return confirmed()
    }

    /// The roles of a hit path's elements, leaf first, and the subroles of its lists, read up to the nearest row's
    /// parent or collection list: what `ScopedPopupClick.nativeSelection` decides on. Nil past the time budget.
    private func selectionShape(_ nodes: [AXUIElement],
                                access: ScopedAXAccess) -> (roles: [String?], subroles: [String?])? {
        var roles: [String?] = [], subroles: [String?] = []
        for node in nodes {
            guard access.hasTime else { return nil }
            let role = access.readString(node, kAXRoleAttribute)
            roles.append(role)
            subroles.append(role == "AXList" ? access.readString(node, kAXSubroleAttribute) : nil)
            // The row's parent, or the collection list, is the last element the decision needs.
            if roles.count >= 2, roles[roles.count - 2] == "AXRow" { break }
            if subroles.last == "AXCollectionList" { break }
        }
        return (roles, subroles)
    }

    /// Why a row selection may not happen now, read fresh after the tap's earlier reads: the grant, trust, secure
    /// input, the launch, focus, the point inside the live frame and uncovered (a window of the same app included),
    /// and the system's element at the point owned by this app, unprotected, on a path into the shared window that
    /// still holds that row inside that table or outline, or that collection item under its leaf and section
    /// (`ScopedPopupClick.rowStillHit`).
    private func rowRefusal(row: AXUIElement, container: AXUIElement, at point: CGPoint, justFocused: Bool,
                            allowsAction: () -> Bool, leaf: AXUIElement? = nil,
                            section: AXUIElement? = nil, cell: AXUIElement? = nil,
                            unreadablePopup: AXUIElement? = nil,
                            title: ScopedPopupClick.TitleRead = .absent) -> ScopedPopupClick.Refusal? {
        let access = ScopedAXAccess()
        func gate(_ hit: ScopedPopupClick.Hit, uncovered: Bool? = nil) -> ScopedPopupClick.Gate {
            ScopedPopupClick.rowWriteGate(
                allowsAction: allowsAction(), trusted: AXIsProcessTrusted(), secureInput: IsSecureEventInputEnabled(),
                launchMatches: NSRunningApplication(processIdentifier: pid).map { launched.matches($0) } == true,
                windowFocused: WindowSizer.isFocused(window, pid: pid), justFocused: justFocused,
                pointInside: ScopedPopupClick.strictlyInside(point, frame), uncovered: uncovered ?? pointUncovered(point),
                hit: hit)
        }
        let screen = ScopedPopupClick.Hit(ownerMatches: true, unprotected: true, inWindow: true, coversTarget: true)
        if let refusal = ScopedPopupClick.refusal(gate(screen)) { return refusal }
        // This read is before the system hit. It stands in only when that hit returns before its own cover
        // query. A window can cover the point while the shared window stays focused, so the write uses the
        // query taken inside the fresh hit, immediately before the element that hit classifies. A checkbox
        // that appears in that query is then what the hit returns.
        let earlier = pointUncovered(point)
        let probe = rowHit(at: point, row: row, container: container, access: access,
                           allowsAction: allowsAction, leaf: leaf, section: section,
                           cell: cell, unreadablePopup: unreadablePopup,
                           title: title)
        return ScopedPopupClick.refusal(gate(probe.hit, uncovered: probe.uncovered ?? earlier))
    }

    /// The system's element at `point`, and this app's own element there, for a row selection: owned by this app,
    /// unprotected, and on a path into the shared window through that row and its table or outline. Unlike a
    /// pointer click's hit, no nearby geometry stands in for the row. `uncovered` is the cover query taken
    /// immediately before the element that is classified. It is nil when this returns before that query.
    private func rowHit(at point: CGPoint, row: AXUIElement, container: AXUIElement,
                        access: ScopedAXAccess, allowsAction: () -> Bool, leaf: AXUIElement? = nil,
                        section: AXUIElement? = nil, cell: AXUIElement? = nil,
                        unreadablePopup: AXUIElement? = nil,
                        title: ScopedPopupClick.TitleRead = .absent) -> (hit: ScopedPopupClick.Hit, uncovered: Bool?) {
        let miss = ScopedPopupClick.Hit(ownerMatches: false, unprotected: false, inWindow: false, coversTarget: false)
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.05)
        var top: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &top) == .success,
              let top else { return (miss, nil) }
        var owner: pid_t = 0
        guard AXUIElementGetPid(top, &owner) == .success, owner == pid else { return (miss, nil) }
        guard ScopedAXAccess.unprotected(top, prepare: access.prepare) else {
            return (ScopedPopupClick.Hit(ownerMatches: true, unprotected: false, inWindow: false, coversTarget: false), nil)
        }
        // The system hit must be in the shared window itself. A same-process sibling window at the point can go
        // unreported as a cover, and the app's own hit there can still resolve through this row.
        guard access.path(from: top, through: window, pid: pid) != nil else {
            return (ScopedPopupClick.Hit(ownerMatches: true, unprotected: true, inWindow: false, coversTarget: false), nil)
        }
        // Ask once, then read the grant and the window, then ask again. Only the second element is classified.
        // The cover query between those reads is returned for the write gate. A distinct checkbox inserted over
        // the old leaf during that query is what the second read returns. Reading the cover again after this
        // returns would see a window the classified element never showed. The two element reads are separate
        // calls, not a retry: a change after the second read still reaches the setter, and it is not read again.
        guard access.prepare(app) else {
            return (ScopedPopupClick.Hit(ownerMatches: true, unprotected: true, inWindow: false, coversTarget: false), nil)
        }
        var probed: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &probed) == .success,
              probed != nil else {
            return (ScopedPopupClick.Hit(ownerMatches: true, unprotected: true, inWindow: false, coversTarget: false), nil)
        }
        _ = allowsAction()
        let uncovered = pointUncovered(point)
        var appHit: AXUIElement?
        let web = ScopedAXAccess.WebSeen()
        guard access.prepare(app),
              AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &appHit) == .success,
              let appHit, let path = access.path(from: appHit, through: window, pid: pid, web: web) else {
            return (ScopedPopupClick.Hit(ownerMatches: true, unprotected: true, inWindow: false, coversTarget: false), uncovered)
        }
        // The fresh path read as the tap's own routing reads it: roles (and list subroles) up to the row's parent or
        // the collection, and what each element's action list says, a pointer role taking the press. A collection's
        // own list is read too, so a press there is not item selection. A row's parent stays unread, as before.
        let nodes = Array(path.dropLast())
        guard let shape = selectionShape(nodes, access: access) else {
            return (ScopedPopupClick.Hit(ownerMatches: true, unprotected: true, inWindow: true, coversTarget: false), uncovered)
        }
        let actionLimit = shape.subroles.last == "AXCollectionList" ? shape.roles.count : max(0, shape.roles.count - 1)
        let actions: [ScopedPopupClick.ActionLookup] = nodes.prefix(max(0, min(nodes.count, actionLimit))).map { node in
            // As the tap's routing reads it. A pointer control takes the press, so it is never row content.
            // An unreadable popup authorizes no press and is not plain content, unless the action list was
            // read and lists the press: that listed press is Mail's outline cell, the row body.
            let read = ScopedAXAccess.pointerRead(node, prepare: access.prepare)
            let lookup = read.takesPress ? ScopedPopupClick.ActionLookup.unread : access.actionLookup(kAXPressAction, on: node)
            return ScopedPopupClick.selectionLookup(authorizesPress: read.takesPress, popup: read.popup, action: lookup)
        }
        return (ScopedPopupClick.Hit(ownerMatches: true, unprotected: true, inWindow: true,
                      coversTarget: ScopedPopupClick.rowStillHit(path: nodes, roles: shape.roles, subroles: shape.subroles,
                                                                 actions: actions, web: web.saw,
                                                                 cellPressIsBody: cellPressIsBody, row: row,
                                                                 container: container, leaf: leaf, section: section,
                                                                 cell: cell, unreadablePopup: unreadablePopup,
                                                                 title: title,
                                                                 name: { access.readString($0, kAXTitleAttribute) },
                                                                 same: { CFEqual($0, $1) })), uncovered)
    }

    /// A real left click, only while the shared window is the focused front window and `target`
    /// is the unprotected element under `point`. An in-window menu portal stays inside this
    /// window, so the same check accepts its items. A separate popup window does not.
    /// Returns `nil` when posted, or the gate refusal reason.
    private typealias FreshNamingPath = (_ roles: [String?], _ path: [AXUIElement]) -> Void

    private func pointerClick(_ target: AXUIElement, at point: CGPoint, button: CGMouseButton = .left,
                              webTracking: Bool = true, inOpenPopup: Bool = false,
                              exactLeaf: AXUIElement? = nil, allowsAction: () -> Bool,
                              noteFreshPath: FreshNamingPath? = nil) -> ScopedPopupClick.Refusal? {
        guard postPointerEvents else { return .denied }
        if webTracking, let refusal = pointerRefusal(target, at: point, access: ScopedAXAccess(), exactLeaf: exactLeaf,
                                                     allowsAction: allowsAction, noteFreshPath: noteFreshPath) {
            lastClick = nil
            return refusal
        }
        if webTracking { pointerWatch?.sillMoved() }
        let now = ProcessInfo.processInfo.systemUptime
        let count: Int64
        if let lastClick, lastClick.button == button, now - lastClick.time <= NSEvent.doubleClickInterval,
           hypot(point.x - lastClick.point.x, point.y - lastClick.point.y) <= 12, lastClick.count < .max {
            count = lastClick.count + 1
        } else {
            count = 1
        }
        let posted = ScopedPopupClickPoster.click(pid: pid, windowID: windowID, at: point, within: frame,
                                                 button: button, count: count, webTracking: webTracking,
                                                 canPress: {
            pointerRefusal(target, at: point, access: ScopedAXAccess(), exactLeaf: exactLeaf,
                           allowsAction: allowsAction, noteFreshPath: noteFreshPath) == nil
        }, buttonsDown: ScopedWheelHit.buttonsDown, activate: {
            // A native click is the window's own event: it must be key and its app frontmost, or
            // the app drops it. Web tracking already runs after the same raise.
            guard let process = NSRunningApplication(processIdentifier: pid) else { return }
            WindowSizer.focusPickedWindow(window, app: process, allowsAction: allowsAction)
        })
        lastClick = posted ? (button, point, now, count) : nil
        if webTracking {
            popupLog.notice("popup.click posted=\(posted) open=\(inOpenPopup)")
        }
        return posted ? nil : .denied
    }

    private func pointerRefusal(_ target: AXUIElement, at point: CGPoint, access: ScopedAXAccess, exactLeaf: AXUIElement?,
                                allowsAction: () -> Bool, noteFreshPath: FreshNamingPath? = nil) -> ScopedPopupClick.Refusal? {
        guard allowsAction(), !ScopedWheelHit.buttonsDown() else { return .denied }
        var gate = ScopedPopupClick.Gate(
            allowsAction: true,
            trusted: AXIsProcessTrusted(),
            secureInput: IsSecureEventInputEnabled(),
            postEventAccess: CGPreflightPostEventAccess(),
            launchMatches: false,
            frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
            windowFocused: WindowSizer.isFocused(window, pid: pid),
            pointInside: ScopedPopupClick.strictlyInside(point, frame),
            uncovered: pointUncovered(point),
            targetAtPoint: false,
            targetInWindow: false,
            unprotected: false,
            ownerMatches: false
        )
        if let live = NSRunningApplication(processIdentifier: pid) {
            gate.launchMatches = launched.matches(live)
        }
        var screen = gate
        screen.targetAtPoint = true
        screen.targetInWindow = true
        screen.unprotected = true
        screen.ownerMatches = true
        if let refusal = ScopedPopupClick.refusal(screen) {
            popupLog.notice("popup.refuse stage=screen reason=\(refusal.rawValue, privacy: .public)")
            return refusal
        }
        let hit = verifiedHit(at: point, target: target, access: access, exactLeaf: exactLeaf,
                              noteFreshPath: noteFreshPath)
        gate.ownerMatches = hit.ownerMatches
        gate.unprotected = hit.unprotected
        gate.targetInWindow = hit.inWindow
        gate.targetAtPoint = hit.coversTarget
        if let refusal = ScopedPopupClick.refusal(gate) {
            popupLog.notice("popup.refuse stage=hit reason=\(refusal.rawValue, privacy: .public)")
            return refusal
        }
        // AX reads may have taken time. Read the screen and local input again at the post boundary.
        guard WindowSizer.isFocused(window, pid: pid) else { return .unfocused }
        guard pointUncovered(point) else { return .occluded }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return .notFrontmost }
        guard !IsSecureEventInputEnabled() else { return .secureInput }
        guard !ScopedWheelHit.buttonsDown() else { return .denied }
        return allowsAction() ? nil : .denied
    }

    /// The system-wide element at `point` belongs to this process and is unprotected, and the
    /// app's own element there descends from the shared window through `target`.
    private func verifiedHit(at point: CGPoint, target: AXUIElement, access: ScopedAXAccess,
                             exactLeaf: AXUIElement?,
                             noteFreshPath: FreshNamingPath? = nil) -> ScopedPopupClick.Hit {
        let miss = ScopedPopupClick.Hit(ownerMatches: false, unprotected: false, inWindow: false, coversTarget: false)
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.05)
        var top: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &top) == .success,
              let top else { return miss }
        var owner: pid_t = 0
        guard AXUIElementGetPid(top, &owner) == .success, owner == pid else { return miss }
        guard ScopedAXAccess.unprotected(top, prepare: access.prepare) else {
            return .init(ownerMatches: true, unprotected: false, inWindow: false, coversTarget: false)
        }
        var appHit: AXUIElement?
        guard access.prepare(app),
              AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &appHit) == .success,
              let appHit, let path = access.path(from: appHit, through: window, pid: pid) else {
            return .init(ownerMatches: true, unprotected: true, inWindow: false, coversTarget: false)
        }
        // Roles already recorded while this path was read. Naming compares the editor and any
        // intervening button. This does not read an action list.
        noteFreshPath?(path.map { access.roleNotes.role(of: $0) }, path)
        let targetOnPath = path.contains { CFEqual($0, target) }
        let covers: Bool
        if let exactLeaf {
            covers = targetOnPath && CFEqual(exactLeaf, appHit)
        } else if targetOnPath {
            covers = true
        } else {
            covers = ScopedPopupClick.coarseHitCoversTarget(role: access.readString(appHit, kAXRoleAttribute),
                                                            frame: access.frame(of: target), at: point) {
                access.path(from: target, through: window, pid: pid)?.dropFirst().contains { CFEqual($0, appHit) } == true
            }
        }
        return .init(ownerMatches: true, unprotected: true, inWindow: true, coversTarget: covers)
    }

    static func usesPanelPointer(process: NSRunningApplication, window: AXUIElement?, noAXWindows: Bool) -> Bool {
        let agent = process.bundleURL.flatMap { Bundle(url: $0) }?
            .object(forInfoDictionaryKey: "LSUIElement")
        let floating = window.map { ScopedAXAccess().readString($0, kAXSubroleAttribute) == "AXFloatingWindow" } ?? false
        return ScopedPopupClick.permitsPanelRouting(bundleID: process.bundleIdentifier,
                                                   accessory: process.activationPolicy == .accessory,
                                                   agent: ScopedPopupClick.isAgent(from: agent), floatingWindow: floating,
                                                   noAXWindows: noAXWindows)
    }

    static func applyPanelPointer(_ event: InputEvent, share: ScopedWindowShare, fieldTap: String? = nil,
                                  continuousScroll: Bool = false, pointerWatch _: PointerWatch,
                                  onAccepted: () -> Void = {}, allowsAction: @escaping () -> Bool,
                                  onEditor: @escaping (AXUIElement) -> Void = { _ in }) {
        let frame = share.frame
        guard frame.width.isFinite, frame.height.isFinite, frame.width >= 1, frame.height >= 1 else { return }
        let x: Double, y: Double
        let input: ScopedPanelPointer.Input
        switch event {
        case .pointer(.leftUp, let px, let py, _):
            (x, y, input) = (px, py, .click(.left))
        case .pointer(.rightUp, let px, let py, _):
            (x, y, input) = (px, py, .click(.right))
        case .scroll(let px, let py, let dx, let dy):
            guard ScopedScroll.accepts(dx: dx, dy: dy), px.isFinite, py.isFinite,
                  (0..<1).contains(px), (0..<1).contains(py), allowsAction() else { return }
            let now = ProcessInfo.processInfo.systemUptime
            var stroke = ScopedScroll.Stroke(x: px, y: py, frame: frame, last: now)
            if continuousScroll, let existing = share.panelScrollStroke,
               existing.continues(x: px, y: py, frame: frame, now: now) {
                stroke = existing
                stroke.last = now
            }
            var remainder = CGPoint(x: stroke.horizontal.pending, y: stroke.vertical.pending)
            let wheel = ScopedPanelPointer.scrollWheel(dx: dx, dy: dy, frame: frame, remainder: &remainder)
            if continuousScroll {
                stroke.horizontal.pending = remainder.x
                stroke.vertical.pending = remainder.y
                share.panelScrollStroke = stroke
            }
            guard let wheel else { return }
            (x, y, input) = (px, py, .scroll(wheel))
        default:
            return
        }
        let pid = share.process.processIdentifier
        let id = share.window.windowID
        guard x.isFinite, y.isFinite, (0..<1).contains(x), (0..<1).contains(y) else { return }
        let point = ScopedWheelScroll.wholePoint(CGPoint(x: frame.minX + x * frame.width,
                                                          y: frame.minY + y * frame.height))
        guard allowsAction(), AXIsProcessTrusted(), !IsSecureEventInputEnabled(), CGPreflightPostEventAccess(),
              ScopedPopupClick.strictlyInside(point, frame),
              visibleFrames().contains(where: { $0.contains(point) }) else { return }

        // A failed or ambiguous window match never authorizes the CG-only path.
        let window: AXUIElement?
        if let matched = share.fitElement, WindowSizer.frame(of: matched) == frame {
            window = matched
        } else if ScopedReveal.hasAXWindows(pid: pid) == false {
            window = nil
        } else {
            guard let matched = WindowSizer.scopedElement(windowID: id, pid: pid, title: "", bounds: frame) else { return }
            window = matched
        }
        guard let process = NSRunningApplication(processIdentifier: pid), share.launched.matches(process),
              usesPanelPointer(process: process, window: window, noAXWindows: window == nil) else { return }
        let root = AXUIElementCreateApplication(pid)
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.05)
        func pathAt(_ position: CGPoint, access: ScopedAXAccess) -> [AXUIElement]? {
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(system, Float(position.x), Float(position.y), &hit) == .success,
                  let hit, !CFEqual(hit, root) else { return nil }
            return access.path(from: hit, through: window ?? root, pid: pid)
        }
        let access = ScopedAXAccess()
        let path = pathAt(point, access: access)
        let verified = path != nil
        let gate = ScopedPopupClick.Gate(
            allowsAction: allowsAction(), trusted: AXIsProcessTrusted(), secureInput: IsSecureEventInputEnabled(),
            postEventAccess: CGPreflightPostEventAccess(), launchMatches: share.launched.matches(process),
            frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
            windowFocused: window.map { WindowSizer.isFocused($0, pid: pid) } ?? false,
            pointInside: ScopedPopupClick.strictlyInside(point, frame),
            uncovered: pointUncovered(point, windowID: id, pid: pid, expectedBounds: frame),
            targetAtPoint: verified, targetInWindow: verified, unprotected: verified,
            ownerMatches: verified)
        guard ScopedPopupClick.panelRefusal(gate, eligible: true) == nil,
              !ScopedWheelHit.buttonsDown(), let source = CGEventSource(stateID: .privateState) else { return }
        let editor: ScopedFieldEditor<AXUIElement>?
        if case .click(.left) = input, window != nil {
            editor = share.actions?.fieldEditor
        } else {
            editor = nil
        }
        let field = editor == nil ? nil : path?.dropLast().first {
            ScopedAXAccess.textEditor($0, prepare: access.prepare) == true
        }
        // Send to the verified panel's process while keeping the local pointer where it is.
        let posted = ScopedPanelPointer.post(input, gate: gate, eligible: true, windowID: id, at: point, source: source,
                                             stillAllowed: {
            pathAt(point, access: ScopedAXAccess()) != nil
                && ScopedPanelPointer.canPlacePointer(localIdle: ScopedWheelHit.localIdle(),
                                                       snapshot: ScopedWheelHit.snapshot(windowID: id, pid: pid), frame: frame)
                && pointUncovered(point, windowID: id, pid: pid, expectedBounds: frame)
                && !ScopedWheelHit.buttonsDown() && CGPreflightPostEventAccess()
                && !IsSecureEventInputEnabled() && allowsAction()
        }, send: { event, _ in
            event.postToPid(pid)
        })
        if posted { onAccepted() }
        if posted, let editor {
            if let field {
                editor.select(field, fieldTap: fieldTap, allowsAction: allowsAction)
                onEditor(field)
            } else {
                editor.clear()
            }
        }
    }

    /// The shared window's live bounds, and whether `point` is strictly inside them with nothing above it.
    /// `bounds` is nil when the window list did not yield them. Callers that pass `expectedBounds` still
    /// fold a mismatch into `uncovered`. The row write compares the returned bounds itself.
    private struct CoverReading {
        var uncovered: Bool
        var bounds: CGRect?
    }

    /// `point` is strictly inside the shared window's live bounds and no window above it covers it.
    private func pointUncovered(_ point: CGPoint) -> Bool {
        coverReading(point).uncovered
    }

    /// The cover query and the bounds it observed.
    private func coverReading(_ point: CGPoint) -> CoverReading {
        Self.coverReading(point, windowID: windowID, pid: pid, checkNotificationCenterOverlay: true)
    }

    static func pointUncovered(_ point: CGPoint, windowID: CGWindowID, pid: pid_t,
                                       expectedBounds: CGRect? = nil, checkNotificationCenterOverlay: Bool = false) -> Bool {
        coverReading(point, windowID: windowID, pid: pid, expectedBounds: expectedBounds,
                     checkNotificationCenterOverlay: checkNotificationCenterOverlay).uncovered
    }

    private static func coverReading(_ point: CGPoint, windowID: CGWindowID, pid: pid_t,
                                     expectedBounds: CGRect? = nil, checkNotificationCenterOverlay: Bool = false) -> CoverReading {
        guard let own = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let mine = own.first(where: { Self.windowNumber($0) == windowID }),
              Self.pid(mine) == pid,
              (mine[kCGWindowIsOnscreen as String] as? Bool) == true,
              let bounds = Self.bounds(mine) else {
            return CoverReading(uncovered: false, bounds: nil)
        }
        let boundsMatch = expectedBounds.map({ $0 == bounds }) ?? true
        guard boundsMatch, ScopedPopupClick.strictlyInside(point, bounds),
              let above = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements], windowID) as? [[String: Any]]
        else { return CoverReading(uncovered: false, bounds: bounds) }
        var covers: [ScopedPopupClick.Cover] = []
        for info in above {
            guard let rect = Self.bounds(info) else { return CoverReading(uncovered: false, bounds: bounds) }
            covers.append(.init(rect: rect, alpha: Self.alpha(info), owner: info[kCGWindowOwnerName as String] as? String,
                                windowID: Self.windowNumber(info) ?? 0, pid: Self.pid(info),
                                layer: info[kCGWindowLayer as String] as? Int,
                                sharingState: info[kCGWindowSharingState as String] as? UInt32))
        }
        let clear = !ScopedPopupClick.occluded(point, by: covers, unreadable: false, visibleFrames: Self.visibleFrames(),
                                              curtains: RaisedCurtainRegistry.current()) { cover in
            guard checkNotificationCenterOverlay else { return false }
            return cover.isNonblockingNotificationCenter(sharedWindowID: windowID, displayFrames: WindowSizer.displayFrames(),
                                                         runningBundle: { pid in
                guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
                      let url = app.bundleURL, url.isFileURL else { return nil }
                return (app.bundleIdentifier, url.resolvingSymlinksInPath().path)
            }, mouseDownWindow: {
                guard let primary = NSScreen.screens.first else { return nil }
                let appKitPoint = NSPoint(x: point.x, y: primary.frame.maxY - point.y)
                return NSWindow.windowNumber(at: appKitPoint, belowWindowWithWindowNumber: 0)
            })
        }
        return CoverReading(uncovered: clear, bounds: bounds)
    }

    /// Display visible frames in CG top-left points (menu bar and Dock excluded).
    private static func visibleFrames() -> [CGRect] {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return [] }
        return NSScreen.screens.map { screen in
            let visible = screen.visibleFrame
            return CGRect(x: visible.minX, y: primaryHeight - visible.maxY, width: visible.width, height: visible.height)
        }
    }

    private static func windowNumber(_ info: [String: Any]) -> UInt32? {
        let raw = info[kCGWindowNumber as String]
        if let id = raw as? UInt32 { return id }
        if let id = raw as? Int, id >= 0 { return UInt32(id) }
        return (raw as? NSNumber)?.uint32Value
    }

    private static func pid(_ info: [String: Any]) -> pid_t? {
        let raw = info[kCGWindowOwnerPID as String]
        if let pid = raw as? pid_t { return pid }
        if let pid = raw as? Int { return pid_t(pid) }
        return (raw as? NSNumber).map { pid_t($0.int32Value) }
    }

    private static func alpha(_ info: [String: Any]) -> Double {
        if let alpha = info[kCGWindowAlpha as String] as? Double { return alpha }
        return (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
    }

    private static func bounds(_ info: [String: Any]) -> CGRect? {
        (info[kCGWindowBounds as String] as? [String: Any]).flatMap {
            CGRect(dictionaryRepresentation: $0 as CFDictionary)
        }
    }

    // MARK: Continuous scrolling (`Hello.scopedScroll` 1, ScopedScroll)

    /// How one axis of a stroke moves its content: a scroll bar with the area's extent (proportional, in points), a
    /// scroll bar without one (one bounded step), the area's page actions (one page), or, vertically and only when the
    /// path offers none of these, reveals of content out of view in the anchor's region (ScopedRevealScroller). Each element was proved to
    /// descend from the shared window when the stroke began, and is proved again every `reverify` seconds.
    private enum ScrollTarget {
        case proportional(bar: AXUIElement, visible: Double, document: Double)
        case step(bar: AXUIElement)
        case page(area: AXUIElement)
        case reveal(ScopedRevealScroller)

        var element: AXUIElement {
            switch self {
            case .proportional(let bar, _, _), .step(let bar): return bar
            case .page(let area): return area
            case .reveal(let scroller): return scroller.region
            }
        }
    }

    private static let reverify: TimeInterval = 0.5
    private var stroke: ScopedScroll.Stroke?
    private var horizontalTarget: ScrollTarget?
    private var verticalTarget: ScrollTarget?
    private var verifiedAt: TimeInterval = 0
    /// Horizontal target search for the current stroke. Unresolved does not mean "no bar".
    private var wheelSearch = ScopedWheelSearch()

    func scrollBoundary(_ phase: ScrollPhase) {
        switch phase {
        case .began:
            endStroke()
            wheel.phase = .scroll
        case .ended:
            finishWheelPhase()
            wheel.phase = .idle
        case .momentumBegan:
            finishWheelPhase()
            wheel.phase = .momentum
        case .momentumEnded:
            endStroke()
        }
    }

    func endStroke() {
        pendingPopupRetry?.cancel()
        pendingPopupRetry = nil
        releaseWheel()
        resetScrollTargets()
    }

    private func resetScrollTargets() {
        stroke = nil
        horizontalTarget = nil
        verticalTarget = nil
        wheelSearch.begin()
    }

    /// Stop, disconnect, refit or share replacement.
    func releaseWheel(why: String = "stop") {
        finishWheelPhase()
        wheel = WheelGesture()
    }

    /// A local pointer or another input route took over.
    func dropWheel(why: String = "foreign") {
        wheelTimeout?.cancel()
        wheelTimeout = nil
        wheelAllows = { false }
        wheel = WheelGesture()
    }

    /// One continuous delta: the content under the stroke's anchor moves `dx`, `dy` of the frame, natural sign, through
    /// a verified pixel wheel, or through the nearest Accessibility scroll targets per axis.
    func scrollContinuously(x: Double, y: Double, dx: Double, dy: Double,
                            onAccepted: () -> Void = {}, allowsAction: @escaping () -> Bool) {
        guard ScopedScroll.accepts(dx: dx, dy: dy), x.isFinite, y.isFinite,
              (0..<1).contains(x), (0..<1).contains(y), frame.width > 0, frame.height > 0, allowsAction() else { return }
        let point = CGPoint(x: frame.minX + x * frame.width, y: frame.minY + y * frame.height)
        if postWheel(at: point, dx: dx, dy: dy, allowsAction: allowsAction) {
            resetScrollTargets()
            onAccepted()
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let access = ScopedAXAccess()
        if stroke?.continues(x: x, y: y, frame: frame, now: now) != true {
            resetScrollTargets()
            stroke = ScopedScroll.Stroke(x: x, y: y, frame: frame, last: now)
            resolveTargets(x: x, y: y, access: access)
            verifiedAt = now
        } else if wheelSearch.takeRetry(dx: dx, dy: dy) {
            // One horizontal-only retry for this stroke. A vertical-dominant packet does not take it,
            // and a timeout here leaves the vertical target that the first search already found.
            resolveHorizontal(x: x, y: y, access: access)
            verifiedAt = now
        } else if now - verifiedAt >= Self.reverify {
            // A view replaced mid-stroke: its element no longer reaches the window, and the stroke stops acting.
            for target in [horizontalTarget, verticalTarget].compactMap({ $0 }) {
                guard access.path(from: target.element, through: window, pid: pid) != nil else {
                    horizontalTarget = nil
                    verticalTarget = nil
                    break
                }
            }
            verifiedAt = now
        }
        guard var current = stroke, allowsAction() else { return }
        let hasScrollTarget = (dx != 0 && horizontalTarget != nil) || (dy != 0 && verticalTarget != nil)
        if hasScrollTarget { onAccepted() }
        current.last = now
        if dy != 0, let target = verticalTarget {
            move(target, axis: &current.vertical, fraction: dy, extent: frame.height, vertical: true,
                 access: access, allowsAction: allowsAction)
        }
        if dx != 0, let target = horizontalTarget {
            move(target, axis: &current.horizontal, fraction: dx, extent: frame.width, vertical: false,
                 access: access, allowsAction: allowsAction)
        }
        stroke = current
    }

    /// The anchor's hit, its path to the window, and the nearest ancestor that can scroll each axis.
    /// A search that runs out of time leaves horizontal unresolved and is retried on the next horizontal delta.
    private func resolveTargets(x: Double, y: Double, access: ScopedAXAccess) {
        horizontalTarget = nil
        verticalTarget = nil
        wheelSearch.begin()
        var hit: AXUIElement?
        guard access.prepare(app) else {
            if !access.hasTime { wheelSearch.timedOut() }
            return
        }
        guard AXUIElementCopyElementAtPosition(app, Float(frame.minX + x * frame.width),
                                               Float(frame.minY + y * frame.height), &hit) == .success,
              let hit else {
            if !access.hasTime { wheelSearch.timedOut() }
            return
        }
        guard let path = access.path(from: hit, through: window, pid: pid) else {
            if !access.hasTime { wheelSearch.timedOut() }
            return
        }
        let horizontal = walkHorizontal(path, access: access, vertical: true)
        wheelSearch.finishWalk(horizontal, hasTime: access.hasTime)
        if verticalTarget == nil, access.hasTime,
           let scroller = ScopedRevealScroller(path: path, window: window, pid: pid, anchorX: frame.minX + x * frame.width, anchorY: frame.minY + y * frame.height,
                                               windowFrame: frame, access: access) {
            verticalTarget = .reveal(scroller)
        }
    }

    /// The horizontal search alone. The vertical target this stroke already found stays.
    private func resolveHorizontal(x: Double, y: Double, access: ScopedAXAccess) {
        let vertical = verticalTarget
        defer { verticalTarget = vertical }
        guard access.prepare(app) else {
            if !access.hasTime { wheelSearch.timedOut() }
            return
        }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(frame.minX + x * frame.width),
                                               Float(frame.minY + y * frame.height), &hit) == .success,
              let hit else {
            if !access.hasTime { wheelSearch.timedOut() }
            return
        }
        guard let path = access.path(from: hit, through: window, pid: pid) else {
            if !access.hasTime { wheelSearch.timedOut() }
            return
        }
        let horizontal = walkHorizontal(path, access: access, vertical: false)
        wheelSearch.finishWalk(horizontal, hasTime: access.hasTime)
    }

    /// Vertical is read only on the first search. A failed horizontal read is remembered and the walk
    /// goes on outward, as `7a997e2b` did: an outer bar is still the target, and with none the search
    /// is indeterminate. A read that fails after the budget ran out leaves it unresolved.
    private func walkHorizontal(_ path: [AXUIElement], access: ScopedAXAccess, vertical: Bool) -> ScopedWheelSearch.WalkOutcome<ScrollTarget> {
        let outcome = ScopedWheelSearch.walkTargets(
            path,
            vertical: vertical,
            hasTime: { access.hasTime },
            readVertical: { readVertical(in: $0, access: access) },
            readHorizontal: { readHorizontal(in: $0, access: access) }
        )
        if vertical { verticalTarget = outcome.vertical }
        horizontalTarget = outcome.horizontal
        return outcome
    }

    /// The horizontal bar, then the page action, as `readVertical(in:access:)` reads the vertical ones. A failed bar read
    /// still reads the page action, as `7a997e2b` did, and reports the failure with it.
    private func readHorizontal(in area: AXUIElement, access: ScopedAXAccess) -> ScopedWheelSearch.HorizontalHit<ScrollTarget> {
        var bar = ScopedWheelSearch.Read.missing
        switch access.copyElement(area, kAXHorizontalScrollBarAttribute as String) {
        case .failed:
            bar = .failed
        case .value(let element):
            if access.path(from: element, through: area, pid: pid) != nil, access.isScrollBar(element) {
                return .init(target: barTarget(element, in: area, vertical: false, access: access), bar: .found, actions: .missing)
            }
        case .missing:
            break
        }
        switch access.copyActionNames(area) {
        case .failed:
            return .init(target: nil, bar: bar, actions: .failed)
        case .missing:
            return .init(target: nil, bar: bar, actions: .missing)
        case .value(let names):
            guard names.contains("AXScrollRightByPage") else { return .init(target: nil, bar: bar, actions: .missing) }
            return .init(target: .page(area: area), bar: bar, actions: .found)
        }
    }

    private func readVertical(in area: AXUIElement, access: ScopedAXAccess) -> ScrollTarget? {
        if let bar = access.element(area, kAXVerticalScrollBarAttribute), access.path(from: bar, through: area, pid: pid) != nil,
           access.isScrollBar(bar) {
            return barTarget(bar, in: area, vertical: true, access: access)
        }
        return access.supports("AXScrollDownByPage", on: area) ? .page(area: area) : nil
    }

    /// A scroll bar that cannot move this axis is nil, so the next area out may scroll.
    /// The horizontal walk uses the same rule and does not treat that nil as a failed read.
    private func barTarget(_ bar: AXUIElement, in area: AXUIElement, vertical: Bool, access: ScopedAXAccess) -> ScrollTarget? {
        guard let visible = access.size(of: area) else { return .step(bar: bar) }
        let shown = vertical ? visible.height : visible.width
        let whole: CGFloat
        if let contents = access.firstContents(of: area), access.path(from: contents, through: area, pid: pid) != nil,
           let document = access.size(of: contents), (vertical ? document.height : document.width) > shown {
            whole = vertical ? document.height : document.width
        } else if let ratio = access.scrollThumbRatio(bar, vertical: vertical) {
            whole = shown / ratio
        } else {
            return .step(bar: bar)
        }
        guard ScopedScroll.valueStep(contentPoints: 1, visible: shown, document: whole) != nil else { return nil }
        return .proportional(bar: bar, visible: shown, document: whole)
    }

    private func move(_ target: ScrollTarget, axis: inout ScopedScroll.Axis, fraction: Double, extent: Double,
                      vertical: Bool, access: ScopedAXAccess, allowsAction: () -> Bool) {
        switch target {
        case .proportional(let bar, let visible, let document):
            guard let points = axis.proportional(fraction, extent: extent),
                  let step = ScopedScroll.valueStep(contentPoints: points, visible: visible, document: document) else { return }
            access.scroll(bar, by: step, allowsAction: allowsAction)
        case .step(let bar):
            guard let direction = axis.page(fraction) else { return }
            access.scroll(bar, by: direction > 0 ? -0.12 : 0.12, allowsAction: allowsAction)
        case .page(let area):
            guard let direction = axis.page(fraction), allowsAction(), access.prepare(area) else { return }
            AXUIElementPerformAction(area, ScopedScroll.pageAction(vertical: vertical, delta: direction) as CFString)
        case .reveal(let scroller):
            guard vertical else { return }
            scroller.move(fraction: fraction, extent: extent, allowsAction: allowsAction)
        }
    }

    // MARK: Scoped wheel

    private struct WheelGesture {
        enum Phase { case idle, scroll, momentum }

        var phase = Phase.idle
        private(set) var anchor: CGPoint?
        private var started = false
        private var remainder = CGPoint.zero

        mutating func delta(dx: Double, dy: Double, frame: CGRect, at point: CGPoint,
                            post: (ScopedWheelScroll.PostedWheel) -> Bool) -> Bool {
            var next = remainder
            if var wheel = ScopedPanelPointer.scrollWheel(dx: dx, dy: dy, frame: frame, remainder: &next) {
                switch phase {
                case .idle: break
                case .scroll:
                    wheel.scrollPhase = Int64((started ? CGScrollPhase.changed : .began).rawValue)
                case .momentum:
                    wheel.momentumPhase = Int64((started ? CGMomentumScrollPhase.continuous : .begin).rawValue)
                }
                guard post(wheel) else { return false }
                started = phase != .idle
            }
            if phase != .idle { anchor = point }
            remainder = next
            return true
        }

        mutating func discardRemainder() {
            remainder = .zero
        }

        mutating func finish() -> (point: CGPoint, wheel: ScopedWheelScroll.PostedWheel)? {
            defer {
                started = false
                anchor = nil
            }
            guard started, let anchor else { return nil }
            var wheel = ScopedWheelScroll.PostedWheel.horizontal(0)
            switch phase {
            case .idle: return nil
            case .scroll: wheel.scrollPhase = Int64(CGScrollPhase.ended.rawValue)
            case .momentum: wheel.momentumPhase = Int64(CGMomentumScrollPhase.end.rawValue)
            }
            return (anchor, wheel)
        }
    }

    private var wheelAllows: () -> Bool = { false }

    private func postWheel(at requestedPoint: CGPoint, dx: Double, dy: Double,
                           allowsAction: @escaping () -> Bool) -> Bool {
        guard postPointerEvents, let wheelSource, frame.width.isFinite, frame.height.isFinite,
              frame.width > 0, frame.height > 0 else { return false }
        let point = wheel.anchor ?? requestedPoint
        guard pointerRefusal(window, at: point, access: ScopedAXAccess(), exactLeaf: nil,
                             allowsAction: allowsAction) == nil else {
            wheel.discardRemainder()
            return false
        }
        guard wheel.delta(dx: dx, dy: dy, frame: frame, at: point, post: {
            ScopedWheelPoster.post($0, at: point, windowID: windowID, pid: pid, source: wheelSource)
        }) else {
            wheel.discardRemainder()
            return false
        }
        if wheel.phase != .idle {
            wheelAllows = allowsAction
            wheelTimeout?.cancel()
            let delay: Duration = wheel.phase == .momentum ? .milliseconds(500) : .seconds(2)
            wheelTimeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.finishWheelPhase()
            }
        }
        return true
    }

    private func finishWheelPhase() {
        wheelTimeout?.cancel()
        wheelTimeout = nil
        let allowsAction = wheelAllows
        wheelAllows = { false }
        guard let ending = wheel.finish(), postPointerEvents, let wheelSource,
              pointerRefusal(window, at: ending.point, access: ScopedAXAccess(), exactLeaf: nil,
                             allowsAction: allowsAction) == nil else { return }
        _ = ScopedWheelPoster.post(ending.wheel, at: ending.point, windowID: windowID, pid: pid, source: wheelSource)
    }
}

/// One time budget for the complete pointer action. Set a short timeout on the exact element
/// before each AX call, including the final write, and cap that timeout at the remaining budget.
struct ScopedAXAccess {
    private let deadline: TimeInterval

    /// `deadline` is a `ProcessInfo.systemUptime` time, 0.25 s from now by default.
    init(deadline: TimeInterval = ProcessInfo.processInfo.systemUptime + 0.25) {
        self.deadline = deadline
    }

    var hasTime: Bool { ProcessInfo.processInfo.systemUptime < deadline }

    func prepare(_ element: AXUIElement) -> Bool {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { return false }
        return AXUIElementSetMessagingTimeout(element, Float(min(0.025, remaining))) == .success
    }

    /// Set when a path read already copied an `AXWebArea` role. The wheel uses it and does not read the role again.
    final class WebSeen {
        var saw = false
    }

    /// Successful role reads for this tap. A later failure does not erase one: the path's protection
    /// read is the evidence a yield reuses, so a timeout cannot turn a button or checkbox into a cell.
    final class RoleNotes {
        private var found: [(element: AXUIElement, role: String)] = []

        func note(_ element: AXUIElement, _ role: String) {
            if let index = found.firstIndex(where: { CFEqual($0.element, element) }) {
                found[index].role = role
            } else {
                found.append((element, role))
            }
        }

        func role(of element: AXUIElement) -> String? {
            found.first(where: { CFEqual($0.element, element) })?.role
        }
    }

    let roleNotes = RoleNotes()

    /// Every action-list result for this tap, oldest first, including an unknown result and a
    /// failed prepare. Naming reuses only a known result that follows the latest unknown result
    /// (`reusableLeafPress`). A known result from before that unknown result is not reused.
    /// Later reads still ask Accessibility; this does not answer them from the note.
    final class ActionNotes {
        private var found: [(element: AXUIElement, reads: [ScopedPopupClick.ActionLookup])] = []

        func note(_ element: AXUIElement, _ press: ScopedPopupClick.ActionLookup) {
            if let index = found.firstIndex(where: { CFEqual($0.element, element) }) {
                found[index].reads.append(press)
            } else {
                found.append((element, [press]))
            }
        }

        func known(of element: AXUIElement) -> ScopedPopupClick.ActionLookup? {
            guard let reads = found.first(where: { CFEqual($0.element, element) })?.reads else { return nil }
            return ScopedPopupClick.reusableLeafPress(reads)
        }
    }

    let actionNotes = ActionNotes()

    func path(from leaf: AXUIElement, through root: AXUIElement, pid: pid_t, web: WebSeen? = nil) -> [AXUIElement]? {
        let notes = roleNotes
        return ScopedAXPath.resolve(from: leaf, through: root, withinBudget: { hasTime }, allowed: { node in
            var owner: pid_t = 0
            return prepare(node) && AXUIElementGetPid(node, &owner) == .success && owner == pid
                && Self.unprotected(node, prepare: prepare, web: web, noteRole: { notes.note($0, $1) })
        }, parent: { element($0, kAXParentAttribute) })
    }

    static func unprotected(_ element: AXUIElement, prepare: (AXUIElement) -> Bool, web: WebSeen? = nil,
                            noteRole: ((AXUIElement, String) -> Void)? = nil) -> Bool {
        protection(element, prepare: prepare, web: web, noteRole: noteRole) == false
    }

    /// Nil means the protection metadata could not be verified.
    static func protection(_ element: AXUIElement, prepare: (AXUIElement) -> Bool, web: WebSeen? = nil,
                           noteRole: ((AXUIElement, String) -> Void)? = nil) -> Bool? {
        for attribute in [kAXRoleAttribute, kAXSubroleAttribute] {
            guard prepare(element) else { return nil }
            var value: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
            if attribute == kAXSubroleAttribute, result == .attributeUnsupported || result == .noValue { continue }
            guard result == .success, let name = value as? String else { return nil }
            if attribute == kAXRoleAttribute { noteRole?(element, name) }
            if name == "AXWebArea" { web?.saw = true }
            if ScopedPopupClick.roleIsProtected(name, subrole: nil, protectedContent: nil) { return true }
        }
        guard prepare(element) else { return nil }
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, "AXProtectedContent" as CFString, &value)
        if result == .success, let value, CFGetTypeID(value) == CFBooleanGetTypeID() {
            return ScopedPopupClick.roleIsProtected(nil, subrole: nil, protectedContent: (value as? Bool) == true)
        }
        if result == .attributeUnsupported || result == .noValue { return false }
        return nil
    }

    /// Role for the cell yield. A non-empty non-cell role already read on this tap is reused and not
    /// read again. A cell, or a target with no such role, is read once; a failure keeps a cell role
    /// already seen, or leaves the role unknown so the yield can still treat it as a possible cell.
    func roleForCellYield(_ node: AXUIElement) -> String? {
        if let known = roleNotes.role(of: node), !known.isEmpty, known != (kAXCellRole as String) {
            return known
        }
        if let fresh = readString(node, kAXRoleAttribute) {
            return fresh
        }
        return roleNotes.role(of: node)
    }

    func element(_ node: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = read(node, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    /// A horizontal bar or action-name read. `missing` is a completed empty answer. `failed` is an
    /// error or a timeout, and must not be treated as "no bar". The walk counts it as a failed read
    /// only while the search budget remains; past the budget it is the search timing out.
    enum Fetch<Value> {
        case value(Value)
        case missing
        case failed
    }

    func copyElement(_ node: AXUIElement, _ attribute: String) -> Fetch<AXUIElement> {
        guard prepare(node) else { return .failed }
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(node, attribute as CFString, &value)
        if result == .attributeUnsupported || result == .noValue { return .missing }
        guard result == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .failed }
        return .value(unsafeBitCast(value, to: AXUIElement.self))
    }

    func copyActionNames(_ node: AXUIElement) -> Fetch<[String]> {
        guard prepare(node) else { return .failed }
        var names: CFArray?
        let result = AXUIElementCopyActionNames(node, &names)
        if result == .attributeUnsupported || result == .noValue { return .missing }
        guard result == .success, let names = names as? [String] else { return .failed }
        return .value(names)
    }

    /// What one editor read established. `takesText` is `acceptsTyping`: the control can take text now.
    /// `provisionalFocus` is `editsTextField`: an enabled field may be focused before its value is writable.
    /// Nil from `editorKind` means the read could not be finished. `recognized` is false for a row, a
    /// button, or any role that is not a text field, text area, combo box, search field, or the group
    /// around a search field.
    struct EditorClassification: Equatable {
        var recognized: Bool
        var takesText: Bool
        var provisionalFocus: Bool
        /// The role and subrole this read already took. A later button probe reuses them.
        var role: String
        var subrole: String?
    }

    /// Whether a tap edits `element`, and whether that element can take text. An enabled text field,
    /// text area, combo box, search field, or the group around a search field can be focused before its
    /// value is writable. The keyboard uses `takesText` only. A button, a row, a secure field that cannot
    /// already take text, and an omitted `AXEnabled` without a writable text attribute are not editors.
    static func editorKind(_ element: AXUIElement, prepare: (AXUIElement) -> Bool) -> EditorClassification? {
        var value: CFTypeRef?
        guard prepare(element),
              AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) == .success,
              let role = value as? String else { return nil }
        value = nil
        var subrole: String?
        if prepare(element),
           AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &value) == .success {
            subrole = value as? String
        }
        let recognized = ScopedPopupClick.recognizesEditor(role: role, subrole: subrole)
        guard recognized else {
            return EditorClassification(recognized: false, takesText: false, provisionalFocus: false,
                                       role: role, subrole: subrole)
        }
        value = nil
        var enabled = false
        var enabledOmitted = false
        guard prepare(element) else { return nil }
        switch AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &value) {
        case .success:
            guard let value, CFGetTypeID(value) == CFBooleanGetTypeID(), (value as? Bool) == true else { return nil }
            enabled = true
        case .attributeUnsupported, .noValue:
            // Some text views omit AXEnabled. That counts only when a writable text attribute is present.
            enabled = true
            enabledOmitted = true
        default:
            return nil
        }
        guard let selection = settable(element, kAXSelectedTextAttribute, prepare: prepare) else { return nil }
        guard let writableValue = selection ? true : settable(element, kAXValueAttribute, prepare: prepare) else { return nil }
        let valueSettable = selection ? false : writableValue
        // Rich web/Electron editors (CodeMirror, Monaco, Tiptap, ProseMirror) may expose a settable
        // selection range and focus without making AXValue or AXSelectedText directly settable.
        let rangeSettable: Bool
        let focusSettable: Bool
        if selection || valueSettable {
            rangeSettable = false
            focusSettable = false
        } else {
            guard let range = settable(element, kAXSelectedTextRangeAttribute, prepare: prepare) else { return nil }
            rangeSettable = range
            if range {
                guard let focus = settable(element, kAXFocusedAttribute, prepare: prepare) else { return nil }
                focusSettable = focus
            } else if let focus = settable(element, kAXFocusedAttribute, prepare: prepare) {
                focusSettable = focus
            } else {
                // An unreadable focus attribute is not a focus-only field, and the walk continues.
                focusSettable = false
            }
        }
        // An offscreen NSTextView with isEditable false and isSelectable true reports this same
        // range-and-focus pair, and it also lists AXSelectedTextRanges and AXSharedTextUIElements.
        // Rich web editors do not. A present marker blocks typing. Unknown is not absence: both
        // markers have to come back unsupported before range and focus count. A later sample that
        // reads both as absent can still allow the web editor.
        var appKitTextView = false
        if rangeSettable && focusSettable {
            let ranges = attributePresent(element, "AXSelectedTextRanges", prepare: prepare)
            let shared = attributePresent(element, "AXSharedTextUIElements", prepare: prepare)
            appKitTextView = ScopedPopupClick.appKitMarkersBlockTyping(
                selectedTextRanges: ranges, sharedTextUIElements: shared)
        }
        let takesText = ScopedPopupClick.acceptsTyping(
            role: role, subrole: subrole, enabled: enabled, settableText: selection,
            settableValue: valueSettable, settableRange: rangeSettable, settableFocus: focusSettable,
            enabledOmitted: enabledOmitted, appKitTextView: appKitTextView)
        let provisional = ScopedPopupClick.editsTextField(
            role: role, subrole: subrole, enabled: enabled, settableText: selection,
            settableValue: valueSettable, settableRange: rangeSettable, settableFocus: focusSettable,
            enabledOmitted: enabledOmitted)
        return EditorClassification(recognized: true, takesText: takesText, provisionalFocus: provisional,
                                   role: role, subrole: subrole)
    }

    /// Whether a tap edits `element`. True for provisional focus as well as a field that already takes text.
    static func textEditor(_ element: AXUIElement, prepare: (AXUIElement) -> Bool) -> Bool? {
        guard let found = editorKind(element, prepare: prepare) else { return nil }
        return found.takesText || found.provisionalFocus
    }

    /// Chrome exposes the native omnibox and the built-in New Tab search as plain text controls.
    /// Verify the toolbar is outside web content or the nearest web root is Chrome's New Tab page.
    static func chromeSearchControl(_ element: AXUIElement, prepare: (AXUIElement) -> Bool) -> Bool {
        // Not named `read`: that is ScopedAXAccess.read, which records the role for this tap.
        func copied(_ node: AXUIElement, _ attribute: String) -> CFTypeRef? {
            guard prepare(node) else { return nil }
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(node, attribute as CFString, &value) == .success ? value : nil
        }
        guard let identifier = copied(element, "AXDOMIdentifier") as? String,
              identifier == "input" || identifier == "view_1012" else { return false }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success,
              NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.google.Chrome" else { return false }
        var node = element
        var inToolbar = false
        for _ in 0..<24 {
            guard let raw = copied(node, kAXParentAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return false }
            node = unsafeBitCast(raw, to: AXUIElement.self)
            var owner: pid_t = 0
            guard AXUIElementGetPid(node, &owner) == .success, owner == pid,
                  let role = copied(node, kAXRoleAttribute) as? String else { return false }
            if role == kAXWindowRole { return identifier == "view_1012" && inToolbar }
            if role == kAXToolbarRole { inToolbar = true }
            if role == "AXWebArea" {
                return identifier == "input" && (copied(node, kAXURLAttribute) as? URL)?.absoluteString == "chrome://new-tab-page/"
            }
        }
        return false
    }

    func supports(_ action: String, on node: AXUIElement) -> Bool {
        actionLookup(action, on: node) == .lists
    }

    /// Whether `node`'s action list holds `action`, lacks it, or could not be read (`ScopedPopupClick.actionLookup`).
    func actionLookup(_ action: String, on node: AXUIElement) -> ScopedPopupClick.ActionLookup {
        guard prepare(node) else {
            // A failed prepare is an unknown read. It drops a success that predates it.
            actionNotes.note(node, .unread)
            return .unread
        }
        var names: CFArray?
        let error = AXUIElementCopyActionNames(node, &names)
        let result = ScopedPopupClick.actionLookup(error, names: names as? [String], action: action)
        actionNotes.note(node, result)
        return result
    }

    /// A known action list already read for `node` on this tap, if one returned.
    func knownAction(on node: AXUIElement) -> ScopedPopupClick.ActionLookup? {
        actionNotes.known(of: node)
    }

    func frame(of node: AXUIElement) -> CGRect? {
        guard let posVal = read(node, kAXPositionAttribute), CFGetTypeID(posVal) == AXValueGetTypeID(),
              let sizeVal = read(node, kAXSizeAttribute), CFGetTypeID(sizeVal) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(posVal, to: AXValue.self), .cgPoint, &origin),
              AXValueGetValue(unsafeBitCast(sizeVal, to: AXValue.self), .cgSize, &size),
              size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    /// The node `findActionable` chose, with the editor judgement and frame test from that search.
    /// A later classification that does not finish keeps these. The press decision does not invent
    /// an ordinary control in their place.
    struct FallbackTarget {
        var element: AXUIElement
        var editor: ScopedPopupClick.EditorHit
        var pointInsideFrame: Bool
    }

    /// Geometry-pruned fallback inside the verified window when AXUIElementCopyElementAtPosition
    /// lands on an unactionable container (such as Chrome's tab strip groups over a tab Close button).
    func findActionable(at point: CGPoint, action: String, in window: AXUIElement, pid: pid_t,
                        allowEditor: Bool, allowPointerRole: Bool = false) -> FallbackTarget? {
        var best: (element: AXUIElement, area: CGFloat, editor: ScopedPopupClick.EditorHit, inside: Bool)?
        var visited = 0
        func walk(_ node: AXUIElement, depth: Int) {
            guard ScopedPopupClick.admit(depth: depth, visited: visited, hasTime: hasTime) else { return }
            visited += 1
            var owner: pid_t = 0
            guard prepare(node), AXUIElementGetPid(node, &owner) == .success else { return }
            let ownerMatches = owner == pid
            let open = ownerMatches && Self.unprotected(node, prepare: prepare)
            guard ScopedPopupClick.branchAllowed(ownerMatches: ownerMatches, unprotected: open) else { return }
            if let rect = frame(of: node) {
                guard rect.insetBy(dx: -ScopedPopupClick.hitSlop, dy: -ScopedPopupClick.hitSlop).contains(point) else { return }
                if depth > 0 {
                    let press = supports(action, on: node) ||
                        (allowPointerRole && Self.pointerRole(node, prepare: prepare))
                    let editor: ScopedPopupClick.EditorHit
                    if allowEditor, let found = Self.editorKind(node, prepare: prepare) {
                        editor = found.takesText ? .writable : (found.provisionalFocus ? .focusOnly : .none)
                    } else {
                        editor = .none
                    }
                    if ScopedPopupClick.fallbackHit(point: point, frame: rect, press: press, editor: editor) {
                        let area = rect.width * rect.height
                        if best == nil || area < best!.area {
                            best = (node, area, editor, rect.contains(point))
                        }
                    }
                }
            }
            guard prepare(node) else { return }
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &raw) == .success,
                  let children = raw as? [AXUIElement] else { return }
            for child in children {
                guard ScopedPopupClick.admit(depth: depth + 1, visited: visited, hasTime: hasTime) else { return }
                walk(child, depth: depth + 1)
            }
        }
        walk(window, depth: 0)
        guard let best, path(from: best.element, through: window, pid: pid) != nil else { return nil }
        return FallbackTarget(element: best.element, editor: best.editor, pointInsideFrame: best.inside)
    }

    func scroll(_ bar: AXUIElement, by step: Double, allowsAction: () -> Bool) {
        guard step.isFinite, read(bar, kAXRoleAttribute) as? String == kAXScrollBarRole, canSet(bar, kAXValueAttribute),
              let position = (read(bar, kAXValueAttribute) as? NSNumber)?.doubleValue, (0...1).contains(position) else { return }
        let updated = min(1, max(0, position + step))
        // At the end already: nothing to write (and no write the app could turn into a jump).
        guard updated != position, allowsAction(), prepare(bar) else { return }
        AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: updated))
    }

    func isScrollBar(_ bar: AXUIElement) -> Bool {
        read(bar, kAXRoleAttribute) as? String == kAXScrollBarRole && canSet(bar, kAXValueAttribute)
    }

    /// AppKit document views can omit AXContents but still expose a proportional scrollbar thumb.
    func scrollThumbRatio(_ bar: AXUIElement, vertical: Bool) -> CGFloat? {
        guard let track = size(of: bar), prepare(bar) else { return nil }
        var count = 0
        guard AXUIElementGetAttributeValueCount(bar, kAXChildrenAttribute as CFString, &count) == .success,
              (1...16).contains(count), prepare(bar) else { return nil }
        var children: CFArray?
        guard AXUIElementCopyAttributeValues(bar, kAXChildrenAttribute as CFString, 0, count, &children) == .success,
              let children = children as? [AXUIElement] else { return nil }
        let length = vertical ? track.height : track.width
        for child in children where read(child, kAXRoleAttribute) as? String == kAXValueIndicatorRole {
            guard let size = size(of: child) else { return nil }
            let thumb = vertical ? size.height : size.width
            // A minimum-size thumb provides no reliable estimate of document length.
            if thumb >= 24, thumb < length { return thumb / length }
        }
        return nil
    }

    func size(of node: AXUIElement) -> CGSize? {
        guard let value = read(node, kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(value, to: AXValue.self), .cgSize, &size),
              size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        return size
    }

    /// A scroll area's document view (`AXContents`, the first): its size is the scrollable extent.
    func firstContents(of area: AXUIElement) -> AXUIElement? {
        guard let value = read(area, kAXContentsAttribute), CFGetTypeID(value) == CFArrayGetTypeID(),
              let items = value as? [AnyObject], let first = items.first,
              CFGetTypeID(first) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(first, to: AXUIElement.self)
    }

    private func canSet(_ node: AXUIElement, _ attribute: String) -> Bool {
        Self.settable(node, attribute, prepare: prepare) == true
    }

    static func settable(_ node: AXUIElement, _ attribute: String, prepare: (AXUIElement) -> Bool) -> Bool? {
        guard prepare(node) else { return nil }
        var settable = DarwinBoolean(false)
        switch AXUIElementIsAttributeSettable(node, attribute as CFString, &settable) {
        case .success: return settable.boolValue
        case .attributeUnsupported, .noValue: return false
        default: return nil
        }
    }

    /// Whether `attribute` exists. The error mapping is `attributePresence`: unsupported and
    /// no value are absence, and any other error is unknown. Nil is not presence.
    static func attributePresent(_ node: AXUIElement, _ attribute: String, prepare: (AXUIElement) -> Bool) -> Bool? {
        guard prepare(node) else { return nil }
        var settable = DarwinBoolean(false)
        let error = AXUIElementIsAttributeSettable(node, attribute as CFString, &settable)
        return ScopedPopupClick.attributePresence(error: error)
    }

    func read(_ node: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard prepare(node), AXUIElementCopyAttributeValue(node, attribute as CFString, &value) == .success else { return nil }
        if attribute == kAXRoleAttribute, let name = value as? String {
            roleNotes.note(node, name)
        }
        return value
    }

    func readString(_ node: AXUIElement, _ attribute: String) -> String? {
        read(node, attribute) as? String
    }

    /// The row title, distinguishing a failed read from a genuinely absent one (`ScopedPopupClick.titleRead`).
    func titleRead(_ node: AXUIElement) -> ScopedPopupClick.TitleRead {
        guard prepare(node) else { return .failed }
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(node, kAXTitleAttribute as CFString, &value)
        let text = error == .success ? value as? String : nil
        return ScopedPopupClick.titleRead(error: error, value: text)
    }

    func flag(_ node: AXUIElement, _ attribute: String) -> Bool? {
        guard let value = read(node, attribute) else { return nil }
        return value as? Bool
    }

    func popupControl(_ node: AXUIElement, along path: [AXUIElement], knownWeb: Bool) -> ScopedPopupClick.Control {
        let ancestors = chain(node, path)
        let inWeb = knownWeb || webTree(ancestors)
        var inMenu = false
        if inWeb {
            for candidate in ancestors.dropFirst() {
                guard hasTime else { break }
                let role = read(candidate, kAXRoleAttribute) as? String
                if role == "AXWebArea" { break }
                let subrole = read(candidate, kAXSubroleAttribute) as? String
                if ScopedPopupClick.isWebMenuOrItemAncestor(role: role, subrole: subrole) {
                    inMenu = true
                    break
                }
            }
        }
        return ScopedPopupClick.Control(
            role: (read(node, kAXRoleAttribute) as? String) ?? "",
            subrole: read(node, kAXSubroleAttribute) as? String,
            hasPopup: ScopedPopupClick.hasPopup(from: read(node, "AXHasPopup")),
            inWebTree: inWeb,
            inWebMenu: inMenu,
            expandedBefore: flag(node, "AXExpanded"),
            expandedAfter: nil
        )
    }

    func ancestorSummary(_ node: AXUIElement, along path: [AXUIElement], limit: Int) -> String {
        var parts: [String] = []
        for candidate in chain(node, path).dropFirst().prefix(limit) {
            guard hasTime else { parts.append("…"); break }
            let r = (read(candidate, kAXRoleAttribute) as? String) ?? "?"
            let s = read(candidate, kAXSubroleAttribute) as? String
            parts.append(s.map { "\(r)/\($0)" } ?? r)
            if r == "AXWebArea" { break }
        }
        return parts.joined(separator: ">")
    }

    /// A Chromium or Electron document: an `AXWebArea` ancestor, or a DOM attribute on the leaf side of the path.
    private func webTree(_ nodes: [AXUIElement]) -> Bool {
        var probedDOM = 0
        for node in nodes {
            guard hasTime else { return false }
            if read(node, kAXRoleAttribute) as? String == "AXWebArea" { return true }
            if probedDOM < 4 {
                probedDOM += 1
                if read(node, "AXDOMClassList") != nil || read(node, "AXDOMIdentifier") != nil { return true }
            }
        }
        return false
    }

    private func chain(_ node: AXUIElement, _ path: [AXUIElement]) -> [AXUIElement] {
        for index in path.indices where CFEqual(path[index], node) {
            return Array(path[index...])
        }
        return [node]
    }

    /// One read of the role, the subrole and, unless those already take the press, `AXHasPopup`.
    /// `popup` is `.absent` when the role or subrole already took the press and the attribute was not read.
    /// A failed `prepare` before that read is not an unreadable popup: the action list still decides.
    static func pointerRead(_ node: AXUIElement, prepare: (AXUIElement) -> Bool) -> (takesPress: Bool, popup: ScopedPopupClick.PopupCapability) {
        func string(_ attribute: String) -> String? {
            guard prepare(node) else { return nil }
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, attribute as CFString, &value) == .success else { return nil }
            return value as? String
        }
        if let role = string(kAXRoleAttribute), ScopedPopupClick.pointerRoles.contains(role) {
            return (true, .absent)
        }
        if let subrole = string(kAXSubroleAttribute), ScopedPopupClick.pointerRoles.contains(subrole) {
            return (true, .absent)
        }
        guard prepare(node) else { return (false, .absent) }
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(node, "AXHasPopup" as CFString, &value)
        let popup = ScopedPopupClick.popupCapability(error, value: value)
        return (ScopedPopupClick.authorizesPress(role: nil, subrole: nil, popup: popup), popup)
    }

    static func pointerRole(_ node: AXUIElement, prepare: (AXUIElement) -> Bool) -> Bool {
        pointerRead(node, prepare: prepare).takesPress
    }
}
