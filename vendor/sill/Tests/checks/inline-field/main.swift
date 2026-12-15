import Foundation

@main
enum InlineFieldCheck {
    /// One fake field. `kind` decides how its setters behave.
    @MainActor
    final class Field {
        enum Kind { case native, claude, textControl, rich, noOpSelection }
        var kind: Kind
        var value: [UInt16]
        var selection: (Int, Int)
        var textArea = true
        var chromeSearch = false
        /// Safari address field: AXValue is the edit, and the caret read may stay nil.
        var addressValue = false
        /// When false, AXSelectedTextRange cannot be read.
        var selectionReadable = true
        var composerKeys = false
        var composerUnicode = false
        var richBackspace = false
        var selectedTextReadable = true
        var submitCount = 0
        /// The AX proof sees only plain text in a uniform style.
        var plain = true
        var fontSize: Double = 15
        let startsWithStructuralLine: Bool
        var focused = true
        var epoch: UInt64 = 1
        var settersSucceed = true
        var writes: [String] = []
        var selections: [(Int, Int)] = []
        var caretSettleDelay: Duration?
        var onSelectionRead: (() -> Void)?
        var afterKey: (() -> Void)?
        /// Called after each successful write, to mutate the field as an app or the Mac would.
        var afterWrite: (() -> Void)?
        /// Claude's composer written empty may read back as its one structural line.
        var emptyReadsLF = false

        init(_ kind: Kind, _ value: String, caret: Int) {
            self.kind = kind
            self.value = Array(value.utf16)
            selection = (caret, 0)
            startsWithStructuralLine = value == "\n" && caret == 0
        }

        var string: String { String(decoding: value, as: UTF16.self) }

        func makeEditor(ownsFocus: ((Int, UInt64) -> Bool)? = nil) -> InlineFieldEditor<Int> {
            let keyboard: InlineFieldEditor<Int>.Keyboard? = kind == .rich || composerKeys || addressValue ? .init(
                qualifies: { _ in true },
                selectedText: { _ in
                    self.selectedTextReadable ? Array(self.value[self.selection.0..<(self.selection.0 + self.selection.1)]) : nil
                },
                prepare: { text in
                    guard text.utf8.allSatisfy({ (0x20..<0x7f).contains($0) }) else { return nil }
                    return { settle, ready in
                        let units = Array(text.utf16)
                        for index in 0..<max(1, units.count) {
                            if index > 0, !(await settle(index)) { return false }
                            guard ready(index) else { return false }
                            if index == 0 { self.writes.append("keys:" + text) }
                            let fragment: [UInt16] = units.isEmpty ? [] : [units[index]]
                            let (start, length) = self.selection
                            let pristine = self.value == [0x0a] && self.selection == (0, 0)
                            self.value.replaceSubrange(start..<(start + length), with: fragment)
                            if pristine { self.value.removeLast() }
                            if self.value.isEmpty { self.value = [0x0a] }
                            self.selection = (start + fragment.count, 0)
                            self.afterKey?()
                        }
                        return true
                    }
                },
                allowsRichText: kind == .rich,
                allowsBackspace: richBackspace,
                prepareUnicode: composerUnicode ? { payload in
                    let text = String(decoding: payload.units, as: UTF16.self)
                    return { _, ready in
                        guard ready(0) else { return false }
                        self.writes.append("unicode:" + text)
                        let (start, length) = self.selection
                        self.value.replaceSubrange(start..<(start + length), with: payload.units)
                        self.selection = (start + payload.units.count, 0)
                        self.afterKey?()
                        return true
                    }
                } : nil,
                submitReturn: { self.submitCount += 1; return true }
            ) : (kind == .textControl ? .init(
                qualifies: { _ in false },
                selectedText: { _ in nil },
                prepare: { _ in nil },
                allowsRichText: false,
                submitReturn: { self.submitCount += 1; return true }
            ) : nil)
            return InlineFieldEditor<Int>(text: .init(
                value: { _ in self.value },
                selection: { _ in
                    self.onSelectionRead?()
                    return self.selectionReadable ? self.selection : nil
                },
                setSelection: { _, location, length in
                    guard self.settersSucceed, location + length <= self.value.count else { return false }
                    self.selections.append((location, length))
                    if let delay = self.caretSettleDelay ?? (self.kind == .rich ? .milliseconds(10) : nil) {
                        Task { @MainActor in
                            try? await Task.sleep(for: delay)
                            self.selection = (location, length)
                        }
                    } else {
                        self.selection = (location, length)
                    }
                    return true
                },
                setSelectedText: { _, text in
                    guard self.settersSucceed else { return false }
                    self.writes.append("selected:" + text)
                    if self.kind == .native {
                        let (start, length) = self.selection
                        self.value.replaceSubrange(start..<(start + length), with: Array(text.utf16))
                        self.selection = (start + text.utf16.count, 0)
                    }
                    self.afterWrite?()
                    return true
                },
                setValue: { _, text in
                    guard self.settersSucceed else { return false }
                    self.writes.append("value:" + text)
                    var units = Array(text.utf16)
                    // Measured: the composer drops its empty structural line after real text.
                    if self.kind == .claude, self.startsWithStructuralLine,
                       units.count > 1, units.last == 0x0a { units.removeLast() }
                    if self.kind == .claude, self.emptyReadsLF, units.isEmpty { units = [0x0a] }
                    self.value = units
                    self.selection = (self.kind == .textControl ? units.count : 0, 0)
                    self.afterWrite?()
                    return true
                },
                selectionSettable: { _ in true },
                valueSettable: { _ in true },
                multiline: { _ in self.textArea },
                qualifiesWholeValue: { _ in self.kind == .claude || self.kind == .textControl },
                plainTextStyle: { _, expected, previous in
                    guard self.plain, self.value == expected else { return nil }
                    if self.chromeSearch { return .chromeSearch }
                    if self.kind == .textControl {
                        return expected.isEmpty ? previous : .textControl
                    }
                    if expected.isEmpty || expected == [0x0a] { return .empty }
                    return .uniform(fontSize: self.fontSize, foreground: [1, 1, 1, 1])
                },
                confirmsAddressValue: { _ in self.addressValue }
            ), keyboard: keyboard, ownsFocus: ownsFocus ?? { field, epoch in field == 7 && self.focused && epoch == self.epoch })
        }
    }

    static func message(_ token: String, _ revision: UInt64, _ text: String, backspace: Int? = nil) -> StreamMessage {
        StreamMessage(kind: .inlineFieldEdit, timestamp: 0, isKeyframe: false,
                      payload: Wire.encode(InlineFieldEdit(token: token, revision: revision, text: text, backspace: backspace)))
    }

    @MainActor
    static func send(_ editor: InlineFieldEditor<Int>, _ revision: UInt64, _ text: String,
                     token: String? = nil, allows: Bool = true, backspace: Int? = nil,
                     negotiated: Bool = false) async -> InlineFieldEditReply? {
        await editor.receive(message(token ?? editor.grant!.token, revision, text, backspace: backspace),
                             allowsBackspace: negotiated, allowsAction: { allows })
    }

    /// A Backspace request on the negotiated grant.
    @MainActor
    static func erase(_ editor: InlineFieldEditor<Int>, _ revision: UInt64, _ count: Int, _ text: String = "",
                      token: String? = nil) async -> InlineFieldEditReply? {
        await send(editor, revision, text, token: token, backspace: count, negotiated: true)
    }

    static func check(_ ok: Bool, _ what: String) {
        if !ok { fatalError(what) }
    }

    @MainActor
    static func main() async {
        // Wire: optional grant, reply revisions, legacy list without the key.
        let grant = InlineFieldGrant(token: UUID().uuidString.lowercased(), revision: 4)
        check(Wire.decode(InlineFieldGrant.self, from: Wire.encode(grant)) == grant, "grant round trip")
        let replyJSON = String(decoding: Wire.encode(InlineFieldEditReply(token: grant.token, revision: 5, outcome: .applied)), as: UTF8.self)
        check(replyJSON.contains("\"outcome\":\"applied\"") && replyJSON.contains("\"revision\":5"), "reply JSON keys")
        check(StreamMessageKind(rawValue: 203) == .inlineFieldEdit, "kind 203")
        var list = WindowList(macName: "Mac", windows: [], active: .none)
        check(!String(decoding: Wire.encode(list), as: UTF8.self).contains("inlineField"), "omitted grant must not be sent")
        list.inlineField = grant
        check(Wire.decode(WindowList.self, from: Wire.encode(list))?.inlineField == grant, "list carries the grant")
        check(InlineFieldEdit.isValidText("", multiline: false), "empty deletes the segment")
        check(!InlineFieldEdit.isValidText("a\nb", multiline: false) && InlineFieldEdit.isValidText("a\nb", multiline: true), "LF only multiline")
        check(!InlineFieldEdit.isValidText("a\u{1b}", multiline: true), "escape refused")
        check(!InlineFieldEdit.isValidText(String(repeating: "é", count: 4097), multiline: true), "8 KiB limit")
        check(InlineFieldEdit.normalized("a\r\nb\rc") == "a\nb\nc", "CR normalized")

        await native()
        await claude()
        await claudeCaret()
        await textControl()
        await literalInput()
        await inlineAutocomplete()
        await rich()
        await searchFocusNotifications()
        await richUnicodeAndStructuralLine()
        await negatives()
        await backspace()
        await backspaceFailures()
        await rotation()
        await safariAddress()
        print("Inline field segment, Claude whole-value and plain drafts, revisions, duplicates, stale, rotation, negotiated Backspace and fail-closed verification passed.")
    }

