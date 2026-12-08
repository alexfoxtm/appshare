import Foundation
import os
import StreamProtocol

/// Literal single-line text carried by a neutral Quartz key event.
struct ComposerUnicodePayload {
    let units: [UInt16]

    init?(_ text: String) {
        let units = Array(text.utf16)
        guard !units.isEmpty, units.allSatisfy({
            $0 >= 0x20 && !(0x7f...0x9f).contains($0) &&
                !(0x2028...0x2029).contains($0) && !(0xf700...0xf8ff).contains($0)
        }) else { return nil }
        self.units = units
    }
}

/// Kind 203: the device's composed segment, kept live in the exact field a scoped click selected
/// (ScopedFieldEditor binds it; this only edits what that binding proved). The host owns one
/// segment at the field's caret. Everything else in the field (the prefix before the caret and the
/// suffix after it, as UTF-16 at the moment of the grant) is checked unchanged before every write
/// and after it, so the remote segment never overwrites what was typed at the Mac. Field contents
/// stay on the Mac: they are compared in memory and never sent or logged.
///
/// Negotiated Backspace (`Hello.inlineBackspace` 1, `InlineFieldGrant.backspace` 1): a request may
/// also erase `backspace` user-perceived characters (grapheme clusters, judged here on the Mac's own
/// text) immediately before the segment, shrinking the prefix; `text` stays the whole desired segment.
/// A legacy request (no `backspace`) never touches the prefix, empty text included.
@MainActor
final class InlineFieldEditor<Element: Equatable> {
    /// How a field's segment is replaced.
    enum Backend: Equatable {
        /// Select exactly the previous segment, then set AXSelectedText (native AppKit fields).
        case selection
        /// Set AXValue to prefix + segment + suffix in a verified plain text control or Claude composer.
        case wholeValue(baseline: [UInt16])
        /// Safari's address field: write AXValue and accept that readback. Do not type or require a caret.
        case addressValue
        /// Deliver changed text to the foreground app after proving its exact AX selection.
        case foregroundKeys
    }

    enum PlainTextStyle: Equatable {
        case textControl
        case chromeSearch
        case empty
        case uniform(fontSize: Double, foreground: [Double])

        var isTextControl: Bool { self == .textControl || self == .chromeSearch }
    }

    struct Text {
        /// The field's whole AXValue as UTF-16, nil when unreadable or longer than `maxValueUnits`.
        let value: (Element) -> [UInt16]?
        /// The selected range (location, length) in UTF-16.
        let selection: (Element) -> (Int, Int)?
        let setSelection: (Element, Int, Int) -> Bool
        let setSelectedText: (Element, String) -> Bool
        let setValue: (Element, String) -> Bool
        /// Both AXSelectedTextRange and AXSelectedText settable.
        let selectionSettable: (Element) -> Bool
        let valueSettable: (Element) -> Bool
        /// AXTextArea: literal LF is allowed.
        let multiline: (Element) -> Bool
        /// The field's live app and Accessibility implementation require the whole-value backend.
        let qualifiesWholeValue: (Element) -> Bool
        /// Check the exact field's structure and attributes. Only an existing binding can pass its prior proof.
        let plainTextStyle: (Element, [UInt16], PlainTextStyle?) -> PlainTextStyle?
        /// The host proved this is the Safari address field. Confirm by AXValue, never by foreground keys.
        let confirmsAddressValue: (Element) -> Bool
    }

    struct Keyboard {
        typealias Delivery = @MainActor (_ settle: @MainActor (Int) async -> Bool, _ ready: @MainActor (Int) -> Bool) async -> Bool
        let qualifies: (Element) -> Bool
        let selectedText: (Element) -> [UInt16]?
        let prepare: (String) -> Delivery?
        var allowsRichText = true
        var allowsBackspace = false
        var prepareUnicode: ((ComposerUnicodePayload) -> Delivery?)?
        var submitReturn: (() -> Bool)? = nil
    }

    private struct KeyboardDelta {
        let start: Int
        let length: Int
        let replacement: String

        var caret: Int { start + replacement.utf16.count }
    }

    static var maxValueUnits: Int { 32 * 1024 }
    /// Readback polls after a write: Electron renderers apply AX setters asynchronously.
    static var verifyDelays: [Int] { [12, 20, 30, 45, 60, 80, 100, 120, 150] }
    /// Probe the value and restored caret more often in the first 32 ms on the
    /// plain composer. Keep the remaining verification schedule and retry budget.
    private static var composerVerifyDelays: [Int] { [0, 4, 4, 4, 5, 5, 5, 5] + verifyDelays.dropFirst(2) }

