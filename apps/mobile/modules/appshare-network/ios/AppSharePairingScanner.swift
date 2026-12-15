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
    /// The visible part of the live camera in scanner coordinates, nil until
    /// the first layout. Targeted delivery suspends while the reticle ink is
    /// not fully inside it.
    @State private var cameraVisibleBounds: CGRect?
    /// The presentation this view started. Every teardown, permission reply
    /// and start-error path carries it: anything for a closed or replaced
    /// presentation is ignored, so a delayed disappearance of view A can
    /// never dismiss view B or cancel B's attempt — and a reused view that
    /// already dismissed cannot skip teardown of its own presentation.
    @State private var presentedID = 0

    var body: some View {
        NavigationStack {
            Group {
                if gate == .live, model.result.phase == "listening" {
                    liveScanner
                } else {
                    standardFlow
                }
            }
            .navigationTitle(copy.screenTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy.cancel, action: dismiss)
                        .frame(minWidth: 44, minHeight: 44)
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

    // MARK: Layout

    /// Every non-listening state: the viewfinder states and the status card in
    /// the ordinary scrollable flow. The live camera never lands here.
    private var standardFlow: some View {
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
    }

    /// The listening camera as the body of the sheet: live video between the
    /// navigation bar and one wrapping hint. The safe content viewport is read
    /// once here, outside any scroll content, so sheet corners, navigation
    /// chrome, cutouts and the home indicator are subtracted by the system
    /// exactly once. The camera stays put and only the hint scrolls, except in
    /// a viewport too short for the camera floor plus a usable hint area.
    private var liveScanner: some View {
        GeometryReader { geo in
            let width = PairingReticleGeometry.previewWidth(geo.size.width, regular: widthClass == .regular)
            let wholeContentScrolls = geo.size.height < PairingReticleGeometry.minimumScrollingViewport
            ScrollView(.vertical) {
                PairingCameraLayout(width: width, viewportHeight: geo.size.height) {
                    ScannerRepresentable(presentation: model.presentationID,
                                         onPayload: handlePayload,
                                         onStartError: handleStartError,
                                         targeted: true,
                                         visibleBounds: cameraVisibleBounds)
                        .id("scanner-\(model.presentationID)")
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(copy.viewfinderLabel)
                        .background {
                            // The camera's visible part in its own coordinates:
                            // the live viewport intersected with the camera's
                            // frame in the scrolling space.
                            GeometryReader { proxy in
                                let frame = proxy.frame(in: .named(Self.liveSpace))
                                let visible = frame.intersection(CGRect(origin: .zero, size: geo.size))
                                Color.clear.preference(
                                    key: PairingCameraVisibleBounds.self,
                                    value: visible.isNull ? CGRect.zero : CGRect(
                                        x: visible.minX - frame.minX,
                                        y: visible.minY - frame.minY,
                                        width: visible.width,
                                        height: visible.height))
                            }
                            .allowsHitTesting(false)
                        }
                    hintViewport(scrolls: !wholeContentScrolls)
                }
                .frame(width: width)
                .frame(maxWidth: .infinity)
            }
            .coordinateSpace(.named(Self.liveSpace))
            // Never `scrollDisabled` here: that environment reaches the nested
            // hint and freezes it even when the hint asks for scrolling. The
            // content is exactly the viewport while the camera is stationary,
            // so this scroll view has no range and the hint keeps its own.
            .scrollBounceBehavior(.basedOnSize)
            .onPreferenceChange(PairingCameraVisibleBounds.self) { cameraVisibleBounds = $0 }
        }
    }

    private static let liveSpace = "pairing-live-scanner"

    /// The hint's own vertical viewport. It scrolls only while the camera can
    /// stay put; in a very short sheet the hint is laid out whole and the
    /// outer view scrolls instead, so exactly one scroll view is active and
    /// no disabled scroll view ever wraps the hint. Re-keyed on the warning so
    /// both entry and recovery start at the top.
    @ViewBuilder
    private func hintViewport(scrolls: Bool) -> some View {
        if scrolls {
            ScrollView(.vertical) {
                hint
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .id(showInvalid)
        } else {
            hint
        }
    }

    /// The one hint under the camera. The normal caption is already spoken by
    /// the camera's label, so it stays out of the accessibility tree; the
    /// invalid warning is the one thing worth reading twice, and both wrap.
    @ViewBuilder
    private var hint: some View {
        if showInvalid {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .accessibilityHidden(true)
                Text(copy.invalidCaption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.footnote)
            .foregroundStyle(.primary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
        } else {
            Text(copy.listeningCaption)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
        }
    }

    // MARK: Viewfinder

    /// The non-camera states' viewfinder. The Network pairing camera is the
    /// body of `liveScanner`, and every target mark retires with listening, so
    /// once the gate is live there is nothing here to reserve.
    @ViewBuilder
    private var viewfinder: some View {
        if gate != .live {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
                    .frame(height: widthClass == .regular ? 360 : 260)
                switch gate {
                case .checking:
                    ProgressView()
                        .accessibilityLabel(copy.checkingCamera)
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
                case .live:
                    // Retired with listening; the branch above keeps it out.
                    EmptyView()
                }
            }
            .accessibilityElement(children: .contain)
        }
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
                // The pointing hint lives under the camera in `liveScanner`;
                // every other state explains itself in the viewfinder or in
                // the cases above.
                EmptyView()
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

/// The live camera's visible rectangle in scanner coordinates, reported from
/// inside the scrolling content so a partially scrolled camera never targets.
private struct PairingCameraVisibleBounds: PreferenceKey {
    static var defaultValue: CGRect? { nil }

    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = nextValue() ?? value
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

// MARK: - Reticle geometry

// scanner-proof-slice:begin
/// The one square shared by the drawn reticle and VisionKit's region of
/// interest, plus the viewport arithmetic around it. Pure (no UIKit):
/// `ScannerProof` extracts this exact section from this file and drives it,
/// so the formula has one home and a change here is the only way to change
/// both the app and the proof.
enum PairingReticleGeometry {
    /// 12% breathing room on each short edge: the side is 76% of the shorter
    /// scanner dimension.
    static let sideFraction: CGFloat = 0.76
    /// A corner arm is at most 36 pt, else 16% of the side.
    static let armFraction: CGFloat = 0.16
    static let maximumArm: CGFloat = 36
    /// Around the camera and hint: 16 pt top, 12 pt between, 16 pt bottom.
    static let inset: CGFloat = 16
    static let spacing: CGFloat = 12
    static let chrome: CGFloat = 2 * inset + spacing
    /// The camera never shrinks below this; only a smaller viewport scrolls.
    static let minimumPreview: CGFloat = 168
    /// The smallest hint area worth scrolling on its own.
    static let minimumHintScroll: CGFloat = 44
    /// Below this viewport the camera floor, the chrome and a scrolling hint
    /// area cannot all fit, so the whole content scrolls instead:
    /// `168 + 44 + 44`.
    static let minimumScrollingViewport: CGFloat = minimumPreview + chrome + minimumHintScroll
    static let regularColumn: CGFloat = 640

    /// A finite, positive scanner viewport. Empty and nonfinite bounds get no
    /// marks and no unrestricted scan; window attachment is a separate gate.
    static func isUsable(_ bounds: CGRect) -> Bool {
        bounds.origin.x.isFinite && bounds.origin.y.isFinite
            && bounds.width.isFinite && bounds.height.isFinite
            && bounds.width > 0 && bounds.height > 0
    }

    /// The centered square inside the scanner's own bounds.
    static func square(in bounds: CGRect) -> CGRect {
        let side = sideFraction * min(bounds.width, bounds.height)
        return CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2,
                      width: side, height: side)
    }

    /// The preview column: `W − 32` compact, `min(W, 640) − 64` regular.
    static func previewWidth(_ viewportWidth: CGFloat, regular: Bool) -> CGFloat {
        let column = regular ? min(max(viewportWidth, 0), regularColumn) : max(viewportWidth, 0)
        return max(0, column - (regular ? 64 : 32))
    }

    /// `Q = max(168, H − 44 − C)`: the camera takes what the viewport leaves
    /// after the chrome and the measured hint.
    static func previewHeight(viewportHeight: CGFloat, captionHeight: CGFloat) -> CGFloat {
        max(minimumPreview, viewportHeight - chrome - captionHeight)
    }

    /// The area left under the camera for the hint.
    static func hintArea(viewportHeight: CGFloat, captionHeight: CGFloat) -> CGFloat {
        max(0, viewportHeight - chrome - previewHeight(viewportHeight: viewportHeight,
                                                       captionHeight: captionHeight))
    }

    /// True when the hint alone takes the overflow (or there is none): the
    /// stack fits, or at least `minimumHintScroll` is left under the camera.
    static func scrollsHintOnly(viewportHeight: CGFloat, captionHeight: CGFloat) -> Bool {
        let preview = previewHeight(viewportHeight: viewportHeight, captionHeight: captionHeight)
        return chrome + preview + captionHeight <= viewportHeight
            || viewportHeight - chrome - preview >= minimumHintScroll
    }

    /// The hint's visible height: all of it, or the area under the camera
    /// while only the hint scrolls. A short viewport keeps the full height and
    /// scrolls the whole content instead.
    static func hintViewportHeight(viewportHeight: CGFloat, captionHeight: CGFloat) -> CGFloat {
        let area = hintArea(viewportHeight: viewportHeight, captionHeight: captionHeight)
        guard scrollsHintOnly(viewportHeight: viewportHeight, captionHeight: captionHeight) else {
            return captionHeight
        }
        return min(captionHeight, area)
    }

    /// What the layout reports to the vertical ScrollView: `44 + Q + C`, or
    /// exactly the viewport when the hint scrolls in place.
    static func contentHeight(viewportHeight: CGFloat, captionHeight: CGFloat) -> CGFloat {
        guard scrollsHintOnly(viewportHeight: viewportHeight, captionHeight: captionHeight) else {
            return chrome + previewHeight(viewportHeight: viewportHeight, captionHeight: captionHeight)
                + captionHeight
        }
        return max(0, viewportHeight)
    }

    /// How much of that content scrolls: zero in ordinary sizes, and only the
    /// floor overflow when the viewport is short.
    static func overflow(viewportHeight: CGFloat, captionHeight: CGFloat) -> CGFloat {
        max(0, contentHeight(viewportHeight: viewportHeight, captionHeight: captionHeight) - viewportHeight)
    }

    /// One corner: a horizontal arm into the vertex, then a vertical arm away
    /// from it. Both arms point inward; the interior stays clear.
    struct Segment: Equatable {
        var arm: CGPoint
        var vertex: CGPoint
        var drop: CGPoint
    }

    /// One path, four distinct subpaths, in reading order: upper left, upper
    /// right, lower left, lower right.
    static func segments(in square: CGRect) -> [Segment] {
        let arm = min(maximumArm, armFraction * min(square.width, square.height))
        return [
            Segment(arm: CGPoint(x: square.minX + arm, y: square.minY),
                    vertex: CGPoint(x: square.minX, y: square.minY),
                    drop: CGPoint(x: square.minX, y: square.minY + arm)),
            Segment(arm: CGPoint(x: square.maxX - arm, y: square.minY),
                    vertex: CGPoint(x: square.maxX, y: square.minY),
                    drop: CGPoint(x: square.maxX, y: square.minY + arm)),
            Segment(arm: CGPoint(x: square.minX + arm, y: square.maxY),
                    vertex: CGPoint(x: square.minX, y: square.maxY),
                    drop: CGPoint(x: square.minX, y: square.maxY - arm)),
            Segment(arm: CGPoint(x: square.maxX - arm, y: square.maxY),
                    vertex: CGPoint(x: square.maxX, y: square.maxY),
                    drop: CGPoint(x: square.maxX, y: square.maxY - arm)),
        ]
    }

    /// The square in overlay-local coordinates: a pure translation by the
    /// overlay's origin in scanner coordinates
    /// (`overlay.convert(.zero, to: scanner.view)`), never a re-centering.
    static func inOverlay(_ square: CGRect, origin: CGPoint) -> CGRect {
        square.offsetBy(dx: -origin.x, dy: -origin.y)
    }
}

/// The opt-in camera's targeting bookkeeping: region of interest and reticle
/// follow one square; a session starts only after a valid region is set on an
/// attached view, updates in place, suspends when the viewport collapses or
/// the view leaves its window, and never revives after teardown. Pure, so the
/// proof drives a recording fake through it.
struct PairingScannerTargeting {
    enum Action: Equatable {
        /// Set `scanner.regionOfInterest` (nil clears it).
        case region(CGRect?)
        /// Start the scanner; always after a valid region.
        case start
        /// Stop delivery.
        case stop
        /// The reticle to draw, in scanner coordinates (nil hides it).
        case marks(CGRect?)
    }

    /// Half of the 5 pt contrast stroke: the ink reaches this far past the
    /// square on every side.
    static let inkReach: CGFloat = 2.5

    private(set) var region: CGRect?
    private(set) var marks: CGRect?
    private(set) var started = false
    private(set) var dismantled = false
    /// The scanner's view is in a window. Detached bounds can stay positive,
    /// so attachment is tracked separately from geometry.
    private(set) var attached = false

    /// Delegate payloads are accepted only while the view is attached and a
    /// targeted session runs on a valid region.
    var acceptsDelivery: Bool { attached && started && region != nil && !dismantled }

    /// One native layout, window transition or representable update. A
    /// detached view, invalid bounds (empty, nonfinite), a refused `allowed`
    /// or a target whose ink leaves `visible` suspend instead: no marks, no
    /// unrestricted scan, no delivery, and no resurrection after teardown.
    mutating func layout(scannerBounds: CGRect, attached: Bool = true, allowed: Bool = true,
                         visible: CGRect? = nil) -> [Action] {
        guard !dismantled else { return [] }
        self.attached = attached
        guard attached, allowed, PairingReticleGeometry.isUsable(scannerBounds) else { return suspend() }
        let square = PairingReticleGeometry.square(in: scannerBounds)
        if let visible {
            let ink = square.insetBy(dx: -Self.inkReach, dy: -Self.inkReach)
            guard visible.contains(ink) else { return suspend() }
        }
        var actions: [Action] = []
        if region != square {
            region = square
            actions.append(.region(square))
        }
        if marks != square {
            marks = square
            actions.append(.marks(square))
        }
        if !started {
            started = true
            actions.append(.start)
        }
        return actions
    }

    /// The start threw or the hardware is unavailable: nothing runs, and the
    /// screen's gate retires the camera, so no retry is scheduled here.
    mutating func startFailed() {
        started = false
    }

    /// The scanner reports itself stopped (backgrounding, interruption): the
    /// next valid layout starts it again instead of assuming it still runs.
    mutating func sessionEnded() {
        guard !dismantled else { return }
        started = false
    }

    /// Dismantle: stop, clear, and ignore every later layout callback.
    mutating func teardown() -> [Action] {
        guard !dismantled else { return [] }
        dismantled = true
        return suspend()
    }

    private mutating func suspend() -> [Action] {
        var actions: [Action] = []
        if started {
            started = false
            actions.append(.stop)
        }
        if region != nil {
            region = nil
            actions.append(.region(nil))
        }
        if marks != nil {
            marks = nil
            actions.append(.marks(nil))
        }
        return actions
    }
}
// scanner-proof-slice:end

// MARK: - Camera layout

/// Two children: the camera viewport and the hint. Measures the hint at the
/// preview width first, gives the camera exactly `P × Q`, and gives the hint
/// `min(C, H − 44 − Q)` when it can scroll in place. Only a viewport too short
/// for both reports `44 + Q + C`, so the whole content scrolls there.
struct PairingCameraLayout: Layout {
    var width: CGFloat
    var viewportHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard width > 0, subviews.count == 2 else { return CGSize(width: max(width, 0), height: 0) }
        let caption = captionSize(subviews)
        return CGSize(width: width,
                      height: PairingReticleGeometry.contentHeight(viewportHeight: viewportHeight,
                                                                   captionHeight: caption.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard width > 0, subviews.count == 2 else { return }
        let caption = captionSize(subviews)
        let preview = PairingReticleGeometry.previewHeight(viewportHeight: viewportHeight,
                                                           captionHeight: caption.height)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY + PairingReticleGeometry.inset),
                          proposal: ProposedViewSize(width: width, height: preview))
        subviews[1].place(at: CGPoint(x: bounds.minX,
                                     y: bounds.minY + PairingReticleGeometry.inset
                                        + preview + PairingReticleGeometry.spacing),
                          proposal: ProposedViewSize(
                            width: width,
                            height: PairingReticleGeometry.hintViewportHeight(
                                viewportHeight: viewportHeight,
                                captionHeight: caption.height)))
    }

    /// The hint at the preview width, with the current locale and Dynamic
    /// Type: exactly the size it is then placed at. Measured on every pass so
    /// a type-size change is never served from a stale cache.
    private func captionSize(_ subviews: Subviews) -> CGSize {
        subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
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
///
/// The Network pairing sheet opts into targeting: one centered square is
/// both VisionKit's `regionOfInterest` and the drawn reticle, reconciled on
/// native layout, window transitions and representable updates. The Wi-Fi
/// pairing call passes nothing, keeping its viewport, scan extent, callback
/// and stop behavior.
struct ScannerRepresentable: UIViewControllerRepresentable {
    var presentation: Int
    var onPayload: (Int, String) -> Void
    var onStartError: (Int, ScannerStartError) -> Void
    var allowed: (() -> Bool)? = nil
    /// Opt-in targeting (Network pairing only); off by default.
    var targeted: Bool = false
    /// The visible part of this view in its own coordinates (nil = all of
    /// it). Targeted delivery suspends while the reticle ink is not fully
    /// inside it.
    var visibleBounds: CGRect? = nil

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
        context.coordinator.visibleBounds = visibleBounds
        if let allowed, !allowed() { scanner.stopScanning(); return }
        context.coordinator.single = allowed != nil
        if targeted {
            // Geometry first: a running session only takes its region and
            // marks in place, never a restart.
            context.coordinator.installIfNeeded(on: scanner)
            context.coordinator.reconcile(scanner)
            return
        }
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
        coordinator.teardown(scanner)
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

        /// Opt-in targeting state; nil on the untargeted Wi-Fi path.
        private var targeting: PairingScannerTargeting?
        /// The visible camera rectangle in scanner coordinates, from the
        /// representable. Reapplied on every reconcile.
        var visibleBounds: CGRect?
        private weak var overlay: ReticleOverlay?
        /// Guards against re-entrant layout while an action is being applied.
        private var applying = false

        init(presentation: Int,
             onPayload: @escaping (Int, String) -> Void,
             onStartError: @escaping (Int, ScannerStartError) -> Void) {
            self.presentation = presentation
            self.onPayload = onPayload
            self.onStartError = onStartError
        }

        /// Mounts the reticle over VisionKit's own preview and starts the pure
        /// targeting machine. The overlay is noninteractive, hidden from
        /// accessibility, and pinned to the container's edges once.
        func installIfNeeded(on scanner: DataScannerViewController) {
            guard overlay == nil else { return }
            targeting = PairingScannerTargeting()
            let overlay = ReticleOverlay()
            overlay.coordinator = self
            overlay.scanner = scanner
            overlay.isUserInteractionEnabled = false
            overlay.isAccessibilityElement = false
            overlay.accessibilityElementsHidden = true
            overlay.backgroundColor = .clear
            overlay.isOpaque = false
            overlay.contentMode = .redraw
            overlay.translatesAutoresizingMaskIntoConstraints = false
            // Assigned before mounting: `didMoveToWindow` reconciles during
            // `addSubview` on an attached container and must find its marks.
            self.overlay = overlay
            scanner.overlayContainerView.addSubview(overlay)
            NSLayoutConstraint.activate([
                overlay.topAnchor.constraint(equalTo: scanner.overlayContainerView.topAnchor),
                overlay.bottomAnchor.constraint(equalTo: scanner.overlayContainerView.bottomAnchor),
                overlay.leadingAnchor.constraint(equalTo: scanner.overlayContainerView.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: scanner.overlayContainerView.trailingAnchor),
            ])
        }

        /// One reconcile from a representable update, native layout or window
        /// transition. Attachment is read from the scanner's own view, so a
        /// detached view never targets, starts or delivers even while its
        /// bounds stay positive. The scanner's own state wins: a session the
        /// system ended restarts on the next valid layout, a running one is
        /// never restarted.
        func reconcile(_ scanner: DataScannerViewController) {
            guard !applying, var targeting else { return }
            if targeting.started, !scanner.isScanning { targeting.sessionEnded() }
            let actions = targeting.layout(scannerBounds: scanner.view.bounds,
                                           attached: scanner.view.window != nil,
                                           visible: visibleBounds)
            self.targeting = targeting
            apply(actions, to: scanner)
        }

        func teardown(_ scanner: DataScannerViewController) {
            guard var targeting else { return }
            let actions = targeting.teardown()
            self.targeting = targeting
            apply(actions, to: scanner)
            overlay?.removeFromSuperview()
            overlay = nil
        }

        private func apply(_ actions: [PairingScannerTargeting.Action], to scanner: DataScannerViewController) {
            guard !applying else { return }
            applying = true
            defer { applying = false }
            for action in actions {
                switch action {
                case .region(let region):
                    scanner.regionOfInterest = region
                case .marks(let marks):
                    overlay?.marks = marks
                case .stop:
                    scanner.stopScanning()
                case .start:
                    guard DataScannerViewController.isSupported, DataScannerViewController.isAvailable else {
                        targeting?.startFailed()
                        DispatchQueue.main.async { [presentation, onStartError] in
                            onStartError(presentation, .unavailable)
                        }
                        continue
                    }
                    do {
                        try scanner.startScanning()
                    } catch {
                        targeting?.startFailed()
                        DispatchQueue.main.async { [presentation, onStartError] in
                            onStartError(presentation, .failed)
                        }
                    }
                }
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            // A targeted session delivers only while attached and running on
            // a valid region.
            if let targeting, !targeting.acceptsDelivery { return }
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

/// The reticle over VisionKit's own preview. Noninteractive and hidden from
/// accessibility; the square is the shared geometry converted once from the
/// scanner's view into overlay-local coordinates. A plain `draw` means no
/// implicit layer animation, so the marks never resize smoothly.
final class ReticleOverlay: UIView {
    weak var coordinator: ScannerRepresentable.Coordinator?
    weak var scanner: DataScannerViewController?
    /// The shared square in scanner coordinates; nil hides the marks.
    var marks: CGRect? {
        didSet { setNeedsDisplay() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Attach and detach are reconciled here: bounds can stay positive
        // across a window change, so layout alone cannot see it.
        guard let scanner else { return }
        coordinator?.reconcile(scanner)
        if marks != nil { setNeedsDisplay() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let scanner else { return }
        coordinator?.reconcile(scanner)
        if marks != nil { setNeedsDisplay() }
    }

    override func draw(_ rect: CGRect) {
        guard let marks, let scanner, let context = UIGraphicsGetCurrentContext() else { return }
        // Explicitly converted: the overlay is not assumed to share the
        // scanner's origin, and the square is never re-centered here.
        let local = convert(marks, from: scanner.view)
        let path = CGMutablePath()
        for segment in PairingReticleGeometry.segments(in: local) {
            path.move(to: segment.arm)
            path.addLine(to: segment.vertex)
            path.addLine(to: segment.drop)
        }
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        // Contrast stroke first, then the white reticle on the same path.
        context.addPath(path)
        context.setLineWidth(5)
        context.setStrokeColor(UIColor.black.withAlphaComponent(0.5).cgColor)
        context.strokePath()
        context.addPath(path)
        context.setLineWidth(3)
        context.setStrokeColor(UIColor.white.cgColor)
        context.strokePath()
        context.restoreGState()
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
