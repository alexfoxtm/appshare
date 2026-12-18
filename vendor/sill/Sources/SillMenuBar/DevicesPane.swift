import AppKit
import SwiftUI
import SillHostCore
import StreamProtocol

/// Settings › Devices, live: Require pairing, which the model keeps in the identity store beside
/// the trust list (never in UserDefaults), the pairing window's switch for screen sharing (in
/// UserDefaults, HostSettings), Lock this Mac when the last device leaves with its warning from the
/// host's status, and the paired devices from the host's status (pushed, so nothing polls), with the
/// model's actions. Opening the pane looks again at whether this Mac has a display to type its
/// password at (the lock's warning).
struct LiveDevicesPane: View {
    let model: AppModel
    @Bindable var settings: HostSettings

    var body: some View {
        DevicesPane(status: model.coordinator?.status.snapshot.remote ?? RemoteStatus(),
                    connectedIDs: Set(model.coordinator?.status.snapshot.devices.compactMap(\.fingerprint) ?? []),
                    requirePairing: Binding(get: { model.localDesktopMode || settings.config.requirePairing }, set: { model.setRequirePairing($0) }),
                    showPairingWindowToScreenSharing: $settings.showPairingWindowToScreenSharing,
                    offConsoleView: $settings.config.offConsoleView,
                    darkenScreen: $settings.darkenScreenOn,
                    darkenOnlyAway: $settings.darkenOnlyAway,
                    darkenKeysLock: $settings.config.darkenKeysLock,
                    darkenHidesPointer: $settings.config.darkenHidesPointer,
                    darkenWait: $settings.config.darkenWait,
                    accessibility: model.permissions.accessibility,
                    lockAfterSession: $settings.config.lockAfterSession,
                    lockSleepsDisplay: $settings.config.lockSleepsDisplay,
                    lockOnlyAfterAway: $settings.config.lockOnlyAfterAway,
                    lockWait: $settings.config.lockWait,
                    requirePairingProblem: model.requirePairingProblem,
                    localDesktopMode: model.localDesktopMode,
                    privacyLock: model.coordinator?.status.snapshot.privacyLock ?? PrivacyLockStatus(),
                    actions: DevicesPane.Actions(pair: { model.pairDevice() },
                                                 disconnect: { model.disconnectDevice($0) },
                                                 remove: { model.removeDevice($0) },
                                                 rename: { model.renameDevice($0, to: $1) },
                                                 allowFiles: { device, allowed in
                                                     guard let remote = model.remote else { return "The host is unavailable." }
                                                     return remote.allowFiles(allowed, device: device)
                                                 }))
            .onAppear { model.coordinator?.lookAtDisplaysForLock() }
    }
}

/// The Devices pane (docs/home-pairing-plan.md §6.1): Require pairing; Show the pairing window to
/// screen sharing (issue #108, PairingWindowSharing); Show this account while another user is on the
/// screen (docs/off-console-plan.md); Lock this Mac when the last device leaves (docs/privacy-mode-plan.md,
/// part 1); and the devices paired with this Mac at home and from afar (one trust list), each with how
/// it paired and how it last connected, Remove, rename and Pair Device…. Values in, actions
/// out, so the previews can draw every state. Errors show inline, never in alerts.
struct DevicesPane: View {
    struct Actions {
        var pair: () -> Void = {}
        /// Ends a connected device's sessions, keeping it paired.
        var disconnect: (String) -> Void = { _ in }
        /// Nil when the device was removed; otherwise why it is still paired.
        var remove: (String) -> String? = { _ in nil }
        var rename: (String, String) -> String? = { _, _ in nil }
        var allowFiles: ((PairedDeviceSummary, Bool) -> String?)?
    }