    private struct Binding {
        let token: String
        let field: Element
        let epoch: UInt64
        let fieldTap: String?
        var backend: Backend
        let multiline: Bool
        /// Shrinks only by an applied Backspace request.
        var prefix: [UInt16]
        var suffix: [UInt16]
        var owned: [UInt16] = []
        /// The field's value as last proved (at the grant, then after each applied edit).
        var confirmed: [UInt16]
        var wholeValueStyle: PlainTextStyle?
        var revision: UInt64 = 0
        /// Optional scheme prefix (e.g. "https://") prepended by Chrome omnibox inline autocomplete.
        var autocompletePrefix: Int = 0
        /// Length of trailing inline autocomplete (or initial select-all URL) selected right after the caret.
        var autocompleteSpan: Int = 0
        /// The token this binding replaced in a known-safe same-field rotation (same exact field, same
        /// focus epoch, focus proved, nothing in flight). Nil for a grant made by a click.
        var replaces: String?
    }

    private struct Inflight: Equatable {
        let token: String
        let revision: UInt64
        let text: String
        let backspace: Int?
        let submit: Bool?
    }

    private static var logger: Logger { Logger(subsystem: "dev.appshare.mac", category: "inline") }

    private let text: Text
    private let keyboard: Keyboard?
    /// True while `field` still holds focus in the shared window under the binding's focus epoch
    /// (ScopedFieldEditor's exact-chain check). False also for secure input.
    private let ownsFocus: (Element, UInt64) -> Bool
    private var binding: Binding?
    private var inflight: Inflight?
    private var generation: UInt64 = 0
    var onChange: (() -> Void)?
    /// Set when a revocation happened while a reply was pending; the caller republishes after it.
    var publishDeferred = false

    var grant: InlineFieldGrant? { grant(backspace: false) }

    /// The grant as published. `backspace` is the caller's proof that the recipient opted in on this same
    /// connection (`Hello.inlineBackspace`) and may act on the share; `receive` must be given the same.
    func grant(backspace: Bool, literalInput: Bool = false, submit: Bool = false) -> InlineFieldGrant? {
        guard let binding else { return nil }
        let literal = literalInput && binding.wholeValueStyle == .chromeSearch && ownsFocus(binding.field, binding.epoch)
        let supportsBackspace = backspace && (binding.backend != .foregroundKeys || keyboard?.allowsBackspace == true)
        let supportsSubmit = submit && !binding.multiline && keyboard?.submitReturn != nil && ownsFocus(binding.field, binding.epoch)
        return InlineFieldGrant(token: binding.token, revision: binding.revision, multiline: binding.multiline,
                                backspace: supportsBackspace ? InlineFieldEdit.backspaceGeneration : nil,
                                replaces: supportsBackspace ? binding.replaces : nil,
                                literalInput: literal ? InlineFieldGrant.literalInputGeneration : nil,
                                submit: supportsSubmit ? InlineFieldEdit.submitGeneration : nil)
    }
    var awaitingReply: Bool { inflight != nil }
    var fieldTap: String? {
        guard let binding, let fieldTap = binding.fieldTap, ownsFocus(binding.field, binding.epoch) else { return nil }
        return fieldTap
    }

    init(text: Text, keyboard: Keyboard? = nil, ownsFocus: @escaping (Element, UInt64) -> Bool) {
        self.text = text
        self.keyboard = keyboard
        self.ownsFocus = ownsFocus
    }

    /// Called once ScopedFieldEditor bound `field` under `epoch` (a click). Grants only a field whose current
    /// value and collapsed caret are readable and whose backend is proved for it.
    func bind(_ field: Element, epoch: UInt64, fieldTap: String? = nil) {
        install(field, epoch: epoch, replacing: nil, fieldTap: fieldTap)
    }

    /// A change at the Mac in the bound field itself: a fresh baseline on the same exact field and focus
    /// epoch, published once (the new grant, or the omission when the field no longer qualifies), never an
    /// omission followed by a grant. Only from the watch or a refused request, each of which proved focus
    /// under the binding's epoch with nothing in flight; `replaces` names the old token only then.
    private func rotate(_ previous: Binding) {
        guard inflight == nil, binding?.token == previous.token else {
            revoke()
            return
        }
        install(previous.field, epoch: previous.epoch, replacing: previous)
    }

    private func install(_ field: Element, epoch: UInt64, replacing previous: Binding?, fieldTap: String? = nil) {
        let hadGrant = binding != nil
        generation &+= 1
        binding = nil
        if hadGrant, inflight != nil { publishDeferred = true }
        if var made = makeBinding(field, epoch: epoch, fieldTap: fieldTap) {
            if let previous, previous.field == field, previous.epoch == epoch { made.replaces = previous.token }
            binding = made
        }
        if hadGrant || binding != nil { onChange?() }
    }

