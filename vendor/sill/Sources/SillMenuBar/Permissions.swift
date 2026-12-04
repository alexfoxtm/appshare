import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Observation
import SillHostCore
import StreamProtocol

/// Screen Recording and Accessibility, for Sill itself, and what macOS lets it do with the clipboard
/// (`clipboardAccess`). TCC keys them to the bundle ID plus the code's designated requirement, so a
/// rebuild signed with the same Apple Development identity keeps them, and what Terminal was granted
/// for the SillHost CLI does not carry over.
///
/// Read on demand, never on a background timer: when the menu opens, once a second while the
/// Permissions pane is on screen, when Sill becomes active, and whenever the host's status changes
/// (a revoked Screen Recording stops the capture, which shows up here on the next read).
@MainActor @Observable
final class PermissionsModel {
    struct Checks {
        var screenRecording: @MainActor (StreamCoordinator?) -> Bool = {
            $0?.captureAccessEffective ?? CGPreflightScreenCaptureAccess()
        }
        var accessibility: () -> Bool = AXIsProcessTrusted
        var clipboard: () -> ClipboardPolicy.MacAccess = MacClipboard.access
        var automation: () -> OSStatus? = { ITermAutomation.permissionStatus() }
    }

    /// Effective Screen Recording: preflight, or a live ScreenCaptureKit answer no older than
    /// CaptureAccessGate.lifetime, never over a fresh refusal (StreamCoordinator.captureAccessEffective).
    /// Preflight alone until the coordinator exists.
    private(set) var screenRecording: Bool
    /// What the last live capture check said (the idle panel's and this pane's words), read with the rest.
    /// `.checking` while Check Access runs.
    private(set) var captureReadiness: CaptureReadiness = .unchecked
    private(set) var accessibility: Bool
    private var screenSetupStarted = false
    private var returnedFromScreenSetup = false
    /// What macOS lets Sill do with the clipboard (ClipboardPolicy.MacAccess, macOS 15.4 and later):
    /// Settings › General's clipboard section says so while it does not allow every read. Read with
    /// the rest (MacClipboard.access), which never reads the clipboard itself; `.allowed` until then.
    private(set) var clipboardAccess = ClipboardPolicy.MacAccess.allowed
    private(set) var automation: PermissionChecklist.Automation = .notRunning
    @ObservationIgnored private var automationCheck: Task<Void, Never>?

    var allGranted: Bool { screenRecording && accessibility }
    var relaunchSuggested: Bool {
        captureReadiness != .checking && checklist.offersRelaunch(returnedFromScreenSetup: returnedFromScreenSetup)
    }

    var checklist: PermissionChecklist {
        let network: PermissionChecklist.Network
        switch coordinator?.status.snapshot.network {
        case .advertising: network = .discoverable
        case .waiting, .failed: network = .unavailable
        default: network = .checking
        }
        return PermissionChecklist(screenRecording: screenRecording, accessibility: accessibility,
                                   network: network, clipboardEnabled: settings.config.shareClipboard,
                                   clipboardAllowed: clipboardAccess == .allowed, automation: automation)
    }

    /// Only inside Sill.app: relaunching the bare binary would open its folder instead.
    let canRelaunch = Bundle.main.bundleURL.pathExtension == "app"

    @ObservationIgnored private let settings: HostSettings
    @ObservationIgnored private let checks: Checks
    /// The host whose CaptureAccessGate every capture guard shares; set when AppModel makes it.
    @ObservationIgnored weak var coordinator: StreamCoordinator? {
        didSet { refresh() }
    }
    @ObservationIgnored private var captureCheck: Task<Void, Never>?

    init(settings: HostSettings, checks: Checks = Checks()) {
        self.settings = settings
        self.checks = checks
        screenRecording = checks.screenRecording(nil)
        accessibility = checks.accessibility()
    }

    func refresh() {
        let sr = checks.screenRecording(coordinator), ax = checks.accessibility()
        if sr != screenRecording { screenRecording = sr }
        if sr && screenSetupStarted {
            screenSetupStarted = false
            returnedFromScreenSetup = false
        }
        let readiness: CaptureReadiness = captureCheck != nil ? .checking : (coordinator?.captureReadiness ?? .unchecked)
        if readiness != captureReadiness { captureReadiness = readiness }
        if ax != accessibility { accessibility = ax }
        let clipboard = checks.clipboard()
        if clipboard != clipboardAccess { clipboardAccess = clipboard }
        let dismissed = settings.dismissedPermissionSteps.intersection(checklist.missingCoreGrants)
        if dismissed != settings.dismissedPermissionSteps { settings.dismissedPermissionSteps = dismissed }
    }

    func refreshAutomation() {
        guard automationCheck == nil else { return }
        let status = Self.automationState(checks.automation())
        if status != automation { automation = status }
    }