    let status: RemoteStatus
    /// The paired devices connected right now, by their id in the trust list (PairedDeviceSummary.id).
    var connectedIDs: Set<String> = []
    @Binding var requirePairing: Bool
    /// Screen Sharing and other remote desktop apps show the pairing window (off by default).
    @Binding var showPairingWindowToScreenSharing: Bool
    /// Show this account while another user is on the screen (HostConfig.offConsoleView; docs/off-console-plan.md).
    @Binding var offConsoleView: Bool
    /// Darken this Mac's screen (HostConfig.darkenScreen), and the rows under it while it is on.
    @Binding var darkenScreen: Bool
    @Binding var darkenOnlyAway: Bool
    @Binding var darkenKeysLock: Bool
    @Binding var darkenHidesPointer: Bool
    @Binding var darkenWait: HostConfig.DarkenWait
    /// Accessibility is granted. Without it a key on the dark Mac is not noticed; a click still is.
    var accessibility: Bool
    /// Lock this Mac when the last device leaves (HostConfig.lockAfterSession; docs/privacy-mode-plan.md, part 1), and
    /// what is shown under it while it is on: Turn off its display too (HostConfig.lockSleepsDisplay), Only after a
    /// device away from home (HostConfig.lockOnlyAfterAway) and Wait before locking (HostConfig.lockWait).
    @Binding var lockAfterSession: Bool
    @Binding var lockSleepsDisplay: Bool
    @Binding var lockOnlyAfterAway: Bool
    /// Wait before locking (HostConfig.lockWait), 30 s or 5 s, under the lock's two switches.
    @Binding var lockWait: HostConfig.LockWait
    /// The last Require pairing change the identity store did not keep.
    var requirePairingProblem: AppModel.RequirePairingProblem?
    var localDesktopMode = false
    /// The lock's state as the host runs it: its warning (no display to type the password at, or the last lock
    /// that failed).
    var privacyLock = PrivacyLockStatus()
    let actions: Actions
    /// "Last connected 2 minutes ago" counts from here (fixed in the previews).
    var now: Date?

    @State private var filesProblem: String?
    @State private var removedName: String?
    /// A Remove the keychain did not keep: the device's name and why.
    @State private var removeProblem: (name: String, reason: String)?
    /// The advanced sections' open state, until the person opens or closes them: see
    /// `disclosureOpen` (SettingsPanes). Each line still says On or Off when collapsed.
    @State private var remoteExpanded: Bool?
    @State private var darkenExpanded: Bool?
    @State private var lockExpanded: Bool?

    /// Why devices can't connect at all: the identity (the key, the trust list) could not be used,
    /// so the home door has no listener. Nil when it works.
    private var unavailable: String? {
        if let problem = status.identityProblem { return problem }
        if case .unavailable(let why) = status.homeDoor { return why }
        return nil
    }