    private func makeBinding(_ field: Element, epoch: UInt64, fieldTap: String?) -> Binding? {
        guard ownsFocus(field, epoch), let value = text.value(field) else { return nil }
        let address = text.confirmsAddressValue(field) && text.valueSettable(field)
        let caret: Int
        let length: Int
        if let selection = text.selection(field) {
            caret = selection.0
            length = selection.1
        } else if address {
            // The range cannot be read. The editable point is the end of the value that can be read.
            caret = value.count
            length = 0
        } else {
            return nil
        }
        let fullSelection = caret == 0 && length == value.count && length > 0
        guard (length == 0 && (0...value.count).contains(caret)) || fullSelection else { return nil }
        let multiline = text.multiline(field) && !address
        let wholeValue = text.qualifiesWholeValue(field)
        let backend: Backend
        let style: PlainTextStyle?
        if address {
            backend = .addressValue
            style = nil
        } else if wholeValue, text.valueSettable(field),
           let plainStyle = text.plainTextStyle(field, value, nil),
           (plainStyle == .chromeSearch && fullSelection) ||
               (length == 0 && (plainStyle.isTextControl || (multiline && (Self.pristine(value) || Self.plainDraft(value))))) {
            backend = .wholeValue(baseline: value)
            style = plainStyle
        } else if length == 0, let keyboard, keyboard.allowsRichText, keyboard.qualifies(field) {
            backend = .foregroundKeys
            style = nil
        } else if length == 0, !wholeValue, text.selectionSettable(field) {
            backend = .selection
            style = nil
        } else {
            return nil
        }
        guard text.value(field) == value, ownsFocus(field, epoch) else { return nil }
        if let (confirmedCaret, confirmedLength) = text.selection(field) {
            guard confirmedCaret == caret, confirmedLength == length else { return nil }
        } else if !address {
            return nil
        }
        let prefix = fullSelection ? [] : Array(value[..<caret])
        let suffix = fullSelection ? [] : Array(value[caret...])
        return Binding(token: UUID().uuidString.lowercased(), field: field, epoch: epoch, fieldTap: fieldTap, backend: backend,
                       multiline: multiline && backend != .foregroundKeys, prefix: prefix,
                       suffix: suffix, confirmed: value, wholeValueStyle: style,
                       autocompleteSpan: fullSelection ? length : 0)
    }

    /// A fresh composer: nothing in it but its empty structural line, if any.
    private static func pristine(_ value: [UInt16]) -> Bool { value.isEmpty || value == [0x0a] }

    /// An existing draft whose value a whole-value write can reproduce: text, LF and tab only (no
    /// U+FFFC object replacement, no other control), and no trailing LF, whose readback in a nonempty
    /// composer is not measured (an empty last line could be lost).
    private static func plainDraft(_ value: [UInt16]) -> Bool {
        guard let last = value.last, last != 0x0a else { return false }
        return value.allSatisfy { $0 == 0x0a || $0 == 0x09 || ($0 >= 0x20 && !(0x7f..<0xa0).contains($0) && $0 != 0xfffc) }
    }

    func revoke() {
        generation &+= 1
        guard binding != nil else { return }
        binding = nil
        if inflight != nil { publishDeferred = true }
        onChange?()
    }

    /// The periodic watch: drop the grant once focus left the field; rotate it (a new token on a
    /// fresh baseline, if the field still qualifies) once the field or its selection changed at the Mac.
    func refresh(allowsAction: () -> Bool) {
        guard let binding, inflight == nil else { return }
        guard allowsAction(), ownsFocus(binding.field, binding.epoch) else {
            revoke()
            return
        }
        if text.value(binding.field) != binding.confirmed || !selectionIntact(binding) {
            rotate(binding)
        }
    }

    /// The selection must still be collapsed where the remote segment ends, or cover only a verified
    /// trailing inline autocomplete suggestion (or initial select-all URL in Chrome's omnibox).
    /// Safari's address field is not in that set: its edit is the AXValue, and a readable range is
    /// not a caret this binding set. `refresh` still rotates when that value changes.
    private func selectionIntact(_ binding: Binding) -> Bool {
        if case .addressValue = binding.backend { return true }
        guard let (location, length) = text.selection(binding.field) else { return false }
        return location == binding.autocompletePrefix + binding.prefix.count + binding.owned.count
            && length == binding.autocompleteSpan
    }