    /// Safari's address field confirms by AXValue. A missing caret must not become `.unknown`, a
    /// readable range after the write must not rotate or refuse the next edit, and a field without
    /// that proof must not be written. A value that changes at the Mac still rotates.
    @MainActor
    static func safariAddress() async {
        let hidden = Field(.native, "Hello world", caret: 11)
        hidden.addressValue = true
        hidden.selectionReadable = false
        hidden.textArea = false
        let hiddenEditor = hidden.makeEditor()
        hiddenEditor.bind(7, epoch: 1)
        guard let hiddenGrant = hiddenEditor.grant else {
            fatalError("Safari address with an unreadable range was not granted")
        }
        let appended = await send(hiddenEditor, 0, "!")
        check(appended?.outcome == .applied && hidden.string == "Hello world!" &&
              hidden.writes == ["value:Hello world!"] && hidden.selections.isEmpty &&
              hiddenEditor.grant?.token == hiddenGrant.token,
              "unreadable Safari address range confirms by AXValue")

        let field = Field(.native, "Hello world", caret: 5)
        field.addressValue = true
        field.textArea = false
        field.afterWrite = { field.selectionReadable = false }
        field.afterKey = { field.selectionReadable = false }
        let editor = field.makeEditor()
        editor.bind(7, epoch: 1)
        guard let grant = editor.grant else { fatalError("Safari address field was not granted") }
        let edit = await send(editor, 0, " big")
        check(edit?.outcome == .applied && field.string == "Hello big world" &&
              field.writes == ["value:Hello big world"] && field.selections.isEmpty &&
              editor.grant?.token == grant.token,
              "matching Safari address value is applied when the caret cannot be read")

        let page = Field(.native, "page", caret: 4)
        page.selectionReadable = false
        page.textArea = false
        let pageEditor = page.makeEditor()
        pageEditor.bind(7, epoch: 1)
        check(pageEditor.grant == nil && page.writes.isEmpty,
              "a value without the Safari address proof is not written")

        // Mid-string edit. selectionReadable stays true. The range after AXValue is not the caret
        // the binding owns: (0, 0), the whole value, or the end. Refresh sits between the two edits.
        func readableRange(_ label: String, _ range: @escaping (Int) -> (Int, Int)) async {
            let field = Field(.native, "Hello world", caret: 5)
            field.addressValue = true
            field.textArea = false
            field.selectionReadable = true
            field.afterWrite = {
                field.selection = range(field.value.count)
                field.selectionReadable = true
            }
            let editor = field.makeEditor()
            editor.bind(7, epoch: 1)
            guard let grant = editor.grant else { fatalError("Safari address \(label) was not granted") }
            let first = await send(editor, 0, " big")
            let written = range(field.value.count)
            check(first?.outcome == .applied && first?.revision == 1 &&
                  field.string == "Hello big world" && field.selectionReadable && field.selection == written &&
                  field.writes == ["value:Hello big world"] && field.selections.isEmpty &&
                  editor.grant?.token == grant.token && editor.grant?.revision == 1,
                  "Safari address \(label) confirms the first AXValue write")
            editor.refresh(allowsAction: { true })
            check(editor.grant?.token == grant.token && editor.grant?.revision == 1 &&
                  field.string == "Hello big world" && field.selection == written && field.writes.count == 1,
                  "Safari address \(label) keeps the binding when refresh sees the range")
            let second = await send(editor, 1, " bigger")
            check(second?.outcome == .applied && second?.revision == 2 &&
                  field.string == "Hello bigger world" &&
                  field.writes == ["value:Hello big world", "value:Hello bigger world"] &&
                  field.selections.isEmpty && editor.grant?.token == grant.token &&
                  editor.grant?.revision == 2,
                  "Safari address \(label) applies the next edit")
        }
        await readableRange("(0, 0)") { _ in (0, 0) }
        await readableRange("(0, length)") { count in (0, count) }
        await readableRange("(length, 0)") { count in (count, 0) }

        let changed = Field(.native, "Hello world", caret: 5)
        changed.addressValue = true
        changed.textArea = false
        changed.selectionReadable = true
        changed.afterWrite = {
            changed.selection = (0, 0)
            changed.selectionReadable = true
        }
        let changedEditor = changed.makeEditor()
        changedEditor.bind(7, epoch: 1)
        guard let changedGrant = changedEditor.grant else { fatalError("Safari address value change was not granted") }
        let kept = await send(changedEditor, 0, " big")
        check(kept?.outcome == .applied && changedEditor.grant?.token == changedGrant.token,
              "Safari address value change starts from an applied edit")
        changed.value = Array("Hello big world!".utf16)
        changedEditor.refresh(allowsAction: { true })
        check(changedEditor.grant?.token != changedGrant.token && changed.string == "Hello big world!",
              "a changed Safari address value still rotates on refresh")
    }

    @MainActor
    static func literalInput() async {
        let search = Field(.textControl, "", caret: 0)
        search.chromeSearch = true
        search.textArea = false
        let editor = search.makeEditor()
        let fieldTap = UUID().uuidString.lowercased()
        editor.bind(7, epoch: 1, fieldTap: fieldTap)
        guard let offered = editor.grant(backspace: true, literalInput: true) else { fatalError("missing Chrome search grant") }
        check(offered.literalInput == 1 && offered.multiline == false && editor.fieldTap == fieldTap &&
              Wire.decode(InlineFieldGrant.self, from: Wire.encode(offered)) == offered,
              "negotiated exact search includes literal input traits")
        let edit = await send(editor, 0, "map")
        check(edit?.outcome == .applied && search.string == "map", "literal traits preserve exact Chrome editing")

        search.value = Array("maps".utf16)
        search.selection = (4, 0)
        editor.refresh(allowsAction: { true })
        check(editor.grant?.token != offered.token && editor.fieldTap == nil, "local baseline changes drop tap provenance")

        let ordinary = Field(.textControl, "ordinary", caret: 8).makeEditor()
        ordinary.bind(7, epoch: 1)
        check(editor.grant(backspace: true)?.literalInput == nil &&
              ordinary.grant(backspace: true, literalInput: true)?.literalInput == nil,
              "legacy recipient and ordinary field omit literal input")
        search.epoch += 1
        check(editor.grant(backspace: true, literalInput: true)?.literalInput == nil,
              "stale search focus omits literal input")
    }

    @MainActor
    static func rich() async {
        let field = Field(.rich, "preCHIPpost", caret: 7)
        let editor = field.makeEditor()
        editor.bind(7, epoch: 1)
        check(editor.grant(backspace: true)?.backspace == nil && editor.grant?.multiline == false,
              "rich foreground grant limits newline and Backspace")
        let first = await send(editor, 0, "about")
        check(first?.outcome == .applied && field.string == "preCHIPaboutpost", "rich insertion beside an atom")
        let correction = await send(editor, 1, "afout")
        check(correction?.outcome == .applied && field.string == "preCHIPafoutpost" &&
              field.writes == ["keys:about", "keys:f"] && field.selections.count == 2 &&
              field.selections[0] == (8, 1) && field.selections[1] == (12, 0) && field.selection == (12, 0),
              "rich correction rewrites only the changed middle and restores its final caret")

        let unsupported = await send(editor, 2, "aλout")
        let newline = await send(editor, 2, "a\nout")
        let acrossAtom = await erase(editor, 2, 1)
        check([unsupported, newline, acrossAtom].allSatisfy { $0?.outcome == .refused } &&
              field.selections.count == 2 && field.writes.count == 2 && field.selection == (12, 0),
              "unsupported requests leave the rich field and selection alone")
        let removed = await send(editor, 2, "")
        check(removed?.outcome == .applied && field.string == "preCHIPpost" && field.writes.last == "keys:",
              "rich deletion erases only owned text")

        let empty = Field(.rich, "\n", caret: 0)
        let emptyEditor = empty.makeEditor()
        emptyEditor.bind(7, epoch: 1)
        let insert = await send(emptyEditor, 0, "x")
        check(insert?.outcome == .applied && empty.string == "x", "rich pristine structural line disappears on typing")
        let clear = await send(emptyEditor, 1, "")
        check(clear?.outcome == .applied && empty.string == "\n", "rich structural line returns when cleared")
        let retype = await send(emptyEditor, 2, "Y")
        check(retype?.outcome == .applied && empty.string == "Y", "rich structural line rebinds for repeated typing")

        field.afterKey = { field.selection = (0, 0) }
        let movedCaret = await send(editor, 3, "two")
        check(movedCaret?.outcome == .unknown && editor.grant == nil && field.string == "preCHIPtpost" &&
              field.selection == (0, 0), "rich burst stops after the same-field caret moves")
    }

