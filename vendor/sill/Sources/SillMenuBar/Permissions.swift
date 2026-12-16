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
    static let resumeSetup = "--resume-permissions"

    struct Checks {
        var screenRecording: @MainActor (StreamCoordinator?) -> Bool = {
            $0?.captureAccessEffective ?? CGPreflightScreenCaptureAccess()
        }
        var screenPreflight: () -> Bool = CGPreflightScreenCaptureAccess
        var captureReadiness: @MainActor (StreamCoordinator?) -> CaptureReadiness? = { $0?.captureReadiness }
        var captureProbe: @MainActor (StreamCoordinator?) async -> CaptureReadiness = {
            await $0?.checkCaptureAccess() ?? .unchecked
        }
        var unlockedRevision: () -> UInt64? = { SessionLock.shared.unlockedRevision }
        var requestScreenAccess: () -> Bool = CGRequestScreenCaptureAccess
        var openSettings: @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
        var accessibility: () -> Bool = AXIsProcessTrusted
        var clipboard: () -> ClipboardPolicy.MacAccess = MacClipboard.access
        /// Removable Volumes as macOS last said it (RemovableVolumesAccess, which never
        /// prompts and never looks at a drive).
        var volumes: () -> RemovableVolumesAccess.Access = { RemovableVolumesAccess.read() }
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
    /// Settings › Sharing's clipboard section says so while it does not allow every read. Read with
    /// the rest (MacClipboard.access), which never reads the clipboard itself; `.allowed` until then.
    private(set) var clipboardAccess = ClipboardPolicy.MacAccess.allowed
    /// Removable Volumes, for the Apps list's external drives: its row in Settings ›
    /// Permissions, read with the rest.
    private(set) var removableVolumes = RemovableVolumesAccess.Access.unknown
    private(set) var automation: PermissionChecklist.Automation = .notRunning
    @ObservationIgnored private var automationCheck: Task<Void, Never>?

    var allGranted: Bool { screenRecording && accessibility }
    var canCheckScreenCapture: Bool { checks.unlockedRevision() != nil && checks.captureReadiness(coordinator) != nil }
    var screenSetupDetail: String? {
        guard captureReadiness != .checking, captureReadiness != .unavailable(.locked) else { return nil }
        if screenSetupStarted && !screenRecording && (captureReadiness == .unchecked || captureReadiness == .denied) {
            return "Turn on AppShare in Privacy & Security › Screen & System Audio Recording, then return here and check access. If macOS reopens AppShare, go to AppShare Settings › Permissions."
        }
        if checks.captureReadiness(coordinator) == nil { return "The Mac host must be running to verify window capture." }
        if captureReadiness == .unchecked {
            return "To show windows on your device, click Check Access. If macOS asks, allow Screen Recording for AppShare."
        }
        return nil
    }
    var relaunchSuggested: Bool {
        canCheckScreenCapture && (captureReadiness == .unchecked || captureReadiness == .denied) &&
            checklist.offersRelaunch(returnedFromScreenSetup: returnedFromScreenSetup)
    }

    static func discovery(_ snapshot: HostStatusSnapshot?) -> PermissionChecklist.Network {
        guard let snapshot else { return .hostUnavailable }
        if snapshot.remote?.identityProblem != nil { return .hostUnavailable }
        if case .unavailable? = snapshot.remote?.homeDoor { return .hostUnavailable }
        switch snapshot.network {
        case .advertising: return snapshot.firewall?.blocksDevices == true ? .firewall : .discoverable
        case .waiting: return .unavailable
        case .failed: return .failed
        case .starting, .registering: return .checking
        case .notAdvertised: return .hostUnavailable
        }
    }

    var checklist: PermissionChecklist {
        let network = Self.discovery(coordinator?.status.snapshot)
        return PermissionChecklist(screenRecording: screenRecording, accessibility: accessibility,
                                   network: network, clipboardEnabled: settings.config.shareClipboard,
                                   clipboardAllowed: clipboardAccess == .allowed,
                                   removableVolumes: removableVolumes, automation: automation)
    }

    /// Only inside Sill.app: relaunching the bare binary would open its folder instead.
    let canRelaunch = Bundle.main.bundleURL.pathExtension == "app"

    @ObservationIgnored private let settings: HostSettings
    @ObservationIgnored private let checks: Checks
    /// The host whose CaptureAccessGate every capture guard shares; set when AppModel makes it.
    @ObservationIgnored weak var coordinator: StreamCoordinator? {
        didSet { captureCheck = nil; refresh() }
    }
    private enum CaptureCheckIntent { case passive, userRequested, freshlyGranted }
    @ObservationIgnored private var captureCheck: (revision: UInt64, intent: CaptureCheckIntent)?

    init(settings: HostSettings, checks: Checks = Checks()) {
        self.settings = settings
        self.checks = checks
        screenRecording = checks.screenRecording(nil)
        accessibility = checks.accessibility()
        removableVolumes = checks.volumes()
    }

    func refresh() {
        let sr = checks.screenRecording(coordinator), ax = checks.accessibility()
        if sr != screenRecording { screenRecording = sr }
        let checking = captureCheck.map { $0.revision == checks.unlockedRevision() } ?? false
        let readiness: CaptureReadiness = checking ? .checking : (checks.captureReadiness(coordinator) ?? .unchecked)
        if readiness != captureReadiness { captureReadiness = readiness }
        if readiness.accessGranted && screenSetupStarted {
            screenSetupStarted = false
            returnedFromScreenSetup = false
        }
        if ax != accessibility { accessibility = ax }
        let clipboard = checks.clipboard()
        if clipboard != clipboardAccess { clipboardAccess = clipboard }
        let volumes = checks.volumes()
        if volumes != removableVolumes { removableVolumes = volumes }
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

    func checkIdleReadiness() {
        guard checks.captureReadiness(coordinator) == .unchecked else { return }
        checkCaptureAccess(.passive)
    }

    /// The button verifies ScreenCaptureKit first because it can work even with a false preflight.
    func checkCaptureAccess() {
        checkCaptureAccess(.userRequested)
    }

    private func checkCaptureAccess(_ intent: CaptureCheckIntent) {
        guard let revision = checks.unlockedRevision() else { refresh(); return }
        // A content query can itself show a macOS consent dialog. A saved "asked" flag is
        // insufficient authority to probe while the menu is idle or AppShare returns from Settings.
        guard intent != .passive || checks.screenPreflight() else { refresh(); return }
        if captureCheck?.revision == revision {
            if intent != .passive { captureCheck?.intent = intent }
            return
        }
        let host = coordinator
        captureCheck = (revision, intent)
        refresh()
        Task { @MainActor [weak self] in
            guard let self, coordinator === host, let started = captureCheck, started.revision == revision else { return }
            var result = CaptureReadiness.unchecked
            if checks.unlockedRevision() == revision, started.intent != .passive || checks.screenPreflight() {
                result = await checks.captureProbe(host)
            }
            guard coordinator === host, let check = captureCheck, check.revision == revision else { return }
            captureCheck = nil
            refresh()
            guard check.intent == .userRequested, checks.unlockedRevision() == revision,
                  result == .denied else { return }
            beginScreenSetup(at: revision)
        }
    }

    /// An Allow click can join a live check. Its successful answer avoids an unnecessary consent request.
    func requestScreenRecording() {
        guard let revision = checks.unlockedRevision() else { refresh(); return }
        refresh()
        guard !screenRecording, checks.unlockedRevision() == revision else { return }
        if captureCheck != nil { checkCaptureAccess(); return }
        beginScreenSetup(at: revision)
    }

    private func beginScreenSetup(at revision: UInt64) {
        guard checks.unlockedRevision() == revision else { return }
        let previouslyAsked = settings.askedScreenRecording
        settings.askedScreenRecording = true
        screenSetupStarted = true
        returnedFromScreenSetup = false
        let alreadyAskedOrAllowed = previouslyAsked || checks.screenPreflight()
        guard checks.unlockedRevision() == revision else { refresh(); return }
        let needsSettings = alreadyAskedOrAllowed || !checks.requestScreenAccess()
        guard checks.unlockedRevision() == revision else { refresh(); return }
        if needsSettings {
            openPrivacyPane(.screenRecording)
        } else {
            checkCaptureAccess(.freshlyGranted)
        }
        refresh()
    }

    func leaveScreenSetup() {
        // An outstanding query may still update the verdict, but must not launch Settings after dismissal.
        captureCheck?.intent = .passive
        screenSetupStarted = false
        returnedFromScreenSetup = false
    }

    func checkAfterScreenSetup() {
        guard screenSetupStarted, !returnedFromScreenSetup else { return }
        returnedFromScreenSetup = true
        checkCaptureAccess(.passive)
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

    /// Allow in System Settings, for the clipboard (Settings › Sharing): Privacy & Security › Paste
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
        if let step, let url = URL(string: step.settingsURL), checks.openSettings(url) { return }
        if let url = URL(string: root) { _ = checks.openSettings(url) }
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

/// A guard refusal the Mac Terminal saw, in the menu's and Settings' words. The pane comes from the
/// shared System Settings anchor (`MacTerminal.AccessHint.Setting` is `PermissionStep`'s raw value),
/// so the detector's answer and the app's pane cannot drift apart.
extension MacTerminal.AccessHint {
    var step: PermissionStep { PermissionStep(rawValue: setting.rawValue) ?? .filesAndFolders }

    var grantArea: String { step == .fullDiskAccess ? "Full Disk Access" : "Files & Folders" }

    /// The menu's one-tap row: opening it lands on the exact Privacy & Security pane. It names
    /// AppShare, the app the person will find there: the shell is its child, so its grant is what counts.
    var menuTitle: String { "Grant Access for AppShare…" }

    var menuSubtitle: String { "The shell can’t read \(path ?? "a protected folder")." }

    var settingsWarning: String {
        "The Terminal shell can’t read \(path ?? "a protected folder") until AppShare is allowed in Privacy & Security › \(grantArea)."
    }
}