    /// `allowsBackspace`: the recipient opted in on this connection and its grant advertised it (the
    /// same proof `grant(backspace:)` was given). A Backspace request without it is refused.
    func receive(_ message: StreamMessage, allowsBackspace: Bool = false, allowsSubmit: Bool = false,
                 allowsAction: @escaping () -> Bool) async -> InlineFieldEditReply? {
        guard message.kind == .inlineFieldEdit, message.payload.count <= InlineFieldEdit.maxPayloadBytes,
              let edit = Wire.decode(InlineFieldEdit.self, from: message.payload),
              InlineFieldEdit.isValidToken(edit.token) else { return nil }
        let request = Inflight(token: edit.token, revision: edit.revision, text: edit.text,
                               backspace: edit.backspace, submit: edit.submit)
        if inflight == request { return nil }
        func reply(_ outcome: InlineFieldEditReply.Outcome, _ revision: UInt64? = nil) -> InlineFieldEditReply {
            .init(token: edit.token, revision: revision ?? edit.revision, outcome: outcome)
        }
        // One at a time; stale or foreign requests leave the grant as it is.
        guard inflight == nil, var current = binding, edit.token == current.token,
              edit.revision == current.revision else { return reply(.refused) }
        let segment = InlineFieldEdit.normalized(edit.text)
        guard InlineFieldEdit.isValidText(segment, multiline: current.multiline) else { return reply(.refused) }
        // Backspace: an explicit count in 1...max, only where negotiated. Judged below on the field as proved.
        if let count = edit.backspace {
            guard allowsBackspace, (1...InlineFieldEdit.maxBackspace).contains(count),
                  current.backend != .foregroundKeys || keyboard?.allowsBackspace == true else { return reply(.refused) }
        }
        let wantsSubmit = edit.submit == true
        if wantsSubmit {
            guard allowsSubmit, !current.multiline, keyboard?.submitReturn != nil else { return reply(.refused) }
        }
        let wanted = Array(segment.utf16)
        let field = current.field

        // The field must still be focused with the last confirmed text and caret.
        guard allowsAction(), ownsFocus(field, current.epoch) else {
            revoke()
            return reply(.refused)
        }
        let valueMatches = text.value(field) == current.confirmed
        if valueMatches, !selectionIntact(current),
           current.wholeValueStyle == .chromeSearch, current.owned.isEmpty,
           let (loc, len) = text.selection(field), loc == 0, len == current.confirmed.count, len > 0 {
            // Chrome's omnibox can apply its URL select-all asynchronously right after focus.
            // Adopt that full selection cleanly so the first key replaces the URL instead of failing.
            current.prefix = []
            current.suffix = []
            current.autocompletePrefix = 0
            current.autocompleteSpan = len
            binding = current
        }
        guard valueMatches, selectionIntact(current) else {
            rotate(current)
            return reply(.refused)
        }
        // Where the device's segment starts after this request: the proved caret, or that many grapheme
        // clusters of the Mac's own text before it, stopping at the field's start (Backspace held there is
        // normal). Refused (grant kept) when the caret splits a cluster, the text is not well-formed, or
        // the erased text holds an object.
        var start = current.prefix.count
        if let count = edit.backspace {
            guard let erased = Self.graphemeStart(in: current.confirmed, before: current.prefix.count, count: count),
                  !current.prefix[erased...].contains(0xfffc) else { return reply(.refused) }
            start = erased
        }
        // Nothing to erase and the same segment: applied without touching the field (or submit immediately).
        if start == current.prefix.count, wanted == current.owned,
           current.autocompleteSpan == 0 || (wantsSubmit && edit.backspace == nil) {
            if wantsSubmit {
                guard allowsAction(), ownsFocus(field, current.epoch), keyboard?.submitReturn?() == true else {
                    revoke()
                    return reply(.unknown)
                }
            }
            binding?.revision &+= 1
            return reply(.applied, edit.revision &+ 1)
        }
        let prefix = Array(current.prefix[..<start])
        let target = prefix + wanted + current.suffix
        guard target.count <= Self.maxValueUnits else { return reply(.refused) }

        inflight = request
        defer { inflight = nil }
        let generation = self.generation
        var keyEdit: (Keyboard, KeyboardDelta, Keyboard.Delivery)?
        switch current.backend {
        case .addressValue:
            let replacement = String(decoding: target, as: UTF16.self)
            guard replacement.utf16.elementsEqual(target),
                  text.confirmsAddressValue(field), text.valueSettable(field) else {
                revoke()
                return reply(.refused)
            }
            guard text.value(field) == current.confirmed, ownsFocus(field, current.epoch) else {
                revoke()
                return reply(.refused)
            }
            // The caret is not part of this proof. A missing range must not refuse the write.
            if !allowsAction() || !text.setValue(field, replacement) {
                revoke()
                return reply(.unknown)
            }
        case .selection:
            let span = current.prefix.count - start + current.owned.count + current.autocompleteSpan
            let writeStart: Int
            let writeSpan: Int
            let writeText: String
            if current.autocompleteSpan == 0,
               let delta = Self.keyboardDelta(current, from: start, to: segment),
               delta.caret == start + wanted.count {
                writeStart = delta.start
                writeSpan = delta.length
                writeText = delta.replacement
            } else {
                writeStart = start
                writeSpan = span
                writeText = segment
            }
            guard allowsAction(), text.setSelection(field, writeStart, writeSpan) else {
                revoke()
                return reply(.refused)
            }
            var selectionMatched = false
            for delay in [0, 8, 12, 20, 30] {
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                guard !Task.isCancelled, self.generation == generation, allowsAction(),
                      text.value(field) == current.confirmed, ownsFocus(field, current.epoch) else { break }
                if let (selected, selectedSpan) = text.selection(field),
                   selected == writeStart, selectedSpan == writeSpan {
                    selectionMatched = true
                    break
                }
            }
            guard selectionMatched else {
                if self.generation == generation { revoke() }
                return reply(.refused)
            }
            guard allowsAction(), text.setSelectedText(field, writeText) else {
                revoke()
                return reply(.unknown)
            }
        case .wholeValue:
            let replacement = String(decoding: target, as: UTF16.self)
            guard replacement.utf16.elementsEqual(target), let style = current.wholeValueStyle else {
                revoke()
                return reply(.refused)
            }
            // A typed burst verifies each key and has a delivery deadline. Keep longer inserts intact.
            if !style.isTextControl, let keyboard, keyboard.qualifies(field),
               let delta = Self.keyboardDelta(current, from: start, to: segment),
               delta.replacement.utf16.count <= 8,
               let deliver = keyboard.prepare(delta.replacement) ??
                   ComposerUnicodePayload(delta.replacement).flatMap({ keyboard.prepareUnicode?($0) }) {
                keyEdit = (keyboard, delta, deliver)
            }
            guard text.plainTextStyle(field, current.confirmed, style) == style,
                  text.value(field) == current.confirmed, selectionIntact(current),
                  ownsFocus(field, current.epoch) else {
                revoke()
                return reply(.refused)
            }
            if keyEdit == nil && (!allowsAction() || !text.setValue(field, replacement)) {
                revoke()
                return reply(.unknown)
            }
        case .foregroundKeys:
            guard let keyboard, let delta = Self.keyboardDelta(current, from: start, to: segment),
                  let deliver = keyboard.prepare(delta.replacement) ??
                      ComposerUnicodePayload(delta.replacement).flatMap({ keyboard.prepareUnicode?($0) }) else {
                return reply(.refused)
            }
            keyEdit = (keyboard, delta, deliver)
        }

        if let (keyboard, delta, deliver) = keyEdit {
            let outcome = await applyKeys(keyboard, delta: delta, deliver: deliver, binding: current,
                                          generation: generation, allowsAction: allowsAction)
            guard outcome == .applied else {
                if self.generation == generation { revoke() }
                return reply(outcome)
            }
        }
        let keyCaret = keyEdit?.1.caret

        var restoringKeyboardCaret = false
        var restoringComposerCaret = false
        let plainComposer = current.wholeValueStyle.map { !$0.isTextControl } ?? false
        let delays = plainComposer ? Self.composerVerifyDelays : Self.verifyDelays
        for (attempt, delay) in delays.enumerated() {
            if delay > 0 {
                try? await Task.sleep(for: .milliseconds(delay), tolerance: plainComposer ? .zero : nil)
            }
            let early = plainComposer && attempt < 3
            guard !Task.isCancelled, self.generation == generation, allowsAction(),
                  ownsFocus(field, current.epoch) else { break }
            guard let observed = text.value(field) else { continue }
            let end = prefix.count + wanted.count
            let exactMatch = accepts(observed, target: target, prefix: prefix, wanted: wanted, in: current)
            let autocompleteMatch = exactMatch ? nil : acceptsAutocomplete(observed, target: target, in: current)
            // A matching address value is applied here. The caret blocks below do not run for it.
            let confirmByValue: Bool
            if case .addressValue = current.backend {
                confirmByValue = true
                guard exactMatch else { continue }
                guard text.value(field) == observed, ownsFocus(field, current.epoch) else { break }
            } else {
                confirmByValue = false
                guard exactMatch || autocompleteMatch != nil else { continue }
            }
            var observedAutocompletePrefix = 0
            var observedAutocompleteSpan = 0
            if !confirmByValue, case .selection = current.backend {
                guard let (caret, span) = text.selection(field) else { continue }
                if let autoPrefix = autocompleteMatch {
                    guard caret == autoPrefix + end, span > 0, caret + span == observed.count else { continue }
                    observedAutocompletePrefix = autoPrefix
                    observedAutocompleteSpan = span
                } else {
                    guard caret == end, span == 0 else { continue }
                }
            }
            if let keyCaret, !confirmByValue, current.backend == .foregroundKeys {
                guard let (caret, length) = text.selection(field), length == 0 else { continue }
                if caret != end {
                    guard caret == keyCaret else { break }
                    if !restoringKeyboardCaret {
                        guard allowsAction(), ownsFocus(field, current.epoch),
                              text.setSelection(field, end, 0) else { break }
                        restoringKeyboardCaret = true
                    }
                }
                guard let (settledCaret, settledSpan) = text.selection(field),
                      settledCaret == end, settledSpan == 0 else { continue }
                guard text.value(field) == observed, ownsFocus(field, current.epoch),
                      allowsAction() else { break }
                if observed != target {
                    if target.isEmpty, observed == [0x0a] || observed == [0x200b] {
                        binding?.suffix = observed
                    } else if observed == target + [0x0a] {
                        binding?.suffix = [0x0a]
                    } else if observed == target + [0x200b] {
                        binding?.suffix = [0x200b]
                    } else {
                        binding?.suffix = []
                    }
                }
            }
            if !confirmByValue, case .wholeValue = current.backend {
                let textControl = current.wholeValueStyle?.isTextControl == true
                // In an early sample, an unchanged value or caret may still be from before the write.
                if early && (observed == current.confirmed || end == current.prefix.count + current.owned.count) { continue }
                let mayChangeEmptyStyle = !textControl &&
                    (Self.pristine(observed) || Self.pristine(current.confirmed))
                // AXValue writes move the caret to the value's end in forms and to 0 in Claude.
                let expectedCaret = keyCaret ?? (textControl ? observed.count : 0)
                guard let style = text.plainTextStyle(field, observed, current.wholeValueStyle),
                      style == current.wholeValueStyle || (mayChangeEmptyStyle && !style.isTextControl),
                      let (caret, span) = text.selection(field) else {
                    if early || textControl { continue }
                    break
                }
                if let autoPrefix = autocompleteMatch {
                    guard caret == autoPrefix + end, span > 0, caret + span == observed.count else { continue }
                    observedAutocompletePrefix = autoPrefix
                    observedAutocompleteSpan = span
                } else {
                    guard span == 0, caret == end || caret == expectedCaret else {
                        if early || textControl { continue }
                        break
                    }
                    // Let a successful caret request settle between the faster polls.
                    if caret != end && (!restoringComposerCaret || attempt >= 8) {
                        guard allowsAction(), ownsFocus(field, current.epoch),
                              text.setSelection(field, end, 0) else { break }
                        restoringComposerCaret = plainComposer
                    }
                    guard let (settledCaret, settledSpan) = text.selection(field),
                          settledCaret == end, settledSpan == 0 else { continue }
                }
                guard text.value(field) == observed, ownsFocus(field, current.epoch) else { break }
                binding?.wholeValueStyle = style
                // Emptied to its structural line: from here the field is the fresh composer it measures as.
                if target.isEmpty, observed == [0x0a] {
                    binding?.backend = .wholeValue(baseline: [0x0a])
                    binding?.suffix = [0x0a]
                }
            }
            binding?.prefix = prefix
            binding?.owned = wanted
            binding?.confirmed = observed
            binding?.autocompletePrefix = observedAutocompletePrefix
            binding?.autocompleteSpan = observedAutocompleteSpan
            if wantsSubmit {
                guard allowsAction(), ownsFocus(field, current.epoch), keyboard?.submitReturn?() == true else {
                    if self.generation == generation { revoke() }
                    return reply(.unknown)
                }
            }
            binding?.revision &+= 1
            return reply(.applied, edit.revision &+ 1)
        }
        // A binding made meanwhile (a new click proved it afresh) is not the one written: keep it.
        let backendName: String
        switch current.backend {
        case .selection: backendName = "selection"
        case .wholeValue: backendName = "wholeValue"
        case .addressValue: backendName = "addressValue"
        case .foregroundKeys: backendName = "foregroundKeys"
        }
        let lastObsLen = text.value(field)?.count ?? -1
        let lastSel = text.selection(field)
        Self.logger.notice("inline.verifyTimeout backend=\(backendName, privacy: .public) tgtLen=\(target.count) obsLen=\(lastObsLen) caret=\(lastSel?.0 ?? -1) span=\(lastSel?.1 ?? -1) ownsFocus=\(self.ownsFocus(field, current.epoch)) genMatch=\(self.generation == generation)")
        if self.generation == generation { revoke() }
        return reply(.unknown)
    }

