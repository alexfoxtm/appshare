import AppKit
import SillHostCore
import StreamProtocol
import SwiftUI

/// The Mac's one prompt for a dedicated Terminal request (TerminalConsentDecision). A separate
/// native window, not a mirror or window-picker sheet: its three actions are Deny (the default),
/// Allow Once for this exact request, and a visible Stop that also ends held Terminal access.
@MainActor
final class TerminalConsentWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private var decide: ((TerminalConsentDecision) -> Void)?

    init(deviceName: String, decide: @escaping (TerminalConsentDecision) -> Void) {
        window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        self.decide = decide
        super.init()
        let content = TerminalConsentPrompt(
            deviceName: deviceName,
            allow: { [weak self] in self?.answer(.allowOnce) },
            deny: { [weak self] in self?.answer(.deny) },
            stop: { [weak self] in self?.answer(.stop) }
        )
        let host = NSHostingController(rootView: content)
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        window.setContentSize(host.view.fittingSize)
        window.title = "Terminal Access"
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

    /// The request or its grant went away: close without answering again.
    func dismissRequest() {
        guard decide != nil else { return }
        decide = nil
        close()
    }

    func windowWillClose(_ notification: Notification) {
        // Closing the window is a denial, the default. The window is already going away, so
        // answer without asking it to close again.
        guard let decide else { return }
        self.decide = nil
        decide(.deny)
    }

    private func answer(_ decision: TerminalConsentDecision) {
        guard let decide else { return }
        self.decide = nil
        decide(decision)
        if window.isVisible { window.close() }
    }
}

private struct TerminalConsentPrompt: View {
    let deviceName: String
    let allow: () -> Void
    let deny: () -> Void
    let stop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.lg) {
            HStack(alignment: .top, spacing: AppShareDesign.Space.md) {
                Image(systemName: "terminal")
                    .font(.system(size: 26))
                    .foregroundStyle(AppShareAppearance.ink)
                    .frame(width: AppShareDesign.Layout.iconSlot)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
                    Text("Allow Terminal access?").font(.headline).accessibilityAddTraits(.isHeader)
                    Text(verbatim: deviceName)
                        .font(.callout)
                        .foregroundStyle(AppShareAppearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("This device would get a Terminal on this Mac, running commands as \(NSUserName()). It could read files and change anything your account can. Allow it only if you started this request.")
                .fixedSize(horizontal: false, vertical: true)
            Text("If you do nothing, this request expires in one minute.")
                .font(.callout)
                .foregroundStyle(AppShareAppearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            AppShareAppearance.divider
            HStack(spacing: AppShareDesign.Space.sm) {
                // Deny is the default action, in look as well as the Return key.
                Button("Deny", action: deny)
                    .appShareBrandPrimaryAction()
                    .keyboardShortcut(.defaultAction)
                Button("Stop", action: stop)
                    .appShareSecondaryAction()
                    .help("Refuse this request and end any Terminal access this device holds.")
                Spacer()
                Button("Allow Once", action: allow)
                    .appShareSecondaryAction()
            }
            .frame(minHeight: AppShareDesign.MinTarget.mac)
        }
        .controlSize(.large)
        .padding(AppShareDesign.Layout.windowPadding)
        .frame(width: 504)
        .tint(AppShareAppearance.control)
        .background(AppShareAppearance.canvas)
        .environment(\.colorScheme, .dark)
    }
}
