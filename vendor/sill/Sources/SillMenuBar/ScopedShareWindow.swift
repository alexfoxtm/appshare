import AppKit
import SillHostCore
import StreamProtocol
import SwiftUI

@MainActor
final class ScopedShareWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let approval = ScopedApproval()

    private var cancelRequest: (() -> Void)?

    init(coordinator: StreamCoordinator, recipient: ScopedRecipientChoice? = nil,
         decide: ((ScopedWindowChoice?) -> Void)? = nil) {
        window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        let content: AnyView
        if let recipient, let decide {
            cancelRequest = { decide(nil) }
            content = AnyView(RequestedWindowPicker(coordinator: coordinator, recipient: recipient,
                                                    share: { decide($0) }, cancel: { [weak self] in self?.close() }))
        } else {
            content = AnyView(ScopedSharePicker(coordinator: coordinator, approval: approval) {
                [weak self] in self?.window.close()
            })
        }
        let host = NSHostingController(rootView: content)
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        window.setContentSize(host.view.fittingSize)
        window.title = "Share One Window"
        AppShareAppearance.apply(to: window)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    var isShowing: Bool { window.isVisible }

    func close() { window.close() }

    func dismissRequest() {
        guard cancelRequest != nil else { return }
        cancelRequest = nil
        close()
    }

    func windowWillClose(_ notification: Notification) {
        approval.task?.cancel()
        let cancel = cancelRequest
        cancelRequest = nil
        cancel?()
    }
}

/// The requesting paired connection is fixed. A refresh clears the choice even if macOS
/// reused the old window number. The Mac must choose again from this exact snapshot.
private struct RequestedWindowPicker: View {
    let coordinator: StreamCoordinator
    let recipient: ScopedRecipientChoice
    let share: (ScopedWindowChoice) -> Void
    let cancel: () -> Void
    @State private var windows: [ScopedWindowChoice] = []
    @State private var selection: UInt32?
    @State private var accessNote: String?
    @State private var loading = true
    @State private var starting = false
    @State private var refresh = UUID()

    private var chosen: ScopedWindowChoice? { windows.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.lg) {
            VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
                Text("Share one window with this device?").font(.headline).accessibilityAddTraits(.isHeader)
                Text(verbatim: recipient.label).fixedSize(horizontal: false, vertical: true)
                Text("Closing the window ends sharing.")
                    .foregroundStyle(AppShareAppearance.secondary).fixedSize(horizontal: false, vertical: true)
            }
            AppShareAppearance.divider
            VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
                Text("Mac window").font(.headline)
                AppSharePopUp(placeholder: "Choose a window", choices: windows.map {
                    .init(value: $0.id, title: label($0), iconURL: $0.applicationURL)
                }, selection: $selection)
                .accessibilityLabel("Mac window")
                .disabled(loading || starting || windows.isEmpty)
                if let chosen {
                    ScrollView {
                        Text(verbatim: label(chosen)).frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(height: 54)
                } else if !loading && windows.isEmpty {
                    Text(accessNote ?? "Open a window, then click Refresh.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: AppShareDesign.Space.sm) {
                Button("Refresh") { selection = nil; loading = true; refresh = UUID() }
                    .appShareSecondaryAction().disabled(loading || starting)
                if loading || starting {
                    ProgressView().controlSize(.small).accessibilityLabel(starting ? "Starting share" : "Finding windows")
                }
                Spacer()
                Button("Cancel", action: cancel).appShareSecondaryAction().keyboardShortcut(.cancelAction)
                Button("Share Window") {
                    guard !starting, !loading, let chosen else { return }
                    starting = true
                    share(chosen)
                }
                .appShareBrandPrimaryAction()
                .disabled(loading || starting || chosen == nil)
            }
            .frame(minHeight: AppShareDesign.MinTarget.mac)
        }
        .controlSize(.large)
        .padding(AppShareDesign.Layout.windowPadding)
        .frame(width: 504)
        .tint(AppShareAppearance.control)
        .background(AppShareAppearance.canvas)
        .environment(\.colorScheme, .dark)
        .task(id: refresh) {
            let result = await coordinator.scopedWindowsCheckingAccess()
            guard !Task.isCancelled else { return }
            windows = result.windows
            accessNote = result.readiness.chooserNote
            loading = false
        }
    }

    private func label(_ choice: ScopedWindowChoice) -> String {
        let title = choice.info.title.isEmpty ? "Untitled Window" : choice.info.title
        return "\(choice.info.appName) — \(title) (#\(choice.id))"
    }
}

