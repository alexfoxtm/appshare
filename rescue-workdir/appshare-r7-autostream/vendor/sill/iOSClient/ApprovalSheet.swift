import ApprovalCore
import StreamProtocol
import SwiftUI

/// The phone's sheet. "Use Mac Password" declines. AppShare does not type the Mac password.
/// ContentView presents it while the stream screen is not up. StreamScreen presents it over the picture.
struct ApprovalSheet: View {
    let comparison: String
    let onApprove: () -> Void
    let onDecline: () -> Void

    var body: some View {
        // As tall as the prompt needs while it fits; when it cannot (landscape, large text) the
        // whole prompt scrolls, so the comparison and both choices are still reached in order.
        ViewThatFits(in: .vertical) {
            prompt
            ScrollView(.vertical) { prompt }
        }
        .background(Color(hex: AppShareDesign.Neutral.canvas))
    }

    private var prompt: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.lg) {
            Text("Approve sudo")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Color(hex: AppShareDesign.Neutral.text))
            Text(comparison)
                .font(.system(size: 32, weight: .regular, design: .monospaced))
                .foregroundStyle(Color(hex: AppShareDesign.Neutral.text))
                .frame(maxWidth: .infinity)
            Text("Match this code on the Mac. AppShare does not type the Mac password.")
                .font(.body)
                .foregroundStyle(Color(hex: AppShareDesign.Neutral.supporting))
            Button("Approve with Face ID", action: onApprove)
                .buttonStyle(AppShareButtonStyle(.primary, size: .lg, fullWidth: true))
            Button("Use Mac Password", action: onDecline)
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity, minHeight: AppShareDesign.MinTarget.ios)
        }
        .padding(AppShareDesign.Space.xl)
    }
}
