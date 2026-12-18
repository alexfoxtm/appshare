import ApprovalCore
import StreamProtocol
import SwiftUI

/// The phone's sheet. "Use Mac Password" declines. AppShare does not type the Mac password.
/// ContentView presents it while the stream screen is not up. StreamScreen presents it over the picture.
struct ApprovalSheet: View {
    let comparison: String
    let onApprove: () -> Void
    let onDecline: () -> Void
    /// VoiceOver starts on the heading, as PairingOverlay's title does.
    @AccessibilityFocusState private var titleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.lg) {
            Text("Approve sudo")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Color(hex: AppShareDesign.Neutral.text))
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($titleFocused)
            Text(comparison)
                .font(.system(size: 32, weight: .regular, design: .monospaced))
                .foregroundStyle(Color(hex: AppShareDesign.Neutral.text))
                .frame(maxWidth: .infinity)
            Text("Match this code on the Mac. AppShare does not type the Mac password.")
                .font(.body)
                .foregroundStyle(Color(hex: AppShareDesign.Neutral.supporting))
            Button("Approve with Face ID", action: onApprove)
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity, minHeight: AppShareDesign.MinTarget.ios)
            Button("Use Mac Password", action: onDecline)
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity, minHeight: AppShareDesign.MinTarget.ios)
        }
        .padding(AppShareDesign.Space.xl)
        .background(Color(hex: AppShareDesign.Neutral.canvas))
        .onAppear { titleFocused = true }
    }
}

/// Keeps the approval comparison and both choices together on one page clear of the Duo's active
/// fold (`DuoPosture.overlayPage`). The closed cover has no fold, so the page is its whole window
/// and the sheet stays one card.
private struct ApprovalPageModifier: ViewModifier {
    @Environment(\.duoEnvironment) private var duoEnvironment

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            let page = DuoPosture.read(geometry, duoEnvironment).overlayPage(in: geometry.size)
            if !page.isEmpty {
                content
                    .frame(width: page.width, height: page.height)
                    .clipped()
                    .position(x: page.midX, y: page.midY)
            }
        }
    }
}

extension View {
    func approvalPage() -> some View {
        modifier(ApprovalPageModifier())
    }
}

/// Keeps the approval comparison and both choices together on one page clear of the Duo's active
/// fold (`DuoPosture.overlayPage`). The closed cover has no fold, so the page is its whole window
/// and the sheet stays one card.
private struct ApprovalPageModifier: ViewModifier {
    @Environment(\.duoEnvironment) private var duoEnvironment

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            let page = DuoPosture.read(geometry, duoEnvironment).overlayPage(in: geometry.size)
            if !page.isEmpty {
                content
                    .frame(width: page.width, height: page.height)
                    .clipped()
                    .position(x: page.midX, y: page.midY)
            }
        }
    }
}

extension View {
    func approvalPage() -> some View {
        modifier(ApprovalPageModifier())
    }
}
