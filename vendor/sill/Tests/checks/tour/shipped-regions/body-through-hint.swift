{
        streamBody
            .fileImporter(isPresented: $fileSender.picking, allowedContentTypes: [.item]) { [generation = fileSender.generation] result in
                fileSender.picked(result, generation: generation)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
                fileSender.restartReceiptClock()
            }
            .tint(Palette.accent)
            .accessibilityHidden(client.hostScopedWindow && scenePhase != .active)
            .overlay {
                if client.hostScopedWindow && scenePhase != .active {
                    Color.black.ignoresSafeArea().accessibilityHidden(true)
                }
            }
            .overlay(alignment: .top) {
                if scopedFieldKeyboard, canFocusScopedField, let hint = client.scopedFieldFocus {
                    ScopedFieldKeyboardInput(secure: hint.state != .text,
                                             grantToken: "\(hint.scope):\(hint.seq)",
                                             canSend: {
                                                 canFocusScopedField && scopedFieldKeyboard
                                                     && client.scopedFieldFocus == hint && client.liveInputGrantToken != nil
                                             },
                                             inputGrantToken: { client.liveInputGrantToken },
                                             send: { client.sendFocusedFieldInput($0, hint: hint, manual: hint.state == .none) },
                                             dismissed: {
                                                 if client.scopedFieldFocus == hint { scopedFieldKeyboard = false }
                                             })
                        .id(hint.scope + ":" + String(hint.seq))
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .top) {
                if let target = client.inlineFieldTarget, client.inlineFieldCanEdit, !client.scopedSecureFocused, client.macTerminal == nil {
                    InlineFieldInput(wantsKeyboard: inlineFieldKeyboard, canFocus: canFocusInlineField,
                                     multiline: client.inlineFieldMultiline,
                                     backspaceEnabled: client.inlineFieldBackspaceEnabled,
                                     submitEnabled: client.inlineFieldSubmitEnabled,
                                     literalInput: client.inlineFieldLiteralInput,
                                     commit: { client.commitInlineFieldText($0, into: target, deletingBeforeSegment: $1, submitting: $2) },
                                     dismissed: { if client.inlineFieldTarget == target { inlineFieldKeyboard = false } })
                        .id(target)
                        .frame(width: 120, height: 48)
                        .padding(.top, 64)
                }
            }
            .overlay(alignment: .top) {
                let terminalUnavailable = client.terminalInputUnavailable
                let message = terminalUnavailable
                    ? "iTerm2 keyboard unavailable. Reopen the share. On the Mac, check iTerm2’s Python API and AppShare’s Automation permission."
                    : (fieldInsertionMessage ?? client.sessionInputNotice)
                if let message, scenePhase == .active, !settingsOpen, client.macTerminal == nil {
                    HStack(spacing: 12) {
                        Text(message).font(.callout)
                        if !terminalUnavailable {
                            Button("Dismiss", systemImage: "xmark") {
                                fieldInsertionMessage = nil
                                client.sessionInputNotice = nil
                            }
                                .labelStyle(.iconOnly)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Palette.control, in: RoundedRectangle(cornerRadius: 12))
                    .padding()
                }
            }
            .overlay { incomingFileNotice }
            .sheet(item: $composerTarget) { target in
                composer(for: target)
            }
            .sheet(isPresented: $appleUpdatePresented, onDismiss: client.dismissAppleUpdate) {
                AppleViewerUpdateSheet(client: client)
                    .presentationDetents([.medium])
            }
            .sheet(isPresented: $windowPickerPresented, onDismiss: {
                if windowPickerSheetShowing { client.closeWindowPicker() }
                windowPickerSheetShowing = false
            }) {
                ScopedWindowPicker(client: client) { windowPickerPresented = false }
                    .modifier(ScopedPickerPresentation())
                    .presentationBackground(Palette.panel)
                    .onAppear { windowPickerSheetShowing = true }
            }
            .onChange(of: client.windowPicker == nil) { _, unavailable in
                if unavailable { windowPickerPresented = false }
            }
            .onChange(of: client.showsInlineAppPicker) { _, showing in
                if showing { windowPickerPresented = false }
            }
            .alert("App Unavailable", isPresented: Binding(
                get: { client.windowPickerProblem != nil },
                set: { if !$0 { client.windowPickerProblem = nil } }
            )) {
                Button("OK") { client.windowPickerProblem = nil }
            } message: {
                Text(client.windowPickerProblem ?? "")
            }
            .alert("Disconnect from the Mac?", isPresented: Binding(
                get: { confirmDisconnect },
                set: { if !$0 { disconnectOwner = nil } }
            ), presenting: disconnectOwner) { owner in
                Button("Disconnect", role: .destructive) {
                    if client.connection === owner { client.disconnect() }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Quit Shared App?", isPresented: Binding(
                get: { client.quitSharedAppConfirmationID != nil },
                // SwiftUI can write false before invoking the selected button. The button or a
                // session invalidation owns dismissal of the captured confirmation.
                set: { _ in }
            ), presenting: client.quitSharedAppConfirmationID) { id in
                Button("Quit App", role: .destructive) { client.confirmQuitSharedApp(id: id) }
                Button("Cancel", role: .cancel) { client.dismissQuitSharedApp() }
            } message: { _ in
                Text("Quitting can close all windows of the shared app. You may need to answer a save prompt on the Mac.")
            }
            .alert("Terminal", isPresented: Binding(
                get: { client.macTerminalNotice != nil },
                set: { if !$0 { client.macTerminalNotice = nil } }
            )) {
                Button("OK") { client.macTerminalNotice = nil }
            } message: {
                Text(client.macTerminalNotice ?? "")
            }
            .onChange(of: client.scopedFieldInsertion) { _, attempt in
                guard let attempt else { return }
                guard let outcome = attempt.outcome else { fieldInsertionMessage = nil; return }
                fieldInsertionMessage = Self.fieldMessage(outcome)
                AccessibilityNotification.Announcement(Self.fieldMessage(outcome)).post()
                if outcome == .inserted, composerTarget == .field(attempt.target) {
                    composerTarget = nil
                }
            }
            .onChange(of: client.inlineFieldIssue) { _, issue in
                fieldInsertionMessage = issue?.rawValue
                if let issue { AccessibilityNotification.Announcement(issue.rawValue).post() }
            }
            .onChange(of: client.inlineFieldTarget) { _, target in
                inlineFieldKeyboard = false
                guard target != nil, pictureReady, canFocusInlineField else { return }
                overlay.setKeyboard(shown: false)
                inlineFieldKeyboard = true
            }
            .onChange(of: canFocusInlineField) { _, canFocus in
                if !canFocus { inlineFieldKeyboard = false }
            }
            .onChange(of: canFocusScopedField, initial: true) { _, allowed in
                scopedFieldKeyboard = allowed && client.scopedFieldFocus.map { $0.state != .none } == true
            }
            .onChange(of: client.scopedFieldFocus) { _, hint in
                if hint?.state == .secure, case .field = composerTarget { composerTarget = nil }
                scopedFieldKeyboard = canFocusScopedField && hint.map { $0.state != .none } == true
            }