import Foundation

/// Decision policy for an explicit Choose App pick after its activation has settled.
enum AgentAppReveal {
    enum Step {
        case finder, textEdit, reopen, statusMenu
    }

    static func firstStep(bundleID: String) -> Step {
        switch bundleID {
        case "com.apple.finder": .finder
        case "com.apple.TextEdit": .textEdit
        default: .reopen
        }
    }

    static func unavailable(bundleID: String, app: String, appPick: Bool) -> String {
        switch bundleID {
        case "com.apple.finder": "On your Mac, open a Finder window, then try again."
        case "io.tailscale.ipn.macsys": "On your Mac, choose Open Tailscale from the Tailscale menu bar icon, then try again."
        default:
            appPick && firstStep(bundleID: bundleID) == .reopen
                ? "On your Mac, open \(app) from its menu bar icon, then try again."
                : "\(app) has no window that can be shared."
        }
    }

    struct Budget {
        static let initialWait: TimeInterval = 1.5
        static let activationWait: TimeInterval = 1
        static let menuReadLimit: TimeInterval = 1
        static let pollInterval: TimeInterval = 0.15

        let deadline: TimeInterval

        init(pickExpires: TimeInterval, switchingWindow: Bool) {
            // Leave time on the original ticket for capture requalification, exact grant lookup
            // and settle, and the first frame. A switch also has to reconnect and look up its handoff.
            deadline = pickExpires - (switchingWindow ? 12.5 : 11.5)
        }

        func actionFits(_ step: Step, now: TimeInterval) -> Bool {
            let actionTime = step == .statusMenu ? Self.menuReadLimit : 0
            return deadline - now >= actionTime + Self.pollInterval
        }

        func waitUntil(_ step: Step, now: TimeInterval) -> TimeInterval {
            switch step {
            case .reopen:
                let remaining = deadline - now
                let menuReserve = Self.menuReadLimit + Self.pollInterval
                if remaining >= menuReserve + 2 * Self.pollInterval {
                    return now + max(2 * Self.pollInterval, (remaining - menuReserve) / 2)
                }
                return deadline
            case .statusMenu:
                return deadline
            case .finder, .textEdit:
                return min(deadline, now + Self.wait(for: step))
            }
        }

        static func wait(for step: Step) -> TimeInterval {
            switch step {
            case .finder, .textEdit: 2.5
            case .reopen, .statusMenu: 1.5
            }
        }
    }

    struct Look<Choice, Exact> {
        var choice: Choice?
        var hasWindow = false
        var activityWindow: Exact?
        var failure: Failure?
        var onScreenIDs: Set<UInt32> = []
        var retryLookup = false
    }

    static func isDocumentWindow(role: String?, subrole: String?) -> Bool {
        role == "AXWindow" && subrole == "AXStandardWindow"
    }

    enum Stage: String {
        case staleWindow = "stale-window"
        case emptyCatalog = "empty-catalog"
        case catalogFailed = "catalog-failed"
        case gone
        case grantBounds = "grant-bounds"
        case grantProofBounds = "grant-proof-bounds"
        case grantVanished = "grant-vanished"
        case captureDenied = "capture-denied"
        case timeout
        case unavailable
    }

    struct Failure {
        let note: String?
        let stage: Stage

        init(_ note: String?, _ stage: Stage) {
            self.note = note
            self.stage = stage
        }
    }

    static func failureLine(_ action: String, failure: Failure?) -> String {
        let message = failure?.note?.split(whereSeparator: \.isNewline).joined(separator: " ")
        let note = message.flatMap { $0.isEmpty ? nil : $0 } ?? "The selection could not be completed."
        let stage = failure?.stage ?? .unavailable
        return "Choose App: \(action) failed: \(note) [stage: \(stage.rawValue)]"
    }

    static func chooseWindow(in eligible: [(id: UInt32, title: String)],
                             original: (id: UInt32, title: String)?, afterReveal: Bool,
                             preferredMainTitle: String?) -> UInt32? {
        if let original {
            return recoveredWindow(in: eligible, original: original, afterReveal: afterReveal)
        }
        if let preferredMainTitle {
            let named = eligible.filter { $0.title == preferredMainTitle }
            if named.count == 1 { return named[0].id }
        }
        return eligible.first?.id
    }

    private static func recoveredWindow(in eligible: [(id: UInt32, title: String)],
                                        original: (id: UInt32, title: String), afterReveal: Bool) -> UInt32? {
        if eligible.contains(where: { $0.id == original.id && $0.title == original.title }) {
            return original.id
        }
        guard afterReveal, eligible.count == 1, let replacement = eligible.first,
              replacement.id != original.id, replacement.title == original.title else { return nil }
        return replacement.id
    }

    static func canRetryGrantBounds(stage: Stage?, alreadyRetried: Bool, original: WindowPickerBroker.Source,
                                    candidate: WindowPickerBroker.Source, now: TimeInterval, expires: TimeInterval) -> Bool {
        stage == .grantBounds && !alreadyRetried && now < expires
            && original.kind == .window && candidate.kind == .window
            && original.windowID == candidate.windowID && original.title == candidate.title
            && original.sameInstance(candidate) && original.bundleID == candidate.bundleID
    }

