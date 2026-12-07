import CoreGraphics
import Foundation

/// Whether the Mac's existing unlock dialog belongs to the shared app and can be reached from the phone.
///
/// The dialog is the system card that says the app is trying to unlock, with Use Mac Password and Cancel,
/// and the password field that card already has. The shared window stays the share. A covered window, a
/// second card, or a card for another app is refused. This does not approve Touch ID.
enum RelatedUnlockDialog {
    /// `coreautha` draws that card. Other authentication agents stay out.
    static let unlockAgent = "coreautha"
    static let chromeOwners: Set<String> = ["Dock", "Window Server"]

    struct Window: Equatable {
        var id: UInt32
        var pid: Int32
        /// Last path component, lowercased. Empty when the path cannot be read.
        var executable: String
        var frame: CGRect
        var alpha: Double
        var onScreen: Bool
        /// Menu bar, cursor, and the Dock's hit window. They are not a cover.
        var systemChrome: Bool
    }

    enum Control: Equatable {
        case button(title: String)
        case prompt(text: String)
        /// The dialog's own secure field. No field text is carried.
        case passwordField(enabled: Bool)
    }

    struct Admitted: Equatable {
        var windowID: UInt32
        var pid: Int32
        var frame: CGRect
        var prompt: String
        /// The button title as the dialog shows it. Nil once the card has moved on to its password field.
        var useMacPassword: String?
        var cancel: String?
        var passwordField: Bool
    }

    enum Decision: Equatable {
        case admit(Admitted)
        case refuse
    }

    /// `windowsFrontToBack` is WindowServer order, front first. `controls` is nil when that window cannot be read.
    static func decide(appName: String, sharedPID: Int32, sharedWindowID: UInt32,
                       windowsFrontToBack: [Window],
                       controls: (UInt32) -> [Control]?) -> Decision {
        let name = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, sharedPID > 0, sharedWindowID > 0 else { return .refuse }
        let candidates = windowsFrontToBack.filter {
            $0.onScreen && $0.alpha.isFinite && $0.alpha > 0 && $0.pid > 0 && $0.pid != sharedPID
                && $0.id != sharedWindowID && $0.executable == unlockAgent && usable($0.frame)
        }
        guard candidates.count == 1, let dialog = candidates.first,
              let index = windowsFrontToBack.firstIndex(of: dialog) else { return .refuse }
        if windowsFrontToBack[..<index].contains(where: { covers($0, dialog) }) { return .refuse }
        guard let read = controls(dialog.id) else { return .refuse }
        return admit(dialog, controls: read, appName: name)
    }

    /// The shared window is still the share. An admitted dialog is a different window.
    static func keepsCurrentShare(sharedWindowID: UInt32, _ decision: Decision) -> Bool {
        switch decision {
        case .refuse:
            return true
        case .admit(let admitted):
            return admitted.windowID != sharedWindowID && admitted.windowID > 0 && admitted.pid > 0
        }
    }

    /// Keystrokes may enter the dialog's own password field only while that field is the secure-input owner.
    static func typingAllowed(admitted: Admitted?, secureInputEnabled: Bool, secureInputOwner: Int32?) -> Bool {
        guard let admitted, admitted.passwordField, secureInputEnabled, let owner = secureInputOwner,
              owner > 0, owner == admitted.pid else { return false }
        return true
    }

    static func normalizeTitle(_ title: String) -> String {
        var text = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasSuffix("...") { text.removeLast(3) }
        else if text.hasSuffix("…") { text.removeLast() }
        else if text.hasSuffix(".") { text.removeLast() }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func admit(_ dialog: Window, controls: [Control], appName: String) -> Decision {
        var prompts: [String] = []
        var useMacPassword: String?
        var cancel: String?
        var passwordFields = 0
        var passwordEnabled = false
        for control in controls {
            switch control {
            case .prompt(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { prompts.append(String(trimmed.prefix(500))) }
            case .button(let title):
                let shown = String(title.prefix(80))
                switch normalizeTitle(shown) {
                case "use mac password":
                    guard useMacPassword == nil else { return .refuse }
                    useMacPassword = shown
                case "cancel":
                    guard cancel == nil else { return .refuse }
                    cancel = shown
                default:
                    break
                }
            case .passwordField(let enabled):
                passwordFields += 1
                if enabled { passwordEnabled = true }
            }
        }
        guard passwordFields <= 1, cancel != nil || useMacPassword != nil else { return .refuse }
        guard cancel != nil else { return .refuse }
        let full = String(prompts.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(2000))
        guard namesSharedApp(full, appName: appName, passwordField: passwordEnabled) else { return .refuse }
        guard useMacPassword != nil || passwordEnabled else { return .refuse }
        let prompt = String(full.prefix(240))
        guard !prompt.isEmpty else { return .refuse }
        return .admit(Admitted(windowID: dialog.id, pid: dialog.pid, frame: dialog.frame, prompt: prompt,
                               useMacPassword: useMacPassword, cancel: cancel, passwordField: passwordEnabled))
    }

    /// The unlock sentence names this app, or the password step says "continue with" this app and then stops.
    static func namesSharedApp(_ prompt: String, appName: String, passwordField: Bool) -> Bool {
        let text = prompt.lowercased()
        let name = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty else { return false }
        if occurs(text, phrase: "\(name) is trying to unlock") { return true }
        return passwordField && continueWith(text, name: name)
    }

    private static func covers(_ front: Window, _ dialog: Window) -> Bool {
        guard front.id != dialog.id, !front.systemChrome, front.onScreen, front.alpha.isFinite, front.alpha > 0,
              usable(front.frame) else { return false }
        return overlaps(front.frame, dialog.frame)
    }

    private static func usable(_ frame: CGRect) -> Bool {
        frame.width > 0 && frame.height > 0 && frame.width.isFinite && frame.height.isFinite
            && frame.minX.isFinite && frame.minY.isFinite
    }

    private static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let hit = a.intersection(b)
        return !hit.isNull && hit.width > 0 && hit.height > 0
    }

    private static func occurs(_ text: String, phrase: String) -> Bool {
        var start = text.startIndex
        while let range = text.range(of: phrase, range: start..<text.endIndex) {
            if boundary(text, at: range.upperBound) { return true }
            start = range.upperBound
        }
        return false
    }

    /// "continue with Name." matches. "continue with Name Helper" does not.
    private static func continueWith(_ text: String, name: String) -> Bool {
        let phrase = "continue with \(name)"
        var start = text.startIndex
        while let range = text.range(of: phrase, range: start..<text.endIndex) {
            let after = range.upperBound
            if after == text.endIndex { return true }
            let next = text[after]
            if next == "." || next == "!" || next == "?" || next == "," || next == ";" || next == ":" || next == "\n" {
                return true
            }
            start = after
        }
        return false
    }

    private static func boundary(_ text: String, at index: String.Index) -> Bool {
        if index == text.endIndex { return true }
        let next = text[index]
        return !next.isLetter && !next.isNumber
    }
}