    /// Edit only changed graphemes in the remote segment and any prefix explicitly erased.
    private static func keyboardDelta(_ binding: Binding, from start: Int, to replacement: String) -> KeyboardDelta? {
        let end = binding.prefix.count + binding.owned.count
        guard (0...binding.confirmed.count).contains(end), (0...end).contains(start) else { return nil }
        let previousUnits = binding.confirmed[start..<end]
        let previous = String(decoding: previousUnits, as: UTF16.self)
        guard previous.utf16.elementsEqual(previousUnits) else { return nil }
        let old = Array(previous)
        let new = Array(replacement)
        let limit = min(old.count, new.count)
        var head = 0
        while head < limit, old[head].utf16.elementsEqual(new[head].utf16) { head += 1 }
        var tail = 0
        while head + tail < limit, old[old.count - tail - 1].utf16.elementsEqual(new[new.count - tail - 1].utf16) {
            tail += 1
        }
        let changedStart = start + old[..<head].reduce(0) { $0 + $1.utf16.count }
        let length = old[head..<(old.count - tail)].reduce(0) { $0 + $1.utf16.count }
        let changed = String(new[head..<(new.count - tail)])
        guard length > 0 || !changed.isEmpty else { return nil }
        if binding.wholeValueStyle != nil {
            // Segment-local Character boundaries may differ where the Mac's text meets the segment.
            guard graphemeStart(in: binding.confirmed, before: changedStart, count: 1) != nil,
                  length == 0 || graphemeStart(in: binding.confirmed, before: changedStart + length, count: 1) != nil
            else { return nil }
        }
        return KeyboardDelta(start: changedStart, length: length, replacement: changed)
    }

