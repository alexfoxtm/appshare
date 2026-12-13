import Foundation
#if canImport(StreamProtocol)
import StreamProtocol
#endif

// Soft Line Breaks (`Sill.softNewlines`, Settings › This iPad / This iPhone): separates a person's own
// Return key tap from line breaks produced by multi-line voice dictation or input-method rewrites
// (such as keyboards that emit multi-line strings or stream `insertText("line 1")`, `insertText("\n")`,
// `insertText("line 2")` back-to-back over `UITextDocumentProxy`).
//
// When enabled on a path that supports Shift-Return (`InputPath.usesShiftReturn`):
//   - Line breaks ("\n", "\r" and "\r\n") inside multi-character `insertText` / `unmarkText` commits and
//     inside `replace` revisions keep their exact UTF-16 representation in `TextComposition`, leave
//     `TextComposition.fence` open (unless a Tab also moved focus), and go out to the Mac as `.softNewline`
//     (`⇧Return`).
//   - A standalone `insertText("\n")` waits briefly (`coalesceWindow`, 45 ms): if another edit immediately
//     follows within `coalesceWindow` under the same live focus, connection and input grant, that pending
//     break is promoted to `.softNewline`; otherwise (including after fast two-thumb typing like "ok" +
//     Return where nothing follows) it flushes as a plain Return and advances `fence`.
//   - Explicit hardware or accessory Return presses are never reinterpreted as soft newlines.
//   - Pending Return callbacks are fenced to a live focus/connection/grant token: losing focus,
//     disconnecting, backgrounding, revoking input, or switching shares discards any pending Return
//     instead of sending a delayed Return into the old or new share.
//   - AppShare scoped paths that cannot safely use Shift-Return (iTerm2 terminals, Passwords/secure
//     fields, manual/unrecognized controls, and single-line fields) preserve their existing behavior;
//     multiline inline editors (kind 203) already transmit literal newlines without sending Return.
//
// Pure: Foundation + TextComposition + KeyChords + StreamProtocol only, checked standalone in
// `Tests/checks/soft-newlines`.

enum SoftNewlines {
    /// Device-local `UserDefaults` key. `-Sill.softNewlines 1` turns it on for one run, `0` off.
    static let switchKey = "Sill.softNewlines"
    /// Off unless turned on by this device's owner so terminals, spreadsheets and chat fields keep plain Return.
    static let defaultOn = false

    /// Lookahead window (seconds) after a standalone Return to detect immediately following streamed text.
    static let coalesceWindow: Double = 0.045

    static let returnUsage: UInt16 = 0x28
    static let deleteBackwardUsage: UInt16 = 0x2A
    static let tabUsage: UInt16 = 0x2B

    enum Copy {
        static let title = "Soft Line Breaks"
        static let footnote = "Sends Shift-Return for line breaks inside multi-line dictation, pasted paragraphs or input-method rewrites so fields that insert a new line on Shift-Return stay open instead of submitting early. Tapping Return on its own still sends Return. Terminals, passwords and single-line fields keep their ordinary Return behavior."
    }

    enum Action: Equatable {
        case text(String)
        case backspaces(Int)
        case softNewline
    }

    /// Which AppShare input surface owns the active keyboard.
    enum InputPath: Equatable {
        case wholeHost
        case scopedTerminal
        case scopedFocusedText
        case scopedSecure
        case scopedManual
        case scopedInlineMultiline
        case scopedInlineSingleLine
        case scopedLegacyField
    }

