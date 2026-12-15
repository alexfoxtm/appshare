import AVFoundation
import SwiftUI
import UIKit
import VisionKit

// AppShare Apple pairing scanner + confirmation UI (T2 round 3/3), on the
// exact base 3a86e0b5 with the frozen T1 R2 contract at
// 666d2897fbf29993a311d0fdaa4f1b9e336aa9db as reference only.
//
// What changed in round 2 (Astra R1 + Opus R1 findings, same files):
// - One immutable prompt snapshot: the compare card renders a
//   `PairingScannerCard` (digits/mac/prompt/attempt from the single
//   `control.card()` read) and the buttons capture that render's token — a
//   stale render answers and dismisses nothing, even after a new render.
// - Before-camera guards: the Route A off switch (`AppSharePairingEnabled`,
//   T2-owned, absent/false = off) and `NSCameraUsageDescription` are read
//   before the camera is constructed, probed or requested. Either missing
//   fails the screen to words, with no `AVCaptureDevice` call.
// - Honest states: authorized-but-unavailable hardware and scanner start
//   failures surface their own labels with Try Again; denied/unsupported
//   get words (the Simulator placeholder no longer points a camera that
//   does not exist); no state promises a typed path or a later round.
// - Per-presentation ownership: present emits listen and subscribes to the
//   push feed; dismiss revokes once and ends the owned attempt through the
//   attempt-scoped dismiss — never a no-arg cancel. The camera unmounts the
//   moment the phase leaves `listening`, so the first accepted scan is the
//   only one; late delegate callbacks, permission replies and observation
//   notifies for a closed presentation are ignored.
// - Copy rides a `PairingScreenCopy` value (defaults: the incumbent
//   wording), so the future native caller can inject its localized strings
//   as plain text. No Expo entrypoint, no JS, no secret across any string.
//
// Operate-mode restraint, in the incumbent AppShare visual language.
// Six-digit tiles, Codes Match / Don't Match, the viewfinder corner marks
// and the permission flow are ported from AppShare's Apache-2.0 sources at
// 612a9efd5acbb0de3a5f366f1fd5fa4bd4728e02
// (vendor/sill/iOSClient/CodeScanner.swift,
// vendor/sill/iOSClient/PairingOverlay.swift `PairingCompareView`); see the
// module README notice pattern. Sill (the AppShare host and native clients)
// is licensed under the Apache License, Version 2.0; the original copyright
// notices remain with their authors. The README "Upstream attribution" list
// does not name these two sources yet — packaging-notice gap, owner-held.
//
// Sizing: compact width stacks the viewfinder over the card; regular width
// (iPad, landscape, multitasking) constrains the column and grows the
// viewfinder — structure follows the size class, never the device model.
// No Expo import, so the simulator-SDK typecheck covers this file.

// MARK: - Caller copy (plain strings, injected later)