@MainActor
private final class ScopedApproval {
    var task: Task<Void, Never>?
}

/// Keeps a picker's choice across a refresh: only the exact choice still present survives.
/// The first look may preselect a sole choice; a later one never hands a vanished choice's
/// decision, and its options, to another.
enum PickerRetention {
    static func retained<Value: Hashable>(_ current: Value?, choices: [Value], firstLook: Bool) -> Value? {
        if let current, choices.contains(current) { return current }
        guard firstLook, current == nil, choices.count == 1 else { return nil }
        return choices[0]
    }
}

/// The options one share may request. Everything beyond pointer control belongs to a window
/// or a receiving device, so it is dropped when the destination changes.
struct ScopedShareGrants {
    var pointer = true
    var terminal = false
    var clipboard = false
    var microphone = false
    /// With the microphone: AppShare Microphone is the Mac's default input during this share (Mac-wide).
    var defaultInput = false
    /// The selected app's sound back to the receiving device, for voice chat.
    var appAudio = false

    mutating func resetOptional() {
        terminal = false
        clipboard = false
        microphone = false
        defaultInput = false
        appAudio = false
    }
}

/// The local window picker's menu text. A unique app and title keeps the compact
/// "App — Title"; same-app windows sharing a title are numbered by window ID (stable when the
/// catalog is reordered) and carry their size, so the Mac can tell them apart before sharing.
enum WindowChoiceLabels {
    struct Window: Hashable {
        let id: UInt32
        let app: String
        let title: String
        let width: Int
        let height: Int
    }

    struct Label: Equatable {
        let title: String
        /// Another window of the same app has this title.
        let ambiguous: Bool
    }

    static func displayTitle(_ title: String) -> String {
        title.isEmpty ? "Untitled Window" : title
    }

    static func make(_ windows: [Window]) -> [UInt32: Label] {
        let named = windows.map { (window: $0, title: displayTitle($0.title)) }
        var counts: [String: Int] = [:]
        for entry in named { counts["\(entry.window.app)\u{1F}\(entry.title)", default: 0] += 1 }
        var labels: [UInt32: Label] = [:]
        for entry in named {
            let collision = counts["\(entry.window.app)\u{1F}\(entry.title)", default: 0] > 1
            var title = "\(entry.window.app) — \(entry.title)"
            if collision {
                if entry.window.width > 0, entry.window.height > 0 {
                    title += " · \(entry.window.width)×\(entry.window.height)"
                }
                title += " (#\(entry.window.id))"
            }
            labels[entry.window.id] = Label(title: title, ambiguous: collision)
        }
        return labels
    }
}

/// Whether the Mac's Share One Window chooser may start a share, and what it says while another
/// one (a window share, Mirror or Virtual Desktop) is live. The chooser stays open across that
/// share's start and end, so this is read again on every look, never fixed when it opens.
enum ScopedShareAvailability {
    static let alreadySharing = "A share is already running. Stop it from the menu bar’s Stop Sharing, then try again."
    static let unavailable = "The window or device became unavailable. Refresh and check the selections."

    static func ready(window: Bool, recipient: Bool, sharing: Bool) -> Bool {
        window && recipient && !sharing
    }

    /// The warning to show: the live share's reason wins over any note this chooser kept.
    static func warning(sharing: Bool, failure: String?) -> String? {
        sharing ? alreadySharing : failure
    }

    /// What a click that did not start a share records. A refusal because a share is live keeps
    /// no note: the warning above already says why, and it must not outlive that share.
    static func refusal(sharing: Bool, lastNote: String?) -> String? {
        sharing ? nil : (lastNote ?? unavailable)
    }
}

private struct ScopedSharePicker: View {
    let coordinator: StreamCoordinator
    let approval: ScopedApproval
    let close: () -> Void
    @State private var windows: [ScopedWindowChoice] = []
    @State private var recipients: [ScopedRecipientChoice] = []
    @State private var windowID: UInt32?
    @State private var recipientID: ObjectIdentifier?
    @State private var grants = ScopedShareGrants()
    @State private var working = false
    /// This chooser's own last failure, never another share's note.
    @State private var failure: String?
    /// Whether a share is live now, read again while the chooser stays open.
    @State private var sharing = false
    /// Whether a recipient list has been read; only the first may preselect a sole device.
    @State private var loadedRecipients = false
    /// The live capture check the last Refresh ran (StreamCoordinator.scopedWindowsCheckingAccess).
    @State private var readiness: CaptureReadiness = .unchecked

