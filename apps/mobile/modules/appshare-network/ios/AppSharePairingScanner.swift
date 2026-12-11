import AVFoundation
import SwiftUI
import UIKit
import VisionKit

// AppShare Apple pairing scanner + confirmation UI (T2 round 1/3), on the
// T1 R1 seam at 61c787a88faeb7256616226a4852d8065ae7709f.
//
// The screen the person points at the Mac's QR code with, and the six-digit
// confirmation card T1's exchange drives. Operate-mode restraint, in the
// incumbent AppShare visual language:
//
// - Six-digit tiles, Codes Match / Don't Match, and the viewfinder corner
//   marks are ported from AppShare's Apache-2.0 sources at
//   612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02
//   (vendor/sill/iOSClient/CodeScanner.swift,
//   vendor/sill/iOSClient/PairingOverlay.swift `PairingCompareView`); see
//   the module README for the notice. Sill (the AppShare host and native
//   clients) is licensed under the Apache License, Version 2.0; the original
//   copyright notices remain with their authors.
// - Type is the system sans with Dynamic Type throughout; controls keep the
//   44 pt minimum target and VoiceOver names the action, the problem and the
//   recovery. Digits read one at a time; status is always a word, never a
//   hue alone.
//
// Fail-closed before the camera: the live scanner mounts only on a device
// that supports DataScanner with video access authorized; denied,
// restricted and unsupported devices get words (plus Open Settings where it
// can help) and Cancel — never a viewfinder, never an attempt. Pointing the
// camera parses locally only; recognition never starts pairing in this round
// (no `begin` path, no Expo entrypoint, no JS), so the recognized card
// offers Cancel only. Dismiss always cancels: `model.cancel()` wipes any
// held secret and ends the live attempt.
//
// Sizing: compact width stacks the viewfinder over the card; regular width
// (iPad, landscape, multitasking) constrains the column and grows the
// viewfinder — structure follows the size class, never the device model.
// No Expo import, so the simulator-SDK typecheck covers this file.

// MARK: - Screen

