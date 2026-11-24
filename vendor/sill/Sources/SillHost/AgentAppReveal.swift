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

    @MainActor
    static func resolve<Choice>(first: Step, unavailable: () -> String, perform: (Step) -> Bool,
                                wait: (Step) async -> (choice: Choice?, hasWindow: Bool, note: String?))
        async -> (Choice?, String?) {
        guard perform(first) || first == .reopen else { return (nil, unavailable()) }
        let result = await wait(first)
        if let choice = result.choice { return (choice, nil) }
        if let note = result.note { return (nil, note) }
        guard first == .reopen, !result.hasWindow, perform(.statusMenu) else { return (nil, unavailable()) }
        let status = await wait(.statusMenu)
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
