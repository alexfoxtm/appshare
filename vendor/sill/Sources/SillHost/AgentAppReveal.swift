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
        var note: String?
        var onScreenIDs: Set<UInt32> = []
    }

    static func visibleIDs(in windows: [(id: UInt32, window: CatalogWindows.Window, isOnScreen: Bool)],
                           ownPID: Int32) -> Set<UInt32> {
        Set(windows.lazy.filter { $0.isOnScreen && CatalogWindows.lists($0.window, ownPID: ownPID) }.map(\.id))
    }

    static func newlyVisibleIDs(_ visible: Set<UInt32>, after previous: Set<UInt32>?) -> Set<UInt32> {
        previous.map { visible.subtracting($0) } ?? visible
    }

    static func canOpenWindow(hasAXWindows: Bool?, visibleIDs: @autoclosure () -> Set<UInt32>?) -> Bool {
        hasAXWindows == false && visibleIDs()?.isEmpty == true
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
            if result.choice != nil || result.note != nil || end - now() < 2 * Budget.pollInterval { break }
            await pause(Budget.pollInterval)
        }
        return result
    }

    @MainActor
    static func resolve<Choice, Exact>(first: Step, budget: Budget?, previouslyVisible: Set<UInt32>? = nil,
                                       now: () -> TimeInterval, allowed: () -> Bool,
                                       unavailable: () -> String, perform: (Step) -> Bool,
                                       wait: (Step, TimeInterval, Set<UInt32>?) async -> Look<Choice, Exact>) async -> (Choice?, String?) {
        func mayPerform(_ step: Step) -> Bool {
            allowed() && (budget?.actionFits(step, now: now()) ?? true)
        }
        func waitUntil(_ step: Step) -> TimeInterval {
            min(now() + Budget.wait(for: step), budget?.deadline ?? .infinity)
        }
        guard mayPerform(first) else { return (nil, unavailable()) }
        if perform(first) {
            let result = await wait(first, waitUntil(first), previouslyVisible)
            if let choice = result.choice { return (choice, nil) }
            if let note = result.note { return (nil, note) }
            if result.hasWindow { return (nil, unavailable()) }
        }
        guard first == .reopen, mayPerform(.statusMenu), perform(.statusMenu) else { return (nil, unavailable()) }
        let status = await wait(.statusMenu, waitUntil(.statusMenu), previouslyVisible)
        if let choice = status.choice { return (choice, nil) }
        return (nil, status.note ?? unavailable())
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
