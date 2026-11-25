import SwiftUI
import AVFoundation
import VisionKit
import StreamProtocol

/// The embedded code scanner (docs/remote-access-plan.md §7.7, §7.10): VisionKit's
/// DataScannerViewController in the card's viewfinder, never a presentation. It reads QR codes; a
/// appshare://pair link goes to `onLink`, anything else shows "That’s not an AppShare code." under the
/// viewfinder for 2 s. The person chose to point the camera, so there is no confirmation step.
/// A link arrives each time the scanner finds the code (again, when a scanner is shown anew with
/// the code in view) and each time the person taps it; StreamClient.scanned decides what starts.
///
/// Where the scanner cannot run (the simulator, a device without the Neural Engine it needs), the
/// card goes straight to the typed path; with the camera refused it says so, with Open Settings.
struct CodeScanner: View {
    @Environment(\.workspaceAppearance) private var workspace
    @Environment(\.scenePhase) private var scenePhase
    /// What the viewfinder shows.
    enum Mode: Equatable {
        /// The live scanner (on a device that supports it, with the camera allowed or not yet asked).
        case live
        /// A drawn stand-in: the DEBUG harness, whose simulator has no scanner.
        case placeholder
        /// The camera was refused: the words and Open Settings in the viewfinder's place.
        case denied
    }

    let mode: Mode
    /// A appshare://pair link, and whether the person tapped the code rather than the scanner finding it.
    let onLink: (PairLink, _ tapped: Bool) -> Void
    /// A scan failed and the same code is held: the caption says a tap on it tries again.
    var retryNeedsTap = false
    /// The Mac whose code it reads, for the caption and VoiceOver: the home card's names it
    /// ("Point at the code on Mac mini", docs/home-pairing-plan.md §7.7); nil for "your Mac".
    var mac: String? = nil
    var onEmbeddedLink: ((EmbeddedPairLink) -> Void)? = nil
    @State private var notSill = false
    @State private var notSillToken = 0
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var requestingAccess = false

    /// Whether this device can scan at all; false in the simulator.
    static var isSupported: Bool { DataScannerViewController.isSupported }

    private var needsAccess: Bool { mode == .denied || (mode == .live && access != .authorized) }
    private var mayRequest: Bool { mode == .live && access == .notDetermined }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(workspace ? WorkspacePalette.canvas : Palette.control)
                if needsAccess {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(mayRequest ? "Allow Camera to scan the pairing code on your Mac." :
                              "Allow Camera for AppShare in Settings, or enter the pairing code.", systemImage: "camera")
                            .font(.system(size: 15))
                            .foregroundStyle(workspace ? Color.white : Palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(mayRequest ? "Allow Camera" : "Open Settings") {
                            if mayRequest {
                                requestingAccess = true
                                Task { @MainActor in
                                    _ = await AVCaptureDevice.requestAccess(for: .video)
                                    access = AVCaptureDevice.authorizationStatus(for: .video)
                                    requestingAccess = false
                                }
                            } else if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .disabled(requestingAccess)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(workspace ? WorkspacePalette.accent : Palette.accent)
                        .frame(minHeight: 44)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                } else if mode == .live {
                    ScannerRepresentable(onPayload: { handle($0, tapped: $1) })
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Frame()
                } else {
                    Frame()
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(workspace ? WorkspacePalette.muted : Palette.muted)
                }
            }
            .accessibilityElement(children: needsAccess ? .contain : .ignore)
            .accessibilityLabel(needsAccess ? "" : mac.map(DiscoveryPolicy.HomeCopy.viewfinderLabel) ?? "Camera allowed. Point it at the code on your Mac.")
            if !needsAccess {
                HStack(alignment: .firstTextBaseline, spacing: AppShareDesign.Space.xs) {
                    if notSill { Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true) }
                    else if mode == .live { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true) }
                    Text(notSill ? invalidCode : retryNeedsTap ? "Tap the code to try again."
                         : mac.map(DiscoveryPolicy.HomeCopy.viewfinderCaption) ?? "Point at the code on your Mac")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
                .foregroundStyle(notSill ? WorkspacePalette.text : WorkspacePalette.supporting)
                .accessibilityHidden(!notSill && !retryNeedsTap)
            }
        }
        .task(id: notSillToken) {
            guard notSillToken > 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { notSill = false }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if mode == .live, phase == .active { access = AVCaptureDevice.authorizationStatus(for: .video) }
        }
    }

    private func handle(_ payload: String, tapped: Bool) {
        if let onEmbeddedLink {
            if let link = EmbeddedPairLink.parse(payload) {
                onEmbeddedLink(link)
                return
            }
        } else if case .success(let link) = PairLink.parse(payload) {
            onLink(link, tapped)
            return
        }
        guard !notSill else { return }
        notSill = true
        notSillToken += 1
        AccessibilityNotification.Announcement(invalidCode).post()
    }

    private var invalidCode: String {
        onEmbeddedLink == nil ? "That’s not an AppShare code." : "That’s not an AppShare Tailscale pairing code."
    }

    /// The corner marks that say "a code goes here".
    private struct Frame: View {
        var body: some View {
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height) * 0.62
                let rect = CGRect(x: (geo.size.width - side) / 2, y: (geo.size.height - side) / 2, width: side, height: side)
                let arm = side * 0.18
                Path { p in
                    for (corner, dx, dy) in [(CGPoint(x: rect.minX, y: rect.minY), 1.0, 1.0), (CGPoint(x: rect.maxX, y: rect.minY), -1.0, 1.0),
                                             (CGPoint(x: rect.minX, y: rect.maxY), 1.0, -1.0), (CGPoint(x: rect.maxX, y: rect.maxY), -1.0, -1.0)] {
                        p.move(to: CGPoint(x: corner.x + dx * arm, y: corner.y))
                        p.addLine(to: corner)
                        p.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * arm))
                    }
                }
                .stroke(Color.white.opacity(0.85), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
            .allowsHitTesting(false)
        }
    }
}

/// DataScannerViewController for QR codes, started once the view is on screen and stopped when it
/// leaves.
private struct ScannerRepresentable: UIViewControllerRepresentable {
    /// A code's text, and whether it came from a tap on its highlight.
    let onPayload: (String, Bool) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                                recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
                                                isPinchToZoomEnabled: true, isGuidanceEnabled: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.onPayload = onPayload
        if !scanner.isScanning, DataScannerViewController.isAvailable { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPayload: onPayload) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onPayload: (String, Bool) -> Void
        init(onPayload: @escaping (String, Bool) -> Void) { self.onPayload = onPayload }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let code) = item, let text = code.payloadStringValue { onPayload(text, false) }
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            if case .barcode(let code) = item, let text = code.payloadStringValue { onPayload(text, true) }
        }
    }
}