    static func visibleIDs(in windows: [(id: UInt32, window: CatalogWindows.Window, isOnScreen: Bool)],
                           ownPID: Int32) -> Set<UInt32> {
        Set(windows.lazy.filter { $0.isOnScreen && CatalogWindows.lists($0.window, ownPID: ownPID) }.map(\.id))
    }

    static func newlyVisibleIDs(_ visible: Set<UInt32>, after previous: Set<UInt32>?) -> Set<UInt32> {
        previous.map { visible.subtracting($0) } ?? visible
    }

    static func canOpenWindow(hasAXWindows: Bool?, agentApp: Bool, knownWindow: @autoclosure () -> Bool?,
                              visibleIDs: @autoclosure () -> Set<UInt32>?) -> Bool {
        if hasAXWindows == nil, !agentApp, knownWindow() != false { return false }
        return hasAXWindows != true && visibleIDs()?.isEmpty == true
    }

    @MainActor
    static func poll<Choice, Exact>(until end: TimeInterval, probeTimeout: TimeInterval, now: () -> TimeInterval,
                                   current: () -> Bool, pause: (TimeInterval) async -> Void,
                                   inspect: (TimeInterval) async -> Look<Choice, Exact>) async -> Look<Choice, Exact> {
        var result = Look<Choice, Exact>()
        while current() {
            let remaining = end - now()
            guard remaining >= Budget.pollInterval else { break }
            var next = await inspect(min(remaining, probeTimeout))
            guard current() else { return Look() }
            next.hasWindow = next.hasWindow || result.hasWindow
            next.onScreenIDs.formUnion(result.onScreenIDs)
            result = next
            if result.choice != nil || (result.failure != nil && !result.retryLookup) || end - now() < 2 * Budget.pollInterval { break }
            await pause(Budget.pollInterval)
        }
        return result
    }

    @MainActor
    static func resolve<Choice, Exact>(first: Step, budget: Budget?, previouslyVisible: Set<UInt32>? = nil,
                                       now: () -> TimeInterval, allowed: () -> Bool,
                                       unavailable: () -> Failure?, perform: (Step) -> Bool,
                                       wait: (Step, TimeInterval, Set<UInt32>?) async -> Look<Choice, Exact>) async -> (Choice?, Failure?) {
        func mayPerform(_ step: Step) -> Bool {
            allowed() && (budget?.actionFits(step, now: now()) ?? true)
        }
        func waitUntil(_ step: Step) -> TimeInterval {
            let began = now()
            return budget?.waitUntil(step, now: began) ?? (began + Budget.wait(for: step))
        }
        guard mayPerform(first) else { return (nil, unavailable()) }
        let dispatched = perform(first)
        var result = Look<Choice, Exact>()
        if dispatched {
            result = await wait(first, waitUntil(first), previouslyVisible)
            if let choice = result.choice { return (choice, nil) }
            if let failure = result.failure, !result.retryLookup { return (nil, failure) }
        }
        let earlierFailure = result.failure
        if first == .reopen, !result.hasWindow, mayPerform(.statusMenu), perform(.statusMenu) {
            result = await wait(.statusMenu, waitUntil(.statusMenu), previouslyVisible)
        } else if first == .reopen, dispatched, let budget, mayPerform(.reopen) {
            // Reopen can still be working when the status command is unavailable or unnecessary.
            result = await wait(.reopen, budget.deadline, previouslyVisible)
        }
        if let choice = result.choice { return (choice, nil) }
        return (nil, result.failure ?? earlierFailure ?? unavailable())
    }

    struct Command {
        let title: String
        let isMenuItem: Bool
        let enabled: Bool
        let hasChildren: Bool
        let hasMark: Bool
    }

    static func canTryStatusMenu(trusted: Bool, secureInput: Bool, sameLaunch: Bool, windowless: @autoclosure () -> Bool) -> Bool {
        trusted && !secureInput && sameLaunch && windowless()
    }

    /// Exact English Open/Show verbs, followed by the localized app name, that name plus
    /// "Window", or "Main Window". Ignore case and whitespace; retain accents and punctuation.
    /// Never prefix-match, strip ellipses, or pick a winner between two qualifying commands.
    static func isWindowCommand(_ title: String, app: String) -> Bool {
        func normalized(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        }
        let name = normalized(app)
        let verbAndTarget = normalized(title).split(separator: " ", maxSplits: 1)
        guard verbAndTarget.count == 2, ["open", "show"].contains(verbAndTarget[0]) else { return false }
        let target = verbAndTarget[1]
        guard !["at login", "on login", "in menu bar", "menu bar icon", "dock icon", "in dock"].contains(target)
        else { return false }
        return target == "main window" || (!name.isEmpty && (target == name || target == "\(name) window"))
    }

    static func commandIndex(in commands: [Command], app: String) -> Int? {
        let matches = commands.indices.filter {
            let command = commands[$0]
            return command.isMenuItem && command.enabled && !command.hasChildren && !command.hasMark
                && isWindowCommand(command.title, app: app)
        }
        return matches.count == 1 ? matches.first : nil
    }
}
