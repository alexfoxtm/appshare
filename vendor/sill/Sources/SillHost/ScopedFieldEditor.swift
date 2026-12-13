import Foundation
import StreamProtocol

/// Routes edits through the same Accessibility graph in production and in the disposable fixture.
@MainActor
final class ScopedFieldEditor<Element: Equatable> {
    enum Write {
        case selectedText(at: Int, previousLength: Int?)
        case emptyValue
    }

    enum Hit {
        case editor(Element)
        case ordinary
        case blocked
    }

    struct Accessibility {
        let owner: (Element) -> Int32?
        let parent: (Element) -> Element?
        let isUnprotected: (Element) -> Bool
        let isEditor: (Element) -> Bool?
        let focused: () -> Element?
        let focus: (Element) -> Bool
        let focusEpoch: () -> UInt64
        let writeMode: (Element) -> Write?
        let write: (Element, Write, String) -> Bool
        let verified: (Element, Write, String) -> Bool
        var collapseSelection: ((Element) -> Void)? = nil
        var prepareCaret: (@MainActor (Element, Bool) async -> Void)? = nil
        var onBindingChange: (((field: Element, epoch: UInt64)?) -> Void)? = nil
    }

    private struct Binding {
        let token: String?
        let field: Element
        let epoch: UInt64
        let fieldTap: String?
    }

    private let root: Element
    private let pid: Int32
    private let ax: Accessibility
    private var binding: Binding?
    private var proposal: UUID?
    private var settle: Task<Void, Never>?
    private var revision: UInt64 = 0
    private var pending: String?
    var awaitingReceipt: Bool { pending != nil }
    var hasFieldSelection: Bool { proposal != nil || binding?.token != nil || pending != nil }
    var onSelectionChange: (() -> Void)?
    var token: String? {
        guard let binding, binding.epoch == ax.focusEpoch() else { return nil }
        return binding.token
    }
    var fieldTap: String? {
        guard let binding, binding.token != nil, let fieldTap = binding.fieldTap,
              holdsFocus(binding.field, epoch: binding.epoch), ax.writeMode(binding.field) != nil,
              holdsFocus(binding.field, epoch: binding.epoch) else { return nil }
        return fieldTap
    }
    var onChange: (() -> Void)?
    /// Kind 203 (InlineFieldEditor) follows this binding: told when a click binds a field, and
    /// when the binding is cleared.
    var onBound: ((Element, UInt64, String?) -> Void)?
    var onCleared: (() -> Void)?

    init(window: Element, pid: Int32, accessibility: Accessibility) {
        root = window
        self.pid = pid
        ax = accessibility
    }

    /// A click may target a text leaf within a Chromium contenteditable. Require the whole
    /// parent chain from the clicked element through the editor to the exact shared window.
    func editor(at hit: Element) -> Hit {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.15
        let withinBudget = { ProcessInfo.processInfo.systemUptime < deadline }
        guard let path = ScopedAXPath.resolve(from: hit, through: root, withinBudget: withinBudget,
                                              allowed: { ax.owner($0) == pid && ax.isUnprotected($0) },
                                              parent: ax.parent) else { return .blocked }
        for candidate in path.dropLast() {
            guard withinBudget(), let isEditor = ax.isEditor(candidate), withinBudget() else { return .blocked }
            if isEditor { return .editor(candidate) }
        }
        return .ordinary
    }