    private func applyKeys(_ keyboard: Keyboard, delta: KeyboardDelta, deliver: Keyboard.Delivery,
                           binding: Binding, generation: UInt64,
                           allowsAction: @escaping () -> Bool) async -> InlineFieldEditReply.Outcome {
        let field = binding.field
        func stillOwnsField() -> Bool {
            !Task.isCancelled && self.generation == generation && allowsAction() && ownsFocus(field, binding.epoch)
        }
        guard stillOwnsField(), keyboard.qualifies(field),
              text.value(field) == binding.confirmed, selectionIntact(binding), stillOwnsField() else { return .refused }
        let changesSelection = delta.length != 0 || delta.start != binding.prefix.count + binding.owned.count
        guard !changesSelection || text.setSelection(field, delta.start, delta.length) else { return .refused }
        // Chromium sets the range in its renderer. Do not type while it is still catching up.
        let expectedSelection = Array(binding.confirmed[delta.start..<(delta.start + delta.length)])
        var selectionConfirmed = false
        for delay in changesSelection ? [0, 8, 12, 20, 30] : [0] {
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            guard stillOwnsField(), text.value(field) == binding.confirmed else { break }
            let selectedMatches = delta.length == 0 || (keyboard.selectedText(field).map { $0 == expectedSelection } ?? true)
            guard let (position, length) = text.selection(field), position == delta.start, length == delta.length,
                  selectedMatches else { continue }
            selectionConfirmed = true
            break
        }
        guard selectionConfirmed else { return .refused }

        // Check the complete expected projection and caret between keys. A posted key is never retried.
        let before = Array(binding.confirmed[..<delta.start])
        let after = Array(binding.confirmed[(delta.start + delta.length)...])
        let replacement = Array(delta.replacement.utf16)
        let pristineLine = binding.confirmed == [0x0a] && delta.start == 0 && delta.length == 0
        func matches(_ value: [UInt16], _ position: Int, _ length: Int, keysSent: Int) -> Bool {
            if keysSent == 0 {
                return value == binding.confirmed && position == delta.start && length == delta.length
            }
            guard position == delta.start + keysSent, length == 0 else { return false }
            let inserted = replacement.prefix(keysSent)
            return value == before + inserted + after || (pristineLine && value.elementsEqual(inserted))
        }
        @MainActor func ready(_ keysSent: Int) -> Bool {
            let selectedMatches = keysSent != 0 || delta.length == 0 ||
                (keyboard.selectedText(field).map { $0 == expectedSelection } ?? true)
            guard stillOwnsField(), let value = text.value(field), let (position, length) = text.selection(field),
                  matches(value, position, length, keysSent: keysSent), selectedMatches else { return false }
            return stillOwnsField()
        }
        @MainActor func settle(_ keysSent: Int) async -> Bool {
            for delay in [0, 4, 8, 12, 20, 30, 50, 75] {
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                guard stillOwnsField(), let value = text.value(field), let (position, length) = text.selection(field) else { return false }
                if matches(value, position, length, keysSent: keysSent) { return true }
                guard matches(value, position, length, keysSent: keysSent - 1) else { return false }
            }
            return false
        }
        guard await deliver(settle, ready) else { return .unknown }
        return .applied
    }