// Safe localized copy the native caller supplies as plain text (Route A:
// the screen cannot reach the JS catalog). Defaults are the incumbent
// wording from the reference views and the T1 safe vocabulary. Nothing
// here promises a typed path or a future round.
struct PairingScreenCopy {
    var screenTitle = "Pair a Mac"
    var cancel = "Cancel"
    var done = "Done"
    var tryAgain = "Try Again"
    var openSettings = "Open Settings"
    var allowCamera = "Allow Camera"
    var viewfinderLabel = "Camera allowed. Point it at the code on your Mac."
    var listeningCaption = "Point at the code on your Mac."
    var invalidCaption = "That’s not an AppShare code."
    var notDeterminedTitle = "Allow Camera to scan the pairing code on your Mac."
    var notDeterminedBody = "The camera stays off until you allow it. Nothing is scanned or sent before then."
    var deniedTitle = "Allow Camera for AppShare in Settings to scan the pairing code."
    var deniedBody = "Camera access was refused, so nothing can be scanned. You can still cancel."
    var restrictedTitle = "Camera is restricted on this device."
    var restrictedBody = "Camera access is restricted (for example by Screen Time or a device policy), so scanning isn’t available. You can still cancel."
    var unsupportedTitle = "Scanning isn’t available on this device."
    var unsupportedBody = "This device can’t scan QR codes. Pairing from a scan needs a device with a camera."
    var unavailableTitle = "Pairing isn’t available."
    var unavailableBody = "The pairing switch is off in this build, so the camera stays off."
    var unconfiguredTitle = "The camera isn’t configured."
    var unconfiguredBody = "This build is missing its camera description, so the camera stays off."
    var hardwareUnavailableTitle = "The camera can’t start right now."
    var hardwareUnavailableBody = "Something else may be using it. Try again, or cancel."
    var startFailedTitle = "The scanner couldn’t start."
    var startFailedBody = "Try again. If it keeps failing, cancel and reopen the screen."
    var recognizedTitle: (String) -> String = { "Found Mac \($0)." }
    var recognizedBody = "This build stops after the scan. Nothing was sent or saved."
    var startingCaption = "Starting pairing…"
    var startingBody = "The code was accepted. Waiting for the Mac to show its comparison."
    var checkingCamera = "Checking camera."
    var compareQuestion: (String) -> String = { "Does \($0) show this code?" }
    var compareCaption = "Pair only if both screens show the same six digits. Accept here and on your Mac."
    var compareWaitingCaption = "Now choose Trust on your Mac if it shows the same six digits."
    var codesMatch = "Codes Match"
    var dontMatch = "Don’t Match"
    var waitingForMac = "Waiting for your Mac…"
    var failedTitle = "Pairing failed."
    var failedBody = "Pairing didn’t finish. Tap Done and reopen the scanner."
    var failedReason: (String) -> String = { "Reason: \($0)." }
    var spokenCode: (String) -> String = { "Code \($0)" }
    var succeededTitle = "Paired."
    var succeededBody = "This Mac is saved. You can close this screen."
    var foundAnnouncement = "Code found."
    var compareAnnouncement = "Compare the code with your Mac."
    var pairedAnnouncement = "Paired."
    var failedAnnouncement = "Pairing failed."

    static var standard: Self { Self() }
}

// MARK: - Screen

