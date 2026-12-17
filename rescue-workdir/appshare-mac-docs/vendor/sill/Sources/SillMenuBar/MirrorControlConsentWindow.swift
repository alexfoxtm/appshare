import AppKit
import StreamProtocol
import SwiftUI

/// The Mac's own one-time question before a paired device may control a whole display.
///
/// Local only: while it is up no input scope exists, so nothing the device sends can answer it,
/// and its buttons are ordinary AppKit controls. Default is Deny (Return and Escape both deny),
/// and Allow is once: a stop, a pause, a background, a display change or a disconnect ends it.
@MainActor
final class MirrorControlConsentWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private var decide: ((Bool) -> Void)?
    private var decided = false

    init(device: String, display: String, decide: @escaping (Bool) -> Void) {
        window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        self.decide = decide
        super.init()
        let host = NSHostingController(rootView: MirrorControlConsentView(
            device: device, display: display,
            allow: { [weak self] in self?.answer(true) },
            deny: { [weak self] in self?.answer(false) }))
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        window.setContentSize(host.view.fittingSize)
        window.title = "Allow Control?"
        AppShareAppearance.apply(to: window)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.standardWindowButton(.zoomButton)?.isHidden = true
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func dismissRequest() { window.close() }

    private func answer(_ allow: Bool) {
        guard !decided else { return }
        decided = true
        let decide = self.decide
        self.decide = nil
        window.close()
        decide?(allow)
    }

    func windowWillClose(_ notification: Notification) {
        // Closing without an answer is a denial, never an implicit grant.
        guard !decided else { return }
        decided = true
        let decide = self.decide
        self.decide = nil
        decide?(false)
    }
}

private struct MirrorControlConsentView: View {
    let device: String
    let display: String
    let allow: () -> Void
    let deny: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.lg) {
            VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
                Text("Allow control of this Mac?").font(.headline).accessibilityAddTraits(.isHeader)
                Text(verbatim: device).fixedSize(horizontal: false, vertical: true)
                Text("This device asks to use your mouse and keyboard on \(display). It can click, scroll, type and press keys as you. You can stop control at any time.")
                    .foregroundStyle(AppShareAppearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            AppShareAppearance.divider
            Text("Only allow this if you recognize the device. Allow Once lasts until you stop it, the device disconnects, or this display stops sharing. Viewing continues either way.")
                .font(.callout)
                .foregroundStyle(AppShareAppearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: AppShareDesign.Space.sm) {
                Spacer()
                Button("Don’t Allow", action: deny)
                    .appShareSecondaryAction()
                    .keyboardShortcut(.defaultAction)
                Button("Allow Once", action: allow)
                    .appShareBrandPrimaryAction()
            }
            .frame(minHeight: AppShareDesign.MinTarget.mac)
        }
        .controlSize(.large)
        .padding(AppShareDesign.Layout.windowPadding)
        .frame(width: 460)
        .tint(AppShareAppearance.control)
        .background(AppShareAppearance.canvas)
        .environment(\.colorScheme, .dark)
        .onExitCommand(perform: deny)
    }
}