    private var selectedWindow: ScopedWindowChoice? { windows.first { $0.id == windowID } }
    private var selectedRecipient: ScopedRecipientChoice? { recipients.first { $0.id == recipientID } }
    private var terminalWindow: Bool { selectedWindow?.info.bundleID == "com.googlecode.iterm2" }
    private var windowLabels: [UInt32: WindowChoiceLabels.Label] {
        WindowChoiceLabels.make(windows.map {
            WindowChoiceLabels.Window(id: $0.id, app: $0.info.appName, title: $0.info.title,
                                      width: $0.info.width, height: $0.info.height)
        })
    }
    /// A deliberate destination change drops the options the old device allowed.
    private var recipientSelection: Binding<ObjectIdentifier?> {
        Binding(get: { recipientID }, set: { picked in
            guard picked != recipientID else { return }
            grants.resetOptional()
            recipientID = picked
        })
    }

    var body: some View {
        ScopedShareLayout(readyToShare: ScopedShareAvailability.ready(window: selectedWindow != nil,
                                                                      recipient: selectedRecipient != nil,
                                                                      sharing: sharing),
                          windowCount: windows.count, recipientCount: recipients.count,
                          canUseTerminal: terminalWindow, canUseMicrophone: coordinator.scopedMicrophoneAvailable,
                          canRouteDefaultInput: coordinator.scopedDefaultInputAvailable,
                          canUseAppAudio: selectedRecipient.map { coordinator.scopedAppAudioAvailable(for: $0) } ?? false,
                          accessNote: readiness.chooserHint(recipientCount: recipients.count,
                                                           windowCount: windows.count),
                          grants: $grants, working: working,
                          failure: ScopedShareAvailability.warning(sharing: sharing, failure: failure),
                          refresh: { Task { await refresh() } },
                          cancel: { approval.task?.cancel(); close() }, share: share) {
            VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                AppSharePopUp(placeholder: "Choose a window",
                              choices: windows.map { .init(value: $0.id, title: label(for: $0), iconURL: $0.applicationURL) },
                              selection: $windowID)
                if let chosen = selectedWindow, windowLabels[chosen.id]?.ambiguous == true {
                    Text(verbatim: label(for: chosen))
                        .font(.caption)
                        .foregroundStyle(AppShareAppearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } recipient: {
            AppSharePopUp(placeholder: "Choose a paired device",
                          choices: recipients.map { .init(value: $0.id, title: $0.label) },
                          selection: recipientSelection)
        }
        .task { await refresh() }
        .task { await watchSharing() }
        .onDisappear { approval.task?.cancel() }
    }

    /// A share may start or end while this chooser is open (a paired device picks a window, starts
    /// Mirror or Virtual Desktop, or stops). Re-read it so Share Window follows without reopening.
    private func watchSharing() async {
        sharing = coordinator.sharingOneWindow
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let now = coordinator.sharingOneWindow
            // A share that starts replaces whatever this chooser last failed with; its warning
            // is the only reason to show, and nothing of it is left when it ends.
            if now, !sharing { failure = nil }
            sharing = now
        }
    }

    private func share() {
        guard let source = selectedWindow, let recipient = selectedRecipient else { return }
        // The tick may be a moment old: a share that just started refuses the click here, and
        // keeps no note of its own to show after that share ends.
        sharing = coordinator.sharingOneWindow
        guard !sharing else { failure = nil; return }
        working = true
        failure = nil
        let requested = grants
        let terminalAllowed = terminalWindow && requested.terminal
        approval.task = Task {
            let started = await coordinator.grantScopedWindow(source, to: recipient, pointer: requested.pointer,
                                                               terminal: terminalAllowed,
                                                               clipboard: requested.clipboard, microphone: requested.microphone,
                                                               appAudio: requested.appAudio && coordinator.scopedAppAudioAvailable(for: recipient),
                                                               defaultInput: requested.microphone && requested.defaultInput
                                                                   && coordinator.scopedDefaultInputAvailable)
            approval.task = nil
            working = false
            sharing = coordinator.sharingOneWindow
            if started { close() } else {
                failure = ScopedShareAvailability.refusal(sharing: sharing,
                                                          lastNote: coordinator.lastScopedWindowNote)
            }
        }
    }

    private func refresh() async {
        working = true
        // Refresh is the answer to the failure warning: a new look replaces the old reason, and a
        // later failed Share sets it again.
        failure = nil
        // A live ScreenCaptureKit check, so a false preflight alone does not hide windows macOS serves.
        let checked = await coordinator.scopedWindowsCheckingAccess()
        readiness = checked.readiness
        windows = checked.windows
        recipients = coordinator.scopedRecipients
        windowID = PickerRetention.retained(windowID, choices: windows.map(\.id), firstLook: false)
        let firstLook = !loadedRecipients
        loadedRecipients = true
        let kept = PickerRetention.retained(recipientID, choices: recipients.map(\.id), firstLook: firstLook)
        if kept != recipientID {
            grants.resetOptional()
            recipientID = kept
        }
        working = false
    }

    private func label(for choice: ScopedWindowChoice) -> String {
        windowLabels[choice.id]?.title
            ?? "\(choice.info.appName) — \(WindowChoiceLabels.displayTitle(choice.info.title))"
    }
}

private struct ScopedShareLayout<Source: View, Recipient: View>: View {
    let readyToShare: Bool
    let windowCount: Int
    let recipientCount: Int
    let canUseTerminal: Bool
    let canUseMicrophone: Bool
    var canRouteDefaultInput = false
    var canUseAppAudio = false
    /// The note under an empty list, from CaptureReadiness.chooserHint; nil keeps the generic hint.
    var accessNote: String? = nil
    @Binding var grants: ScopedShareGrants
    let working: Bool
    let failure: String?
    let refresh: () -> Void
    let cancel: () -> Void
    let share: () -> Void
    @ViewBuilder var source: Source
    @ViewBuilder var recipient: Recipient

