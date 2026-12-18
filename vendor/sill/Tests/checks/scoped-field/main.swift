import Foundation

@main
enum ScopedFieldCheck {
    enum Node: Int {
        case root, editor, textLeaf, otherField, otherWindow, otherWindowField
        case foreignWindow, foreignField, passwordBox, secureChild, foreignOwned
    }

    @MainActor
    final class TestAccessibility {
        typealias Editor = ScopedFieldEditor<Node>
        var focused: Node? = .otherField
        var epoch: UInt64 = 0
        var writes: [(Node, String)] = []
        var verified = true
        var verifyMisses = 0
        var verifyCalls = 0
        var acceptsFocus = true
        var writeResult = true
        var canInsert = true
        var unavailableRole: Node?
        var collapsed: [Node] = []
        var boundTrack: [Node?] = []

        func makeEditor() -> Editor {
            Editor(window: .root, pid: 100, accessibility: .init(
                owner: { $0 == .foreignField || $0 == .foreignWindow || $0 == .foreignOwned ? 200 : 100 },
                parent: { node in
                    switch node {
                    case .editor, .otherField, .passwordBox: .root
                    case .textLeaf: .editor
                    case .otherWindowField: .otherWindow
                    case .foreignField: .foreignWindow
                    case .secureChild: .passwordBox
                    case .foreignOwned: .root
                    default: nil
                    }
                },
                isUnprotected: { $0 != .passwordBox },
                isEditor: {
                    guard $0 != self.unavailableRole else { return nil }
                    return [.editor, .otherField, .otherWindowField, .foreignField, .secureChild, .foreignOwned].contains($0)
                },
                focused: { self.focused },
                focus: {
                    guard self.acceptsFocus else { return false }
                    self.focused = $0
                    self.epoch += 1
                    return true
                },
                focusEpoch: { self.epoch },
                writeMode: { _ in self.canInsert ? .selectedText(at: 0, previousLength: 0) : nil },
                write: {
                    if self.writeResult { self.writes.append(($0, $2)) }
                    return self.writeResult
                },
                verified: { _, _, _ in
                    self.verifyCalls += 1
                    if self.verifyMisses > 0 {
                        self.verifyMisses -= 1
                        return false
                    }
                    return self.verified
                },
                collapseSelection: { self.collapsed.append($0) },
                onBindingChange: { self.boundTrack.append($0?.field) }
            ))
        }
    }