/// The native pairing scanner screen. Owned by the app on the main actor;
/// dismissed through `onDismiss` after `model.cancel()`.
struct AppSharePairingScannerScreen: View {
    @ObservedObject var model: AppSharePairingScannerModel
    /// Dismisses the screen. The screen calls `model.cancel()` first, so a
    /// dismiss can never strand an attempt or a secret.
    var onDismiss: () -> Void = {}

    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var gate: CameraGate = .checking
    @State private var requestingAccess = false
    @State private var showInvalid = false
    @State private var invalidToken = 0
    @State private var answerSent = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    viewfinder
                    statusCard
                }
                .padding(.horizontal, widthClass == .regular ? 32 : 16)
                .padding(.vertical, 16)
                .frame(maxWidth: widthClass == .regular ? 640 : .infinity)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Pair a Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: dismiss)
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .onAppear {
            model.beginListening()
            model.refresh()
            gate = CameraGate.current()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                gate = CameraGate.current()
                model.refresh()
            }
        }
        .onChange(of: model.result.phase) {
            let phase = model.result.phase
            if phase != "comparing" { answerSent = false }
            if phase == "failed" || phase == "succeeded" {
                UIAccessibility.post(notification: .announcement,
                                     argument: phase == "succeeded" ? "Paired." : "Pairing failed.")
            }
        }
        .task(id: invalidToken) {
            guard invalidToken > 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { showInvalid = false }
        }
    }

    // MARK: Viewfinder

    @ViewBuilder
    private var viewfinder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.secondarySystemBackground))
                .frame(height: widthClass == .regular ? 360 : 260)
            switch gate {
            case .checking:
                ProgressView()
                    .accessibilityLabel("Checking camera.")
            case .live:
                ScannerRepresentable(onPayload: handlePayload)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                CornerMarks()
            case .placeholder:
                CornerMarks()
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            case .denied, .unsupported, .notDetermined:
                gateMessage
            }
        }
        .accessibilityElement(children: gate == .live ? .ignore : .contain)
        .accessibilityLabel(gate == .live ? "Camera allowed. Point it at the code on your Mac." : "")
    }

    @ViewBuilder
    private var gateMessage: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(gate.title, systemImage: "camera")
                .font(.system(size: 15))
                .fixedSize(horizontal: false, vertical: true)
            Text(gate.body)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if gate == .notDetermined {
                Button("Allow Camera") { requestAccess() }
                    .disabled(requestingAccess)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(minHeight: 44)
            } else if gate == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { UIApplication.shared.open(url) }
                    .font(.system(size: 15, weight: .semibold))
                    .frame(minHeight: 44)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: Status card

    @ViewBuilder
    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch model.result.phase {
            case "comparing":
                if let code = model.result.code, let mac = model.result.mac {
                    AppSharePairingCompareCard(code: code, mac: mac, answerSent: answerSent) {
                        answer($0)
                    }
                }
            case "recognized":
                Label("Found Mac \(model.result.peer ?? "Unknown").", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Pairing starts in a later round. Nothing was sent or saved; cancel to forget this code.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Cancel", action: dismiss)
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            case "failed":
                Label("Pairing failed.", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(model.result.error ?? "try-again")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Reason: \(model.result.error ?? "unknown").")
                HStack(spacing: 12) {
                    Button("Try Again", action: listenAgain)
                        .buttonStyle(.borderedProminent)
                        .frame(minHeight: 44)
                    Button("Done", action: dismiss)
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                }
            case "succeeded":
                Label("Paired.", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("This Mac is saved. You can close this screen.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Done", action: dismiss)
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
            default:
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if showInvalid {
                        Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                    } else if gate == .live {
                        Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
                    }
                    Text(showInvalid ? "That’s not an AppShare code." : "Point at the code on your Mac.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
                .foregroundStyle(showInvalid ? .primary : .secondary)
                .accessibilityHidden(!showInvalid)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Actions

    private func handlePayload(_ text: String) {
        switch model.ingest(text) {
        case .recognized:
            UIAccessibility.post(notification: .announcement, argument: "Code found.")
        case .notPairingCode:
            guard !showInvalid else { return }
            showInvalid = true
            invalidToken += 1
            UIAccessibility.post(notification: .announcement, argument: "That’s not an AppShare code.")
        }
    }

    private func requestAccess() {
        requestingAccess = true
        Task { @MainActor in
            _ = await AVCaptureDevice.requestAccess(for: .video)
            gate = CameraGate.current()
            requestingAccess = false
        }
    }

    /// Answers the prompt the card showed, by its single-use ID. A stale or
    /// disabled attempt reports `false` and changes nothing; only Cancel
    /// remains. Never the legacy unscoped answer.
    private func answer(_ accepted: Bool) {
        if model.answerCurrent(accepted) {
            answerSent = accepted
        }
    }

    private func listenAgain() {
        model.beginListening()
    }

    private func dismiss() {
        model.cancel()
        onDismiss()
    }
}

// MARK: - Camera gate

/// Why the viewfinder may not show the live scanner. Fail-closed: only
/// `.live` mounts the camera, and only after the person's explicit Allow.
private enum CameraGate: Equatable {
    case checking
    /// No DataScanner on this device (the Simulator has none): words and a
    /// drawn stand-in, never a camera request.
    case placeholder
    case live
    case notDetermined
    case denied
    case unsupported

    @MainActor
    static func current() -> CameraGate {
        guard DataScannerViewController.isSupported else { return .placeholder }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .live
        case .notDetermined: return .notDetermined
        case .denied, .restricted: return .denied
        @unknown default: return .denied
        }
    }

    var title: String {
        switch self {
        case .notDetermined: return "Allow Camera to scan the pairing code on your Mac."
        case .denied: return "Allow Camera for AppShare in Settings, or enter the pairing code when the typed path lands."
        case .unsupported, .placeholder: return "Scanning isn’t available on this device."
        case .live, .checking: return ""
        }
    }

    var body: String {
        switch self {
        case .notDetermined: return "The camera stays off until you allow it. Nothing is scanned or sent before then."
        case .denied: return "Camera access was refused, so nothing can be scanned. You can still cancel."
        case .unsupported, .placeholder: return "This device can’t scan QR codes. Pairing from a scan needs a device with a camera."
        case .live, .checking: return ""
        }
    }
}

// MARK: - Corner marks

/// The corner marks that say "a code goes here".
private struct CornerMarks: View {
    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height) * 0.62
            let rect = CGRect(x: (geo.size.width - side) / 2, y: (geo.size.height - side) / 2, width: side, height: side)
            let arm = side * 0.18
            Path { p in
                for (corner, dx, dy) in [(CGPoint(x: rect.minX, y: rect.minY), 1.0, 1.0),
                                         (CGPoint(x: rect.maxX, y: rect.minY), -1.0, 1.0),
                                         (CGPoint(x: rect.minX, y: rect.maxY), 1.0, -1.0),
                                         (CGPoint(x: rect.maxX, y: rect.maxY), -1.0, -1.0)] {
                    p.move(to: CGPoint(x: corner.x + dx * arm, y: corner.y))
                    p.addLine(to: corner)
                    p.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * arm))
                }
            }
            .stroke(Color.white.opacity(0.85), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Live scanner

/// DataScannerViewController for QR codes, started once the view is on
/// screen and stopped when it leaves. Payloads go straight to the model,
/// which parses natively; nothing is logged and no secret crosses a string
/// boundary out of this module.
private struct ScannerRepresentable: UIViewControllerRepresentable {
    var onPayload: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: false,
            isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.onPayload = onPayload
        if #available(iOS 16, *), !scanner.isScanning, DataScannerViewController.isSupported {
            try? scanner.startScanning()
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPayload: onPayload) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onPayload: (String) -> Void
        init(onPayload: @escaping (String) -> Void) { self.onPayload = onPayload }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let code) = item, let text = code.payloadStringValue {
                    onPayload(text)
                }
            }
        }
    }
}

