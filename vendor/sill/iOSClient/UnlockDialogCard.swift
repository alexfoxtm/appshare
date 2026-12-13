import StreamProtocol
import SwiftUI

/// The shared app's Mac unlock card, drawn from the titles the card already has. Typing goes to that card's
/// password field. Nothing typed is kept in this view.
struct UnlockDialogCard: View {
    let dialog: UnlockDialog
    let press: (UnlockDialog.Button) -> Void
    let send: (InputEvent) -> Void
    let canSend: () -> Bool
    let inputGrantToken: () -> String?

    @State private var typing = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(dialog.prompt ?? "")
                .font(.subheadline)
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if dialog.passwordField == true {
                if typing, let target = dialog.target {
                    ScopedFieldKeyboardInput(secure: true, grantToken: target, canSend: canSend,
                                             inputGrantToken: inputGrantToken, send: send,
                                             dismissed: { typing = false })
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else {
                    Button("Type password") { typing = true }
                        .buttonStyle(.plain)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Palette.text)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Palette.control, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHint("Types into the password field on the Mac")
                }
            }
            if let title = dialog.useMacPassword {
                action(title, button: .useMacPassword, primary: true)
            }
            if let title = dialog.cancel {
                action(title, button: .cancel, primary: false)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    private func action(_ title: String, button: UnlockDialog.Button, primary: Bool) -> some View {
        Button(title) { press(button) }
            .buttonStyle(.plain)
            .font(.body.weight(.semibold))
            .foregroundStyle(primary ? Color(hex: AppShareDesign.Neutral.onAction) : Palette.text)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(primary ? Color(hex: AppShareDesign.Action.primary) : Palette.control, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityHint("Acts on the Mac dialog")
    }
}
