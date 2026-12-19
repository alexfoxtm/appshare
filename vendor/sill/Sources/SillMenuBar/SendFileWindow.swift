import AppKit
import SillHostCore
import StreamProtocol
import SwiftUI

/// Coordinates choosing an exact paired capable recipient (when more than one is connected) and
/// opening a non-modal macOS `NSOpenPanel` to pick one regular file to send.
@MainActor
final class SendFileController: NSObject, NSWindowDelegate {
    private var chooserWindow: NSWindow?
    private weak var openPanel: NSOpenPanel?

    func present(coordinator: StreamCoordinator, onStarted: @escaping () -> Void) {
        guard !coordinator.fileTransferStatus.isActive else { return }
        if let panel = openPanel, panel.isVisible {
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
            return
        }
        if let window = chooserWindow, window.isVisible {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            return
        }
        let recipients = coordinator.fileTransferRecipients
        guard !recipients.isEmpty else { return }
        if recipients.count == 1 {
            openFilePanel(for: recipients[0], coordinator: coordinator, onStarted: onStarted)
            return
        }
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        let host = NSHostingController(rootView: SendFileRecipientPicker(
            coordinator: coordinator,
            cancel: { [weak self] in self?.closeChooser() },
            choose: { [weak self] recipient in
                self?.closeChooser()
                self?.openFilePanel(for: recipient, coordinator: coordinator, onStarted: onStarted)
            }
        ))
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        window.setContentSize(host.view.fittingSize)
        window.title = "Send File"
        AppShareAppearance.apply(to: window)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        chooserWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        closeChooser()
        openPanel?.cancel(nil)
        openPanel = nil
    }

    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === chooserWindow {
            chooserWindow = nil
        }
    }

    private func closeChooser() {
        let window = chooserWindow
        chooserWindow = nil
        window?.close()
    }

    private func openFilePanel(for recipient: ScopedRecipientChoice, coordinator: StreamCoordinator,
                               onStarted: @escaping () -> Void) {
        let parts = recipient.label.components(separatedBy: " · ")
        let name = StatusText.shortName(parts.first ?? recipient.label)
        let detail = parts.dropFirst().joined(separator: " · ")
        let panel = NSOpenPanel()
        panel.title = "Send File"
        panel.message = detail.isEmpty
            ? "Choose a file (up to 100 MB) to send to \(name)."
            : "Choose a file (up to 100 MB) to send to \(name) (\(detail))."
        panel.prompt = "Send"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        panel.treatsFilePackagesAsDirectories = false
        openPanel = panel
        NSApp.activate()
        panel.begin { [weak self, weak coordinator] response in
            MainActor.assumeIsolated {
                if self?.openPanel === panel { self?.openPanel = nil }
                guard response == .OK, let url = panel.url, let coordinator else { return }
                coordinator.startFileTransfer(fileURL: url, to: recipient)
                onStarted()
            }
        }
    }
}

private struct SendFileRecipientPicker: View {
    let coordinator: StreamCoordinator
    let cancel: () -> Void
    let choose: (ScopedRecipientChoice) -> Void

    @State private var recipients: [ScopedRecipientChoice] = []
    @State private var selectedID: ObjectIdentifier?
    /// Whether a list has been read; only the first may preselect a sole device.
    @State private var loaded = false
    /// Re-reads the list every second while the window stays open: a device that connects, says it
    /// receives files, or leaves changes it with no click (the status menu refreshes itself the same
    /// way while it shows). `.common` keeps its beat while the device pop-up is open.
    @State private var liveRefresh = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var selectedRecipient: ScopedRecipientChoice? {
        recipients.first { $0.id == selectedID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.lg) {
            VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                Label("Receiving device", systemImage: "ipad.and.iphone")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppShareAppearance.secondary)
                AppSharePopUp(
                    placeholder: "Choose a paired device",
                    choices: recipients.map { .init(value: $0.id, title: $0.label) },
                    selection: $selectedID
                )
                .labelsHidden()
                .accessibilityLabel(Text("Receiving device"))
                .frame(maxWidth: .infinity)
            }
            .padding(AppShareDesign.Space.md)
            .background(AppShareAppearance.surface, in: RoundedRectangle(cornerRadius: AppShareDesign.Layout.cardRadius))
            .overlay {
                RoundedRectangle(cornerRadius: AppShareDesign.Layout.cardRadius)
                    .strokeBorder(AppShareAppearance.outline, lineWidth: AppShareDesign.Layout.hairline)
                    .allowsHitTesting(false)
            }
            .controlSize(.large)

            if recipients.isEmpty {
                Text("Connect a paired device that supports file receiving.")
                    .font(.callout)
                    .foregroundStyle(AppShareAppearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            AppShareAppearance.divider

            HStack(spacing: AppShareDesign.Space.sm) {
                Button("Refresh", action: refresh)
                    .appShareSecondaryAction()
                Spacer()
                Button("Cancel", action: cancel)
                    .appShareSecondaryAction()
                    .keyboardShortcut(.cancelAction)
                Button {
                    if let recipient = selectedRecipient { choose(recipient) }
                } label: {
                    Text("Choose File…")
                        .fontWeight(.semibold)
                }
                .appSharePrimaryAction()
                .keyboardShortcut(.defaultAction)
                .disabled(selectedRecipient == nil)
            }
            .controlSize(.large)
            .frame(minHeight: AppShareDesign.MinTarget.mac)
        }
        .padding(AppShareDesign.Layout.windowPadding)
        .frame(width: 420)
        .tint(AppShareAppearance.control)
        .background(AppShareAppearance.canvas)
        .environment(\.colorScheme, .dark)
        .onAppear(perform: refresh)
        .onReceive(liveRefresh) { _ in refresh() }
    }

    /// Reads the recipients on opening, once a second while open, and from Refresh. Writes only what
    /// differs, so a second with no device change changes nothing.
    private func refresh() {
        let next = coordinator.fileTransferRecipients
        let firstLook = !loaded
        loaded = true
        let selection = PickerRetention.retained(selectedID, choices: next.map(\.id), firstLook: firstLook)
        guard next.map(\.id) != recipients.map(\.id) || next.map(\.label) != recipients.map(\.label)
                || selection != selectedID else { return }
        recipients = next
        selectedID = selection
    }
}
