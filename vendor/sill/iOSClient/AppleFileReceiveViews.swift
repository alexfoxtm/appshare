import SwiftUI
import UIKit
import StreamProtocol

/// A transfer stays visible over the picture while it receives. Files presents the save destination
/// only after verification and a separate tap.
struct IncomingFileCard: View {
    @ObservedObject var receiver: AppleFileReceiver
    let sender: String
    let save: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
            switch receiver.state {
            case .idle:
                EmptyView()
            case .offered(let offer, let id):
                label("Receive file from \(sender)?", offer: offer)
                actions("Accept", action: { receiver.accept(id) },
                        secondary: "Decline", secondaryAction: { receiver.decline(id) })
            case .receiving(let offer, let received):
                label("Receiving file", offer: offer)
                if offer.size > 0 {
                    ProgressView(value: Double(received), total: Double(offer.size))
                        .accessibilityLabel("File transfer progress")
                } else {
                    ProgressView().accessibilityLabel("Verifying file")
                }
                Button("Cancel Transfer", role: .cancel, action: receiver.cancel)
                    .frame(minHeight: AppShareDesign.MinTarget.ios)
            case .ready(let offer):
                label("File ready", offer: offer)
                actions("Save to Files…", action: save, secondary: "Discard", secondaryAction: receiver.cancel)
            case .notice(let message):
                Text(message)
                Button("Dismiss", action: receiver.dismissNotice)
                    .frame(minHeight: AppShareDesign.MinTarget.ios)
            }
        }
        .padding(AppShareDesign.Layout.gutter)
        .frame(maxWidth: 420, alignment: .leading)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: AppShareDesign.Layout.cardRadius))
        .foregroundStyle(Palette.text)
        .accessibilityElement(children: .contain)
    }

    private func label(_ title: String, offer: FileTransfer.Offer) -> some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
            Text(title).font(.headline)
            Text(offer.name)
                .lineLimit(2)
                .truncationMode(.middle)
                .accessibilityLabel(offer.name)
            Text(ByteCountFormatter.string(fromByteCount: Int64(offer.size), countStyle: .file))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func actions(_ title: String, action: @escaping () -> Void,
                         secondary: String, secondaryAction: @escaping () -> Void) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppShareDesign.Space.sm) { buttons(title, action, secondary, secondaryAction) }
            VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) { buttons(title, action, secondary, secondaryAction) }
        }
    }

    private func buttons(_ title: String, _ action: @escaping () -> Void,
                         _ secondary: String, _ secondaryAction: @escaping () -> Void) -> some View {
        Group {
            Button(action: action) { Text(title).frame(minHeight: AppShareDesign.MinTarget.ios) }
                .buttonStyle(.borderedProminent)
            Button(role: .cancel, action: secondaryAction) { Text(secondary).frame(minHeight: AppShareDesign.MinTarget.ios) }
                .buttonStyle(.bordered)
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