    var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.lg) {
            route
            if recipientCount == 0 || windowCount == 0 {
                Text(accessNote ?? (recipientCount == 0
                     ? "Open this Mac on a paired device, then click Refresh."
                     : "Open a window and check Screen Recording in AppShare."))
                    .font(.callout)
                    .foregroundStyle(AppShareAppearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            AppShareAppearance.divider

            VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
                Text("Allow on the receiving device")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
                    Toggle("Click, scroll, and edit text in this window", isOn: $grants.pointer)
                    if grants.pointer {
                        Text("Keep the shared window frontmost on the Mac to edit a field from your device.")
                            .font(.callout)
                            .foregroundStyle(AppShareAppearance.secondary)
                            .padding(.leading, AppShareAppearance.checkboxTextInset)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Toggle("Type in this iTerm2 session", isOn: $grants.terminal)
                        .disabled(!canUseTerminal)
                        .help("Available for a window from iTerm2.")
                    Toggle("Exchange plain text with this Mac’s clipboard", isOn: $grants.clipboard)
                    Toggle("Use the device’s mic as AppShare Microphone", isOn: $grants.microphone)
                        .disabled(!canUseMicrophone)
                        .help("Requires AppShare Microphone and Use device microphones in Settings.")
                    if grants.microphone && canUseMicrophone {
                        Toggle("Also make it the Mac’s default input while sharing", isOn: $grants.defaultInput)
                            .disabled(!canRouteDefaultInput)
                            .padding(.leading, AppShareAppearance.checkboxTextInset)
                            .help("For apps that use the Mac’s default microphone, such as a voice chat button.")
                        Text("Apps using the Mac’s default microphone switch for this share. AppShare restores your previous input when sharing ends and keeps the current input during an active call.")
                            .font(.callout)
                            .foregroundStyle(AppShareAppearance.secondary)
                            .padding(.leading, AppShareAppearance.checkboxTextInset * 2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Toggle("Play this app’s sound on the device for voice chat", isOn: $grants.appAudio)
                        .disabled(!canUseAppAudio)
                        .help("Requires a receiving device whose AppShare supports voice chat.")
                    if grants.appAudio && canUseAppAudio {
                        Text("When this device turns on playback, it hears sound from the selected Mac app.")
                            .font(.callout)
                            .foregroundStyle(AppShareAppearance.secondary)
                            .padding(.leading, AppShareAppearance.checkboxTextInset)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(working)
            }

            if let failure { Warning(failure) }

            AppShareAppearance.divider

            // One control size for the whole action row, so Refresh, Cancel and Share Window share a
            // height (MinTarget.mac) and a centre line.
            HStack(spacing: AppShareDesign.Space.sm) {
                Button("Refresh", action: refresh).disabled(working)
                    .appShareSecondaryAction()
                if working {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Working")
                }
                Spacer()
                Button("Cancel", action: cancel)
                    .appShareSecondaryAction()
                    .keyboardShortcut(.cancelAction)
                Button(action: share) {
                    Text("Share Window")
                        .fontWeight(.semibold)
                }
                .appShareBrandPrimaryAction()
                .keyboardShortcut(.defaultAction)
                .disabled(working || !readyToShare)
            }
            .controlSize(.large)
            .frame(minHeight: AppShareDesign.MinTarget.mac)
        }
        .padding(AppShareDesign.Layout.windowPadding)
        .frame(width: 504)
        .tint(AppShareAppearance.control)
        .background(AppShareAppearance.canvas)
        .environment(\.colorScheme, .dark)
        .onChange(of: failure) { _, failure in
            // Share's work ends after the click: the warning appears while focus stays on the
            // button, so VoiceOver would not meet it.
            if let failure { AccessibilityNotification.Announcement(failure).post() }
        }
    }

    private var route: some View {
        // Glyph and both pop-ups share one centre line; the labels above the pop-ups don't move it.
        HStack(alignment: .appShareControlCenter, spacing: AppShareDesign.Space.md) {
            endpoint("Mac window", image: "macwindow") { source }
            Image(nsImage: StatusGlyph.brandMark)
                .resizable()
                .renderingMode(.template)
                .aspectRatio(contentMode: .fit)
                .frame(width: AppShareDesign.Layout.iconSlot + AppShareDesign.Space.sm,
                       height: AppShareDesign.Layout.iconSlot)
                .foregroundStyle(AppShareAppearance.ink)
                .accessibilityHidden(true)
            endpoint("Receiving device", image: "ipad.and.iphone") { recipient }
        }
        .padding(AppShareDesign.Space.md)
        .background(AppShareAppearance.surface, in: RoundedRectangle(cornerRadius: AppShareDesign.Layout.cardRadius))
        .overlay {
            RoundedRectangle(cornerRadius: AppShareDesign.Layout.cardRadius)
                .strokeBorder(AppShareAppearance.outline, lineWidth: AppShareDesign.Layout.hairline)
                .allowsHitTesting(false)
        }
        .controlSize(.large)
        .disabled(working)
    }

    private func endpoint<Control: View>(_ label: String, image: String, @ViewBuilder control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
            Label(label, systemImage: image)
                .font(.caption.weight(.medium))
                .foregroundStyle(AppShareAppearance.secondary)
                .accessibilityHidden(true)
            control()
                .labelsHidden()
                .accessibilityLabel(Text(label))
                .frame(maxWidth: .infinity)
                .alignmentGuide(.appShareControlCenter) { $0[VerticalAlignment.center] }
        }
        // minWidth 0 on both columns: they split the row equally, whatever their titles say.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

extension ScopedShareWindow {
    /// Renders the same native layout with disposable values and no running host.
    static func preview(ready: Bool, longLabels: Bool = false) -> some View {
        let titles: [AppSharePopUp<Int>.Choice] = longLabels
            ? [.init(value: 1, title: "iTerm2 — Localization and accessibility review — EAST"),
               .init(value: 2, title: "iTerm2 — Localization and accessibility review — WEST")]
            : [.init(value: 1, title: "iTerm2 — Review")]
        return ScopedShareLayout(readyToShare: ready, windowCount: titles.count, recipientCount: ready ? 1 : 0,
                          canUseTerminal: ready, canUseMicrophone: ready,
                          grants: .constant(ScopedShareGrants(pointer: ready, clipboard: ready)),
                          working: false, failure: nil, refresh: {}, cancel: {}, share: {}) {
            AppSharePopUp(placeholder: "Choose a window",
                          choices: ready ? titles : [],
                          selection: .constant(ready ? 1 : nil))
        } recipient: {
            AppSharePopUp(placeholder: "Choose a paired device",
                          choices: ready ? [.init(value: 1, title: longLabels
                              ? "Review device with a long name — Fold"
                              : "Review iPad")] : [],
                          selection: .constant(ready ? 1 : nil))
        }
    }
}

extension View {
    /// AppShare's primary action on the Mac with the brand fill: `action.primary` (Tide) under an
    /// `onAction` label (313 S1, design-tokens §4.3). Everything else matches `appSharePrimaryAction`,
    /// whose unavailable look it keeps while disabled.
    func appShareBrandPrimaryAction() -> some View {
        modifier(AppShareBrandPrimaryAction())
    }
}

private struct AppShareBrandPrimaryAction: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        if isEnabled {
            content.buttonStyle(.borderedProminent)
                .tint(AppShareAppearance.actionPrimary)
                .foregroundStyle(AppShareAppearance.onAction)
                .controlSize(.large)
        } else {
            content.appSharePrimaryAction()
        }
    }
}
