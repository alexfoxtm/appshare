import SwiftUI
import UIKit
import StreamProtocol

private typealias D = AppShareDesign

/// A transfer stays visible over the picture while it receives. Files presents the save destination
/// only after verification and a separate tap.
///
/// S12: an offer, a transfer and a ready file are a C8 card at `radius.lg` (featured file icon, name in
/// `headline`, size in `mono`, the C13 bar with its percent in `mono`) with one primary; a done or failed
/// transfer is a C14 success or error banner with its words.
struct IncomingFileCard: View {
    @ObservedObject var receiver: AppleFileReceiver
    let sender: String
    let save: () -> Void

    var body: some View {
        Group {
            switch receiver.state {
            case .idle:
                EmptyView()
            case .notice(let message):
                AppShareBanner(message == AppleFileReceiver.savedNotice ? .success : .error, message: message) {
                    Button("Dismiss", action: receiver.dismissNotice)
                        .buttonStyle(AppShareButtonStyle(.tertiary, size: .sm))
                        .fixedSize()
                }
            case .offered(let offer, let id):
                card {
                    label("Receive file from \(sender)?", offer: offer)
                    actions("Accept", action: { receiver.accept(id) },
                            secondary: "Decline", secondaryAction: { receiver.decline(id) })
                }
            case .receiving(let offer, let received):
                card {
                    label("Receiving file", offer: offer)
                    if offer.size > 0 {
                        progress(Double(received) / Double(offer.size))
                    } else {
                        ProgressView()
                            .tint(Color(hex: D.Fg.secondary))
                            .accessibilityLabel("Verifying file")
                    }
                    HStack {
                        Spacer(minLength: 0)
                        Button("Cancel Transfer", role: .cancel, action: receiver.cancel)
                            .buttonStyle(AppShareButtonStyle(.secondary))
                    }
                }
            case .ready(let offer):
                card {
                    label("File ready", offer: offer)
                    actions("Save to Files…", action: save, secondary: "Discard", secondaryAction: receiver.cancel)
                }
            }
        }
        .frame(maxWidth: 420, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    /// C8 at `radius.lg`: `bg.surface`, a `border.primary` hairline over the picture, `lg` padding.
    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: D.Radius.lg, style: .continuous)
        return VStack(alignment: .leading, spacing: D.Space.md) { content() }
            .padding(D.Space.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color(hex: D.Bg.surface)))
            .overlay(shape.strokeBorder(Color(hex: D.Border.primary), lineWidth: D.Layout.hairline))
    }

    private func label(_ title: String, offer: FileTransfer.Offer) -> some View {
        HStack(alignment: .top, spacing: D.Layout.iconGap) {
            AppShareFeaturedIcon("doc", size: .sm)
            VStack(alignment: .leading, spacing: D.Layout.lineGap) {
                Text(title)
                    .font(.appShare(.callout))
                    .foregroundStyle(Color(hex: D.Text.secondary))
                Text(offer.name)
                    .font(.appShare(.headline))
                    .foregroundStyle(Color(hex: D.Text.primary))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .accessibilityLabel(offer.name)
                Text(ByteCountFormatter.string(fromByteCount: Int64(offer.size), countStyle: .file))
                    .font(.appShare(.caption).monospaced())
                    .foregroundStyle(Color(hex: D.Text.secondary))
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// C13 determinate with its percent in `mono`; VoiceOver reads the bar's own label and value.
    private func progress(_ fraction: Double) -> some View {
        HStack(spacing: D.Space.md) {
            AppShareProgressBar(value: fraction, label: "File transfer progress")
            Text(min(max(fraction, 0), 1), format: .percent.precision(.fractionLength(0)))
                .font(.appShare(.mono).monospacedDigit())
                .foregroundStyle(Color(hex: D.Text.secondary))
                .accessibilityHidden(true)
        }
    }

    /// Secondary then the one primary, trailing; stacked with the primary first when they do not fit.
    private func actions(_ title: String, action: @escaping () -> Void,
                         secondary: String, secondaryAction: @escaping () -> Void) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: D.Space.sm) {
                Spacer(minLength: 0)
                Button(secondary, role: .cancel, action: secondaryAction)
                    .buttonStyle(AppShareButtonStyle(.secondary))
                Button(title, action: action)
                    .buttonStyle(AppShareButtonStyle(.primary))
            }
            VStack(spacing: D.Space.sm) {
                Button(title, action: action)
                    .buttonStyle(AppShareButtonStyle(.primary, fullWidth: true))
                Button(secondary, role: .cancel, action: secondaryAction)
                    .buttonStyle(AppShareButtonStyle(.secondary, fullWidth: true))
            }
        }
    }
}

struct AppleFileExportSheet: ViewModifier {
    @ObservedObject var receiver: AppleFileReceiver

    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { receiver.export }, set: { newValue in
            if newValue == nil, let request = receiver.export {
                receiver.endExport(request, saved: false)
            }
        })) { request in
            FileExportPicker(url: request.url) { saved in receiver.endExport(request, saved: saved) }
                .interactiveDismissDisabled()
        }
    }
}

private struct FileExportPicker: UIViewControllerRepresentable {
    let url: URL
    let completed: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completed: completed) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let completed: (Bool) -> Void
        init(completed: @escaping (Bool) -> Void) { self.completed = completed }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            completed(!urls.isEmpty)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { completed(false) }
    }
}