    /// The readback proves the segment and untouched surroundings. An empty Chromium/Electron editor
    /// can project as one structural LF or zero-width space that disappears on insertion and returns after deletion.
    private func accepts(_ observed: [UInt16], target: [UInt16], prefix: [UInt16], wanted: [UInt16],
                         in binding: Binding) -> Bool {
        if observed == target { return true }
        if binding.backend == .foregroundKeys {
            let lf: [UInt16] = [0x0a]
            let zwsp: [UInt16] = [0x200b]
            if target.isEmpty { return observed == lf || observed == zwsp }
            if (binding.suffix == lf || binding.suffix == zwsp) && observed == prefix + wanted { return true }
            if binding.suffix.isEmpty && !wanted.isEmpty && (observed == target + lf || observed == target + zwsp) { return true }
            return false
        }
        guard case .wholeValue(let baseline) = binding.backend else { return false }
        guard binding.wholeValueStyle?.isTextControl != true else { return false }
        if target.isEmpty { return observed == [0x0a] }
        guard baseline == [0x0a], prefix.isEmpty, binding.suffix == [0x0a], !wanted.isEmpty else { return false }
        return observed == wanted
    }

    /// Single-line text controls (such as Chrome's address bar with history) can append a selected
    /// inline autocomplete suffix immediately after the typed text, optionally matching case-insensitively
    /// or prepending a URL scheme (`https://`, `http://`, `www.`). Returns the scheme prefix length in UTF-16.
    private func acceptsAutocomplete(_ observed: [UInt16], target: [UInt16], in binding: Binding) -> Int? {
        guard !binding.multiline, binding.suffix.isEmpty, !target.isEmpty else { return nil }
        let isChromeSearch = binding.wholeValueStyle == .chromeSearch
        let eligible: Bool
        switch binding.backend {
        case .selection: eligible = true
        case .wholeValue: eligible = binding.wholeValueStyle?.isTextControl == true
        case .addressValue: eligible = false
        case .foregroundKeys: eligible = false
        }
        guard eligible, observed.count > target.count else { return nil }
        if observed.prefix(target.count).elementsEqual(target) { return 0 }
        guard isChromeSearch else { return nil }
        let observedString = String(decoding: observed, as: UTF16.self)
        let targetString = String(decoding: target, as: UTF16.self)
        guard observedString.utf16.elementsEqual(observed), targetString.utf16.elementsEqual(target) else { return nil }
        if observedString.lowercased().hasPrefix(targetString.lowercased()) {
            return 0
        }
        for scheme in ["https://www.", "http://www.", "https://", "http://", "www."] {
            let candidate = scheme + targetString
            if observedString.lowercased().hasPrefix(candidate.lowercased()),
               observed.count > candidate.utf16.count {
                return scheme.utf16.count
            }
        }
        return nil
    }

    /// The UTF-16 offset `count` grapheme clusters before `end` in `value`, by the Mac's own Unicode
    /// rules, or 0 when fewer precede it. Nil when `value` is not well-formed UTF-16 or `end` is not a
    /// cluster boundary of the whole value (a caret inside a cluster).
    static func graphemeStart(in value: [UInt16], before end: Int, count: Int) -> Int? {
        guard count > 0, (0...value.count).contains(end) else { return nil }
        let string = String(decoding: value, as: UTF16.self)
        guard string.utf16.elementsEqual(value) else { return nil }
        var boundaries: [Int] = []
        var offset = 0
        for character in string {
            boundaries.append(offset)
            offset += character.utf16.count
            if offset > end { break }
        }
        if offset == end { boundaries.append(offset) }
        guard let last = boundaries.last, last == end else { return nil }
        return boundaries[max(0, boundaries.count - 1 - count)]
    }
}