/// The native pairing scanner screen. Owned by the app on the main actor;
/// dismissed through `onDismiss` after the presentation-scoped dismiss.
struct AppSharePairingScannerScreen: View {
    @ObservedObject var model: AppSharePairingScannerModel
    var copy = PairingScreenCopy.standard
    /// Dismisses the screen. The screen calls the presentation-scoped
    /// dismiss first (once), so a dismiss can never strand an attempt or a
    /// secret, dismiss a replacement, or cancel a replacement's attempt.
    var onDismiss: () -> Void = {}

    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var gate: CameraGate = .checking
    @State private var requestingAccess = false
    @State private var showInvalid = false
    @State private var invalidToken = 0
    @State private var dismissed = false
    /// The presentation this view started. Every teardown, permission reply
    /// and start-error path carries it: anything for a closed or replaced
    /// presentation is ignored, so a delayed disappearance of view A can
    /// never dismiss view B or cancel B's attempt — and a reused view that
    /// already dismissed cannot skip teardown of its own presentation.
    @State private var presentedID = 0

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
            .navigationTitle(copy.screenTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy.cancel, action: dismiss)
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .onAppear {
            // Fresh presentation identity per appearance: a reused view that
            // already dismissed must still tear down its next presentation
            // (scanner V1). The presenter also builds one fresh screen+model
            // per call and never re-shows a retained controller.
            dismissed = false
            model.present()
            presentedID = model.presentationID
            gate = CameraGate.current(unless: model.result.phase)
        }
        .onDisappear {
            dismiss()
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active, model.isLive {
                gate = CameraGate.current(unless: model.result.phase)
                model.refresh()
            }
        }
        .onChange(of: model.result.phase) {
            let phase = model.result.phase
            if phase == "failed" || phase == "succeeded" {
                UIAccessibility.post(notification: .announcement,
                                     argument: phase == "succeeded" ? copy.pairedAnnouncement : copy.failedAnnouncement)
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
                    .accessibilityLabel(copy.checkingCamera)
            case .live where model.result.phase == "listening":
                ScannerRepresentable(presentation: model.presentationID,
                                      onPayload: handlePayload,
                                      onStartError: handleStartError)
                    .id("scanner-\(model.presentationID)")
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                CornerMarks()
            case .live:
                CornerMarks()
            case .placeholder:
                // No camera exists here (always on the Simulator): drawn
                // stand-in plus the real explanation, shown and spoken —
                // never an instruction to point a missing camera.
                VStack(spacing: 8) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(gate.title(copy: copy))
                        .font(.subheadline.weight(.semibold))
                    Text(gate.body(copy: copy))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .fixedSize(horizontal: false, vertical: true)
            case .denied, .restricted, .unsupported, .notDetermined, .unavailableSwitch,
                 .unconfigured, .unavailableHardware, .startFailed:
                gateMessage
            }
        }
        .accessibilityElement(children: gate == .live && model.result.phase == "listening" ? .ignore : .contain)
        .accessibilityLabel(gate == .live && model.result.phase == "listening" ? copy.viewfinderLabel : "")
    }

    @ViewBuilder
    private var gateMessage: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(gate.title(copy: copy), systemImage: "camera")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Text(gate.body(copy: copy))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if gate == .notDetermined {
                Button(copy.allowCamera) { requestAccess() }
                    .disabled(requestingAccess)
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            } else if gate == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                Button(copy.openSettings) { UIApplication.shared.open(url) }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            } else if gate == .startFailed || gate == .unavailableHardware {
                Button(copy.tryAgain) {
                    gate = CameraGate.current(unless: model.result.phase)
                }
                .font(.subheadline.weight(.semibold))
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
                if let card = model.renderCard {
                    AppSharePairingCompareCard(card: card, copy: copy,
                                               answerSent: model.answeredPrompt == card.prompt) {
                        answer($0, $1)
                    }
                    .id(card.prompt)
                }
            case "waiting":
                Label(copy.startingCaption, systemImage: "qrcode.viewfinder")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(copy.startingBody)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(copy.cancel, action: dismiss)
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            case "recognized":
                Label(copy.recognizedTitle(model.result.peer ?? "Unknown"), systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(copy.recognizedBody)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(copy.cancel, action: dismiss)
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            case "failed":
                Label(copy.failedTitle, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(copy.failedBody)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(copy.failedBody) \(copy.failedReason(model.result.error ?? "unknown"))")
                // No in-sheet retry: the promise for this presentation has
                // settled and the attempt is retained, so re-presenting would
                // only restore the old failure. Done dismisses; a retry is a
                // fresh `scanAndPair` call with a fresh presentation.
                Button(copy.done, action: dismiss)
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
            case "succeeded":
                Label(copy.succeededTitle, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(copy.succeededBody)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button(copy.done, action: dismiss)
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
            case "unavailable", "unconfigured":
                Label(model.result.phase == "unconfigured" ? copy.unconfiguredTitle : copy.unavailableTitle,
                      systemImage: "camera.fill")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(model.result.phase == "unconfigured" ? copy.unconfiguredBody : copy.unavailableBody)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(copy.done, action: dismiss)
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
            default:
                // The pointing caption only when a camera can actually scan.
                // Every other gate explains itself in the viewfinder, with
                // words — never an instruction to point a missing camera.
                if gate == .live {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if showInvalid {
                            Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                        } else {
                            Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
                        }
                        Text(showInvalid ? copy.invalidCaption : copy.listeningCaption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.footnote)
                    .foregroundStyle(showInvalid ? .primary : .secondary)
                    .accessibilityHidden(!showInvalid)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Actions

    /// The presentation this callback belongs to rides along: a late
    /// delegate callback for a closed presentation is ignored outright.
    private func handlePayload(presentation: Int, text: String) {
        guard presentation == model.presentationID, model.isLive else { return }
        switch model.ingest(text) {
        case .recognized:
            UIAccessibility.post(notification: .announcement, argument: copy.foundAnnouncement)
        case .notPairingCode:
            guard !showInvalid else { return }
            showInvalid = true
            invalidToken += 1
            UIAccessibility.post(notification: .announcement, argument: copy.invalidCaption)
        case .ignored:
            break
        }
    }

    private func handleStartError(presentation: Int, error: ScannerStartError) {
        guard presentation == model.presentationID, model.isLive else { return }
        gate = error == .unavailable ? .unavailableHardware : .startFailed
    }

    /// Permission is bound to the rendered presentation: validated before
    /// requesting (live, same presentation, still asking), and an obsolete
    /// completion writes no view state at all — not even the spinner.
    private func requestAccess() {
        let presentation = presentedID
        guard presentation != 0, presentation == model.presentationID, model.isLive,
              gate == .notDetermined else { return }
        requestingAccess = true
        Task { @MainActor in
            _ = await AVCaptureDevice.requestAccess(for: .video)
            guard presentation == presentedID, presentation == model.presentationID,
                  model.isLive else { return }
            gate = CameraGate.current(unless: model.result.phase)
            requestingAccess = false
        }
    }

    /// Answers with the rendered card's token, captured at render time. A
    /// stale render's token matches nothing and the answer lands nowhere.
    /// The waiting row is scoped to the displayed prompt by the model.
    private func answer(_ prompt: UInt64, _ accepted: Bool) {
        _ = model.answer(prompt: prompt, accepted: accepted)
    }

    /// Dismisses once, bound to the presentation this view started: the
    /// presentation-scoped revoke runs inside exactly once for that id, and
    /// the host dismissal runs once here. A delayed disappearance of this
    /// view after a replacement re-presented names the old id, which the
    /// model no longer matches — the replacement and its attempt survive.
    /// A reused view that already dismissed cannot dismiss again.
    private func dismiss() {
        guard !dismissed else { return }
        dismissed = true
        model.dismiss(presentation: presentedID)
        onDismiss()
    }
}

// MARK: - Camera gate

/// Why the viewfinder may not show the live scanner. Fail-closed: the off
/// switch and the TCC description are read before any support or
/// authorization probe, and only `.live` mounts the camera — after the
/// person's explicit Allow. Ordered cheapest-first: switch, configuration,
/// hardware support, authorization.
enum CameraGate: Equatable {
    case checking
    /// No DataScanner on this device (the Simulator has none): words plus
    /// the drawn stand-in, never a camera request.
    case placeholder
    case live
    case notDetermined
    case denied
    case restricted
    case unsupported
    /// The Route A off switch is absent/false: no camera, ever.
    case unavailableSwitch
    /// `NSCameraUsageDescription` is missing: mounting would abort at TCC.
    case unconfigured
    /// Supported and authorized, but the hardware cannot scan right now.
    case unavailableHardware
    /// `startScanning` threw: retryable, nothing started.
    case startFailed

    /// `phase` short-circuits the probe: an `.unavailable`/`.unconfigured`
    /// model never reaches `AVCaptureDevice`.
    @MainActor
    static func current(unless phase: String) -> CameraGate {
        if phase == "unavailable" { return .unavailableSwitch }
        if phase == "unconfigured" { return .unconfigured }
        guard DataScannerViewController.isSupported else { return .placeholder }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .live
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .denied
        }
    }

    func title(copy: PairingScreenCopy) -> String {
        switch self {
        case .notDetermined: return copy.notDeterminedTitle
        case .denied: return copy.deniedTitle
        case .restricted: return copy.restrictedTitle
        case .unsupported, .placeholder: return copy.unsupportedTitle
        case .unavailableSwitch: return copy.unavailableTitle
        case .unconfigured: return copy.unconfiguredTitle
        case .unavailableHardware: return copy.hardwareUnavailableTitle
        case .startFailed: return copy.startFailedTitle
        case .live, .checking: return ""
        }
    }

    func body(copy: PairingScreenCopy) -> String {
        switch self {
        case .notDetermined: return copy.notDeterminedBody
        case .denied: return copy.deniedBody
        case .restricted: return copy.restrictedBody
        case .unsupported, .placeholder: return copy.unsupportedBody
        case .unavailableSwitch: return copy.unavailableBody
        case .unconfigured: return copy.unconfiguredBody
        case .unavailableHardware: return copy.hardwareUnavailableBody
        case .startFailed: return copy.startFailedBody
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
                                         (CGPoint(x: rect.minX, y: rect.minY), 1.0, -1.0),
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

/// What `startScanning` can report instead of a viewfinder.
enum ScannerStartError: Error, Equatable {
    /// The hardware reports itself unavailable (in use, restricted at start
    /// time): honest label, no retry storm.
    case unavailable
    /// `startScanning` threw: retryable.
    case failed
}

/// DataScannerViewController for QR codes, started once the view is on
/// screen and stopped when it leaves. Mounted only while the presentation
/// is `listening` — the first accepted scan unmounts it. Payloads and start
/// errors carry the owning presentation; anything for a closed presentation
/// is ignored. Payloads go straight to the model, which parses natively;
/// nothing is logged and no secret crosses a string boundary out of this
/// module.
struct ScannerRepresentable: UIViewControllerRepresentable {
    var presentation: Int
    var onPayload: (Int, String) -> Void
    var onStartError: (Int, ScannerStartError) -> Void
    var allowed: (() -> Bool)? = nil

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
        context.coordinator.presentation = presentation
        context.coordinator.onPayload = onPayload
        context.coordinator.onStartError = onStartError
        if let allowed, !allowed() { scanner.stopScanning(); return }
        context.coordinator.single = allowed != nil
        guard !scanner.isScanning else { return }
        guard DataScannerViewController.isSupported, DataScannerViewController.isAvailable else {
            // Async: `updateUIViewController` must not mutate view state
            // synchronously during the view update.
            DispatchQueue.main.async { onStartError(presentation, .unavailable) }
            return
        }
        do {
            try scanner.startScanning()
        } catch {
            DispatchQueue.main.async { onStartError(presentation, .failed) }
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(presentation: presentation, onPayload: onPayload, onStartError: onStartError)
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var single = false
        var presentation: Int
        var onPayload: (Int, String) -> Void
        var onStartError: (Int, ScannerStartError) -> Void

        init(presentation: Int,
             onPayload: @escaping (Int, String) -> Void,
             onStartError: @escaping (Int, ScannerStartError) -> Void) {
            self.presentation = presentation
            self.onPayload = onPayload
            self.onStartError = onStartError
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let code) = item, let text = code.payloadStringValue {
                    if single { dataScanner.stopScanning() }
                    onPayload(presentation, text)
                    if single { return }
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
/// groups of three tiles, ViewThatFits horizontal/vertical buttons, the
/// waiting row once the answer is away. The buttons capture `card.prompt` —
/// the token this render showed — so a stale render answers nothing.
struct AppSharePairingCompareCard: View {
    var card: PairingScannerCard
    var copy = PairingScreenCopy.standard
    /// The person's answer already left through the prompt ID: show the
    /// waiting row instead of the buttons.
    var answerSent: Bool = false
    var answer: (UInt64, Bool) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(copy.compareQuestion(card.mac))
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            digits
            Text(answerSent ? copy.compareWaitingCaption : copy.compareCaption)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if answerSent {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(copy.waitingForMac)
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
            UIAccessibility.post(notification: .announcement, argument: copy.compareAnnouncement)
        }
    }

    /// Two groups of three tiles, the same as on the Mac; VoiceOver reads
    /// one digit at a time.
    private var digits: some View {
        HStack(spacing: 12) {
            ForEach(Array(PairingCompareCode.runs(card.code).enumerated()), id: \.offset) { _, run in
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
        .accessibilityLabel(copy.spokenCode(card.code.map(String.init).joined(separator: " ")))
    }

    @ViewBuilder
    private var buttons: some View {
        Button(action: { answer(card.prompt, true) }) {
            Text(copy.codesMatch)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(minWidth: 88, minHeight: 44)
                .padding(.horizontal, 16)
                .background(Color.accentColor, in: .rect(cornerRadius: 12))
                .contentShape(Rectangle())
        }
        Button(action: { answer(card.prompt, false) }) {
            Text(copy.dontMatch)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
    }
}
