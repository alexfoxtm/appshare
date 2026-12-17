import Foundation

@main
enum ScopedFieldCheck {
    enum Node: Int {
        case root, editor, textLeaf, otherField, otherWindow, otherWindowField
        case foreignWindow, foreignField, passwordBox, secureChild
    }

    @MainActor
    final class TestAccessibility {
        typealias Editor = ScopedFieldEditor<Node>
        var focused: Node? = .otherField
        var epoch: UInt64 = 0
        var writes: [(Node, String)] = []
        var verified = true
        var canInsert = true
        var unavailableRole: Node?
        var collapsed: [Node] = []
        var boundTrack: [Node?] = []

        func makeEditor() -> Editor {
            Editor(window: .root, pid: 100, accessibility: .init(
                owner: { $0 == .foreignField || $0 == .foreignWindow ? 200 : 100 },
                parent: { node in
                    switch node {
                    case .editor, .otherField, .passwordBox: .root
                    case .textLeaf: .editor
                    case .otherWindowField: .otherWindow
                    case .foreignField: .foreignWindow
                    case .secureChild: .passwordBox
                    default: nil
                    }
                },
                isUnprotected: { $0 != .passwordBox },
                isEditor: {
                    guard $0 != self.unavailableRole else { return nil }
                    return [.editor, .otherField, .otherWindowField, .foreignField, .secureChild].contains($0)
                },
                focused: { self.focused },
                focus: {
                    self.focused = $0
                    self.epoch += 1
                    return true
                },
                focusEpoch: { self.epoch },
                writeMode: { _ in self.canInsert ? .selectedText(at: 0, previousLength: 0) : nil },
                write: {
                    self.writes.append(($0, $2))
                    return true
                },
                verified: { _, _, _ in self.verified },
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
        precondition(exceeded == nil)

        let graph = TestAccessibility()
        let editor = graph.makeEditor()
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

        for hit: Node in [.otherWindowField, .foreignField, .secureChild] {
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

        print("Scoped field exact insertion, receipt, replay, secure/foreign targets and focus loss passed.")
    }

    static func message(token: String, text: String) -> StreamMessage {
        StreamMessage(kind: .scopedFieldEdit, timestamp: 0, isKeyframe: false,
                      payload: Wire.encode(ScopedFieldEdit(token: token, text: text)))
    }
}
