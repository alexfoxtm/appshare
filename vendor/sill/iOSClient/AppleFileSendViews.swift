import StreamProtocol
import SwiftUI

struct AppleFileSendChip: View {
    @ObservedObject var sender: AppleFileSender

    var body: some View {
        let generation = sender.generation
        VStack(alignment: .leading, spacing: 0) {
            Text(sender.status ?? "").font(.subheadline).lineLimit(2)
            HStack(spacing: 8) {
                if sender.saved { action(sender.copyTitle, generation, sender.copy) }
                if sender.needsConfirmation { action("Send", generation, sender.confirm) }
                action(sender.busy ? "Cancel" : "Dismiss", generation, sender.dismiss)
            }
        }
        .padding(.horizontal, 12).padding(.top, 8)
        .foregroundStyle(Palette.text)
        .background(Palette.control, in: RoundedRectangle(cornerRadius: 12))
    }

    private func action(_ title: String, _ generation: UUID, _ run: @escaping () -> Void) -> some View {
        Button {
            if generation == sender.generation { run() }
        } label: {
            Text(title).frame(minWidth: CGFloat(AppShareDesign.MinTarget.ios), minHeight: CGFloat(AppShareDesign.MinTarget.ios))
        }
    }
}