    /// Whether Soft Line Breaks translates embedded breaks into Shift-Return on `path`.
    /// Scoped multiline inline editors already send literal `\n` over kind 203 without a Return key;
    /// iTerm2 drops Shift-Return; Passwords, manual controls and single-line fields require plain Return.
    static func usesShiftReturn(on path: InputPath) -> Bool {
        switch path {
        case .wholeHost, .scopedFocusedText: return true
        case .scopedTerminal, .scopedSecure, .scopedManual,
             .scopedInlineMultiline, .scopedInlineSingleLine, .scopedLegacyField:
            return false
        }
    }

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: switchKey) != nil else { return defaultOn }
        return defaults.bool(forKey: switchKey)
    }

    static func isSingleNewline(_ text: String) -> Bool {
        TextInputRules.isSingleNewline(text)
    }

    /// Expands `TextComposition.Output` into `Action`s. When `soft` is true, newly emitted ASCII line
    /// breaks ("\n", "\r", "\r\n") become `.softNewline` (`⇧Return`); literal U+2028 stays Unicode text.
    static func actions(for outputs: [TextComposition.Output], soft: Bool) -> [Action] {
        var result: [Action] = []
        for output in outputs {
            switch output {
            case .backspaces(let n):
                if n > 0 { result.append(.backspaces(n)) }
            case .text(let s):
                guard !s.isEmpty else { continue }
                guard soft else {
                    result.append(.text(s))
                    continue
                }
                var run = ""
                for ch in s {
                    if ch == "\n" || ch == "\r" || ch == "\r\n" {
                        if !run.isEmpty {
                            result.append(.text(run))
                            run = ""
                        }
                        result.append(.softNewline)
                    } else {
                        run.append(ch)
                    }
                }
                if !run.isEmpty {
                    result.append(.text(run))
                }
            }
        }
        return result
    }

    /// Converts `insertText` into `ScopedFieldFocus` (kind 207) events. Secure (Passwords) and manual
    /// paths always preserve existing single-key/text behavior; non-secure focused text editors with
    /// `soft` enabled split embedded LF/CR/CRLF into Shift-Return (already accepted by kind 207) and
    /// preserve literal U+2028 untouched.
    static func scopedFocusedEvents(for text: String, soft: Bool, secure: Bool) -> [InputEvent] {
        guard !secure, soft else {
            switch text {
            case "\n", "\r", "\r\n":
                return [.key(hidUsage: returnUsage, down: true, modifiers: 0)]
            case "\t":
                return [.key(hidUsage: tabUsage, down: true, modifiers: 0)]
            default:
                return [.text(text)]
            }
        }
        var result: [InputEvent] = []
        var run = ""
        func flushRun() {
            guard !run.isEmpty else { return }
            result.append(.text(run))
            run = ""
        }
        for ch in text {
            if ch == "\n" || ch == "\r" || ch == "\r\n" {
                flushRun()
                result.append(.key(hidUsage: returnUsage, down: true, modifiers: KeyModifiers.shift.rawValue))
            } else if ch == "\t" {
                flushRun()
                result.append(.key(hidUsage: tabUsage, down: true, modifiers: 0))
            } else {
                run.append(ch)
            }
        }
        flushRun()
        return result
    }

    struct Gate: Equatable {
        var enabled: Bool = SoftNewlines.defaultOn
        private(set) var pendingReturnAt: Double?
        private(set) var pendingGrant: String?
        private var pendingReturnText: String?

        var hasPendingReturn: Bool { pendingReturnAt != nil }

        mutating func discardPending() {
            pendingReturnAt = nil
            pendingGrant = nil
            pendingReturnText = nil
        }

        private mutating func discardIfStale(grant: String?) {
            guard pendingReturnAt != nil else { return }
            if grant == nil || pendingGrant != grant {
                discardPending()
            }
        }

        private mutating func settlePending(forFollowUpAt now: Double,
                                            in composition: inout TextComposition,
                                            grant: String?) -> (actions: [Action], promoted: Bool) {
            discardIfStale(grant: grant)
            guard let armedAt = pendingReturnAt else { return ([], false) }
            let text = pendingReturnText ?? "\n"
            discardPending()
            if enabled && now - armedAt <= SoftNewlines.coalesceWindow {
                let out = composition.insert(text, softNewlines: true)
                return (SoftNewlines.actions(for: out, soft: true), true)
            }
            let out = composition.insert(text, softNewlines: false)
            return (SoftNewlines.actions(for: out, soft: false), false)
        }

        mutating func insert(_ text: String, into composition: inout TextComposition, at now: Double,
                             explicitReturn: Bool = false, grant: String? = "live") -> [Action] {
            discardIfStale(grant: grant)
            guard !text.isEmpty || composition.isComposing else { return [] }
            if explicitReturn {
                let flushed = flushPendingAsHard(in: &composition, grant: grant)
                return flushed + SoftNewlines.actions(for: composition.insert(text, softNewlines: false), soft: false)
            }
            guard enabled, let grant else {
                let flushed = flushPendingAsHard(in: &composition, grant: grant)
                return flushed + SoftNewlines.actions(for: composition.insert(text, softNewlines: false), soft: false)
            }

            let settled = settlePending(forFollowUpAt: now, in: &composition, grant: grant)
            let effective: String
            if composition.marked == nil, composition.selection == nil,
               !composition.retype.isEmpty, text.hasPrefix(composition.retype) {
                effective = String(text.dropFirst(composition.retype.count))
            } else {
                effective = text
            }

            if SoftNewlines.isSingleNewline(effective), !composition.isComposing, composition.selection == nil {
                if settled.promoted {
                    // Consecutive standalone "\n" tokens inside an active streamed paragraph break ("\n", "\n"):
                    let out = composition.insert(text, softNewlines: true)
                    return settled.actions + SoftNewlines.actions(for: out, soft: true)
                }
                pendingReturnAt = now
                pendingGrant = grant
                pendingReturnText = text
                return settled.actions
            }

            let soft = !SoftNewlines.isSingleNewline(effective)
            let out = composition.insert(text, softNewlines: soft)
            return settled.actions + SoftNewlines.actions(for: out, soft: soft)
        }

        mutating func replace(_ range: NSRange, with text: String, taken: Int?,
                              in composition: inout TextComposition, at now: Double,
                              grant: String? = "live") -> [Action] {
            discardIfStale(grant: grant)
            var prefix: [Action] = []
            let oldLength = composition.length
            let appending = range.location == oldLength && range.length == 0
            if let armedAt = pendingReturnAt {
                guard composition.refusal(range, with: text, taken: taken) == nil else { return [] }
                if now - armedAt > SoftNewlines.coalesceWindow {
                    prefix = flushPendingAsHard(in: &composition, grant: grant)
                } else {
                    prefix = settlePending(forFollowUpAt: now, in: &composition, grant: grant).actions
                }
            }
            let soft = enabled && grant != nil
            let translated = appending ? NSRange(location: range.location + composition.length - oldLength, length: 0) : range
            let out = composition.replace(translated, with: text, taken: taken, softNewlines: soft)
            return prefix + SoftNewlines.actions(for: out, soft: soft)
        }

        mutating func willSelect(in composition: inout TextComposition, grant: String? = "live") -> [Action] {
            flushPendingAsHard(in: &composition, grant: grant)
        }

        mutating func setMarked(_ text: String?, selected: NSRange,
                                in composition: inout TextComposition, at now: Double,
                                grant: String? = "live") -> [Action] {
            discardIfStale(grant: grant)
            var prefix: [Action] = []
            if let text, !text.isEmpty {
                prefix = settlePending(forFollowUpAt: now, in: &composition, grant: grant).actions
            }
            let soft = enabled && grant != nil
            let out = composition.setMarked(text, selected: selected, softNewlines: soft)
            return prefix + SoftNewlines.actions(for: out, soft: soft)
        }

        mutating func unmark(in composition: inout TextComposition, at now: Double,
                             grant: String? = "live") -> [Action] {
            discardIfStale(grant: grant)
            var prefix: [Action] = []
            if composition.isComposing {
                prefix = settlePending(forFollowUpAt: now, in: &composition, grant: grant).actions
            }
            let soft = enabled && grant != nil && !(composition.marked.map(SoftNewlines.isSingleNewline) ?? true)
            let out = composition.unmark(softNewlines: soft)
            return prefix + SoftNewlines.actions(for: out, soft: soft)
        }

        mutating func deleteBackward(in composition: inout TextComposition, grant: String? = "live") -> [Action] {
            discardIfStale(grant: grant)
            if pendingReturnAt != nil {
                discardPending()
                return []
            }
            let soft = enabled && grant != nil
            return SoftNewlines.actions(for: composition.deleteBackward(softNewlines: soft), soft: soft)
        }

        mutating func flushPendingAsHard(in composition: inout TextComposition, grant: String? = "live") -> [Action] {
            discardIfStale(grant: grant)
            guard pendingReturnAt != nil else { return [] }
            let text = pendingReturnText ?? "\n"
            discardPending()
            return SoftNewlines.actions(for: composition.insert(text, softNewlines: false), soft: false)
        }
    }

    /// Pending-Return lookahead gate for AppShare's `ScopedFieldKeyboardInput` (`UIKeyInput`, kind 207).
    /// Active only for non-secure focused text editors (`state == .text`); Passwords (`.secure`) and
    /// manual (`.none`) controls keep plain Return without arming a delayed timer.
    struct ScopedKeyGate: Equatable {
        var enabled: Bool = SoftNewlines.defaultOn
        var secure: Bool = true
        private(set) var pendingReturnAt: Double?
        private(set) var pendingGrant: String?

        var hasPendingReturn: Bool { pendingReturnAt != nil }

        mutating func discardPending() {
            pendingReturnAt = nil
            pendingGrant = nil
        }

        private mutating func discardIfStale(grant: String?) {
            guard pendingReturnAt != nil else { return }
            if grant == nil || pendingGrant != grant {
                discardPending()
            }
        }

        mutating func insert(_ text: String, at now: Double, grant: String?) -> [InputEvent] {
            discardIfStale(grant: grant)
            guard !text.isEmpty else { return [] }
            guard !secure, enabled, let grant else {
                let prefix = flushPendingAsHard(grant: grant)
                return prefix + SoftNewlines.scopedFocusedEvents(for: text, soft: false, secure: secure)
            }
            var prefix: [InputEvent] = []
            var promoted = false
            if let armedAt = pendingReturnAt {
                discardPending()
                if now - armedAt <= SoftNewlines.coalesceWindow {
                    prefix = [.key(hidUsage: returnUsage, down: true, modifiers: KeyModifiers.shift.rawValue)]
                    promoted = true
                } else {
                    prefix = [.key(hidUsage: returnUsage, down: true, modifiers: 0)]
                }
            }
            if SoftNewlines.isSingleNewline(text) {
                if promoted {
                    return prefix + [.key(hidUsage: returnUsage, down: true, modifiers: KeyModifiers.shift.rawValue)]
                }
                pendingReturnAt = now
                pendingGrant = grant
                return prefix
            }
            return prefix + SoftNewlines.scopedFocusedEvents(for: text, soft: true, secure: false)
        }

        mutating func deleteBackward(grant: String?) -> [InputEvent] {
            discardIfStale(grant: grant)
            if pendingReturnAt != nil {
                discardPending()
                return []
            }
            return [.key(hidUsage: deleteBackwardUsage, down: true, modifiers: 0)]
        }

        mutating func flushPendingAsHard(grant: String?) -> [InputEvent] {
            discardIfStale(grant: grant)
            guard pendingReturnAt != nil else { return [] }
            discardPending()
            return [.key(hidUsage: returnUsage, down: true, modifiers: 0)]
        }
    }
}