    @MainActor
    static func searchFocusNotifications() async {
        typealias Event = ScopedFieldFocusNotification<Int>
        let app = 1, sharedWindow = 2, otherWindow = 3
        let search = 7, otherEditor = 8, searchChild = 9, unknown = 10
        struct Scenario {
            let name: String
            let event: Event
            let reason: Event.Reason
            let callback: Event.CallbackRelation
            var windows: [Event.Sample]? = nil
            var editorSample: Event.Sample = .cannotComplete
            var samePID = true
            var before: Event.AppFocus = .frontmost
            var after: Event.AppFocus = .frontmost
            var deactivates = false
            var restoresLiveFocus = false
            var revokesControl = false
        }
        let scenarios = [
            Scenario(name: "same editor timeout recovers", event: .editor(search),
                     reason: .matchingEditorCannotComplete, callback: .exactEditor,
                     windows: [.cannotComplete, .element(sharedWindow)], restoresLiveFocus: true),
            Scenario(name: "live focus stays unavailable", event: .editor(search),
                     reason: .matchingEditorCannotComplete, callback: .exactEditor),
            Scenario(name: "control revoked during live proof", event: .editor(search),
                     reason: .matchingEditorCannotComplete, callback: .exactEditor, restoresLiveFocus: true,
                     revokesControl: true),
            Scenario(name: "workspace deactivation advances epoch during reads", event: .editor(search),
                     reason: .matchingEditorCannotComplete, callback: .exactEditor, deactivates: true),
            Scenario(name: "different editor before focus returned", event: .editor(otherEditor),
                     reason: .callbackMismatch, callback: .differentEditor, editorSample: .element(search)),
            Scenario(name: "different window before focus returned", event: .window(otherWindow),
                     reason: .callbackMismatch, callback: .otherWindow, editorSample: .element(search)),
            Scenario(name: "app-element callback", event: .editor(app),
                     reason: .callbackMismatch, callback: .appElement),
            Scenario(name: "unknown element callback", event: .editor(unknown),
                     reason: .callbackMismatch, callback: .editorUnproved),
            Scenario(name: "exact window callback with editor timeout", event: .window(sharedWindow),
                     reason: .editorSampleRejected, callback: .exactWindow),
            Scenario(name: "descendant callback with editor timeout", event: .editor(searchChild),
                     reason: .editorSampleRejected, callback: .descendant),
            Scenario(name: "callback PID unavailable or wrong", event: .editor(search),
                     reason: .callbackPIDUnproved, callback: .pidUnproved, samePID: false),
            Scenario(name: "live focused window differs", event: .editor(search),
                     reason: .windowSampleRejected, callback: .exactEditor, windows: [.element(otherWindow)]),
            Scenario(name: "focused window never answers", event: .editor(search),
                     reason: .windowSampleRejected, callback: .exactEditor, windows: [.cannotComplete, .cannotComplete]),
            Scenario(name: "focused window unavailable", event: .editor(search),
                     reason: .windowSampleRejected, callback: .exactEditor, windows: [.unavailable]),
            Scenario(name: "focused editor unavailable", event: .editor(search),
                     reason: .editorSampleRejected, callback: .exactEditor, editorSample: .unavailable),
            Scenario(name: "live editor instead differs", event: .editor(search),
                     reason: .editorSampleRejected, callback: .exactEditor, editorSample: .element(otherEditor)),
            Scenario(name: "secure input already active", event: .editor(search),
                     reason: .appFocusBefore, callback: .unchecked, before: .secureInput),
            Scenario(name: "secure input starts during reads", event: .editor(search),
                     reason: .appFocusAfter, callback: .exactEditor, after: .secureInput),
            Scenario(name: "shared app leaves foreground during reads", event: .editor(search),
                     reason: .appFocusAfter, callback: .exactEditor, after: .notFrontmost)
        ]

        for scenario in scenarios {
            let field = Field(.rich, "", caret: 0)
            let epoch = ScopedFieldFocusEpoch()
            var focusedElement: Int? = search
            var observedBinding: (field: Int, epoch: UInt64)?
            var revokeOnFocusRead = false
            var allowsControl = true
            let scoped = ScopedFieldEditor(window: sharedWindow, pid: 9, accessibility: .init(
                owner: { _ in 9 },
                parent: { element in
                    switch element {
                    case search, otherEditor: return sharedWindow
                    case searchChild: return search
                    default: return nil
                    }
                },
                isUnprotected: { _ in true },
                isEditor: { $0 == search || $0 == otherEditor },
                focused: {
                    if revokeOnFocusRead { allowsControl = false }
                    return focusedElement
                },
                focus: { _ in false },
                focusEpoch: { epoch.current },
                writeMode: { _ in nil },
                write: { _, _, _ in false },
                verified: { _, _, _ in false },
                onBindingChange: { observedBinding = $0 }
            ))
            let editor = field.makeEditor(ownsFocus: scoped.holdsFocus)
            scoped.onBound = { editor.bind($0, epoch: $1, fieldTap: $2) }
            scoped.select(search, allowsAction: { allowsControl })
            for _ in 0..<30 where editor.grant == nil {
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard let token = editor.grant?.token, let binding = observedBinding else {
                check(false, "\(scenario.name): missing click-bound editor")
                continue
            }

            field.afterKey = {
                field.afterKey = nil
                var calls: [String] = []
                let windowSamples = scenario.windows ?? [.element(sharedWindow)]
                var samples = windowSamples
                let decision = scenario.event.evaluate(
                    boundEditor: binding.field, app: app, window: sharedWindow,
                    appFocus: {
                        calls.append("appFocus")
                        if calls.count == 1 { return scenario.before }
                        if scenario.deactivates { epoch.advance() }
                        return scenario.after
                    },
                    hasExpectedPID: { element in
                        calls.append("pid")
                        return element == search && scenario.samePID
                    },
                    focusedWindow: {
                        calls.append("window")
                        return samples.isEmpty ? .unavailable : samples.removeFirst()
                    },
                    focusedElement: {
                        calls.append("editor")
                        return scenario.editorSample
                    },
                    editorRelation: { element in
                        calls.append("relation")
                        if case .editor(let resolved) = scoped.editor(at: element) {
                            return resolved == binding.field ? .sameEditor : .differentEditor
                        }
                        return .unproved
                    }
                )
                check(decision.reason == scenario.reason && decision.callback == scenario.callback,
                      "\(scenario.name): decision identifies the callback relation and fence")
                if scenario.reason == .matchingEditorCannotComplete {
                    let windows = Array(repeating: "window", count: windowSamples.count)
                    check(calls == ["appFocus", "pid"] + windows + ["editor", "appFocus"],
                          "\(scenario.name): timeout never reads editor protections or retries editor focus")
                    check(decision.window == .matched && decision.editor == .cannotComplete &&
                          decision.retriedWindow == (windows.count == 2),
                          "\(scenario.name): timeout diagnostics identify the verified window sample")
                    focusedElement = nil
                }
                let outcome = epoch.record(preserving: decision.preservesEpoch, ifCurrent: binding.epoch)
                if scenario.deactivates {
                    check(outcome == .alreadyAdvanced && epoch.current == binding.epoch + 1,
                          "\(scenario.name): callback cannot undo deactivation or advance it again")
                } else {
                    check(outcome == (decision.preservesEpoch ? .retained : .advanced),
                          "\(scenario.name): applies the production epoch decision")
                }
                if outcome == .retained {
                    check(epoch.current == binding.epoch && !scoped.holdsFocus(search, epoch: binding.epoch),
                          "\(scenario.name): retained epoch alone does not prove live focus")
                } else {
                    focusedElement = search
                    check(!scoped.holdsFocus(search, epoch: binding.epoch),
                          "\(scenario.name): restored focus cannot revive the old binding")
                }
                if scenario.restoresLiveFocus { focusedElement = search }
                revokeOnFocusRead = scenario.revokesControl
            }

            let completes = scenario.restoresLiveFocus && !scenario.revokesControl
            let singleKey = scenario.restoresLiveFocus || (scenario.reason == .matchingEditorCannotComplete && !scenario.deactivates)
            let edit = await editor.receive(message(token, 0, singleKey ? "a" : "ab"), allowsAction: { allowsControl })
            if completes {
                check(edit?.outcome == .applied && field.string == "a" && editor.grant?.token == token,
                      "first character verifies after fresh focus, value and caret proof")
                let next = await send(editor, 1, "ab", token: token)
                check(next?.outcome == .applied && field.string == "ab" && field.writes == ["keys:a", "keys:b"],
                      "the next edit posts only its delta")
            } else {
                check(edit?.outcome == .unknown && editor.grant == nil && field.string == "a",
                      "\(scenario.name): no applied receipt or second key")
                let replay = await send(editor, 0, "ab", token: token)
                check(replay?.outcome == .refused && field.string == "a" && field.writes.count == 1,
                      "\(scenario.name): no replay of the posted key")
            }
        }
        print("Scoped focus notifications: \(scenarios.count) click-to-edit scenarios checked.")
    }

    @MainActor
    static func richUnicodeAndStructuralLine() async {
        // Rich / Electron / Chrome foregroundKeys supports Unicode fallback and missing AXSelectedText readback.
        let field = Field(.rich, "", caret: 0)
        field.composerUnicode = true
        field.selectedTextReadable = false
        let editor = field.makeEditor()
        editor.bind(7, epoch: 1)
        let cyrillic = await send(editor, 0, "Привет")
        check(cyrillic?.outcome == .applied && field.string == "Привет" && field.writes.last == "unicode:Привет",
              "rich foregroundKeys falls back to Unicode payload for Cyrillic")
        let corrected = await send(editor, 1, "Приве!")
        check(corrected?.outcome == .applied && field.string == "Приве!" && field.selection == (6, 0),
              "rich replacement succeeds even when AXSelectedText readback is unavailable")
        let emoji = await send(editor, 2, "Приве!🔥")
        check(emoji?.outcome == .applied && field.string == "Приве!🔥" && field.selection == (8, 0),
              "rich foregroundKeys appends emoji without losing focus")

        // Contenteditable adding a trailing structural LF on first text stays bound.
        let ce = Field(.rich, "", caret: 0)
        ce.composerUnicode = true
        ce.afterKey = {
            if !ce.value.isEmpty && ce.value.last != 0x0a { ce.value.append(0x0a) }
        }
        let ceEditor = ce.makeEditor()
        ceEditor.bind(7, epoch: 1)
        let first = await send(ceEditor, 0, "a")
        check(first?.outcome == .applied && ce.string == "a\n" && ce.selection == (1, 0),
              "contenteditable structural trailing LF accepted on first character")
        let second = await send(ceEditor, 1, "ab")
        check(second?.outcome == .applied && ce.string == "ab\n" && ce.selection == (2, 0),
              "typing continues with structural trailing LF")

        // Foreground editor with allowsBackspace erases pre-existing Mac text cleanly, refusing objects.
        let preexisting = Field(.rich, "hello", caret: 5)
        preexisting.richBackspace = true
        let preEditor = preexisting.makeEditor()
        preEditor.bind(7, epoch: 1)
        check(preEditor.grant(backspace: true)?.backspace == 1, "foreground editor advertises backspace when enabled")
        let b1 = await erase(preEditor, 0, 1)
        check(b1?.outcome == .applied && preexisting.string == "hell" && preexisting.selection == (4, 0),
              "foreground backspace erases pre-existing Mac character")
        let b2 = await erase(preEditor, 1, 2)
        check(b2?.outcome == .applied && preexisting.string == "he" && preexisting.selection == (2, 0),
              "foreground backspace erases multiple pre-existing characters")
    }

    @MainActor
    static func inlineAutocomplete() async {
        // Chrome address bar with history appends a selected inline completion after the typed prefix.
        let omnibox = Field(.textControl, "", caret: 0)
        omnibox.chromeSearch = true
        omnibox.textArea = false
        let editor = omnibox.makeEditor()
        editor.bind(7, epoch: 1)
        omnibox.afterWrite = {
            if omnibox.string == "g" {
                omnibox.value = Array("google.com".utf16)
                omnibox.selection = (1, 9)
            } else if omnibox.string == "go" {
                omnibox.value = Array("google.com".utf16)
                omnibox.selection = (2, 8)
            }
        }
        let r1 = await send(editor, 0, "g")
        check(r1?.outcome == .applied && omnibox.string == "google.com" && omnibox.selection == (1, 9),
              "first char with inline autocomplete accepted")
        let r2 = await send(editor, 1, "go")
        check(r2?.outcome == .applied && omnibox.string == "google.com" && omnibox.selection == (2, 8),
              "second char continues through inline autocomplete")
        let r3 = await send(editor, 2, "goz")
        check(r3?.outcome == .applied && omnibox.string == "goz" && omnibox.selection == (3, 0),
              "diverging text clears inline autocomplete cleanly")

        // Case-insensitive and https://-prepended omnibox autocomplete with delayed selection settle.
        let upper = Field(.textControl, "", caret: 0)
        upper.chromeSearch = true
        upper.textArea = false
        let upperEditor = upper.makeEditor()
        upperEditor.bind(7, epoch: 1)
        var upperPolls = 0
        upper.afterWrite = {
            if upper.string == "G" {
                upper.value = Array("google.com".utf16)
                upper.selection = (10, 0) // stale selection on first poll
                upper.onSelectionRead = {
                    upperPolls += 1
                    if upperPolls >= 2 { upper.selection = (1, 9); upper.onSelectionRead = nil }
                }
            } else if upper.string == "Go" {
                upper.value = Array("https://google.com".utf16)
                upper.selection = (10, 8)
            }
        }
        let u1 = await send(upperEditor, 0, "G")
        check(u1?.outcome == .applied && upper.string == "google.com" && upper.selection == (1, 9),
              "case-insensitive autocomplete with delayed selection settle accepted")
        let u2 = await send(upperEditor, 1, "Go")
        check(u2?.outcome == .applied && upper.string == "https://google.com" && upper.selection == (10, 8),
              "https://-prepended autocomplete accepted")

        // Chrome omnibox bound with full-URL select-all replaces the URL on first key or clears on Backspace.
        let selected = Field(.textControl, "https://github.com/foo", caret: 0)
        selected.chromeSearch = true
        selected.textArea = false
        selected.selection = (0, selected.value.count)
        let selectedEditor = selected.makeEditor()
        selectedEditor.bind(7, epoch: 1)
        check(selectedEditor.grant != nil, "omnibox with full-URL select-all is granted")
        let cleared = await erase(selectedEditor, 0, 1)
        check(cleared?.outcome == .applied && selected.string == "", "Backspace clears selected omnibox URL")

        // Delayed select-all arriving between bind and first keystroke still replaces cleanly.
        let delayedSelect = Field(.textControl, "https://github.com/foo", caret: 0)
        delayedSelect.chromeSearch = true
        delayedSelect.textArea = false
        let delayedEditor = delayedSelect.makeEditor()
        delayedEditor.bind(7, epoch: 1)
        delayedSelect.selection = (0, delayedSelect.value.count)
        let replaced = await send(delayedEditor, 0, "g")
        check(replaced?.outcome == .applied && delayedSelect.string == "g" && delayedSelect.selection == (1, 0),
              "delayed omnibox select-all replaces URL instead of refusing key #1")

        // Negotiated submit on single-line omnibox (including with live inline autocomplete!) fires Return.
        let sub = Field(.textControl, "", caret: 0)
        sub.chromeSearch = true
        sub.textArea = false
        let subEditor = sub.makeEditor()
        subEditor.bind(7, epoch: 1)
        check(subEditor.grant(backspace: true, literalInput: true, submit: true)?.submit == 1 &&
              subEditor.grant(backspace: true, literalInput: true, submit: false)?.submit == nil,
              "submit advertised only when negotiated on single-line field")
        sub.afterWrite = {
            if sub.string == "iph" {
                sub.value = Array("iphones.ru".utf16)
                sub.selection = (3, 7)
            }
        }
        let typedAuto = await send(subEditor, 0, "iph")
        check(typedAuto?.outcome == .applied && sub.string == "iphones.ru" && sub.selection == (3, 7),
              "typed prefix with inline autocomplete")
        let submitMsg = StreamMessage(kind: .inlineFieldEdit, timestamp: 0, isKeyframe: false,
                                      payload: Wire.encode(InlineFieldEdit(token: subEditor.grant!.token, revision: 1, text: "iph", submit: true)))
        let refusedNoOptIn = await subEditor.receive(submitMsg, allowsBackspace: true, allowsSubmit: false, allowsAction: { true })
        check(refusedNoOptIn?.outcome == .refused && sub.submitCount == 0, "unnegotiated submit refused")
        let submitted = await subEditor.receive(submitMsg, allowsBackspace: true, allowsSubmit: true, allowsAction: { true })
        check(submitted?.outcome == .applied && sub.submitCount == 1 && sub.string == "iphones.ru",
              "submit fires Return while preserving omnibox autocomplete")
    }

    @MainActor
    static func textControl() async {
        for multiline in [true, false] {
            let suffix = multiline ? "tail\n" : "tail"
            let field = Field(.textControl, "🤝" + suffix, caret: 2)
            field.textArea = multiline
            let editor = field.makeEditor()
            editor.bind(7, epoch: 1)
            check(editor.grant?.multiline == multiline, "verified Chromium text control grant")
            let segment = multiline ? "draft\n" : "draft"
            let edit = await send(editor, 0, segment)
            check(edit?.outcome == .applied && field.string == "🤝" + segment + suffix &&
                  field.selection == (2 + segment.utf16.count, 0), "Chromium segment and restored caret before suffix")
            let erase = await send(editor, 1, "")
            check(erase?.outcome == .applied && field.string == "🤝" + suffix && field.selection == (2, 0) &&
                  field.writes == ["value:🤝" + segment + suffix, "value:🤝" + suffix], "Chromium deletion preserves baseline")
        }

        let field = Field(.textControl, "🙂", caret: 2)
        let editor = field.makeEditor()
        editor.bind(7, epoch: 1)
        let cleared = await erase(editor, 0, 1)
        check(cleared?.outcome == .applied && field.string.isEmpty, "confirmed deletion to an empty Chrome control")
        let retyped = await send(editor, 1, "new")
        check(retyped?.outcome == .applied && field.string == "new", "same Chrome control still writable after clearing")

        field.plain = false
        let edit = await send(editor, 2, "draft")
        check(edit?.outcome == .refused && field.string == "new" && field.writes == ["value:", "value:new"],
              "Chromium refuses if the field can no longer be proved safe to rewrite")
    }

    @MainActor
    static func native() async {
        let field = Field(.native, "Hello world", caret: 5)
        let editor = field.makeEditor()
        var published = 0
        editor.onChange = { published += 1 }
        editor.bind(7, epoch: 1)
        guard let first = editor.grant else { fatalError("native field not granted") }
        check(first.revision == 0 && InlineFieldEdit.isValidToken(first.token) && published == 1, "fresh grant")

        var r = await send(editor, 0, " big")
        check(r == .init(token: first.token, revision: 1, outcome: .applied) && field.string == "Hello big world", "first segment")
        r = await send(editor, 1, " bigger")
        check(r?.revision == 2 && r?.outcome == .applied && field.string == "Hello bigger world", "growing segment")
        r = await send(editor, 2, " Big")  // IME correction
        check(r?.outcome == .applied && field.string == "Hello Big world" && field.selection == (9, 0), "correction keeps caret at segment end")
        let writes = field.writes.count
        r = await send(editor, 3, " Big")  // unchanged: applied without writing
        check(r?.outcome == .applied && r?.revision == 4 && field.writes.count == writes, "no-op applied without a write")
        r = await send(editor, 4, " two\nlines")
        check(r?.outcome == .applied && field.string == "Hello two\nlines world", "multiline in a text area")
        r = await send(editor, 5, "")
        check(r?.revision == 6 && field.string == "Hello world" && editor.grant?.token == first.token, "delete to empty, same token")
        check(field.writes.allSatisfy { $0.hasPrefix("selected:") }, "native uses only the selection")

        // Stale and duplicate.
        let stale = await send(editor, 2, "late")
        check(stale == .init(token: first.token, revision: 2, outcome: .refused) && editor.grant?.revision == 6, "stale refused, grant kept")
        let foreign = await send(editor, 6, "x", token: UUID().uuidString.lowercased())
        check(foreign?.outcome == .refused && editor.grant?.token == first.token, "foreign token refused")
        check(await editor.receive(message("NOT-A-UUID", 6, "x"), allowsAction: { true }) == nil, "malformed token ignored")

        field.afterWrite = { field.afterWrite = nil }
        async let a = send(editor, 6, "dup")
        async let b = send(editor, 6, "dup")
        let (ra, rb) = await (a, b)
        check([ra, rb].compactMap { $0 }.count == 1 && [ra, rb].contains { $0?.outcome == .applied }, "duplicate in flight ignored")
        check(field.string == "Hellodup world", "duplicate wrote once")

        // A change typed at the Mac rotates the token on a fresh baseline and is never overwritten.
        field.value = Array("Hellodup world!".utf16)
        let changed = await send(editor, 7, "x")
        check(changed?.outcome == .refused && field.string == "Hellodup world!", "Mac change refused, untouched")
        check(editor.grant != nil && editor.grant?.token != first.token && editor.grant?.revision == 0, "token rotated")
        field.selection = (2, 3)
        editor.refresh(allowsAction: { true })
        check(editor.grant == nil, "selected text: no grant (not collapsed)")

        // Text field: LF refused, grant kept.
        let single = Field(.native, "", caret: 0)
        single.textArea = false
        let line = single.makeEditor()
        line.bind(7, epoch: 1)
        let lf = await send(line, 0, "a\nb")
        check(lf?.outcome == .refused && line.grant?.revision == 0 && single.writes.isEmpty, "LF refused in a text field")
    }

    @MainActor
    static func claude() async {
        let field = Field(.claude, "\n", caret: 0)
        let editor = field.makeEditor()
        editor.bind(7, epoch: 1)
        guard editor.grant != nil else { fatalError("pristine Claude composer not granted") }
        var r = await send(editor, 0, "marker")
        check(r?.outcome == .applied && r?.revision == 1 && field.string == "marker", "marker applied")
        check(field.writes.last == "value:marker\n", "the baseline LF is written back, never discarded")
        check(field.selection == (6, 0), "caret put after the segment")
        r = await send(editor, 1, "marker2")
        check(r?.outcome == .applied && field.string == "marker2", "changed segment")
        r = await send(editor, 2, "")
        check(r?.outcome == .applied && r?.revision == 3 && field.string == "\n" && field.writes.last == "value:\n", "back to the LF")
        r = await send(editor, 3, "two\nlines")
        check(r?.outcome == .applied && field.string == "two\nlines", "multiline")
        check(!field.writes.contains { $0.hasPrefix("selected:") }, "Claude never uses the no-op AXSelectedText")

        // Local text typed into the composer: rotation grants the plain draft on a fresh baseline.
        let before = editor.grant!.token
        field.value = Array("two\nlines typed".utf16)
        field.selection = (15, 0)
        editor.refresh(allowsAction: { true })
        check(editor.grant != nil && editor.grant?.token != before && editor.grant?.revision == 0, "plain draft rotated")

        // An existing plain draft keeps the exact prefix and the exact segment sent by the device.
        let existing = Field(.claude, "x", caret: 1)
        let draft = existing.makeEditor()
        draft.bind(7, epoch: 1)
        guard let first = draft.grant else { fatalError("plain Claude draft not granted") }
        r = await send(draft, 0, "yz")
        check(r?.outcome == .applied && existing.string == "xyz" && existing.selection == (3, 0), "draft segment after the caret")
        r = await send(draft, 1, "yz\n")
        check(r?.outcome == .applied && existing.string == "xyz\n" && existing.writes.last == "value:xyz\n", "trailing LF sent exactly once")
        r = await send(draft, 2, "")
        check(r?.outcome == .applied && existing.string == "x" && existing.selection == (1, 0), "back to the draft")
        check(!existing.writes.contains { $0.hasPrefix("selected:") }, "draft never uses AXSelectedText")
        // Retap after dismiss: the edited draft is granted again, the caret inside it.
        draft.revoke()
        existing.value = Array("ab\ncd".utf16)
        existing.selection = (1, 0)
        draft.bind(7, epoch: 1)
        check(draft.grant != nil && draft.grant?.token != first.token, "retap grants the draft again")
        r = await send(draft, 0, "Q")
        check(r?.outcome == .applied && existing.string == "aQb\ncd" && existing.selection == (2, 0), "prefix, suffix and caret kept")
        let oldDraft = draft.grant!.token
        let writes = existing.writes
        existing.selection = (0, 0)
        r = await send(draft, 1, "stale", token: oldDraft)
        check(r?.outcome == .refused && existing.writes == writes && draft.grant?.token != oldDraft,
              "local caret move rotates the draft before a stale rewrite")

        // Not reproducible by a whole-value write: rich content, a trailing LF, an embedded object.
        for (value, plain) in [("x", false), ("x\n", true), ("a\u{fffc}", true)] {
            let rich = Field(.claude, value, caret: 1)
            rich.plain = plain
            let richEditor = rich.makeEditor()
            richEditor.bind(7, epoch: 1)
            check(richEditor.grant == nil && rich.writes.isEmpty, "unsupported Claude draft never granted: \(value.debugDescription)")
        }
        for stillPlain in [true, false] {
            let restyled = Field(.claude, "draft", caret: 5)
            let restyledEditor = restyled.makeEditor()
            restyledEditor.bind(7, epoch: 1)
            restyled.plain = stillPlain
            restyled.fontSize = 16
            let result = await send(restyledEditor, 0, "more")
            check(result?.outcome == .refused && restyled.writes.isEmpty && restyledEditor.grant == nil,
                  "an attribute-only draft change refuses a rewrite")
        }

        // Any other normalization fails closed.
        let odd = Field(.claude, "\n", caret: 0)
        let oddEditor = odd.makeEditor()
        oddEditor.bind(7, epoch: 1)
        odd.afterWrite = { odd.value = Array("marker ".utf16) }
        let unknown = await send(oddEditor, 0, "marker")
        check(unknown?.outcome == .unknown && unknown?.revision == 0 && oddEditor.grant == nil, "unexpected readback unknown")

        let truncated = Field(.claude, "draft", caret: 5)
        let truncatedEditor = truncated.makeEditor()
        truncatedEditor.bind(7, epoch: 1)
        truncated.afterWrite = { truncated.value.removeLast() }
        let uncertain = await send(truncatedEditor, 0, " more\n")
        check(uncertain?.outcome == .unknown && truncatedEditor.grant == nil &&
              truncated.writes == ["value:draft more\n"], "an existing draft's missing LF is not accepted or retried")

        // Focus left the composer: even a no-op revision must be refused.
        let blurred = Field(.claude, "\n", caret: 0)
        let blurredEditor = blurred.makeEditor()
        blurredEditor.bind(7, epoch: 1)
        blurred.focused = false
        let b = await send(blurredEditor, 0, "")
        check(b?.outcome == .refused && blurred.writes.isEmpty && blurredEditor.grant == nil, "blurred composer refused")

        // Pristine empty composer: exact readback only.
        let empty = Field(.claude, "", caret: 0)
        let emptyEditor = empty.makeEditor()
        emptyEditor.bind(7, epoch: 1)
        let e = await send(emptyEditor, 0, "hi")
        check(e?.outcome == .applied && empty.string == "hi", "empty composer")

        // The first successful AXValue write can outrun both renderer readbacks.
        let delayed = Field(.claude, "draft", caret: 5)
        delayed.caretSettleDelay = .milliseconds(9)
        let delayedEditor = delayed.makeEditor()
        delayedEditor.bind(7, epoch: 1)
        delayed.afterWrite = {
            let written = delayed.value
            delayed.value = Array("draft".utf16)
            delayed.selection = (5, 0)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(128))
                delayed.value = written
                delayed.selection = (0, 0)
            }
        }
        let verified = await send(delayedEditor, 0, " text")
        check(verified?.outcome == .applied && delayed.string == "draft text" && delayed.selection == (10, 0),
              "the original delayed value and caret still receive exact readback")
    }

    @MainActor
    static func claudeCaret() async {
        let field = Field(.claude, "prepost", caret: 3)
        field.composerKeys = true
        field.composerUnicode = true
        let editor = field.makeEditor()
        editor.bind(7, epoch: 1)
        var sawReset = false
        field.onSelectionRead = { if field.selection == (0, 0) { sawReset = true } }
        for (revision, segment) in ["t", "te", "teh", "the", "th"].enumerated() {
            let reply = await send(editor, UInt64(revision), segment)
            check(reply?.outcome == .applied && field.string == "pre" + segment + "post",
                  "keys preserve the text around a corrected mid-line segment")
        }
        let erased = await erase(editor, 5, 1, "th")
        check(erased?.outcome == .applied && field.string == "prthpost" && field.selection == (4, 0) &&
              !sawReset && field.writes == ["keys:t", "keys:e", "keys:h", "keys:he", "keys:", "keys:"],
              "appends, corrections and deletions avoid a whole-value caret reset")
        let unicode = await send(editor, 6, "thЖé🙂")
        check(unicode?.outcome == .applied && field.string == "prthЖé🙂post" && field.selection == (8, 0) &&
              field.writes.last == "unicode:Жé🙂" && !sawReset,
              "a single-line Unicode edit preserves the existing mid-line caret")
        let composed = await send(editor, 7, "thЖé🙂\n")
        check(composed?.outcome == .applied && field.string == "prthЖé🙂\npost" &&
              field.writes.last == "value:prthЖé🙂\npost",
              "a newline still uses the verified whole-value path")
        let layoutControl = "\u{f700}"
        let functionKey = await send(editor, 8, layoutControl)
        check(functionKey?.outcome == .applied && field.writes.last == "value:pr" + layoutControl + "post" &&
              ["\u{001b}", "\u{0085}", "\u{2028}", "\u{2029}", "\u{f8ff}"].allSatisfy({ ComposerUnicodePayload($0) == nil }),
              "control and Cocoa function characters cannot be carried by a synthetic key")
        let longInsert = "a longer fixture phrase"
        let inserted = await send(editor, 9, longInsert)
        check(inserted?.outcome == .applied && field.string == "pr" + longInsert + "post" &&
              field.writes.last == "value:pr" + longInsert + "post",
              "large replacements keep their verified whole-value path and delivery budget")

        let moved = Field(.claude, "prepost", caret: 3)
        moved.composerKeys = true
        let movedEditor = moved.makeEditor()
        movedEditor.bind(7, epoch: 1)
        let token = movedEditor.grant?.token
        moved.afterKey = { moved.focused = false }
        let partial = await send(movedEditor, 0, "abc", token: token)
        let replay = await send(movedEditor, 0, "abc", token: token)
        check(partial?.outcome == .unknown && replay?.outcome == .refused &&
              moved.string == "preapost" && moved.writes == ["keys:abc"],
              "focus loss mid-burst stops delivery without a whole-value retry")

        let lost = Field(.claude, "prepost", caret: 3)
        lost.composerKeys = true
        lost.composerUnicode = true
        let lostEditor = lost.makeEditor()
        lostEditor.bind(7, epoch: 1)
        let lostToken = lostEditor.grant?.token
        lost.afterKey = { lost.focused = false }
        let uncertain = await send(lostEditor, 0, "🙂", token: lostToken)
        let uncertainReplay = await send(lostEditor, 0, "🙂", token: lostToken)
        check(uncertain?.outcome == .unknown && uncertainReplay?.outcome == .refused &&
              lost.string == "pre🙂post" && lost.writes == ["unicode:🙂"],
              "an uncertain Unicode post is never replayed or rewritten")
    }

    @MainActor
    static func negatives() async {
        // A setter that reports success and changes nothing is never applied.
        let noop = Field(.noOpSelection, "abc", caret: 3)
        let noopEditor = noop.makeEditor()
        noopEditor.bind(7, epoch: 1)
        let token = noopEditor.grant!.token
        let r = await send(noopEditor, 0, "x")
        check(r?.outcome == .unknown && noop.string == "abc" && noopEditor.grant == nil, "unchanged readback unknown")
        let again = await send(noopEditor, 0, "x", token: token)
        check(again?.outcome == .refused && noop.writes.count == 1, "no retry after unknown")

        // Setter failure.
        let failing = Field(.native, "", caret: 0)
        let failingEditor = failing.makeEditor()
        failingEditor.bind(7, epoch: 1)
        failing.settersSucceed = false
        let f = await send(failingEditor, 0, "x")
        check(f?.outcome == .refused && failingEditor.grant == nil && failing.string.isEmpty, "selection set failure refused")

        // Focus lost, epoch moved, secure/revoked action.
        for lose in 0..<3 {
            let field = Field(.native, "a", caret: 1)
            let editor = field.makeEditor()
            editor.bind(7, epoch: 1)
            var allows = true
            switch lose {
            case 0: field.focused = false
            case 1: field.epoch = 2
            default: allows = false
            }
            let out = await send(editor, 0, "b", allows: allows)
            check(out?.outcome == .refused && editor.grant == nil && field.writes.isEmpty, "lost focus/secure refused \(lose)")
        }

        // Focus lost during verification.
        let racing = Field(.native, "", caret: 0)
        let racingEditor = racing.makeEditor()
        racingEditor.bind(7, epoch: 1)
        racing.afterWrite = { racing.focused = false }
        let lost = await send(racingEditor, 0, "x")
        check(lost?.outcome == .unknown && racingEditor.grant == nil, "focus lost before verification unknown")

        // Unrelated local content changing during verification.
        let local = Field(.native, "ab", caret: 1)
        let localEditor = local.makeEditor()
        localEditor.bind(7, epoch: 1)
        local.afterWrite = { local.value = Array("aXbZ".utf16) }
        let interfered = await send(localEditor, 0, "X")
        check(interfered?.outcome == .unknown && localEditor.grant == nil, "concurrent local change unknown")

        // Revoke while in flight defers the publish; nothing binds without focus.
        let deferred = Field(.native, "", caret: 0)
        let deferredEditor = deferred.makeEditor()
        deferredEditor.bind(7, epoch: 1)
        deferred.afterWrite = { deferredEditor.revoke() }
        let gone = await send(deferredEditor, 0, "x")
        check(gone?.outcome == .unknown && deferredEditor.publishDeferred, "revoked in flight")
        let unfocused = Field(.native, "", caret: 0)
        unfocused.focused = false
        let unfocusedEditor = unfocused.makeEditor()
        unfocusedEditor.bind(7, epoch: 1)
        check(unfocusedEditor.grant == nil, "no grant without focus")

        let movingFocus = Field(.claude, "\n", caret: 0)
        let movingEditor = movingFocus.makeEditor()
        movingEditor.bind(7, epoch: 1)
        movingFocus.onSelectionRead = { movingFocus.focused = false }
        let afterInspection = await send(movingEditor, 0, "hello")
        check(afterInspection?.outcome == .refused && movingFocus.writes.isEmpty,
              "Claude focus changed during preflight; no field was written")

        // Invalid text keeps the grant; oversize payload ignored.
        let field = Field(.native, "", caret: 0)
        let editor = field.makeEditor()
        editor.bind(7, epoch: 1)
        let control = await send(editor, 0, "a\u{7}")
        check(control?.outcome == .refused && editor.grant?.revision == 0, "control char refused, grant kept")
        let huge = StreamMessage(kind: .inlineFieldEdit, timestamp: 0, isKeyframe: false,
                                 payload: Data(repeating: 0x20, count: InlineFieldEdit.maxPayloadBytes + 1))
        check(await editor.receive(huge, allowsAction: { true }) == nil, "oversize ignored")
        let big = await send(editor, 0, String(repeating: "a", count: InlineFieldEdit.maxTextBytes + 1))
        check(big?.outcome == .refused && field.writes.isEmpty, "over 8 KiB refused")
    }

    @MainActor
    static func backspace() async {
        // Wire: the flag rides the grant only when the caller proves the peer opted in; multiline kept.
        let flagged = Field(.claude, "hello", caret: 5)
        let editor = flagged.makeEditor()
        editor.bind(7, epoch: 1)
        guard let plain = editor.grant, let negotiated = editor.grant(backspace: true) else { fatalError("draft not granted") }
        check(plain.backspace == nil && negotiated.backspace == 1 && negotiated.multiline == true &&
              negotiated.token == plain.token, "Backspace flag only on the negotiated grant")
        check(!String(decoding: Wire.encode(plain), as: UTF8.self).contains("backspace"), "legacy grant omits the key")
        check(Wire.decode(InlineFieldEdit.self, from: Wire.encode(InlineFieldEdit(token: plain.token, revision: 0, text: "")))?.backspace == nil,
              "legacy edit decodes without Backspace")

        // Main: an existing plain Claude draft erased to its final character and on to empty.
        let token = plain.token
        var r = await send(editor, 0, "")
        check(r?.outcome == .applied && flagged.string == "hello" && flagged.writes.isEmpty, "empty legacy edit never deletes the draft")
        r = await erase(editor, 1, 1)
        check(r == .init(token: token, revision: 2, outcome: .applied) && flagged.string == "hell" &&
              flagged.selection == (4, 0) && flagged.writes.last == "value:hell", "one Backspace erases the character before the caret")
        r = await erase(editor, 2, 1, "p!")
        check(r?.outcome == .applied && flagged.string == "help!" && flagged.selection == (5, 0), "Backspace then the new segment")
        r = await erase(editor, 3, 1, "p")
        check(r?.outcome == .applied && flagged.string == "hep" && flagged.selection == (3, 0), "erases before the segment, segment kept")
        r = await erase(editor, 4, 1)
        check(r?.outcome == .applied && flagged.string == "h" && flagged.selection == (1, 0), "the text is the whole desired segment")
        r = await send(editor, 5, "")
        check(r?.outcome == .applied && flagged.string == "h", "empty legacy edit keeps the prefix")
        r = await erase(editor, 6, 1)
        check(r?.outcome == .applied && flagged.string == "" && flagged.writes.last == "value:", "final character erased to empty")
        // Backspace held at the start: applied as a no-op, no write, the grant advancing.
        let writes = flagged.writes.count
        let held = await erase(editor, 7, 1)
        let coalesced = await erase(editor, 8, InlineFieldEdit.maxBackspace)
        check(held == .init(token: token, revision: 8, outcome: .applied) && coalesced?.revision == 9 &&
              coalesced?.outcome == .applied && flagged.writes.count == writes && editor.grant?.token == token,
              "empty prefix: applied without a write")
        let typedAtStart = await erase(editor, 9, 3, "Hi")
        check(typedAtStart?.outcome == .applied && flagged.string == "Hi", "and a segment still types at the start")

        // A coalesced count past the prefix stops at character 0; the suffix stays.
        let overrun = Field(.claude, "abc tail", caret: 3)
        let overrunEditor = overrun.makeEditor()
        overrunEditor.bind(7, epoch: 1)
        r = await erase(overrunEditor, 0, 10, "Z")
        check(r?.outcome == .applied && r?.revision == 1 && overrun.string == "Z tail" && overrun.selection == (1, 0),
              "overrun saturates at the start, suffix kept")
        let caretAtZero = Field(.native, "tail", caret: 0)
        let zeroEditor = caretAtZero.makeEditor()
        zeroEditor.bind(7, epoch: 1)
        r = await erase(zeroEditor, 0, 1)
        check(r?.outcome == .applied && caretAtZero.string == "tail" && caretAtZero.writes.isEmpty, "caret at 0: no-op")

        // The final character, read back as Claude's structural line; the composer then works as a fresh one.
        let last = Field(.claude, "x", caret: 1)
        last.emptyReadsLF = true
        let lastEditor = last.makeEditor()
        lastEditor.bind(7, epoch: 1)
        r = await erase(lastEditor, 0, 1)
        check(r?.outcome == .applied && last.string == "\n" && last.selection == (0, 0) && last.writes == ["value:"],
              "last character erased; structural LF accepted")
        r = await send(lastEditor, 1, "new")
        check(r?.outcome == .applied && last.string == "new\n" && last.writes.last == "value:new\n", "typing after emptying keeps the LF")
        r = await send(lastEditor, 2, "")
        check(r?.outcome == .applied && last.string == "\n", "and back to the line")

        // An allowed LF in the draft is one character; erasing across it is exact.
        let lines = Field(.claude, "ab\ncd", caret: 4)
        let linesEditor = lines.makeEditor()
        linesEditor.bind(7, epoch: 1)
        r = await erase(linesEditor, 0, 2)
        check(r?.outcome == .applied && lines.string == "abd" && lines.selection == (2, 0), "LF erased as one character, suffix kept")

        // Native field: a selection replace covering the erased characters and the old segment.
        let native = Field(.native, "Hello world", caret: 5)
        let nativeEditor = native.makeEditor()
        nativeEditor.bind(7, epoch: 1)
        r = await send(nativeEditor, 0, "X")
        r = await erase(nativeEditor, 1, 2, "X")
        check(r?.outcome == .applied && native.string == "HelX world" && native.selection == (4, 0) &&
              native.writes.allSatisfy { $0.hasPrefix("selected:") }, "native Backspace by selection")

        // Unicode: grapheme clusters by the Mac's rules, never a UTF-16 unit.
        let emoji = Field(.claude, "a\u{1F44D}\u{1F3FD}e\u{301}", caret: 7)
        let emojiEditor = emoji.makeEditor()
        emojiEditor.bind(7, epoch: 1)
        r = await erase(emojiEditor, 0, 1)
        check(r?.outcome == .applied && emoji.string == "a\u{1F44D}\u{1F3FD}", "combining sequence is one character")
        r = await erase(emojiEditor, 1, 1)
        check(r?.outcome == .applied && emoji.string == "a" && emoji.selection == (1, 0), "skin-tone emoji is one character")

        // Retap: a fresh grant on the edited draft, caret inside it; Backspace takes the new prefix.
        emojiEditor.revoke()
        emoji.value = Array("one two".utf16)
        emoji.selection = (3, 0)
        emojiEditor.bind(7, epoch: 1)
        r = await erase(emojiEditor, 0, 2)
        check(r?.outcome == .applied && emoji.string == "o two" && emoji.selection == (1, 0), "retap: prefix and suffix kept")
    }

    @MainActor
    static func backspaceFailures() async {
        // Not negotiated, or out of range: refused before anything is read or written; grant kept.
        let field = Field(.claude, "draft", caret: 5)
        let editor = field.makeEditor()
        editor.bind(7, epoch: 1)
        let token = editor.grant!.token
        for (count, negotiated) in [(1, false), (0, true), (-1, true), (InlineFieldEdit.maxBackspace + 1, true)] {
            let r = await send(editor, 0, "", backspace: count, negotiated: negotiated)
            check(r?.outcome == .refused && field.writes.isEmpty && editor.grant?.token == token && editor.grant?.revision == 0,
                  "Backspace \(count) negotiated \(negotiated) refused")
        }
        // Stale grant: an old token or revision erases nothing.
        let stale = await erase(editor, 0, 1, token: UUID().uuidString.lowercased())
        let old = await erase(editor, 3, 1)
        check(stale?.outcome == .refused && old?.outcome == .refused && field.writes.isEmpty, "stale Backspace refused")

        // Caret inside a cluster (retap between a letter and its accent): no cut through it.
        let split = Field(.native, "e\u{301}x", caret: 1)
        let splitEditor = split.makeEditor()
        splitEditor.bind(7, epoch: 1)
        let cut = await erase(splitEditor, 0, 1)
        check(cut?.outcome == .refused && split.writes.isEmpty && splitEditor.grant?.revision == 0, "caret inside a cluster refused")
        let cutCoalesced = await erase(splitEditor, 0, InlineFieldEdit.maxBackspace)
        check(cutCoalesced?.outcome == .refused && split.writes.isEmpty, "saturation never excuses a split cluster")
        check(InlineFieldEditor<Int>.graphemeStart(in: [0x61, 0xd83d], before: 2, count: 1) == nil, "lone surrogate refused")
        check(InlineFieldEditor<Int>.graphemeStart(in: Array("\u{1F1FA}\u{1F1F8}\u{1F1EC}\u{1F1E7}".utf16), before: 8, count: 1) == 4,
              "regional-indicator pairs")

        // An object in the erased text.
        let object = Field(.native, "a\u{fffc}", caret: 2)
        let objectEditor = object.makeEditor()
        objectEditor.bind(7, epoch: 1)
        let attachment = await erase(objectEditor, 0, 1)
        check(attachment?.outcome == .refused && object.writes.isEmpty, "object replacement never erased")

        // Rich content after the grant: refused, no write.
        let rich = Field(.claude, "draft", caret: 5)
        let richEditor = rich.makeEditor()
        richEditor.bind(7, epoch: 1)
        rich.plain = false
        let restyled = await erase(richEditor, 0, 1)
        check(restyled?.outcome == .refused && rich.writes.isEmpty && richEditor.grant == nil, "rich draft refused")

        // Focus changed: refused and revoked, nothing written.
        let blurred = Field(.claude, "draft", caret: 5)
        let blurredEditor = blurred.makeEditor()
        blurredEditor.bind(7, epoch: 1)
        blurred.epoch = 2
        let moved = await erase(blurredEditor, 0, 1)
        check(moved?.outcome == .refused && blurred.writes.isEmpty && blurredEditor.grant == nil, "focus change refused")

        // Concurrent edit at the Mac before the write: rotated, never erased.
        let typed = Field(.claude, "draft", caret: 5)
        let typedEditor = typed.makeEditor()
        typedEditor.bind(7, epoch: 1)
        let typedToken = typedEditor.grant!.token
        typed.value = Array("drafts".utf16)
        typed.selection = (6, 0)
        let raced = await erase(typedEditor, 0, 1, token: typedToken)
        check(raced?.outcome == .refused && typed.string == "drafts" && typed.writes.isEmpty &&
              typedEditor.grant?.token != typedToken, "Mac edit first: refused, rotated")

        // Concurrent edit during verification: unknown, revoked, never replayed.
        let racing = Field(.claude, "draft", caret: 5)
        let racingEditor = racing.makeEditor()
        racingEditor.bind(7, epoch: 1)
        let racingToken = racingEditor.grant!.token
        racing.afterWrite = { racing.value = Array("drafX".utf16) }
        let unknown = await erase(racingEditor, 0, 1)
        check(unknown?.outcome == .unknown && racingEditor.grant == nil, "concurrent edit: unknown")
        let replay = await erase(racingEditor, 0, 1, token: racingToken)
        check(replay?.outcome == .refused && racing.writes.count == 1, "no replay after unknown")

        // Ambiguous readback: the line kept when the target was not empty.
        let ambiguous = Field(.claude, "ab", caret: 2)
        let ambiguousEditor = ambiguous.makeEditor()
        ambiguousEditor.bind(7, epoch: 1)
        ambiguous.afterWrite = { ambiguous.value = Array("a\n".utf16) }
        let lf = await erase(ambiguousEditor, 0, 1)
        check(lf?.outcome == .unknown && ambiguousEditor.grant == nil, "an extra LF is not the target")

        // Erased to empty, read back as anything but empty or the structural line: unknown.
        let leftover = Field(.claude, "ab", caret: 2)
        let leftoverEditor = leftover.makeEditor()
        leftoverEditor.bind(7, epoch: 1)
        leftover.afterWrite = { leftover.value = Array("a".utf16) }
        let notEmpty = await erase(leftoverEditor, 0, 2)
        check(notEmpty?.outcome == .unknown && leftoverEditor.grant == nil, "an emptied field must read back empty")

        // Duplicate Backspace in flight: once.
        let dup = Field(.native, "abc", caret: 3)
        let dupEditor = dup.makeEditor()
        dupEditor.bind(7, epoch: 1)
        async let a = erase(dupEditor, 0, 1)
        async let b = erase(dupEditor, 0, 1)
        let (ra, rb) = await (a, b)
        check([ra, rb].compactMap { $0 }.count == 1 && dup.string == "ab", "duplicate Backspace erased once")
    }

    /// A same-field rotation publishes once (grant or omission), names the old token only on the
    /// negotiated grant, and never overrides a local caret move; a focus-epoch change still revokes.
    @MainActor
    static func rotation() async {
        let field = Field(.claude, "draft", caret: 5)
        let editor = field.makeEditor()
        var published: [InlineFieldGrant?] = []
        editor.onChange = { published.append(editor.grant(backspace: true)) }
        editor.bind(7, epoch: 1)
        let token = editor.grant!.token
        check(published.count == 1 && published[0]?.replaces == nil, "a click's grant replaces nothing")
        let r = await send(editor, 0, " more")
        check(r?.outcome == .applied && field.selection == (10, 0), "applied")

        // A deliberate local click at the start, right after a whole-value write: kept, and rotated there.
        field.selection = (0, 0)
        editor.refresh(allowsAction: { true })
        check(field.selection == (0, 0) && published.count == 2, "local caret move kept, one publish")
        guard let second = published.last ?? nil else { fatalError("rotation lost the grant") }
        check(second.token != token && second.revision == 0 && second.replaces == token && second.backspace == 1,
              "rotation names the token it replaces")
        check(editor.grant?.replaces == nil && editor.grant(backspace: false)?.replaces == nil,
              "replaces only on the negotiated grant")
        let next = await erase(editor, 0, 1)
        check(next?.outcome == .applied && field.writes.count == 1, "nothing before the new caret: no write")
        let typed = await send(editor, 1, "> ")
        check(typed?.outcome == .applied && field.string == "> draft more", "edits continue at the clicked caret")

        // A Mac edit that leaves no qualifying draft: one omission, nothing after it.
        field.value = Array("> draft more\n".utf16)
        field.selection = (13, 0)
        let before = published.count
        editor.refresh(allowsAction: { true })
        check(editor.grant == nil && published.count == before + 1 && published.last! == nil, "unqualified rotation: one omission")

        // A refused request on a changed field rotates the same way, atomically.
        let other = Field(.native, "ab", caret: 2)
        let otherEditor = other.makeEditor()
        var otherPublished: [InlineFieldGrant?] = []
        otherEditor.onChange = { otherPublished.append(otherEditor.grant(backspace: true)) }
        otherEditor.bind(7, epoch: 1)
        let otherToken = otherEditor.grant!.token
        other.value = Array("abc".utf16)
        other.selection = (3, 0)
        let refused = await send(otherEditor, 0, "x", token: otherToken)
        check(refused?.outcome == .refused && otherPublished.count == 2 && otherPublished[1]?.replaces == otherToken,
              "refused rotation: one publish naming the old token")

        // Focus epoch moved: revoked, never rotated, nothing replaces.
        other.epoch = 2
        otherEditor.refresh(allowsAction: { true })
        check(otherEditor.grant == nil && otherPublished.count == 3 && otherPublished[2] == nil, "epoch change revokes")
        // A new click on the new epoch: a plain grant again.
        otherEditor.bind(7, epoch: 2)
        check(otherEditor.grant(backspace: true)?.replaces == nil, "re-tap grant replaces nothing")

        // Rebinding while a write is in flight is never a rotation.
        let busy = Field(.native, "", caret: 0)
        let busyEditor = busy.makeEditor()
        busyEditor.bind(7, epoch: 1)
        busy.afterWrite = { busyEditor.bind(7, epoch: 1) }
        let inflight = await send(busyEditor, 0, "x")
        check(inflight?.outcome == .unknown && busyEditor.publishDeferred && busyEditor.grant != nil &&
              busyEditor.grant(backspace: true)?.replaces == nil, "in-flight click: a fresh grant kept, publish deferred")
    }
}