    var body: some View {
        Form {
            Section {
                Toggle("Require pairing", isOn: $requirePairing)
                    .disabled(unavailable != nil || localDesktopMode)
                if let problem = unavailable {
                    Warning("Devices can’t connect: AppShare couldn’t use its key in your keychain (\(withoutFullStop(problem))). Quit AppShare and open it again, and choose Always Allow if the keychain asks.")
                } else if let p = requirePairingProblem {
                    let reason = withoutFullStop(p.reason)
                    Warning(p.wanted
                            ? "Pairing is required until AppShare quits: AppShare couldn’t update the keychain (\(reason)). Try again."
                            : "Pairing is still required: AppShare couldn’t update the keychain (\(reason)). Try again.")
                }
            } footer: {
                if localDesktopMode {
                    Footnote("Pairing is required in Full Desktop Mode.")
                } else if requirePairing {
                    Footnote("Each iPhone or iPad pairs once: over the USB cable by itself, or on Wi\u{2011}Fi with a code this Mac shows when the device asks. Everything devices send and receive is encrypted.")
                } else {
                    Warning("Any device on your network (or nearby, with Direct Wireless Connection on) and any app on this Mac can see and control it without pairing. Connections are still encrypted.")
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            // The Mac-only options, each a disclosure open while its setting is on (or until the
            // person closes it): a collapsed one still says On or Off on its line.
            Section {
                DisclosureGroup(isExpanded: disclosureOpen($remoteExpanded, while: showPairingWindowToScreenSharing || offConsoleView)) {
                    Toggle("Show the pairing window to screen sharing", isOn: $showPairingWindowToScreenSharing)
                    Footnote("Turn this on to pair while you use this Mac through Screen Sharing or another remote desktop app, as you would a Mac without a display. While it’s on, anyone who can see this Mac’s screen remotely can read the code. Devices streaming this Mac never show the window.")
                    Toggle("Show this account while another user is on the screen", isOn: $offConsoleView)
                    Footnote("For a Mac you reach only through AppShare. While another user, or the login window, is on this Mac’s screen, devices see this account’s own desktop and windows instead of nothing: not what the screen shows, and nothing they tap or type reaches this account until it’s back on the screen.")
                } label: {
                    HStack {
                        Text("Screen sharing and off-console use")
                        Spacer()
                        Text(showPairingWindowToScreenSharing || offConsoleView ? "On" : "Off")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            // Darken this Mac's screen (part 2): at once, the Mac's alone, off until its user turns it on.
            Section {
                DisclosureGroup(isExpanded: disclosureOpen($darkenExpanded, while: darkenScreen)) {
                    Toggle(DarkenPolicy.Words.toggle, isOn: $darkenScreen)
                    if darkenScreen {
                        Toggle(DarkenPolicy.Words.awayToggle, isOn: $darkenOnlyAway)
                        Toggle(DarkenPolicy.Words.keysToggle, isOn: $darkenKeysLock)
                        if darkenKeysLock, !accessibility {
                            Warning(DarkenPolicy.Words.accessibilityWarning)
                        }
                        Toggle(DarkenPolicy.Words.pointerToggle, isOn: $darkenHidesPointer)
                        Picker(DarkenPolicy.Words.waitPicker, selection: $darkenWait) {
                            ForEach(HostConfig.DarkenWait.allCases, id: \.self) { wait in
                                Text(DarkenPolicy.Words.waitChoice(wait)).tag(wait)
                            }
                        }
                    }
                    Footnote(darkenScreen
                             ? DarkenPolicy.Words.footnoteOn(onlyAway: darkenOnlyAway, keysLock: darkenKeysLock,
                                                             wait: darkenWait.seconds, lock: lockAfterSession)
                             : DarkenPolicy.Words.footnoteOff)
                } label: {
                    HStack {
                        Text(DarkenPolicy.Words.toggle)
                        Spacer()
                        Text(darkenScreen ? "On" : "Off").foregroundStyle(.secondary)
                    }
                }
            }
            // Lock this Mac when the last device leaves (docs/privacy-mode-plan.md, part 1; #283, #275): at once, no
            // restart; the Mac's alone. While it is on, its two switches (#275's display; the plan's open decision 5's
            // scope), its wait (5 or 30 s) and its warning, from the host's status.
            Section {
                DisclosureGroup(isExpanded: disclosureOpen($lockExpanded, while: lockAfterSession)) {
                    Toggle(PrivacyPolicy.Words.toggle, isOn: $lockAfterSession)
                    if lockAfterSession {
                        Toggle(PrivacyPolicy.Words.sleepToggle, isOn: $lockSleepsDisplay)
                        Toggle(PrivacyPolicy.Words.awayToggle, isOn: $lockOnlyAfterAway)
                        Picker(PrivacyPolicy.Words.waitPicker, selection: $lockWait) {
                            ForEach(HostConfig.LockWait.allCases, id: \.self) { wait in
                                Text(PrivacyPolicy.Words.seconds(wait.seconds)).tag(wait)
                            }
                        }
                        if let warning = privacyLock.warning {
                            Warning(warning)
                        }
                    }
                    Footnote(lockAfterSession ? PrivacyPolicy.Words.footnoteOn(PrivacyPolicy.grace, sleeps: lockSleepsDisplay, onlyAway: lockOnlyAfterAway)
                                              : PrivacyPolicy.Words.footnoteOff)
                } label: {
                    HStack {
                        Text(PrivacyPolicy.Words.toggle)
                        Spacer()
                        Text(lockAfterSession ? "On" : "Off").foregroundStyle(.secondary)
                    }
                }
            }
            pairedDevices
        }
    }

    private var pairedDevices: some View {
        Section {
            if let removedName {
                Text("\(removedName) can no longer connect. To use it again, pair it again.")
            }
            if let removeProblem {
                Warning("\(removeProblem.name) is still paired: AppShare couldn’t update the keychain (\(withoutFullStop(removeProblem.reason))). Try again.")
            }
            if unavailable != nil {
                // The trust list lives with the key: unread, not empty.
                Text("Your paired devices show here once AppShare can use its key again.").foregroundStyle(.secondary)
            } else if status.paired.isEmpty {
                Text("No paired devices yet.").foregroundStyle(.secondary)
            }
            ForEach(status.paired) { device in
                PairedDeviceRow(device: device, now: now,
                                connected: connectedIDs.contains(device.id),
                                disconnect: { actions.disconnect(device.id) },
                                remove: {
                                    // Said only once the keychain kept it: otherwise the device
                                    // would be trusted again at the next launch.
                                    if let reason = actions.remove(device.id) {
                                        removedName = nil
                                        removeProblem = (device.name, reason)
                                    } else {
                                        removedName = device.name
                                        removeProblem = nil
                                    }
                                },
                                rename: { actions.rename(device.id, $0) })
                if let allow = actions.allowFiles {
                    Toggle("Allow sending files to this Mac", isOn: Binding(get: { device.fileReceiveAllowed },
                        set: { filesProblem = allow(device, $0) }))
                        .disabled(unavailable != nil)
                        .accessibilityLabel("Allow \(device.name) to send files to this Mac")
                }
            }
            if let filesProblem { Warning(filesProblem) }
            Button("Pair Device…") { actions.pair() }
                .appShareSecondaryAction()
                .disabled(unavailable != nil)
        } header: {
            Text("Paired Devices")
        } footer: {
            if localDesktopMode {
                Footnote("In Full Desktop Mode, paired devices on your local network can see and control the whole Mac. Return to Window Sharing to leave this mode. Remove a device here to revoke access.")
            } else if AppModel.isAppShare {
                Footnote("A paired device can control a display or an app window and open Terminal when enabled. This works on your local network and over AppShare Network. Stop sharing from the menu bar or remove a device here to revoke access.")
            } else {
                Footnote("A paired device can see and control this Mac on your network, nearby, and from afar while Remote Access is on. If one is lost, remove it here.")
            }
        }
    }
}

/// One paired device: its name (double-click, Rename or the accessibility action starts editing:
/// Return saves, Esc cancels), how it paired, when and how it last connected (at home or from
/// away) or that it is connected now, and Disconnect (only while it is), Rename and Remove, with no
/// confirmation since neither takes access away.
struct PairedDeviceRow: View {
    let device: PairedDeviceSummary
    let now: Date?
    /// A live session of this paired device is connected: the row says so and offers Disconnect.
    var connected = false
    /// Ends this device's sessions, keeping it paired.
    var disconnect: () -> Void = {}
    let remove: () -> Void
    /// Nil when the store saved the name; otherwise why not, and the row stays editable.
    let rename: (String) -> String?

    @State private var editing = false
    @State private var text = ""
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        if connected {
            // One announcement for the row, its buttons still reachable inside it.
            row.accessibilityElement(children: .contain)
                .accessibilityLabel(Text("\(device.name), connected now"))
        } else {
            row
        }
    }

    private var row: some View {
        LabeledContent {
            HStack(spacing: AppShareDesign.Space.sm) {
                if connected {
                    Button("Disconnect", action: disconnect)
                        .appShareSecondaryAction()
                        .accessibilityLabel("Disconnect \(device.name)")
                }
                // A visible route for the keyboard: the name itself only takes a double-click or
                // an accessibility action.
                if !editing {
                    Button("Rename") { startEditing() }
                        .appShareSecondaryAction()
                        .accessibilityLabel("Rename \(device.name)")
                }
                Button("Remove", action: remove)
                    .appShareSecondaryAction()
            }
        } label: {
            if editing {
                VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
                    TextField("Name", text: $text)
                        .focused($focused)
                        .onSubmit { save() }
                        .onExitCommand { cancel() }
                        .onChange(of: text) { _, _ in problem = nil }
                    if let problem {
                        Text(problem)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text(device.name)
                    .onTapGesture(count: 2) { startEditing() }
                    .accessibilityAction(named: "Rename") { startEditing() }
            }
            Text(connected ? "Connected now" : Self.detail(device, now: now ?? Date()))
        }
    }

    private func startEditing() {
        text = device.name
        problem = nil
        editing = true
        focused = true
    }

    /// Return: a blank name is refused here; a name the store did not keep leaves the draft
    /// editable with the reason, so the same Return retries it.
    private func save() {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            problem = "Enter a name."
            return
        }
        if rename(clean) != nil {
            problem = "Couldn’t save the name. Try again."
        } else {
            problem = nil
            editing = false
        }
    }

    private func cancel() {
        problem = nil
        editing = false
    }

    /// "Paired Sep 25 over the USB cable · last connected 2 minutes ago over Wi‑Fi", "Paired Sep 24
    /// with the QR code · last connected yesterday through Tailscale".
    static func detail(_ device: PairedDeviceSummary, now: Date) -> String {
        var out = "Paired \(day(device.pairedAt, now: now))"
        if let method = device.displayMethod { out += " \(method)" }
        if let seen = device.lastSeen {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .full
            formatter.dateTimeStyle = .named
            let when = now.timeIntervalSince(seen) < 60 ? "just now" : formatter.localizedString(for: seen, relativeTo: now)
            out += " · last connected \(when)"
            if let route = device.lastRoute { out += " \(route)" }
        }
        return out
    }

    static func day(_ date: Date, now: Date) -> String {
        let sameYear = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: now)
        return sameYear ? date.formatted(.dateTime.month(.abbreviated).day()) : date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}