// MARK: - Compare card

/// The comparison's six digits in place of the scanner caption: the Mac's
/// pairing window shows the same six, and nothing is saved, on either side,
/// until both people accept them. Codes Match and the Mac's Trust (in either
/// order) pair; Don't Match closes the pairing and the Mac saves nothing.
///
/// Styling follows `PairingCompareView` at 612a9efd (see file header): two
/// groups of three monospaced tiles, ViewThatFits horizontal/vertical
/// buttons, the waiting row once the answer is away.
struct AppSharePairingCompareCard: View {
    var code: String
    var mac: String
    /// The person's answer already left through the prompt ID: show the
    /// waiting row instead of the buttons.
    var answerSent: Bool = false
    var answer: (Bool) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Does \(mac) show this code?")
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            digits
            Text(answerSent ? "Now choose Trust on your Mac if it shows the same six digits."
                : "Pair only if both screens show the same six digits. Accept here and on your Mac.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if answerSent {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for your Mac…")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
                .accessibilityElement(children: .combine)
            } else {
                ViewThatFits(in: .horizontal) {
                    if !typeSize.isAccessibilitySize {
                        HStack(spacing: 16) { buttons }
                    }
                    VStack(alignment: .leading, spacing: 8) { buttons }
                }
                .buttonStyle(.plain)
            }
        }
        .onAppear {
            UIAccessibility.post(notification: .announcement, argument: "Compare the code with your Mac.")
        }
    }

    /// Two groups of three tiles, the same as on the Mac; VoiceOver reads
    /// one digit at a time.
    private var digits: some View {
        HStack(spacing: 12) {
            ForEach(Array(PairingCompareCode.runs(code).enumerated()), id: \.offset) { _, run in
                HStack(spacing: 4) {
                    ForEach(Array(run.enumerated()), id: \.offset) { _, digit in
                        Text(String(digit))
                            .font(.system(size: 28, weight: .semibold, design: .monospaced))
                            .frame(width: 38, height: 50)
                            .background(Color(.secondarySystemBackground),
                                        in: .rect(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12)
                                .strokeBorder(Color(.separator), lineWidth: 1))
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Code \(code.map(String.init).joined(separator: " "))")
    }

    @ViewBuilder
    private var buttons: some View {
        Button(action: { answer(true) }) {
            Text("Codes Match")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(minWidth: 88, minHeight: 44)
                .padding(.horizontal, 16)
                .background(Color.accentColor, in: .rect(cornerRadius: 12))
                .contentShape(Rectangle())
        }
        Button(action: { answer(false) }) {
            Text("Don’t Match")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
    }
}