    func requestAutomation() {
        guard automationCheck == nil else { return }
        guard automation == .notAsked else { openPrivacyPane(.automation); return }
        automation = .checking
        automationCheck = Task { @MainActor [weak self] in
            let status = await Task.detached { ITermAutomation.permissionStatus(requestConsent: true) }.value
            guard let self else { return }
            automationCheck = nil
            automation = Self.automationState(status)
        }
    }

    private static func automationState(_ status: OSStatus?) -> PermissionChecklist.Automation {
        switch status {
        case nil: .notRunning
        case noErr: .allowed
        case OSStatus(errAEEventWouldRequireUserConsent): .notAsked
        case OSStatus(errAEEventNotPermitted): .denied
        default: .unavailable
        }
    }

    /// Check Access: one bounded live ScreenCaptureKit query (StreamCoordinator.checkCaptureAccess), the
    /// public way to learn whether macOS serves AppShare now. It reads and writes no TCC record and
    /// approves nothing; macOS shows its own alert if it has never asked about AppShare.
    func checkIdleReadiness() {
        guard let coordinator, coordinator.captureReadiness == .unchecked,
              screenRecording || settings.askedScreenRecording else { return }
        checkCaptureAccess()
    }

    func checkCaptureAccess() {
        guard captureCheck == nil, let coordinator else { refresh(); return }
        captureCheck = Task { @MainActor [weak self] in
            _ = await coordinator.checkCaptureAccess()
            self?.captureCheck = nil
            self?.refresh()
        }
        refresh()
    }

    /// Allow… for Screen Recording. The first time, the system's own alert, which offers System
    /// Settings. A saved preference can outlive the code signature that originally asked.
    func requestScreenRecording() {
        let previouslyAsked = settings.askedScreenRecording
        settings.askedScreenRecording = true
        screenSetupStarted = true
        returnedFromScreenSetup = false
        if previouslyAsked {
            openPrivacyPane(.screenRecording)
        } else {
            _ = CGRequestScreenCaptureAccess()
        }
        refresh()
    }

    func checkAfterScreenSetup() {
        guard screenSetupStarted, !returnedFromScreenSetup else { return }
        returnedFromScreenSetup = true
        checkCaptureAccess()
    }

    /// Allow… for Accessibility: the system's alert once, then the pane. A grant takes effect at
    /// once, no relaunch.
    func requestAccessibility() {
        let previouslyAsked = settings.askedAccessibility
        settings.askedAccessibility = true
        if previouslyAsked {
            openPrivacyPane(.accessibility)
        } else {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        refresh()
    }

    /// Allow in System Settings, for the clipboard (Settings › General): Privacy & Security › Paste
    /// from Other Apps, where the person sets Sill to Allow. While macOS has not asked about Sill yet
    /// (`notAsked`), it is not listed there, so one read first has macOS ask (MacClipboard.askOnce),
    /// and the pane opens once that alert is answered.
    func allowClipboard() {
        guard clipboardAccess == .notAsked else { openPrivacyPane(.clipboard); return }
        MacClipboard.askOnce { [weak self] in
            Task { @MainActor in
                self?.refresh()
                self?.openPrivacyPane(.clipboard)
            }
        }
    }

    /// System Settings › Privacy & Security, at `anchor`'s pane when that link opens, else at the
    /// top of Privacy & Security.
    func openPrivacyPane(_ step: PermissionStep? = nil) {
        let root = "x-apple.systempreferences:com.apple.preference.security"
        if let step, let url = URL(string: step.settingsURL), NSWorkspace.shared.open(url) { return }
        if let url = URL(string: root) { NSWorkspace.shared.open(url) }
    }

    func openLocalNetwork() { openPrivacyPane(.localNetwork) }

    /// Quits and opens Sill again, so a Screen Recording grant takes effect. A shell outlives this
    /// process, waits until it has exited, then has LaunchServices open the bundle, so Sill, not
    /// the shell, is the responsible process for its permissions. From a button or menu action
    /// only: terminate can run a modal loop (see AppDelegate).
    func relaunch() {
        relaunch(arguments: [])
    }

    func relaunch(arguments: [String]) {
        if canRelaunch {
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: "/bin/sh")
            let command = #"while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done; shift; if [ "$#" -eq 0 ]; then exec /usr/bin/open "$0"; fi; exec /usr/bin/open "$0" --args "$@""#
            shell.arguments = ["-c", command, Bundle.main.bundlePath, String(ProcessInfo.processInfo.processIdentifier)] + arguments
            do { try shell.run() } catch {
                print("Relaunch failed: \(error.localizedDescription)")
                return
            }
        }
        NSApp.terminate(nil)
    }
}
