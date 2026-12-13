import StreamProtocol
import SwiftUI

/// Phone → Mac send (S12): a C14 chip with the C13 determinate bar while it prepares and sends; a
/// success banner with the saved folder's words once the Mac has it; an error banner with the words of
/// the failure. Every action is a link or tertiary, so the chip never adds a primary over the picture.
struct AppleFileSendChip: View {
    @ObservedObject var sender: AppleFileSender

    var body: some View {
        let generation = sender.generation
        let status = sender.status ?? ""
        Group {
            if sender.failed {
                AppShareBanner(.error, message: status) {
                    action("Dismiss", generation, sender.dismiss, .tertiary)
                }
            } else if sender.saved {
                AppShareBanner(.success, message: status) {
                    action(sender.copyTitle, generation, sender.copy, .tertiary)
                    action("Dismiss", generation, sender.dismiss, .tertiary)
                }
            } else {
                AppShareChip(systemImage: "arrow.up.doc", label: status, progress: sender.progress) {
                    if sender.needsConfirmation { action("Send", generation, sender.confirm, .link) }
                    action(sender.busy ? "Cancel" : "Dismiss", generation, sender.dismiss, .link)
                }
            }
        }
        .lineLimit(4)
    }

    private func action(_ title: String, _ generation: UUID, _ run: @escaping () -> Void,
                        _ hierarchy: AppShareButtonStyle.Hierarchy) -> some View {
        Button(title) {
            if generation == sender.generation { run() }
        }
        .buttonStyle(AppShareButtonStyle(hierarchy, size: .sm))
        .fixedSize()
    }
}