    @MainActor
    static func main() async {
        let deepPath = ScopedAXPath.resolve(from: 0, through: 40, withinBudget: { true },
                                              allowed: { _ in true }, parent: { $0 + 1 })
        precondition(deepPath == Array(0...40))
        let cycle = ScopedAXPath.resolve(from: 0, through: 40, withinBudget: { true },
                                         allowed: { _ in true }, parent: { $0 == 20 ? 1 : $0 + 1 })
        precondition(cycle == nil)
        let blocked = ScopedAXPath.resolve(from: 0, through: 40, withinBudget: { true },
                                           allowed: { $0 != 19 }, parent: { $0 + 1 })
        precondition(blocked == nil)
        var steps = 0
        let exceeded = ScopedAXPath.resolve(from: 0, through: 40, withinBudget: { steps < 25 },
                                            allowed: { _ in true }, parent: { node in
            steps += 1
            return node + 1
        })
        precondition(exceeded == nil && steps == 25)
        var cycleCalls = 0
        let shortCycle = ScopedAXPath.resolve(from: 0, through: 9, withinBudget: { true },
                                              allowed: { _ in true }, parent: { node in
            cycleCalls += 1
            return node == 2 ? 0 : node + 1
        })
        precondition(shortCycle == nil && cycleCalls == 3)
        var rootBudgetCalls = 0
        let lateDenied = ScopedAXPath.resolve(from: 0, through: 1, withinBudget: {
            rootBudgetCalls += 1
            return rootBudgetCalls < 3
        }, allowed: { _ in true }, parent: { $0 + 1 })
        precondition(lateDenied == nil && rootBudgetCalls == 3)
        precondition(ScopedFieldEdit.isValidToken(UUID().uuidString.lowercased()))
        precondition(!ScopedFieldEdit.isValidToken(UUID().uuidString))
        precondition(!ScopedFieldEdit.isValidText(""))
        precondition(ScopedFieldEdit.isValidText(String(repeating: "a", count: 8 * 1024)))
        precondition(!ScopedFieldEdit.isValidText(String(repeating: "a", count: 8 * 1024 + 1)))
        precondition(!ScopedFieldEdit.isValidText("a\u{7f}b"))
        precondition(!ScopedFieldEdit.isValidText("a\u{2028}b"))
        precondition(ScopedFieldEdit.isValidText("Exact 🪟"))

        let graph = TestAccessibility()
        let editor = graph.makeEditor()
        editor.select(.textLeaf, allowsAction: { true })
        precondition(!editor.hasFieldSelection && graph.focused == .otherField)
        guard case .editor(let field) = editor.editor(at: .textLeaf), field == .editor else {
            fatalError("An exact nested editor was refused")
        }
        graph.unavailableRole = .textLeaf
        guard case .blocked = editor.editor(at: .textLeaf) else {
            fatalError("An unavailable hit role was treated as an ordinary child of an editor")
        }
        graph.unavailableRole = nil
        var focusAtSelection = [Node?]()
        editor.onSelectionChange = { [weak editor] in
            if editor?.hasFieldSelection == true { focusAtSelection.append(graph.focused) }
        }
        let fieldTap = UUID().uuidString.lowercased()
        let fieldTapScope = UUID().uuidString.lowercased()
        let coordinator = try! String(contentsOfFile: "Sources/SillHost/StreamCoordinator.swift", encoding: .utf8)
        let mirrorInput = coordinator.components(separatedBy: "private func handleMirrorMessage(").last!
            .components(separatedBy: "let pointerAllowed:").first!
        guard let release = mirrorInput.range(of: "injector.apply(event, in: .null, from: id)"),
              let tapCheck = mirrorInput.range(of: "ScopedFieldTap.decision(in: message.payload, expectedScope: scope)"),
              let focus = mirrorInput.range(of: "refreshMirrorFieldFocus(at: point"),
              release.upperBound <= tapCheck.lowerBound, tapCheck.upperBound <= focus.lowerBound,
              mirrorInput.contains("fieldTap: token, authorized: authorized"),
              coordinator.contains("connections[id] === connection, viewerModes[id]?.mirrorControlConsent == true")
        else { fatalError("Home Mirror must balance the press before answering an authorized tagged tap") }
        precondition(coordinator.contains("""
                    if authorizedRecipient, fieldTap, share.actions != nil || share.usesPanelPointer {
                        list.scopedFieldTap = ScopedFieldTap.generation
                        list.fieldTapScope = share.publication.generation.uuidString.lowercased()
                        if scopedSliderRecipient(share, id: id) { list.scopedSlider = ScopedSlider.generation }
                    }
                    if let actions = share.actions {
        """) && coordinator.components(separatedBy: "list.scopedFieldTap =").count == 2,
                     "The host must advertise tagged taps only with the authorized share's scope")
        let tapJSON = Data("{\"pointer\":{\"_0\":\"leftUp\",\"x\":0.4,\"y\":0.5,\"fieldTap\":\"\(fieldTap)\",\"fieldTapScope\":\"\(fieldTapScope)\"}}".utf8)
        precondition(Wire.decode(InputEvent.self, from: tapJSON) == .pointer(.leftUp, x: 0.4, y: 0.5))
        precondition(ScopedFieldTap.decision(in: tapJSON, expectedScope: fieldTapScope) == .accepted(fieldTap))
        let oldPointer = Wire.encode(InputEvent.pointer(.leftUp, x: 0.4, y: 0.5))
        precondition(ScopedFieldTap.decision(in: oldPointer, expectedScope: nil) == .untagged)
        let neighborJSON = Data(String(decoding: tapJSON, as: UTF8.self).replacingOccurrences(of: "leftUp", with: "rightUp").utf8)
        let missingScope = Data("{\"pointer\":{\"_0\":\"leftUp\",\"x\":0.4,\"y\":0.5,\"fieldTap\":\"\(fieldTap)\"}}".utf8)
        precondition(ScopedFieldTap.decision(in: neighborJSON, expectedScope: fieldTapScope) == .reject)
        precondition(ScopedFieldTap.decision(in: missingScope, expectedScope: fieldTapScope) == .reject)
        let staleScope = UUID().uuidString.lowercased()
        precondition(ScopedFieldTap.decision(in: tapJSON, expectedScope: staleScope) == .reject)
        let scopeOnly = Data("{\"pointer\":{\"_0\":\"leftUp\",\"x\":0.4,\"y\":0.5,\"fieldTapScope\":\"\(fieldTapScope)\"}}".utf8)
        precondition(ScopedFieldTap.decision(in: scopeOnly, expectedScope: fieldTapScope) == .reject)
        let badTap = Data("{\"pointer\":{\"_0\":\"leftUp\",\"x\":0.4,\"y\":0.5,\"fieldTap\":\"not-a-token\",\"fieldTapScope\":\"\(fieldTapScope)\"}}".utf8)
        precondition(ScopedFieldTap.decision(in: badTap, expectedScope: fieldTapScope) == .reject)
        let badScope = Data("{\"pointer\":{\"_0\":\"leftUp\",\"x\":0.4,\"y\":0.5,\"fieldTap\":\"\(fieldTap)\",\"fieldTapScope\":\"NOT-A-TOKEN\"}}".utf8)
        precondition(ScopedFieldTap.decision(in: badScope, expectedScope: "NOT-A-TOKEN") == .reject)
        let mirrorRelease = InputEvent.pointer(.leftUp, x: 0.25, y: 0.75)
        let taggedMirror = ScopedFieldTap.taggedMirrorRelease(mirrorRelease, fieldTap: fieldTap, scope: fieldTapScope)
        precondition(taggedMirror.flatMap { ScopedFieldTap.decision(in: $0, expectedScope: fieldTapScope) } == .accepted(fieldTap))
        precondition(ScopedFieldTap.taggedMirrorRelease(.pointer(.rightUp, x: 0.25, y: 0.75),
                                                         fieldTap: fieldTap, scope: fieldTapScope) == nil)
        editor.select(field, fieldTap: fieldTap, allowsAction: { true })
        precondition(editor.hasFieldSelection && editor.token == nil && editor.fieldTap == nil && focusAtSelection == [.otherField])
        try? await Task.sleep(for: .milliseconds(150))
        let token = editor.token!
        precondition(editor.hasFieldSelection && ScopedFieldEdit.isValidToken(token) && editor.fieldTap == fieldTap)
        let words = "Exact window. Unicode 🪟"
        let request = message(token: token, text: words)
        let sent = await editor.receive(request, offersContinuation: true, allowsAction: { true })
        precondition(sent?.outcome == .inserted && sent?.token == token)
        precondition(graph.writes.count == 1 && graph.writes[0].0 == .editor && graph.writes[0].1 == words)
        precondition(editor.token != nil && editor.token != token)
        precondition(sent?.nextToken == editor.token && editor.fieldTap == nil)
        precondition(Wire.decode(ScopedFieldEditReply.self, from: Wire.encode(sent!)) == sent)
        let duplicate = await editor.receive(request, allowsAction: { true })
        precondition(duplicate?.outcome == .refused && duplicate?.nextToken == nil && graph.writes.count == 1)

        for hit: Node in [.otherWindowField, .foreignField, .secureChild, .foreignOwned] {
            guard case .blocked = editor.editor(at: hit) else { fatalError("Unapproved hit was accepted") }
        }
        // Even returning to the original focus does not restore its old grant.
        let obsolete = editor.token!
        graph.focused = .otherField
        graph.epoch += 1
        graph.focused = .editor
        graph.epoch += 1
        let stale = await editor.receive(message(token: obsolete, text: "stale"), allowsAction: { true })
        precondition(stale?.outcome == .refused && graph.writes.count == 1 && editor.token == nil && !editor.hasFieldSelection)

        editor.select(.editor, allowsAction: { true })
        try? await Task.sleep(for: .milliseconds(150))
        let control = await editor.receive(message(token: editor.token!, text: "never\nsubmit"), allowsAction: { true })
        precondition(control?.outcome == .refused && graph.writes.count == 1)

        editor.select(.editor, allowsAction: { true })
        try? await Task.sleep(for: .milliseconds(150))
        graph.verified = false
        let uncertainToken = editor.token!
        let uncertain = await editor.receive(message(token: uncertainToken, text: "verify separately"),
                                             offersContinuation: true, allowsAction: { true })
        precondition(uncertain?.outcome == .unknown && uncertain?.nextToken == nil && editor.token == nil)
        let noRetry = await editor.receive(message(token: uncertainToken, text: "verify separately"), allowsAction: { true })
        precondition(noRetry?.outcome == .refused && graph.writes.count == 2)

        graph.canInsert = false
        var inlineEpoch: UInt64?
        editor.onBound = { [weak editor] field, epoch, _ in
            precondition(field == .editor && editor?.holdsFocus(field, epoch: epoch) == true)
            inlineEpoch = epoch
        }
        editor.onCleared = { inlineEpoch = nil }
        editor.select(.editor, allowsAction: { true })
        try? await Task.sleep(for: .milliseconds(150))
        precondition(editor.token == nil && inlineEpoch == graph.epoch)
        graph.epoch += 1
        editor.refresh(allowsAction: { true })
        precondition(inlineEpoch == nil && graph.boundTrack.last == .some(nil) && !graph.collapsed.isEmpty)

        // Adopt a newly focused verified editor after AXPress on a click-to-edit control.
        graph.canInsert = true
        graph.focused = .root
        let adoptTap = UUID().uuidString.lowercased()
        editor.adoptFocusedAfterPress(previous: .root, fieldTap: adoptTap, allowsAction: { true })
        try? await Task.sleep(for: .milliseconds(30))
        graph.focused = .editor
        graph.epoch += 1
        try? await Task.sleep(for: .milliseconds(140))
        precondition(editor.token != nil && editor.fieldTap == adoptTap && graph.boundTrack.last == .some(.editor))

        // Wire guards, refresh, refusal paths, retry and window adoption.
        let wireGraph = TestAccessibility()
        let wireEditor = wireGraph.makeEditor()
        let validToken = UUID().uuidString.lowercased()
        let wrongKind = StreamMessage(kind: .input, timestamp: 0, isKeyframe: false,
                                      payload: Wire.encode(ScopedFieldEdit(token: validToken, text: "x")))
        let wrongKindReply = await wireEditor.receive(wrongKind, allowsAction: { true })
        precondition(wrongKindReply == nil)
        let malformed = StreamMessage(kind: .scopedFieldEdit, timestamp: 0, isKeyframe: false,
                                      payload: Data("not json".utf8))
        let malformedReply = await wireEditor.receive(malformed, allowsAction: { true })
        precondition(malformedReply == nil)
        let badTokenReply = await wireEditor.receive(message(token: UUID().uuidString, text: "x"),
                                                      allowsAction: { true })
        precondition(badTokenReply == nil)
        let medium = message(token: validToken, text: String(repeating: "a", count: 17 * 1024))
        precondition(medium.payload.count > 16 * 1024 && medium.payload.count <= 18 * 1024)
        let mediumReply = await wireEditor.receive(medium, allowsAction: { true })
        precondition(mediumReply?.outcome == .refused && wireGraph.writes.isEmpty)
        let oversized = message(token: validToken, text: String(repeating: "a", count: 18 * 1024))
        precondition(oversized.payload.count > 18 * 1024)
        let oversizedReply = await wireEditor.receive(oversized, allowsAction: { true })
        precondition(oversizedReply == nil)

        let replaceGraph = TestAccessibility()
        let replaceEditor = replaceGraph.makeEditor()
        var replaceCleared = 0
        replaceEditor.select(.editor, allowsAction: { true })
        try? await Task.sleep(for: .milliseconds(150))
        let firstToken = replaceEditor.token
        replaceEditor.onCleared = { replaceCleared += 1 }
        replaceEditor.select(.editor, allowsAction: { true })
        precondition(replaceCleared == 1 && replaceEditor.token == nil && replaceEditor.hasFieldSelection)
        try? await Task.sleep(for: .milliseconds(150))
        let secondToken = replaceEditor.token
        precondition(firstToken != nil && secondToken != nil && secondToken != firstToken)
        let oldWrite = await replaceEditor.receive(message(token: firstToken!, text: "old"), allowsAction: { true })
        precondition(oldWrite?.outcome == .refused && replaceGraph.writes.isEmpty)

        let focusFailGraph = TestAccessibility()
        let focusFailEditor = focusFailGraph.makeEditor()
        focusFailGraph.acceptsFocus = false
        focusFailEditor.select(.editor, allowsAction: { true })
        precondition(!focusFailEditor.hasFieldSelection && focusFailGraph.focused == .otherField)

        let gateGraph = TestAccessibility()
        let gateEditor = gateGraph.makeEditor()
        let focusGraph = TestAccessibility()
        let focusEditor = focusGraph.makeEditor()
        let writeFailGraph = TestAccessibility()
        let writeFailEditor = writeFailGraph.makeEditor()
        let noOfferGraph = TestAccessibility()
        let noOfferEditor = noOfferGraph.makeEditor()
        let retryGraph = TestAccessibility()
        let retryEditor = retryGraph.makeEditor()
        let refreshGateGraph = TestAccessibility()
        let refreshGateEditor = refreshGateGraph.makeEditor()
        let refreshFocusGraph = TestAccessibility()
        let refreshFocusEditor = refreshFocusGraph.makeEditor()
        let refreshEpochGraph = TestAccessibility()
        let refreshEpochEditor = refreshEpochGraph.makeEditor()
        for fresh in [gateEditor, focusEditor, writeFailEditor, noOfferEditor, retryEditor,
                      refreshGateEditor, refreshFocusEditor, refreshEpochEditor] {
            fresh.select(.editor, allowsAction: { true })
        }
        try? await Task.sleep(for: .milliseconds(150))
        precondition(refreshGateEditor.token != nil && refreshFocusEditor.token != nil
                     && refreshEpochEditor.token != nil)

        let gated = await gateEditor.receive(message(token: gateEditor.token!, text: "blocked"),
                                             allowsAction: { false })
        precondition(gated?.outcome == .refused && gateGraph.writes.isEmpty && gateEditor.token == nil)
        focusGraph.focused = .otherField
        let unfocused = await focusEditor.receive(message(token: focusEditor.token!, text: "blocked"),
                                                  allowsAction: { true })
        precondition(unfocused?.outcome == .refused && focusGraph.writes.isEmpty)
        writeFailGraph.writeResult = false
        let failedWrite = await writeFailEditor.receive(message(token: writeFailEditor.token!, text: "unsure"),
                                                        offersContinuation: true, allowsAction: { true })
        precondition(failedWrite?.outcome == .unknown && failedWrite?.nextToken == nil
                     && writeFailEditor.token == nil && writeFailGraph.writes.isEmpty
                     && writeFailGraph.verifyCalls == 0)
        let noOfferToken = noOfferEditor.token!
        let noOffer = await noOfferEditor.receive(message(token: noOfferToken, text: "once"),
                                                  allowsAction: { true })
        precondition(noOffer?.outcome == .inserted && noOffer?.nextToken == nil
                     && noOfferEditor.token != nil && noOfferEditor.token != noOfferToken)
        retryGraph.verifyMisses = 1
        let retried = await retryEditor.receive(message(token: retryEditor.token!, text: "retry"),
                                                allowsAction: { true })
        precondition(retried?.outcome == .inserted && retryGraph.verifyCalls == 2
                     && retryGraph.writes.count == 1)

        refreshGateEditor.refresh(allowsAction: { false })
        precondition(refreshGateEditor.token == nil && !refreshGateEditor.hasFieldSelection)
        refreshFocusGraph.focused = .otherField
        refreshFocusEditor.refresh(allowsAction: { true })
        precondition(refreshFocusEditor.token == nil && !refreshFocusEditor.hasFieldSelection)
        refreshEpochGraph.epoch += 1
        precondition(refreshEpochEditor.token == nil)
        refreshEpochEditor.refresh(allowsAction: { true })
        precondition(!refreshEpochEditor.hasFieldSelection)

        let adoptGateGraph = TestAccessibility()
        let adoptGateEditor = adoptGateGraph.makeEditor()
        adoptGateEditor.adoptFocusedAfterPress(previous: .root, allowsAction: { false })
        precondition(!adoptGateEditor.hasFieldSelection && adoptGateGraph.boundTrack.isEmpty)

        let sameEditorGraph = TestAccessibility()
        let sameEditor = sameEditorGraph.makeEditor()
        sameEditorGraph.focused = .editor
        sameEditor.adoptFocusedAfterPress(previous: .textLeaf, fieldTap: UUID().uuidString.lowercased(),
                                          allowsAction: { true })
        try? await Task.sleep(for: .milliseconds(500))
        precondition(sameEditor.token == nil && !sameEditor.hasFieldSelection && sameEditorGraph.writes.isEmpty)

        print("Scoped field exact insertion, receipt, replay, secure/foreign targets and focus loss passed.")
    }

    static func message(token: String, text: String) -> StreamMessage {
        StreamMessage(kind: .scopedFieldEdit, timestamp: 0, isKeyframe: false,
                      payload: Wire.encode(ScopedFieldEdit(token: token, text: text)))
    }
}
