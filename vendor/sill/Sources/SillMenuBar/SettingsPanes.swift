import AppKit
import Combine
import SwiftUI
import SillHostCore
import StreamProtocol

/// One Settings tab: a grouped Form in the window's fixed size (SettingsWindowFit). The controls
/// bind straight to `settings.config`, whose didSet is the one path to the host (see HostSettings).
struct SettingsPane: View {
    let tab: SettingsTab
    let model: AppModel
    /// The previews (DebugHooks): General's update section in this state instead of the live one,
    /// so a render does not depend on what an earlier run stored.
    var previewUpdates: UpdatePolicy.Pane?
    /// …and its clipboard section with macOS's answer as given, never read from this Mac.
    var previewClipboardAccess: ClipboardPolicy.MacAccess?
    /// …and what the macOS firewall does as given (FirewallRule), never asked.
    var previewFirewall: FirewallRule.Verdict?
    var previewPermissions: PermissionChecklist?
    /// Switches the Settings window's tab (the Devices route in Sharing). None in previews.
    var openTab: ((SettingsTab) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // What this tab is for, in one small line, as System Settings names its pages.
            Text(tab.purpose)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, AppShareDesign.Space.lg)
                .padding(.top, AppShareDesign.Space.sm)
                .padding(.bottom, AppShareDesign.Space.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                switch tab {
                case .general: GeneralPane(model: model, settings: model.settings, previewUpdates: previewUpdates)
                case .connection: ConnectionPane(model: model, settings: model.settings, previewFirewall: previewFirewall)
                case .sharing: SharingPane(model: model, settings: model.settings, previewClipboardAccess: previewClipboardAccess,
                                           openTab: openTab)
                case .audio: AudioPane(model: model, settings: model.settings)
                case .display: DisplayPane(model: model, settings: model.settings)
                case .devices: LiveDevicesPane(model: model, settings: model.settings)
                case .permissions: PermissionsPane(model: model, preview: previewPermissions)
                case .remoteAccess: LiveRemoteAccessPane(model: model, settings: model.settings)
                case .iosDevices: LiveIPadRefreshPane(model: model)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .controlSize(.regular)
        }
        .frame(width: SettingsTabController.detailWidth)
        // No tint over the whole Form: the native controls own their selection and focus colours
        // (a graphite tint repainted every control, not just the surfaces around them).
        .background(AppShareAppearance.canvas)
        .environment(\.colorScheme, .dark)
        // Permissions and the login item change behind Sill's back, in System Settings. Re-read
        // them once a second, only while this tab is on screen, and when Sill becomes active; an
        // idle Sill with Settings closed wakes for nothing. The Devices and Remote Access panes
        // follow the host's status, which is pushed, so they poll nothing; iPhone & iPad scans when it
        // opens and on request only.
        .task(id: model.visibleSettingsTab == tab) {
            // Connection on screen: whether the macOS firewall blocks Sill, asked again (FirewallCheck).
            if model.visibleSettingsTab == tab, tab == .connection { model.coordinator?.checkFirewall() }
            guard model.visibleSettingsTab == tab, tab != .devices, tab != .remoteAccess,
                  tab != .iosDevices else { return }
            while !Task.isCancelled {
                model.permissions.refresh()
                if tab == .permissions, !model.synthetic { model.permissions.refreshAutomation() }
                model.loginItem.refresh()
                model.signInVerifier.refresh()
                // Where Sill runs, for Update Now (nothing unless a release is offered and it is available).
                if tab == .general { model.updater.refresh() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.loginItem.refresh()
            model.signInVerifier.refresh()
            if tab == .general { model.updater.refresh() }
            // Back from Terminal with the command run: Connection's firewall line follows.
            if model.visibleSettingsTab == tab, tab == .connection { model.coordinator?.checkFirewall() }
        }
    }
}

/// Footer text the way System Settings sets it: small, secondary, from the leading edge.
struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A disclosure's open state: open while `active` (its setting is on, or needs attention)
/// unless the person has opened or closed it themselves. So a collapsed disclosure never hides
/// a state that matters.
func disclosureOpen(_ choice: Binding<Bool?>, while active: Bool) -> Binding<Bool> {
    Binding(get: { choice.wrappedValue ?? active }, set: { choice.wrappedValue = $0 })
}

/// A problem line identified by its symbol and text.
struct Warning: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(AppShareAppearance.ink)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A system error message inside a sentence of ours: without its own full stop.
func withoutFullStop(_ text: String) -> String {
    text.hasSuffix(".") ? String(text.dropLast()) : text
}

// MARK: General

/// Startup, updates and this Mac: what the app is and where it starts.
private struct GeneralPane: View {
    let model: AppModel
    @Bindable var settings: HostSettings
    var previewUpdates: UpdatePolicy.Pane?

    private static let runsFromApplications = Bundle.main.bundlePath.hasPrefix("/Applications/")

    var body: some View {
        Form {
            Section("Startup") {
                Toggle("Launch at login", isOn: Binding(get: { model.loginItem.isOn }, set: { model.loginItem.set($0) }))
                    .disabled(!model.loginItem.available)
                if !model.loginItem.available {
                    Footnote("Available when AppShare runs from its app bundle.")
                } else if model.loginItem.needsApproval {
                    LabeledContent("Waiting for your approval") {
                        Button("Approve in System Settings…") { model.loginItem.openSystemSettings() }
                            .appShareSecondaryAction()
                    }
                }
                if let error = model.loginItem.error {
                    Warning(error).font(.callout)
                }
            }
            Section {
                LabeledContent("Device name") { Text(networkName) }
            } header: {
                Text("This Mac")
            } footer: {
                Footnote("The name nearby devices look for. Change it in Sharing settings, from Connection.")
            }
            if let preview = previewUpdates {
                UpdatesSection(pane: preview, automatic: .constant(true))
            } else if !AppModel.isAppShare {
                UpdatesSection(pane: model.updates.pane, install: model.updater.pane, installAvailable: model.updater.available,
                               automatic: $settings.updateCheck, autoSwitch: model.updater.automaticSwitch,
                               autoUpdate: Binding(get: { model.updater.memory.on }, set: { model.updater.setAutomaticUpdate($0) }),
                               nightlySwitch: model.updater.nightlySwitch,
                               nightly: Binding(get: { model.updater.memory.nightly }, set: { model.updater.setNightly($0) }),
                               actions: UpdatesSection.Actions(checkNow: { model.updates.checkNow() },
                                                               openRelease: { NSWorkspace.shared.open($0) },
                                                               updateNow: { model.updater.updateNow() },
                                                               confirm: { model.updater.confirm() },
                                                               cancel: { model.updater.cancelUpdate() }))
            }
            DisclosureGroup {
                LabeledContent("Application") {
                    Text(Bundle.main.bundlePath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                if !Self.runsFromApplications {
                    Warning("Keep one copy in Applications so login and permission settings apply to this app.")
                }
                HStack {
                    Button("Show Log…") { model.showLog?() }
                        .appShareSecondaryAction()
                    Button("Reveal Log File") {
                        if let url = HostLog.shared.fileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    .appShareSecondaryAction()
                    .disabled(HostLog.shared.fileURL == nil)
                }
            } label: {
                Text("Diagnostics")
            }
            Section {
                // A way out when the status item is hidden (a crowded menu bar, the notch).
                Button("Quit AppShare") { NSApp.terminate(nil) }
                    .appShareSecondaryAction()
            } footer: {
                Footnote("AppShare \(AppModel.version) (\(AppModel.build)). Free and open source.")
            }
        }
    }

    private var networkName: String {
        let snapshot = model.coordinator?.status.snapshot ?? HostStatusSnapshot()
        switch snapshot.network {
        case .advertising(let name): return "“\(name)”"
        case .notAdvertised: return "Not advertised (test pattern mode)"
        case .failed: return "Not visible (the listener failed)"
        case .waiting: return "Not yet (waiting for the network)"
        case .starting, .registering: return "Registering…"
        }
    }
}

// MARK: Connection

/// How devices find and reach this Mac: discovery, Wi-Fi, remote sign-in and the firewall.
private struct ConnectionPane: View {
    let model: AppModel
    @Bindable var settings: HostSettings
    var previewFirewall: FirewallRule.Verdict?

    var body: some View {
        Form {
            Section {
                Toggle("Verify remote screen sign-in",
                       isOn: Binding(get: { model.signInVerifier.isOn }, set: { model.signInVerifier.set($0) }))
                    .disabled(!model.signInVerifier.available)
                if !model.signInVerifier.available {
                    Footnote("Available when AppShare runs from Applications.")
                } else if model.signInVerifier.needsApproval {
                    LabeledContent("Waiting for your approval") {
                        Button("Approve in System Settings…") { model.signInVerifier.openSystemSettings() }
                            .appShareSecondaryAction()
                    }
                } else {
                    Footnote("Checks that AppShare can reach Apple’s Screen Sharing for remote sign-in. The helper returns only a connection result.")
                }
                if let error = model.signInVerifier.error {
                    Warning(error).font(.callout)
                }
            } header: {
                Text("Remote Sign-In")
            }
            Section {
                Button("Open Sharing Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.link)
                .tint(AppShareAppearance.ink)
                Toggle("Direct wireless connection", isOn: Binding(
                    get: { !model.localDesktopMode && settings.config.directWireless },
                    set: { settings.config.directWireless = $0 }))
                    .disabled(model.localDesktopMode)
            } header: {
                Text("Network")
            } footer: {
                Footnote("Connect a nearby iPhone or iPad without shared Wi-Fi. This can interrupt Wi-Fi streaming. Nearby devices can discover this Mac; pairing is required while Require pairing is on.")
            }
            if let firewall = previewFirewall ?? model.coordinator?.status.snapshot.firewall, firewall.blocksDevices {
                FirewallSection(verdict: firewall)
            }
        }
    }
}

// MARK: Sharing

/// What paired devices can use on this Mac: the clipboard, Terminal, files and a virtual desktop.
private struct SharingPane: View {
    let model: AppModel
    @Bindable var settings: HostSettings
    var previewClipboardAccess: ClipboardPolicy.MacAccess?
    /// Switches to another Settings tab; nil in previews.
    var openTab: ((SettingsTab) -> Void)?

    var body: some View {
        Form {
            if model.localDesktopMode {
                Section {
                    Footnote("Local network only. Choose Return to Window Sharing in the AppShare menu to use AppShare Network, Terminal or Virtual Desktop.")
                }
            }
            // The clipboard both ways (HostClipboard): at once, no restart. Each device has its own
            // switch too. macOS's answer is read with the permissions (once a second while this pane
            // shows, and when Sill becomes active), never in a preview.
            ClipboardSection(shareClipboard: $settings.config.shareClipboard,
                             images: $settings.config.shareClipboardImages,
                             access: previewClipboardAccess ?? model.permissions.clipboardAccess,
                             allow: { model.permissions.allowClipboard() })
            if AppModel.isAppShare {
                Section {
                    Toggle("Allow Terminal on paired devices", isOn: Binding(
                        get: { settings.allowMacTerminal }, set: { model.setMacTerminalAllowed($0) }))
                        .disabled(model.terminalSettingPending || model.localDesktopMode)
                    if let problem = model.terminalSettingProblem { Warning(problem) }
                    if let hint = model.coordinator?.status.snapshot.terminalAccessHint {
                        HStack(alignment: .firstTextBaseline) {
                            Warning(hint.settingsWarning)
                            Button("Open Settings…") { model.permissions.openPrivacyPane(hint.step) }
                        }
                    }
                    if model.terminalCleanupUnconfirmed {
                        Button("Try Again") { model.setMacTerminalAllowed(false) }
                            .disabled(model.terminalSettingPending || model.localDesktopMode)
                    }
                } header: {
                    Text("Terminal")
                } footer: {
                    Footnote(model.localDesktopMode
                        ? "Unavailable in Full Desktop Mode. Return to Window Sharing to use Terminal."
                        : "Paired devices can run shell commands as your Mac user while this Mac is unlocked. Turning this off closes their terminals.")
                }
                if let remote = model.remote {
                    ReceivedFilesSection(remote: remote, volumes: model.permissions.removableVolumes)
                }
                VirtualDesktopSection(settings: settings,
                                      paired: model.coordinator?.status.snapshot.remote?.paired ?? [],
                                      unavailable: model.localDesktopMode,
                                      openDevices: openTab.map { open in { open(.devices) } })
            }
        }
    }
}

// MARK: Audio

/// What devices hear and what they can use as a microphone.
private struct AudioPane: View {
    /// The driver's setup as the pane shows it: the queue's answer, or that it hasn't answered.
    private enum MicSetup: Equatable {
        case checking
        case status(AppShareMicrophoneSetup.Status)
        case notResponding
    }
    let model: AppModel
    @Bindable var settings: HostSettings
    /// Read off the main actor, on the microphone queue.
    @State private var micSetup = MicSetup.checking

    var body: some View {
        Form {
            Section {
                Toggle("Use device microphones", isOn: $settings.config.deviceMicrophone)
                if settings.config.deviceMicrophone {
                    switch micSetup {
                    case .status(.ready):
                        Footnote("AppShare Microphone is ready.")
                    case .status(.driverNotLoaded):
                        Warning("Install the AppShare Microphone driver, then restart the Mac.")
                    case .status(.driverUnavailable):
                        Warning("AppShare can’t use the loaded microphone driver. Install the driver that matches this AppShare build, then restart the Mac.")
                    case .checking:
                        Footnote("Checking AppShare Microphone…")
                    case .notResponding:
                        Footnote("The sound system isn’t responding. AppShare will try again when it answers.")
                    }
                }
                if settings.config.deviceMicrophone && AppModel.isAppShare {
                    Toggle("Make AppShare Microphone the Mac’s default input while sharing", isOn: $settings.pickerDefaultInput)
                        .padding(.leading, AppShareAppearance.checkboxTextInset)
                }
            } header: {
                Text("Microphone")
            } footer: {
                Footnote("Choose AppShare Microphone in the shared app. Applies to windows chosen on a paired device. Apps using the Mac’s default input switch too. Active calls keep their input. AppShare restores the previous input when sharing ends.")
            }
            Section {
                Toggle("Send audio (beta)", isOn: $settings.config.sendAudio)
                if settings.config.sendAudio, let problem = model.coordinator?.status.snapshot.audio?.problem {
                    Warning("AppShare \(problem). The picture is unaffected.")
                }
            } header: {
                Text("Sound")
            } footer: {
                Footnote("Beta. Devices play the sound of what you stream: all of the streamed window’s app, or every app for the Desktop. The Mac keeps playing it too. A connected device can also turn this on or off in AppShare and mute playback on its own device. Nothing is recorded.")
            }
        }
        // Core Audio stays off the main actor: the driver is asked on the microphone queue and this
        // pane shows its answer, "checking" while it has none, or that the sound system isn't
        // responding after a bounded wait.
        .task(id: settings.config.deviceMicrophone) { await readMicSetup() }
        // The driver can be installed while the pane is open: re-read when the app comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await readMicSetup() }
        }
    }

    private func readMicSetup() async {
        guard settings.config.deviceMicrophone else { micSetup = .checking; return }
        guard let coordinator = model.coordinator else { micSetup = .checking; return }
        micSetup = .checking
        if let status = await coordinator.microphoneSetupStatus() {
            micSetup = .status(status)
        } else {
            micSetup = .notResponding
        }
    }
}
// MARK: Firewall

/// The macOS firewall keeps devices out (FirewallRule; a user's report of 2026-10-29), in the
/// Permissions pane's style: what it blocks and why that matters, then the Terminal command that
/// unblocks Sill, the running executable's path in it, with Copy; or, for Block all incoming
/// connections, where to turn it off. Nothing while the firewall lets devices in. Sill never runs the
/// command itself (it needs an administrator). Drawn alone in the previews in each verdict.
struct FirewallSection: View {
    let verdict: FirewallRule.Verdict
    @State private var copied = false

    var body: some View {
        if let line = FirewallRule.Copy.paneLine(verdict) {
            let command = FirewallRule.Copy.command(verdict)
            Section {
                LabeledContent {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(AppShareAppearance.ink)
                            .accessibilityHidden(true)
                        if let command {
                            Button(copied ? "Copied" : "Copy") { copy(command) }
                                .appShareSecondaryAction()
                                .help("Copies the command, to paste into Terminal")
                        }
                    }
                } label: {
                    Text("Firewall")
                    Text(line)
                }
                if let lines = FirewallRule.Copy.commandLines(verdict) {
                    // A line for the tool and one for each option, never "--" over "unblockapp".
                    Text(verbatim: lines.joined(separator: "\n"))
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(command ?? "")
                }
            }
        }
    }

    /// The command onto the clipboard, and "Copied" on the button for 2 s (VoiceOver hears it).
    private func copy(_ command: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copied = true
        AccessibilityNotification.Announcement("Copied").post()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

// MARK: Clipboard

/// Share clipboard with devices (HostClipboard, docs/clipboard-plan.md): the switch and its footnote,
/// Include images under it (`HostConfig.shareClipboardImages`, the Mac owner's say on images: indented,
/// with its words, dimmed while the switch above is off), and while the switch is on and macOS does not
/// allow every read Sill makes on its own (ClipboardPolicy.MacAccess), why what is copied here stays on
/// this Mac and the way to allow it. Drawn alone in the previews in each of macOS's answers (DebugHooks).
struct ClipboardSection: View {
    @Binding var shareClipboard: Bool
    @Binding var images: Bool
    let access: ClipboardPolicy.MacAccess
    var allow: () -> Void = {}

    var body: some View {
        Section {
            Toggle("Share clipboard with devices", isOn: $shareClipboard)
            // The form draws the second line as the switch's description, under its title.
            Toggle(isOn: $images) {
                Text(ClipboardPolicy.Copy.macImagesTitle)
                Text(ClipboardPolicy.Copy.macImagesFootnote)
            }
            .padding(.leading, 18)
            .disabled(!shareClipboard)
            if shareClipboard, let warning = ClipboardPolicy.Copy.macAccessWarning(access) {
                VStack(alignment: .leading, spacing: 6) {
                    Warning(warning)
                    if let hint = ClipboardPolicy.Copy.macAccessHint(access) {
                        Text(hint)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button(ClipboardPolicy.Copy.macAccessButton, action: allow)
                        .appShareSecondaryAction()
                }
            }
        } header: {
            Text("Clipboard")
        } footer: {
            Footnote(ClipboardPolicy.Copy.macFootnote)
        }
    }
}

// MARK: Updates

/// Settings › General's update check: the automatic switch, the line (what the last check found, or
/// why Sill cannot check), Open Release Page… while a newer release is offered, and Check Now. With
/// Update Now in this build (`installAvailable`), its button beside them, its progress, its question
/// before a disconnect, and why it cannot run here (docs/one-click-update-plan.md §4.7). Plain values
/// in, so the previews draw every state. Errors show here and in the log, never in an alert.
struct UpdatesSection: View {
    struct Actions {
        var checkNow: () -> Void = {}
        var openRelease: (URL) -> Void = { _ in }
        var updateNow: () -> Void = {}
        var confirm: () -> Void = {}
        var cancel: () -> Void = {}
    }

    let pane: UpdatePolicy.Pane
    var install = UpdateInstallPolicy.Pane()
    var installAvailable = false
    @Binding var automatic: Bool
    /// Automatically update Sill (UpdateAutoPolicy): shown only in a build with Update Now. Settings is the only
    /// place that turns it on (AppUpdater.setAutomaticUpdate).
    var autoSwitch = UpdateAutoPolicy.Switch()
    var autoUpdate: Binding<Bool> = .constant(false)
    /// "Use nightly builds" (plan §16): shown only where Update Now is and a nightly key is compiled in.
    var nightlySwitch = UpdateAutoPolicy.Switch()
    var nightly: Binding<Bool> = .constant(false)
    var actions = Actions()

    var body: some View {
        Section {
            Toggle("Check for updates automatically", isOn: $automatic)
            if autoSwitch.shown {
                Toggle("Automatically update AppShare", isOn: autoUpdate)
                    .disabled(!autoSwitch.enabled)
                // Why it can't act here; said once (Update Now's row may say the same refusal under its button).
                if let note = autoSwitch.note, note != install.note {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if nightlySwitch.shown {
                Toggle("Use nightly builds", isOn: nightly)
                    .disabled(!nightlySwitch.enabled)
                if let note = nightlySwitch.note {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            LabeledContent {
                HStack(spacing: 8) {
                    if install.updateNow {
                        Button(install.updateNowTitle) { actions.updateNow() }
                            .appSharePrimaryAction()
                            .disabled(!install.updateNowEnabled)
                    }
                    if let url = pane.releasePage {
                        Button("Open Release Page…") { actions.openRelease(url) }
                            .appShareSecondaryAction()
                    }
                    Button("Check Now") { actions.checkNow() }
                        .appShareSecondaryAction()
                        .disabled(!pane.canCheck || install.busy)
                }
            } label: {
                // The line, and under it on a line of its own the download's size ("2.4 of 5.9 MB").
                VStack(alignment: .leading, spacing: 2) {
                    if let installed = install.installed {
                        Label(installed, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(AppShareAppearance.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    let result = install.line ?? pane.line
                    if install.line != nil ? install.failed : pane.failed {
                        Warning(result)
                    } else {
                        Text(result).fixedSize(horizontal: false, vertical: true)
                    }
                    if let detail = install.detail {
                        Text(detail)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            // VoiceOver hears Check Now's result, which arrives after the click.
            .onChange(of: pane.resultID) { _, _ in
                AccessibilityNotification.Announcement(pane.line).post()
            }
            // …and each step of an update, and its question.
            .onChange(of: install.announce) { _, line in
                if let line { AccessibilityNotification.Announcement(line).post() }
            }
            if install.progress != nil || install.spinning {
                HStack(spacing: 8) {
                    if let progress = install.progress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView().controlSize(.small)
                        Spacer(minLength: 0)
                    }
                    if install.cancel, install.question == nil {
                        Button("Cancel") { actions.cancel() }
                            .appShareSecondaryAction()
                    }
                }
            }
            if let question = install.question {
                VStack(alignment: .leading, spacing: 8) {
                    Text(question)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button(install.confirmTitle ?? "Update") { actions.confirm() }
                            .appSharePrimaryAction()
                        Button("Cancel") { actions.cancel() }
                            .appShareSecondaryAction()
                    }
                }
            }
            // A copy the automatic update checked waits for its moment: its Cancel beside the note (no progress
            // bar or question to carry it).
            let waitingCancel = install.cancel && install.progress == nil && !install.spinning && install.question == nil
            if let note = install.note {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if waitingCancel {
                        Spacer(minLength: 8)
                        Button("Cancel") { actions.cancel() }
                            .appShareSecondaryAction()
                    }
                }
            } else if waitingCancel {
                HStack {
                    Spacer()
                    Button("Cancel") { actions.cancel() }
                        .appShareSecondaryAction()
                }
            }
        } footer: {
            Footnote(installAvailable ? UpdateInstallPolicy.footnote(automatic: autoSwitch.shown && autoUpdate.wrappedValue,
                                                                     nightly: nightlySwitch.shown && nightly.wrappedValue) : UpdatePolicy.footnote)
        }
    }
}

// MARK: Display

/// What a device sees: the stream's quality, the virtual display it comes from, and the advanced
/// pacing switches.
private struct DisplayPane: View {
    let model: AppModel
    @Bindable var settings: HostSettings
    @State private var retrying = false

    private static let resolutions: [AppSharePopUp<CGFloat>.Choice] = [
        .init(value: 2, title: "Retina"),
        .init(value: 1, title: "Standard"),
    ]

    /// The menu's pair, plus the value a device set between them (a scale is any 1…2 now) so the
    /// pop-up shows what runs rather than the first choice.
    private static func resolutionChoices(_ current: CGFloat) -> [AppSharePopUp<CGFloat>.Choice] {
        guard !resolutions.contains(where: { $0.value == current }) else { return resolutions }
        return [.init(value: current, title: "\(Double(current))x")] + resolutions
    }

    var body: some View {
        let snapshot = model.coordinator?.status.snapshot ?? HostStatusSnapshot()
        Form {
            Section {
                Picker("Frame rate limit", selection: $settings.config.maxFPS) {
                    // A rate a device set (30, 90…) selects no segment otherwise.
                    if ![60, 120].contains(settings.config.maxFPS) {
                        Text("\(settings.config.maxFPS) fps").tag(settings.config.maxFPS)
                    }
                    Text("60 fps").tag(60)
                    Text("120 fps").tag(120)
                }
                .pickerStyle(.segmented)
                popUp("Quality", selection: $settings.config.bitrate, choices: qualities(with: settings.config.bitrate))
                popUp("Resolution", selection: $settings.config.captureScale, choices: Self.resolutionChoices(settings.config.captureScale))
            } header: {
                Text("Video Quality")
            } footer: {
                Footnote("Each device asks for its own screen’s rate, up to this limit. Quality is per 60 fps; a 120 fps stream gets twice as much. \(QualityPreset.fastLinkNote) A new quality applies to the running stream at once; a new frame rate or resolution restarts it for a moment.")
            }
            // Away from home (docs/remote-bundle-plan.md §5): its own quality, which a device away
            // sets too; the menu's Quality stays the home one.
            Section {
                DisclosureGroup {
                    popUp("Quality", selection: $settings.config.awayBitrate, choices: qualities(with: settings.config.awayBitrate))
                    popUp("Resolution", selection: $settings.config.awayCaptureScale, choices: Self.resolutionChoices(settings.config.awayCaptureScale))
                    let route = AppModel.isAppShare ? "over AppShare Network" : "through a VPN or over the internet"
                    Footnote("AppShare streams at these while every connected device is away from home \(route), so a slow connection never starts at your home quality. A device away from home changes these, and never your Quality and Resolution above."
                             + (model.coordinator?.status.snapshot.away == true ? " Streaming at these now." : ""))
                } label: {
                    Text("Away from home")
                }
            }
            Section {
                DisclosureGroup {
                    Toggle("Prioritize encoding speed", isOn: $settings.config.prioritizeSpeed)
                    Footnote("Lower latency when the Mac is busy, at a softer picture.")
                    if AppModel.isAppShare {
                        Toggle("Adaptive frame rate for shared apps", isOn: $settings.adaptiveAppFrames)
                        Footnote("Pilot. Sends fewer frames while a shared window has small updates. Input and motion restore the permitted frame rate.")
                        Toggle("Adaptive frame rate for the Desktop (test)", isOn: $settings.adaptiveDesktopFrames)
                        Footnote("Test. Paces the whole Desktop before encoding and leaves Full Screen Mirror alone. The menu keeps showing the negotiated rate beside the measured one.")
                    }
                    Toggle("Desktop layout on compact devices", isOn: $settings.config.desktopLayout)
                    Footnote("Sizes a shared window like a desktop when the device’s area is tablet-sized, then scales that window onto the device. A phone-sized area is left as it is. Off, the window matches the device’s area. Applies the next time a window is shared, or when the device’s screen size changes.")
                } label: {
                    Text("Advanced")
                }
            }
            if snapshot.softwareEncoder {
                Section {
                    Warning(snapshot.hardwareEncoderStuck
                          ? "The hardware encoder is stuck, so streams use the software encoder: up to 60 fps at Standard resolution. Restarting the Mac fixes this."
                          : "The hardware encoder is busy or not answering, so streams use the software encoder: up to 60 fps at Standard resolution. AppShare switches back by itself once it keeps up again.")
                }
            }
            Section {
                Toggle("Stream from a virtual display", isOn: $settings.config.virtualDisplay)
                LabeledContent("Status") {
                    HStack(spacing: 8) {
                        Text(statusText(snapshot))
                            .multilineTextAlignment(.trailing)
                        if canRetry(snapshot) {
                            Button("Try Again") {
                                retrying = true
                                Task { @MainActor in
                                    await model.coordinator?.retryVirtualDisplay()
                                    retrying = false
                                }
                            }
                            .appShareSecondaryAction()
                            .disabled(retrying || model.coordinator == nil)
                        }
                    }
                }
                if settings.config.virtualDisplay, let failure = snapshot.lastStageFailure {
                    LabeledContent("Last window") {
                        Text("Streamed where it is: \(failure)").multilineTextAlignment(.trailing)
                    }
                }
            } header: {
                Text("Virtual Display")
            } footer: {
                VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
                    Footnote("AppShare moves the window you pick onto an invisible display made for your device, so it keeps updating when other windows cover it and text is drawn at your device’s scale. The window leaves this screen while it streams and comes back when you stop streaming or quit AppShare.")
                    Footnote("Uses a private macOS interface (CGVirtualDisplay). If a macOS update breaks it, AppShare streams the window where it is.")
                }
            }
        }
    }

    private func qualities(with bitrate: Int) -> [AppSharePopUp<Int>.Choice] {
        var choices = QualityPreset.allCases.map { AppSharePopUp<Int>.Choice(value: $0.rawValue, title: $0.title) }
        if QualityPreset(rawValue: bitrate) == nil {
            choices.append(.init(value: bitrate, title: QualityPreset.title(forBitrate: bitrate)))
        }
        return choices
    }

    private func popUp<Value: Hashable>(_ label: String, selection: Binding<Value>,
                                        choices: [AppSharePopUp<Value>.Choice]) -> some View {
        LabeledContent(label) {
            AppSharePopUp(placeholder: nil, choices: choices, selection: Binding(
                get: { selection.wrappedValue },
                set: { if let value = $0 { selection.wrappedValue = value } }
            ))
            .frame(width: 200)
            .accessibilityLabel(Text(label))
        }
    }

    private func statusText(_ s: HostStatusSnapshot) -> String {
        let sr = model.permissions.screenRecording, ax = model.permissions.accessibility
        if s.virtualDisplayAPIMissing, let problem = s.virtualDisplayProblem {
            return "Not available on this version of macOS: \(problem)"
        }
        if !sr && !ax { return "Needs Screen Recording and Accessibility" }
        if !ax { return "Needs Accessibility" }
        if !sr { return "Needs Screen Recording" }
        if let problem = s.virtualDisplayProblem { return "Off for this session: \(problem)" }
        return "Available"
    }

    /// A run-level disable (the system removed the display too often) can be retried; a missing
    /// API or permission cannot.
    private func canRetry(_ s: HostStatusSnapshot) -> Bool {
        s.virtualDisplayProblem != nil && !s.virtualDisplayAPIMissing && model.permissions.allGranted
    }
}
// MARK: Permissions

struct PermissionsPane: View {
    let model: AppModel
    let preview: PermissionChecklist?
    @State private var optionalExpanded: Bool?
    private var permissions: PermissionsModel { model.permissions }
    private var settings: HostSettings { model.settings }

    /// Something optional is not allowed yet: the disclosure opens by itself then.
    private func optionalNeedsAttention(_ checklist: PermissionChecklist) -> Bool {
        !checklist.accessibility || (checklist.clipboardEnabled && !checklist.clipboardAllowed)
            || checklist.automation == .denied || checklist.automation == .unavailable
    }

    var body: some View {
        let checklist = preview ?? permissions.checklist
        let readiness = preview.map {
            $0.screenRecording ? CaptureReadiness.ready(eligibleWindows: 2) : .denied
        } ?? permissions.captureReadiness
        let step = checklist.viewingStep(captureVerified: readiness.accessGranted)
        Form {
            Section {
                LabeledContent {
                    Button("Not Now") { model.closeSettings?() }
                        .appShareSecondaryAction()
                } label: {
                    Text(model.localDesktopMode ? "Set up Full Desktop Mode" : "Set up local viewing")
                    Text("Resume anytime in AppShare Settings › Permissions.")
                }
                discoveryRow(checklist.network)
                captureRow(readiness)
                if preview == nil, permissions.relaunchSuggested {
                    LabeledContent(model.localDesktopMode
                        ? "Relaunching ends active shares and returns to Window Sharing. Check access again after AppShare reopens."
                        : "If you turned on AppShare, reopen it and check access again. Relaunching ends active shares.") {
                        Button(permissions.canRelaunch ? "Relaunch AppShare" : "Quit AppShare") {
                            permissions.relaunch(arguments: [PermissionsModel.resumeSetup])
                        }
                        .appShareSecondaryAction()
                    }
                }
                LabeledContent {
                    Button("Pair Device…") { model.pairDevice() }
                        .appShareSecondaryAction()
                        .disabled(preview == nil && !model.presentation.canPair)
                } label: {
                    Text("3. Pair your device")
                    if model.localDesktopMode {
                        Text("Paired devices on your local network can see and control the whole Mac in Full Desktop Mode. Return to Window Sharing to leave this mode. Remove a device in Settings › Devices to revoke access.")
                    } else if preview == nil && !model.presentation.canPair {
                        Text("Pairing isn’t available yet. Check the AppShare menu and Settings › Devices.")
                    } else if preview == nil && model.coordinator?.status.snapshot.remote?.paired.isEmpty == false {
                        Text("In Saved Macs, tap this Mac to control a display. To use one app window, tap the window icon and choose the window on your device.")
                    } else {
                        Text("Tap Add Mac → Find nearby Macs. If asked, allow Local Network on iPhone or iPad, or Nearby devices on Android.")
                        Text("Select this Mac, tap Scan Mac QR and allow camera access. Confirm on both devices only if the digits match. Older devices can enter the code shown here.")
                    }
                }
            } header: {
                switch step {
                case .discovery: Text("Step 1 of 3 · Find this Mac")
                case .capture: Text("Step 2 of 3 · Verify Screen Recording")
                case .pair: Text("Step 3 of 3 · Connect your device")
                }
            }
            Section {
                // Open while something optional is missing, so its state is never hidden.
                DisclosureGroup(isExpanded: disclosureOpen($optionalExpanded, while: optionalNeedsAttention(checklist))) {
                    optionalRows(checklist)
                } label: {
                    Text("Optional features")
                }
            } footer: {
                Footnote("Viewing needs none of these. Set up clipboard sharing in Sharing and device microphones in Audio. Choose app audio when sharing.")
            }
        }
        // A permission granted in System Settings arrives silently: the row and the step change
        // in place under the person. onChange fires only on a real change, so each grant is said
        // once, and a refresh that reads the same says nothing.
        .onChange(of: checklist) { old, new in
            guard let line = Self.grantAnnouncement(from: old, to: new) else { return }
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: line,
                                            .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    /// What to announce when permissions arrive while the pane is open: the grant, once.
    static func grantAnnouncement(from old: PermissionChecklist, to new: PermissionChecklist) -> String? {
        var granted: [String] = []
        if !old.screenRecording && new.screenRecording { granted.append("Screen Recording") }
        if !old.accessibility && new.accessibility { granted.append("Accessibility") }
        switch granted.count {
        case 0: return nil
        case 1: return "\(granted[0]) is now allowed."
        default: return "\(granted.joined(separator: " and ")) are now allowed."
        }
    }

    private func discoveryRow(_ network: PermissionChecklist.Network) -> some View {
        LabeledContent {
            switch network {
            case .firewall:
                Button("Open Connection…") { model.showSettings?(.connection) }
                    .appShareSecondaryAction()
                    .accessibilityHint("Opens AppShare Settings › Connection to review the firewall notice.")
            case .hostUnavailable:
                Button("Open Devices…") { model.showSettings?(.devices) }
                    .appShareSecondaryAction()
                    .accessibilityHint("Opens AppShare Settings › Devices for this Mac’s connection details.")
            default:
                Button("Local Network…") { permissions.openLocalNetwork() }
                    .appShareSecondaryAction()
                    .accessibilityHint("Opens System Settings to review Local Network access for AppShare.")
            }
        } label: {
            Text("1. Local Network")
            Text(network.guidance)
            if network == .discoverable, preview == nil, let name = model.presentation.advertisedName {
                Text("Look for \(name) under Find nearby Macs in AppShare.")
            }
        }
    }

    private func captureRow(_ readiness: CaptureReadiness) -> some View {
        LabeledContent {
            Button(readiness == .checking ? "Checking…" : "Check Access") {
                permissions.checkCaptureAccess()
            }
            .appShareSecondaryAction()
            .disabled(readiness == .checking || (preview == nil && !permissions.canCheckScreenCapture))
            .accessibilityHint("Checks screen capture and opens Screen Recording setup if macOS refuses access.")
            if case .unavailable = readiness, readiness != .unavailable(.locked), !permissions.screenRecording {
                Button("Screen Recording…") { permissions.requestScreenRecording() }
                    .appShareSecondaryAction()
                    .disabled(!permissions.canCheckScreenCapture)
            }
        } label: {
            if model.localDesktopMode && readiness.accessGranted {
                Text("2. Screen Recording · Access verified")
            } else {
                Text("2. Screen Recording · \(readiness.title)")
                if case .ready(.some(0)) = readiness {
                    Text("Access verified. Open a window to share and check again.")
                } else if let detail = (preview == nil ? permissions.screenSetupDetail : nil) ?? readiness.detail {
                    Text(detail)
                }
            }
        }
    }

    @ViewBuilder private func optionalRows(_ checklist: PermissionChecklist) -> some View {
        switch checklist.removableVolumes {
        case .allowed:
            PermissionRow(title: RemovableVolumesAccess.title, icon: "externaldrive",
                          explanation: RemovableVolumesAccess.explanation,
                          allowed: true, button: nil, action: {})
        case .denied, .unknown:
            PermissionRow(title: RemovableVolumesAccess.title, icon: "externaldrive",
                          explanation: RemovableVolumesAccess.explanation,
                          allowed: false, button: RemovableVolumesAccess.openSettings,
                          action: { permissions.openPrivacyPane(.filesAndFolders) })
        case .notAsked:
            PermissionRow(title: RemovableVolumesAccess.title, icon: "externaldrive",
                          explanation: RemovableVolumesAccess.explanation,
                          allowed: false, status: RemovableVolumesAccess.notAsked,
                          button: nil, action: {})
        }
        PermissionRow(title: "Accessibility", icon: "accessibility",
                      explanation: "Let paired devices click, scroll and type, and let AppShare move and resize shared windows.",
                      allowed: checklist.accessibility,
                      button: settings.askedAccessibility ? "Open Settings…" : "Allow…",
                      action: permissions.requestAccessibility)
        if checklist.clipboardEnabled {
            PermissionRow(title: "Paste from Other Apps", icon: "clipboard",
                          explanation: "Set AppShare to Allow to sync copied text while Share clipboard is on.",
                          allowed: checklist.clipboardAllowed,
                          button: permissions.clipboardAccess == .notAsked ? "Allow…" : "Open Settings…",
                          action: permissions.allowClipboard)
        }
        let state = checklist.automation
        let status: String? = switch state {
        case .notRunning: "Open iTerm2 to check"
        case .checking: "Checking…"
        case .unavailable: "Couldn’t check access"
        default: nil
        }
        PermissionRow(title: "Automation · iTerm2", icon: "terminal",
                      explanation: "Allow AppShare to control iTerm2 to type in a shared iTerm2 session.",
                      allowed: state == .allowed, status: status,
                      button: state == .notAsked ? "Allow…" :
                          (state == .denied || state == .unavailable ? "Open Settings…" : nil),
                      action: permissions.requestAutomation)
    }
}

private struct PermissionRow: View {
    let title: String
    let icon: String
    let explanation: String
    let allowed: Bool
    var status: String?
    let button: String?
    let action: () -> Void

    var body: some View {
        LabeledContent {
            if allowed {
                Label(status ?? "Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(AppShareAppearance.ink)
            } else if let button {
                Button(button, action: action)
                    .appShareSecondaryAction()
                    .accessibilityLabel("\(button) \(title)")
            }
        } label: {
            Label {
                VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
                    Text(title)
                    Text(explanation)
                        .foregroundStyle(.secondary)
                    if !allowed, let status {
                        Text(status).foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: icon).accessibilityHidden(true)
            }
        }
    }
}

private struct VirtualDesktopBundleField: View {
    @Bindable var settings: HostSettings
    @State private var draft = ""
    @State private var rejected = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
            TextField("Apps, by bundle ID", text: $draft)
                .focused($focused)
                .onAppear { draft = stored }
                .onChange(of: settings.virtualDesktopApproval.recipient) { _, _ in
                    guard !focused else { return }
                    draft = stored
                    rejected = false
                }
                .onSubmit { commit() }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { commit() }
                }
            if rejected {
                Footnote("Use bundle IDs separated by commas, for example com.apple.TextEdit.")
            }
        }
    }

    private var stored: String { settings.virtualDesktopApproval.bundleIDs.joined(separator: ", ") }

    /// Saves only a list every entry of which the existing parser accepts. A rejected entry stays
    /// in the field, with the reason, and the saved approval is untouched (never widened).
    private func commit() {
        let entries = draft.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard entries.allSatisfy({ VirtualDesktopMode.bundleID($0) != nil }) else {
            rejected = true
            return
        }
        var next = settings.virtualDesktopApproval
        next.bundleIDs = entries
        settings.virtualDesktopApproval = next.normalized()
        draft = stored
        rejected = false
    }
}

private struct VirtualDesktopSection: View {
    @Bindable var settings: HostSettings
    let paired: [PairedDeviceSummary]
    var unavailable = false
    /// Shows the Devices tab: the way out of the no-device state.
    var openDevices: (() -> Void)?

    var body: some View {
        let approval = settings.virtualDesktopApproval
        let accepted = approval.normalized()
        let deviceChosen = paired.contains { $0.id == accepted.recipient }
        Section {
            Group {
                Toggle("Virtual Desktop for one paired device", isOn: Binding(
                    get: { settings.virtualDesktopApproval.enabled },
                    set: { on in
                        var next = settings.virtualDesktopApproval
                        next.enabled = on
                        settings.virtualDesktopApproval = next
                    }))
                Picker("Device", selection: Binding(
                    get: { settings.virtualDesktopApproval.recipient },
                    set: { recipient in
                        var next = settings.virtualDesktopApproval
                        next.recipient = recipient
                        settings.virtualDesktopApproval = next
                    })) {
                    Text("None").tag("")
                    ForEach(paired) { device in
                        Text(device.name).tag(device.id)
                    }
                }
                .disabled(paired.isEmpty && approval.recipient.isEmpty)
                VirtualDesktopBundleField(settings: settings)
                Toggle("Also allow pointer and keyboard", isOn: Binding(
                    get: { settings.virtualDesktopApproval.control },
                    set: { on in
                        var next = settings.virtualDesktopApproval
                        next.control = on
                        settings.virtualDesktopApproval = next
                    }))
                Picker("Keep the display after the session", selection: Binding(
                    get: { settings.virtualDesktopApproval.retention.rawValue },
                    set: { seconds in
                        guard let retention = VirtualDesktopMode.Retention.host(seconds) else { return }
                        var next = settings.virtualDesktopApproval
                        next.retention = retention
                        settings.virtualDesktopApproval = next
                    })) {
                    Text("5 seconds").tag(5)
                    Text("30 seconds").tag(30)
                }
            }
            .disabled(unavailable)
            if !unavailable, approval.enabled, (!deviceChosen || accepted.bundleIDs.isEmpty) {
                VirtualDesktopNeeds(deviceChosen: deviceChosen, hasDevices: !paired.isEmpty,
                                    hasApps: !accepted.bundleIDs.isEmpty, openDevices: openDevices)
            }
        } header: {
            Text("Virtual Desktop")
        } footer: {
            if unavailable {
                Footnote("Unavailable in Full Desktop Mode. Return to Window Sharing to use Virtual Desktop.")
            } else {
                Footnote("Off until you turn it on here. The chosen device, when its app says it can, gets the apps you list on a display AppShare creates for that session. Your desktop is not used instead. Pointer and keyboard stay off unless you allow them. Stopping, disconnecting, locking, or removing the device ends the session immediately. The display itself can remain for the time you pick, with nothing shared, so its windows can move back. Another device keeps the usual one-window share.")
            }
        }
    }
}

/// Why an enabled Virtual Desktop cannot start, in the same terms the mode itself uses: no paired
/// device chosen, or no bundle ID it accepts. Neither changes the saved approval.
private struct VirtualDesktopNeeds: View {
    let deviceChosen: Bool
    let hasDevices: Bool
    let hasApps: Bool
    let openDevices: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
            if !deviceChosen {
                Warning(hasDevices ? "Choose one paired device." : "No device is paired yet.")
            }
            if !hasApps {
                Warning("Add at least one app’s bundle ID.")
            }
            Footnote("Until both are set, sharing stays one window at a time.")
            if !hasDevices, let openDevices {
                Button("Open Devices", action: openDevices)
                    .appShareSecondaryAction()
            }
        }
    }
}

private struct ReceivedFilesSection: View {
    let remote: RemoteAccess
    let volumes: RemovableVolumesAccess.Access
    @State private var folder = ""
    @State private var usable = true
    @State private var problem: String?

    var body: some View {
        Section("Received Files") {
            Text(folder.isEmpty ? "Choose a destination" : folder).textSelection(.enabled)
            HStack {
                Button("Choose Folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.canCreateDirectories = true
                    panel.resolvesAliases = false
                    if panel.runModal() == .OK, let url = panel.url { choose(url.path) }
                }
                // Available whenever it would change something, and whenever the folder cannot be
                // used: then it is the button that tries to make the default folder again.
                if folder != remote.defaultFileFolder || !usable { Button("Reset to Default") { choose(remote.defaultFileFolder) } }
                if !folder.isEmpty {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder)]) }
                }
            }
            if let problem { Warning(problem) }
            if let warning = RemovableVolumesAccess.folderWarning(folderPath: folder.isEmpty ? nil : folder, access: volumes, usable: usable) {
                Warning(warning)
            }
            Footnote("Allow each paired device in Devices. Received files are marked as downloads.")
        }
        .onAppear { look() }
    }

    /// The chosen folder as the host has it, and whether it is still usable (it may be gone,
    /// unmounted or read-only since it was chosen).
    private func look() {
        folder = remote.fileFolder ?? ""
        usable = remote.fileFolderUsable()
    }

    private func choose(_ path: String) {
        problem = remote.setFileFolder(path)
        look()
    }
}
