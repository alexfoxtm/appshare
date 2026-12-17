import AppKit
import ApplicationServices
import Carbon
import StreamProtocol

/// Owns focus metadata and exact-editor input for one published scoped share.
@MainActor
final class ScopedFocusedKeyboard {
    private struct Context {
        let path: [AXUIElement]
        let window: AXUIElement
        let focusedPID: pid_t
    }

    private typealias Sampler = ScopedFocusSampler<AXUIElement, AXUIElement, Context, ScopedAXAccess>
    private typealias Focus = Sampler.Focus

    private let pid: pid_t
    private let app: AXUIElement
    private let target: () -> (AXUIElement, CGRect)?
    private let secureInputOwner: () -> pid_t?
    private let admits: (ScopedFieldFocus.State) -> Bool
    private let publish: (ScopedFieldFocus, TimeInterval?, @escaping @Sendable () -> Void) -> Void
    private let sampler: Sampler
    private var observation: AXObserver?
    private var activation: [NSObjectProtocol] = []
    private var pending: Task<Void, Never>?
    private var samplePlan = ScopedSampleSchedule()

    /// `admits` is checked for every hint before it is sent. `publish` gets each hint with the deadline of the
    /// Mirror tap it answers (`ProcessInfo.systemUptime`), or nil, for the send point to check again, and the
    /// report for the send point to call, from any queue, if it drops the hint because that deadline has passed.
    init(pid: pid_t, scope: String, target: @escaping () -> (AXUIElement, CGRect)?,
         secureInputOwner: @escaping () -> pid_t? = ScopedKeyboardDelivery.consoleSecureInputOwner,
         requiresTapForFocus: Bool = false,
         admits: @escaping (ScopedFieldFocus.State) -> Bool = { _ in true },
         publish: @escaping (ScopedFieldFocus, TimeInterval?, @escaping @Sendable () -> Void) -> Void) {
        self.pid = pid
        self.app = AXUIElementCreateApplication(pid)
        self.target = target
        self.secureInputOwner = secureInputOwner
        self.admits = admits
        self.publish = publish
        self.sampler = Sampler(scope: scope, requiresTapForFocus: requiresTapForFocus)
        var observer: AXObserver?
        if AXObserverCreate(pid, { _, _, _, context in
            guard let context else { return }
            let watch = Unmanaged<ScopedFocusedKeyboard>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor [weak watch] in watch?.refresh() }
        }, &observer) == .success, let observer {
            let context = Unmanaged.passUnretained(self).toOpaque()
            AXUIElementSetMessagingTimeout(app, 0.025)
            AXObserverAddNotification(observer, app, kAXFocusedUIElementChangedNotification as CFString, context)
            AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification as CFString, context)
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            observation = observer
        }
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification] {
            activation.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in Task { @MainActor in self?.refresh() }
            })
        }
    }

    isolated deinit {
        pending?.cancel()
        if let observation {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observation), .commonModes)
        }
        for token in activation { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    }

    /// `fieldTap`: the Mirror viewer's accepted token for this release, echoed by the text hint it finds.
    func refresh(afterTapAt point: CGPoint? = nil, fieldTap: String? = nil, identifiesEditor: Bool = true,
                 editor: AXUIElement? = nil) {
        if let point {
            sampler.tap(at: point, now: ProcessInfo.processInfo.systemUptime, fieldTap: fieldTap,
                        identifiesEditor: identifiesEditor, element: editor)
        }
        if let delay = samplePlan.notify(pendingTapDeadline: point == nil ? sampler.tapDeadline : nil) {
            wait(for: delay)
        }
    }

    /// Starts the plan's wait, in place of any pending one (`ScopedSampleSchedule`).
    private func wait(for delay: TimeInterval = ScopedSampleSchedule.delay) {
        pending?.cancel()
        let wake = ContinuousClock.now.advanced(by: .seconds(delay))
        let tolerance: Duration? = sampler.tapDeadline == nil ? nil : .zero
        pending = Task { [weak self] in
            do { try await Task.sleep(until: wake, tolerance: tolerance, clock: .continuous) } catch { return }
            // A wait cancelled after its sleep ended must not run: the plan already belongs to its replacement.
            guard !Task.isCancelled else { return }
            self?.publishCurrent()
        }
    }

    /// A hint the send point dropped counts as never sent. The report lands after the drop, maybe after a sample
    /// that skipped the same state as sent, so the next sample sends what the viewer missed. A sample already
    /// waiting, maybe a newer tap's, keeps its time.
    private func reconcile(_ seq: Int64) {
        if sampler.withdraw(seq), samplePlan.reconcile() { wait() }
    }

    private func publishCurrent() {
        pending = nil
        let started = ProcessInfo.processInfo.systemUptime
        let tapDeadline = sampler.tapDeadline
        let retry = samplePlan.fire()
        let outcome = sampler.sample(Sampler.IO(
            now: { ProcessInfo.processInfo.systemUptime },
            target: target,
            budget: { ScopedAXAccess(deadline: $0) },
            readContext: { self.readContext(window: $0, access: $1) },
            readFocus: { self.readFocus($0, access: $1) },
            frame: { $1.frame(of: $0) },
            admits: admits), retry: retry)
        if let next = outcome.publish {
            publish(next, outcome.deadline) { [weak self] in
                Task { @MainActor in self?.reconcile(next.seq) }
            }
        }
        if let delay = samplePlan.nextDelay(started: started, finished: ProcessInfo.processInfo.systemUptime,
                                            tapDeadline: tapDeadline, needsRetry: outcome.resample) {
            wait(for: delay)
        }
    }

    private var frontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    private func readContext(window: AXUIElement?, access: ScopedAXAccess) -> Context? {
        guard frontmost, AXIsProcessTrusted(), let window,
              let focusedWindow = access.element(app, kAXFocusedWindowAttribute),
              let focused = access.element(app, kAXFocusedUIElementAttribute) else { return nil }
        var focusedPID: pid_t = 0
        guard AXUIElementGetPid(focused, &focusedPID) == .success, focusedPID > 0,
              let path = ScopedAXPath.resolve(from: focused, through: window, withinBudget: { access.hasTime },
                                              allowed: { node in
                  var owner: pid_t = 0
                  return AXUIElementGetPid(node, &owner) == .success && (owner == pid || owner == focusedPID)
              }, parent: { access.element($0, kAXParentAttribute) }) else { return nil }
        if focusedWindow != window {
            guard path.contains(focusedWindow),
                  access.read(focusedWindow, kAXRoleAttribute) as? String == kAXSheetRole else { return nil }
        }
        return Context(path: path, window: focusedWindow, focusedPID: focusedPID)
    }

    private func readFocus(_ context: Context, access: ScopedAXAccess) -> Focus {
        for node in context.path {
            guard let protected = ScopedAXAccess.protection(node, prepare: access.prepare) else { return Focus() }
            if protected {
                guard let found = ScopedAXAccess.editorKind(node, prepare: access.prepare) else { return Focus() }
                switch ScopedPopupClick.focusHint(protected: true, recognizedEditor: found.recognized,
                                                   takesText: found.takesText) {
                case .secure:
                    return Focus(state: .secure, editor: node, focused: context.path.first, window: context.window)
                case .text:
                    return Focus(state: .text, editor: node, focused: context.path.first, window: context.window)
                case .none:
                    return Focus()
                }
            }
        }
        for node in context.path.dropLast() {
            guard let found = ScopedAXAccess.editorKind(node, prepare: access.prepare) else { return Focus() }
            if ScopedPopupClick.focusHint(protected: false, recognizedEditor: found.recognized,
                                           takesText: found.takesText) == .text {
                return Focus(state: .text, editor: node, focused: context.path.first, window: context.window)
            }
        }
        return Focus()
    }

    @discardableResult
    func apply(_ event: InputEvent, payload: Data) -> Bool {
        guard let hint = sampler.hint, hint.matchesInput(payload), let sharedWindow = target()?.0 else { return false }

        let result = ScopedKeyboardDelivery.post(event, to: pid, layoutOnly: hint.state != .text) {
            let access = ScopedAXAccess()
            guard target()?.0 == sharedWindow, let context = readContext(window: sharedWindow, access: access) else {
                refresh()
                return false
            }
            let current = hint.state == .none ? Focus() : readFocus(context, access: access)
            guard ScopedKeyboardDelivery.allowsFocus(hint: hint.state, live: current.state,
                                                      sameEditor: sampler.bindsInput(current)),
                  target()?.0 == sharedWindow, let focused = context.path.first,
                  ScopedKeyboardDelivery.allowsSystemFocus(app: pid, focusedPID: context.focusedPID,
                                                            focused: focused, read: access.element) else {
                refresh()
                return false
            }
            let secureInput = IsSecureEventInputEnabled()
            return ScopedKeyboardDelivery.allowsSecureInput(enabled: secureInput,
                owner: secureInput ? secureInputOwner() : nil, app: pid, focused: context.focusedPID,
                eligibleOwner: ScopedKeyboardDelivery.eligibleOwner) && frontmost
        }
        return result.posted > 0
    }
}