    func select(_ field: Element, fieldTap: String? = nil, allowsAction: @escaping () -> Bool) {
        clear()
        guard allowsAction(), isEditor(field) else { return }
        let attempt = UUID()
        proposal = attempt
        onSelectionChange?()
        let wasFocused = currentFocus(in: field)
        if !wasFocused {
            guard allowsAction(), ax.focus(field) else { clear(); return }
        }

        // AX focus writes and app activation are asynchronous across Electron, Chrome and AppKit.
        // Poll across a short bounded window so fast native fields settle quickly and slower web
        // or newly activated windows still complete focus.
        settle = Task { @MainActor [weak self] in
            for delay in [35, 55, 70, 90, 120] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self, self.proposal == attempt else { return }
                guard allowsAction() else { break }
                if self.currentFocus(in: field) {
                    self.settle = nil
                    await self.finishSelection(field, fieldTap: fieldTap, moveCaretToEnd: !wasFocused, allowsAction: allowsAction)
                    if self.proposal == attempt {
                        self.proposal = nil
                        self.onSelectionChange?()
                    }
                    return
                }
            }
            guard !Task.isCancelled, let self, self.proposal == attempt else { return }
            self.settle = nil
            await self.finishSelection(field, fieldTap: fieldTap, moveCaretToEnd: !wasFocused, allowsAction: allowsAction)
            if self.proposal == attempt {
                self.proposal = nil
                self.onSelectionChange?()
            }
        }
    }

    /// After an ordinary AXPress on a click-to-edit control (e.g. Safari URL bar, search trigger,
    /// wrapper div), adopt a newly focused verified editor inside the same shared window.
    func adoptFocusedAfterPress(previous: Element?, fieldTap: String? = nil, allowsAction: @escaping () -> Bool) {
        guard allowsAction() else { return }
        let attempt = UUID()
        proposal = attempt
        settle?.cancel()
        settle = Task { @MainActor [weak self] in
            for delay in [45, 75, 110, 140] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self, self.proposal == attempt else { return }
                guard allowsAction() else { break }
                guard let focused = self.ax.focused(), focused != previous,
                      case .editor(let field) = self.editor(at: focused) else { continue }
                if let previous, case .editor(let prevField) = self.editor(at: previous), prevField == field {
                    continue
                }
                self.settle = nil
                await self.finishSelection(field, fieldTap: fieldTap, moveCaretToEnd: true, allowsAction: allowsAction)
                if self.proposal == attempt {
                    self.proposal = nil
                    self.onSelectionChange?()
                }
                return
            }
            guard !Task.isCancelled, let self, self.proposal == attempt else { return }
            self.settle = nil
            self.proposal = nil
        }
    }

    /// Called by the owned click's settle task. No other focus change can mint a token.
    private func finishSelection(_ field: Element, fieldTap: String?, moveCaretToEnd: Bool, allowsAction: @escaping () -> Bool) async {
        let epoch = ax.focusEpoch()
        guard allowsAction(), holdsFocus(field, epoch: epoch) else { return }
        ax.onBindingChange?((field, epoch))
        // AppKit NSTextField, SwiftUI TextField and browser fields either select all text or place
        // the caret at offset 0 on AXFocused=true. Move to the end of existing text so Backspace
        // can delete existing characters and typing appends naturally.
        if let prepareCaret = ax.prepareCaret {
            await prepareCaret(field, moveCaretToEnd)
        } else {
            ax.collapseSelection?(field)
        }
        guard !Task.isCancelled, allowsAction(), holdsFocus(field, epoch: epoch) else {
            ax.onBindingChange?(nil)
            return
        }
        // Inline editing verifies its own backend. The one-use token needs a separate AX insertion probe.
        let token = ax.writeMode(field).map { _ in UUID().uuidString.lowercased() }
        guard holdsFocus(field, epoch: epoch), allowsAction() else {
            ax.onBindingChange?(nil)
            return
        }
        binding = Binding(token: token, field: field, epoch: epoch, fieldTap: fieldTap)
        onBound?(field, epoch, fieldTap)
        if token != nil { onChange?() }
    }

    func refresh(allowsAction: () -> Bool) {
        guard let binding else { return }
        if !allowsAction() || binding.epoch != ax.focusEpoch() || !currentFocus(in: binding.field)
            || binding.epoch != ax.focusEpoch() {
            clear()
        }
    }

    func clear() {
        let hadSelection = hasFieldSelection
        onCleared?()
        revision &+= 1
        proposal = nil
        settle?.cancel()
        settle = nil
        let hadToken = binding?.token != nil
        binding = nil
        ax.onBindingChange?(nil)
        if hadSelection { onSelectionChange?() }
        if hadToken { onChange?() }
    }

    func receive(_ message: StreamMessage, offersContinuation: Bool = false,
                 allowsAction: () -> Bool) async -> ScopedFieldEditReply? {
        guard message.kind == .scopedFieldEdit, message.payload.count <= ScopedFieldEdit.maxPayloadBytes,
              let edit = Wire.decode(ScopedFieldEdit.self, from: message.payload),
              ScopedFieldEdit.isValidToken(edit.token) else { return nil }

        if pending == edit.token { return nil }
        guard pending == nil, let binding, edit.token == binding.token else {
            return .init(token: edit.token, outcome: .refused)
        }
        // Consume before asking AX to write. A timed-out AX request can still have reached the app.
        self.binding = nil
        pending = edit.token
        let revision = self.revision
        defer {
            pending = nil
            ax.onBindingChange?(self.binding.map { ($0.field, $0.epoch) })
            onSelectionChange?()
        }
        guard ScopedFieldEdit.isValidText(edit.text), allowsAction(),
              binding.epoch == ax.focusEpoch(), currentFocus(in: binding.field),
              let mode = ax.writeMode(binding.field),
              binding.epoch == ax.focusEpoch(), allowsAction() else {
            return .init(token: edit.token, outcome: .refused)
        }
        guard ax.write(binding.field, mode, edit.text) else {
            return .init(token: edit.token, outcome: .unknown)
        }

        // Application AX setters can return before an Electron renderer has processed the edit.
        // Only the written substring or the observed text length and caret are inspected.
        for _ in 0..<3 {
            try? await Task.sleep(for: .milliseconds(55))
            guard !Task.isCancelled, self.revision == revision,
                  binding.epoch == ax.focusEpoch(), allowsAction(), currentFocus(in: binding.field) else { break }
            guard ax.verified(binding.field, mode, edit.text) else { continue }
            if binding.epoch == ax.focusEpoch(), allowsAction(), ax.writeMode(binding.field) != nil,
               holdsFocus(binding.field, epoch: binding.epoch), allowsAction() {
                let nextToken = UUID().uuidString.lowercased()
                self.binding = Binding(token: nextToken, field: binding.field, epoch: binding.epoch, fieldTap: nil)
                ax.onBindingChange?((binding.field, binding.epoch))
                return .init(token: edit.token, outcome: .inserted, nextToken: offersContinuation ? nextToken : nil)
            }
            return .init(token: edit.token, outcome: .inserted)
        }
        return .init(token: edit.token, outcome: .unknown)
    }

    private func isEditor(_ field: Element) -> Bool {
        if case .editor(let resolved) = editor(at: field) { return resolved == field }
        return false
    }

    /// `field` still holds focus in the shared window, under the focus epoch it was bound in.
    func holdsFocus(_ field: Element, epoch: UInt64) -> Bool {
        epoch == ax.focusEpoch() && currentFocus(in: field) && epoch == ax.focusEpoch()
    }

    private func currentFocus(in field: Element) -> Bool {
        // The focus path checks every ancestor, including the resolved editor and the exact window.
        guard let focused = ax.focused(), case .editor(let resolved) = editor(at: focused) else { return false }
        return resolved == field
    }
}
