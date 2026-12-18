import AppKit
import SillHostCore
import StreamProtocol
import SwiftUI

@MainActor
final class ScopedShareWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let approval = ScopedApproval()

    init(coordinator: StreamCoordinator) {
        window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        let host = NSHostingController(rootView: ScopedSharePicker(coordinator: coordinator, approval: approval) {
            [weak self] in self?.window.close()
        })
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

    func windowWillClose(_ notification: Notification) {
        approval.task?.cancel()
    }
}

@MainActor
private final class ScopedApproval {
    var task: Task<Void, Never>?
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
    @State private var failed = false
    /// The live capture check the last Refresh ran (StreamCoordinator.scopedWindowsCheckingAccess).
    @State private var readiness: CaptureReadiness = .unchecked

    private var selectedWindow: ScopedWindowChoice? { windows.first { $0.id == windowID } }
    private var selectedRecipient: ScopedRecipientChoice? { recipients.first { $0.id == recipientID } }
    private var terminalWindow: Bool { selectedWindow?.info.bundleID == "com.googlecode.iterm2" }

    var body: some View {
        ScopedShareLayout(readyToShare: selectedWindow != nil && selectedRecipient != nil,
                          windowCount: windows.count, recipientCount: recipients.count,
                          canUseTerminal: terminalWindow, canUseMicrophone: coordinator.scopedMicrophoneAvailable,
                          canRouteDefaultInput: coordinator.scopedDefaultInputAvailable,
                          canUseAppAudio: selectedRecipient.map { coordinator.scopedAppAudioAvailable(for: $0) } ?? false,
                          accessNote: readiness.detail,
                          grants: $grants, working: working,
                          failure: failed ? coordinator.scopedWindowNote ?? "The window or device became unavailable. Refresh and check the selections." : nil,
                          refresh: { Task { await refresh() } },
                          cancel: { approval.task?.cancel(); close() }, share: share) {
            AppSharePopUp(placeholder: "Choose a window",
                          choices: windows.map { .init(value: $0.id, title: label(for: $0), iconURL: $0.applicationURL) },
                          selection: $windowID)
        } recipient: {
            AppSharePopUp(placeholder: "Choose a paired device",
                          choices: recipients.map { .init(value: $0.id, title: $0.label) },
                          selection: $recipientID)
        }
        .task { await refresh() }
        .onDisappear { approval.task?.cancel() }
    }

    private func share() {
        guard let source = selectedWindow, let recipient = selectedRecipient else { return }
        working = true
        failed = false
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
            if started { close() } else { failed = true }
        }
    }

    private func refresh() async {
        working = true
        failed = false
        // A live ScreenCaptureKit check, so a false preflight alone does not hide windows macOS serves.
        let checked = await coordinator.scopedWindowsCheckingAccess()
        readiness = checked.readiness
        windows = checked.windows
        recipients = coordinator.scopedRecipients
        if selectedWindow == nil { windowID = nil }
        if selectedRecipient == nil { recipientID = recipients.count == 1 ? recipients[0].id : nil }
        working = false
    }

    private func label(for choice: ScopedWindowChoice) -> String {
        let title = choice.info.title.isEmpty ? "Untitled Window" : choice.info.title
        return "\(choice.info.appName) — \(title)"
    }
}


private struct ScopedShareGrants {
    var pointer = true
    var terminal = false
    var clipboard = false
    var microphone = false
    /// With the microphone: AppShare Microphone is the Mac's default input during this share (Mac-wide).
    var defaultInput = false
    /// The selected app's sound back to the receiving device, for voice chat.
    var appAudio = false
}

private struct ScopedShareLayout<Source: View, Recipient: View>: View {
    let readyToShare: Bool
    let windowCount: Int
    let recipientCount: Int
    let canUseTerminal: Bool
    let canUseMicrophone: Bool
    var canRouteDefaultInput = false
    var canUseAppAudio = false
    /// Why no window is listed, from the live capture check; nil keeps the generic hint.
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
                Text(recipientCount == 0
                     ? "Open this Mac on a paired device, then click Refresh."
                     : accessNote ?? "Open a window and check Screen Recording in AppShare.")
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
                .appSharePrimaryAction()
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
