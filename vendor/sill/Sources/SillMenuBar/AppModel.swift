import AppKit
import Observation
import Security
import SillHostCore
import StreamProtocol

/// Owns the host for the app: the settings, the coordinator, remote access and the small models
/// the menu and the windows bind to. Works out what the status item says (`presentation`)
/// whenever any of it changes, and holds the App Nap and sleep guard. Main actor.
@MainActor @Observable
final class AppModel {
    let settings: HostSettings
    let permissions: PermissionsModel
    let loginItem = LoginItemModel()
    /// The screen sign-in verifier daemon: set up and disabled from Settings › Connection (SignInVerifierItem.swift).
    let signInVerifier = SignInVerifierItem()
    let tailscale = TailscaleHost()
    /// Settings › iPhone & iPad and the automatic refresh (IPadRefreshController.swift): AppShare.app
    /// itself only, never a bare or --synthetic binary.
    let ipadRefresh = IPadRefreshController(enabled: AppModel.bundled && AppModel.isAppShare
                                            && !CommandLine.arguments.contains("--synthetic"))
    /// The update check (GitHub's releases feed): the menu's "Sill 0.4 Is Available…" and Settings ›
    /// General's section. Started once the host has started, or could not.
    let updates: UpdateChecker
    /// Update Now: the one-click update of the release the check offers (docs/one-click-update-plan.md).
    /// Not available without an update key compiled in (UpdateManifest.releaseKeys).
    let updater: AppUpdater
    /// `--synthetic`: the Desktop streams a test pattern and the host stays off Bonjour, exactly
    /// as with the CLI's flag. No onboarding in this mode.
    let synthetic = CommandLine.arguments.contains("--synthetic")
    private(set) var coordinator: StreamCoordinator?
    /// The menu bar's own key for a phone connection: PhoneMicrophoneIndicator counts sessions as
    /// Int, while the host names a connection by ObjectIdentifier. Minted only while it shows one.
    private var phoneMicrophoneKeys: [ObjectIdentifier: Int] = [:]
    private var nextPhoneMicrophoneKey = 1
    /// The microphone questions open or waiting for the run loop, by pairing pin: one per pairing,
    /// so a second needs-trust while that pairing's question is open asks nothing more.
    private var microphoneQuestions: Set<String> = []
    /// Questions waiting for the one alert on screen to close, in order: the modal loop must not
    /// nest. Each is already in `microphoneQuestions`. A waiter holds no coordinator, so a retired
    /// host is not kept alive by it; the timer reads the live one.
    private var microphoneQuestionsWaiting: [(session: ObjectIdentifier, fingerprint: String)] = []
    private var microphoneQuestionShowing = false
    /// The coordinator could not be created (the listener refused its parameters). Shown in the
    /// menu; the app keeps running so the user can read it and quit.
    private(set) var startupError: String?
    /// What the status item, its card and the menu show.
    private(set) var presentation: StatusPresentation
    /// The Settings tab on screen, nil while Settings is closed: the panes that poll run only
    /// while theirs is visible.
    var visibleSettingsTab: SettingsTab? {
        didSet {
            if oldValue == .permissions && visibleSettingsTab != .permissions { permissions.leaveScreenSetup() }
        }
    }
    var settingsWindowVisible = false
    private(set) var terminalSettingPending = false
    private(set) var terminalSettingProblem: String?
    private(set) var terminalCleanupUnconfirmed = false
    var terminalEndProblem = false
    /// The last Require pairing change the identity store did not keep, for the Devices pane.
    private(set) var requirePairingProblem: RequirePairingProblem?

    /// A Require pairing change that was not saved: what was asked, and why not.
    struct RequirePairingProblem: Equatable {
        var wanted: Bool
        var reason: String
    }

    /// What this process is, read once at launch: its signing identifier as the kernel holds it, how
    /// it is signed, its bundle's identifier and folder (AppIdentity).
    nonisolated static let launchIdentity = AppIdentity.Facts.current()
    /// Sill.app itself, not the bare SillMenuBar binary: Sill's own code, which runs with Sill's
    /// Screen Recording and Accessibility grants wherever it runs from, decided by what the code is
    /// (signed as Sill or with any certificate, or a bundle that says it is Sill, or a `.app`), never
    /// by its folder's name alone (the security scan of 2026-10-18, finding 1, fixed 2026-10-29: a
    /// copy renamed Sill.bin, or a link to Sill.app's executable, read as the bare binary). It
    /// honours no TEST ONLY variable or `-Sill…After` hook that bears on who gets in or what pairing
    /// needs (docs/home-pairing-plan.md §4.3, §6.6): any process of this user can start it with an
    /// environment and arguments.
    nonisolated static let bundled = AppIdentity.isSillApp(launchIdentity)
    nonisolated static let isAppShare = AppIdentity.isAppShare(launchIdentity)
    nonisolated static let displayName = "AppShare"
    private static let desktopAccessFlag = "--full-desktop-access"
    private static let usesScopedWindows = !CommandLine.arguments.contains("--synthetic")
        && !CommandLine.arguments.contains(desktopAccessFlag)
    var localDesktopMode: Bool { Self.isAppShare && CommandLine.arguments.contains(Self.desktopAccessFlag) }

    /// This applies only to the current explicitly launched desktop mode. Saved window-mode settings
    /// are retained, and the desktop listener never opens an unpaired or remote route.
    private func exposureForCurrentMode(_ config: HostConfig) -> HostConfig {
        guard localDesktopMode else { return config }
        var local = config
        local.requirePairing = true
        local.remoteAccess = false
        local.internetAccess = false
        local.directWireless = false
        return local
    }

    func relaunchDesktopMode(_ enabled: Bool) {
        guard Self.bundled, enabled != localDesktopMode else { return }
        permissions.relaunch(arguments: enabled ? [Self.desktopAccessFlag] : [])
    }
    var showsTailscale: Bool { Self.isAppShare && Self.usesScopedWindows }

    /// Wired by the app delegate: the status item's glyph and tooltip, and the windows.
    @ObservationIgnored var onPresentation: ((StatusPresentation) -> Void)?
    @ObservationIgnored var showSettings: ((SettingsTab?) -> Void)?
    @ObservationIgnored var closeSettings: (() -> Void)?
    @ObservationIgnored var showLog: (() -> Void)?
    /// Shows the pairing window with this offer (or brings it forward with the same code).
    @ObservationIgnored var showPairing: ((RemoteAccess.PairingOffer) -> Void)?
    /// The pairing window, if it shows a code, brought forward and key; false when it shows none.
    @ObservationIgnored var bringPairingForward: (() -> Bool)?
    /// Closes the pairing window as its Cancel does; false when it was not on screen.
    @ObservationIgnored var closePairingWindow: (() -> Bool)?
    /// The notice for a device that paired by itself over the USB cable (its paired name and key).
    @ObservationIgnored var showCableNotice: ((CableNotice) -> Void)?
    /// TEST ONLY (-SillSettingsAfter): the Settings window's controller, once it has been made.
    @ObservationIgnored var settingsWindowForTests: (() -> SettingsWindowController?)?

    @ObservationIgnored private var quitting = false
    @ObservationIgnored private var loggedStatus: String?
    @ObservationIgnored private var napActivity: NSObjectProtocol?
    @ObservationIgnored private var napHold = NapHold.none
    /// Recomputes the presentation when a menu item that lasts a while runs out with nothing else
    /// changing then (the older-device item's 10 minutes).
    @ObservationIgnored private var presentationExpiry: Task<Void, Never>?
    @ObservationIgnored private var presentationExpiryAt: Date?

    init() {
        let scopedApp = Self.isAppShare && Self.usesScopedWindows
        let settings = HostSettings(base: scopedApp ? .scopedApp : .app)
        self.settings = settings
        permissions = PermissionsModel(settings: settings)
        let updates = UpdateChecker(configuration: DebugHooks.updateConfiguration(testPattern: CommandLine.arguments.contains("--synthetic")),
                                    automatic: settings.updateCheck)
        self.updates = updates
        // The switch reaches the checker from launch on: Settings… is in the menu before the host
        // is up (up to a second or more), and -SillSetAfter counts from launch. Before `start()`
        // the checker only records it.
        settings.onUpdateCheckChange = { [settings, updates] in updates.setAutomatic(settings.updateCheck) }
        let updater = AppUpdater(bundled: Self.bundled, accessGroup: Self.entitledKeychainAccessGroup())
        self.updater = updater
        updater.offer = { [updates] in updates.offer }
        // Automatically update Sill (docs/one-click-update-plan.md §15): the daily check's switch, a check's
        // answer, the pairing window, and the host's hold on new sessions (none connected and none can be,
        // or nothing installs by itself).
        updater.checkOn = { [settings] in settings.updateCheck }
        updates.onAnswered = { [weak updater] in updater?.checkAnswered() }
        updater.latestRelease = { [updates] in updates.latest }

        // A test feed or a test version (the check's -SillUpdateFeed, -SillUpdateVersion) is in use: Update
        // Now is then unavailable rather than acting on what a test said.
        let bundleVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        updater.checkerUsesTestValues = { [updates] in
            updates.configuration.testFeed || updates.configuration.running != bundleVersion
        }
        presentation = StatusText.present(snapshot: HostStatusSnapshot(),
                                          permissions: PermissionState(screenRecording: true, accessibility: true),
                                          startupError: nil, hasCoordinator: false)
        // The devices an update would disconnect, each by its connection (two iPads of one name are two
        // devices), named as the menu's card names it. The key is the connection's endpoint (a new
        // connection has a new source port) with its object's identity, which alone can be reused once a
        // connection is gone: a device that connects later is never taken for one the person agreed to.
        // After an update the person started in Settings › General, the new Sill opens that window again.
        updater.showUpdated = { [weak self] in self?.showSettings?(.general) }
        updater.devices = { [weak self] in
            (self?.coordinator?.status.snapshot.devices ?? []).map {
                UpdateInstallPolicy.Device(key: "\($0.endpoint) \(String(describing: $0.id))", name: $0.name ?? "a device")
            }
        }
        updater.pairing = { [weak self] in
            switch self?.coordinator?.status.snapshot.remote?.pairing {
            case .open?, .comparing?: return true
            default: return false
            }
        }
        updater.hold = { [weak self] on in self?.coordinator?.holdNewSessions(on) ?? 0 }
    }

    func setMacTerminalAllowed(_ enabled: Bool) {
        guard !terminalSettingPending,
              enabled != settings.allowMacTerminal || (!enabled && terminalCleanupUnconfirmed) else { return }
        terminalSettingPending = true
        terminalSettingProblem = nil
        terminalCleanupUnconfirmed = false
        MacTerminalAccessChange.apply(enabled, save: { [weak self] allowed in
            guard let self else { return false }
            if settings.allowMacTerminal != allowed, !settings.saveMacTerminalAccess(allowed) { return false }
            if allowed { coordinator?.setMacTerminalAllowed(true) }
            return true
        }, clear: { completed in
            if !enabled, let coordinator {
                coordinator.setMacTerminalAllowed(false, completed: completed)
            } else if Self.bundled {
                StreamCoordinator.requestMacTerminalCleanup(acceptDurableIntent: enabled, completed: completed)
            } else {
                completed(true)
            }
        }, completed: { [weak self] result in
            guard let self else { return }
            terminalSettingPending = false
            switch result {
            case .applied: break
            case .preferenceRejected:
                terminalSettingProblem = settings.allowMacTerminal
                    ? "AppShare couldn’t save the setting. Terminal is still on. Try again."
                    : "AppShare couldn’t save the setting. Terminal is still off. Try again."
            case .cleanupUnconfirmed:
                terminalCleanupUnconfirmed = true
                terminalSettingProblem = "Terminal is off. AppShare couldn’t confirm the previous sessions ended."
            }
        })
    }

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unbundled" }

    /// Starts the host: the same coordinator as the CLI, under the AppKit loop that is already
    /// running, asking for no permission at launch. Never exits on an error.
    func start() {
        // Sill.app's code in a folder that is not a .app (a renamed copy, a link to its executable):
        // one line on why it takes no test hook. Nothing for Sill.app where it belongs, or the bare binary.
        if let note = AppIdentity.note(Self.launchIdentity) { print(note) }
        observePresentation()
        ipadRefresh.start()
        // The lock notifications: the ask rule's second witness that this Mac is locked
        // (SessionLock), beside the session dictionary the CLI has alone.
        SessionLock.shared.watchNotifications()
        Task { @MainActor in
            do {
                let store = makeIdentityStore()
                var pending: Task<HostIdentityStartup.IdentityLoad, Never>?
                let loaded: HostIdentityStartup.IdentityLoad
                if let keychain = store as? KeychainIdentityStore {
                    let (first, work) = await HostIdentityStartup.first { keychain.loadWithoutInteraction() }
                    if first == nil { pending = work }
                    loaded = first ?? .failure(IdentityStoreError("AppShare is waiting for the keychain."))
                } else {
                    loaded = HostIdentityStartup.load(store)
                }
                guard !quitting else { return }
                let remote = makeRemoteAccess(store, loaded: loaded)
                let c = try await startHost(remote)
                guard !quitting else { return }
                if let keychain = store as? KeychainIdentityStore,
                   pending != nil || HostIdentityStartup.needsApproval(loaded) {
                    recoverIdentity(keychain, initial: loaded, pending: pending, replacing: c)
                } else if showsTailscale {
                    tailscale.restore(remote: remote)
                }
                Stats.shared.startPrinting()
                print("\(Self.displayName) \(Self.version) (\(Self.build)) running from \(Bundle.main.bundlePath); log file \(HostLog.shared.fileURL?.path ?? "none")")
                // Off by default, and worth seeing in a log someone sends (issue #108).
                if settings.showPairingWindowToScreenSharing { print(PairingWindowSharing.line(on: true)) }
                // This Sill's host is up: the copy an update replaced (kept until now so it could be put
                // back) and anything else earlier updates left go. Not when the host could not start: the
                // copy before may be the way back.
                updater.afterHostUp()
            } catch {
                startupError = "\(error)"
                print("AppShare couldn’t start: \(error)")
                updater.hostDidNotStart()
            }
            onboardIfNeeded()
            // Never before the host is up, and also when it could not start: a newer Sill may be the fix.
            startUpdates()
        }
    }

    private func startHost(_ remote: RemoteAccess, replacing old: StreamCoordinator? = nil) async throws -> StreamCoordinator {
        // Set identity and pairing before the first Bonjour registration. A closed listener
        // binds without advertising or accepting sessions while keychain access is unavailable.
        var config = settings.config
        config.requirePairing = launchRequirePairing(remote)
        config = exposureForCurrentMode(config)
        let c = try StreamCoordinator(config: config, synthetic: synthetic, appKitLoop: true, remote: remote,
                                      homePairing: true, testHooks: !Self.bundled,
                                      hostVersion: SillVersion(Self.version) != nil ? Self.version : nil,
                                      scopedWindowMode: Self.usesScopedWindows,
                                      advertisedName: Self.isAppShare ? "AppShare on \(Host.current().localizedName ?? "Mac")" : nil)
        c.keepRunningOnListenerFailure()
        if let old { await old.retireClosedHomeListener() }
        guard !quitting else { c.shutdownForExit(); throw CancellationError() }

        // Settings may have changed while waiting for the old socket to close.
        if !localDesktopMode { settings.config.requirePairing = config.requirePairing }
        if old != nil, exposureForCurrentMode(settings.config) != config {
            c.setTarget(exposureForCurrentMode(settings.config))
        }
        coordinator = c
        permissions.coordinator = c
        let indicator = PhoneMicrophoneIndicator.shared
        indicator.stopFeed = { [weak c] in c?.phoneMicrophoneStop() }
        c.onPhoneMicrophoneControl = { [weak self, weak c] control, session in
            guard let self, let c, self.coordinator === c else { return }
            switch control {
            case PhoneMicrophoneControl.armed.rawValue:
                self.showPhoneMicrophone(session, name: c.phoneMicrophoneName(for: session))
            case PhoneMicrophoneControl.replaced.rawValue, PhoneMicrophoneControl.stopped.rawValue:
                // The replaced phone's name goes at once; the new phone's arm follows.
                self.hidePhoneMicrophone()
            case "microphone.needs-trust":
                // The first arm from this pairing: ask once. denied is the Mac's answer, and the
                // indicator stays hidden for it.
                self.askPhoneMicrophone(c, session: session)
            default:
                break
            }
        }
        c.onPhoneMicrophoneSourceChange = { [weak self, weak c] session in
            guard let self, let c, self.coordinator === c else { return }
            guard let session else { return self.hidePhoneMicrophone() }
            self.showPhoneMicrophone(session, name: c.phoneMicrophoneName(for: session))
        }
        if c.scopedWindowMode {
            c.presentSingleWindow = { [weak c] recipient, decide in
                guard let c else { decide(nil); return {} }
                let prompt = ScopedShareWindow(coordinator: c, recipient: recipient, decide: decide)
                prompt.show()
                return { prompt.dismissRequest() }
            }
            // A dedicated Terminal request and a marked Mirror control ask from a paired local
            // device need no prompt here: the host validates them and grants through its own
            // rechecked path once the pending offer is published.
            c.restoreLastSharedApps(settings.lastSharedAppsData())
            c.onLastSharedAppsChanged = { [settings] data in
                settings.saveLastSharedAppsData(data)
            }
            // The person's Stop Control is per device, not per run: it must outlive a quit, an
            // update and a Mac restart. The save first, so a restore that rewrites the list
            // (a removed pairing, an unreadable file) is kept.
            c.onMirrorControlStopsChanged = { [settings] data in
                settings.saveMirrorControlStopsData(data)
            }
            c.restoreMirrorControlStops(settings.mirrorControlStopsData())
            if ipadRefresh.enabled {
                c.stagedAppleUpdates = { [weak ipadRefresh] in
                    guard let ipadRefresh, let page = ipadRefresh.page, page.on, page.identity.valid,
                          let staged = page.stored, let build = Int(staged.build),
                          (1...999_999_999).contains(build) else { return [] }
                    let now = Date()
                    return page.managedDevices.filter { $0.canOfferStagedUpdate(at: now) }.map { row in
                        .init(udid: row.device.udid, version: staged.version, build: build) { [weak ipadRefresh] allowed, done in
                            ipadRefresh?.installUpdate(udid: row.device.udid, enrollment: row.enrollment, build: build,
                                                       sha256: staged.sha256, canInstall: allowed, completion: done) ?? false
                        }
                    }
                }
            }
            c.adaptiveAppFrames = settings.adaptiveAppFrames
            settings.onAdaptiveAppFramesChange = { [settings, weak c] in
                c?.adaptiveAppFrames = settings.adaptiveAppFrames
            }
            c.virtualDesktopApproval = settings.virtualDesktopApproval
            settings.onVirtualDesktopChange = { [settings, weak c] in
                c?.virtualDesktopApproval = settings.virtualDesktopApproval
            }
            c.onVirtualDesktopApprovalChange = { [settings] approval in
                settings.virtualDesktopApproval = approval
            }
            c.windowPickerPolicy = WindowPickerPolicy(routeDefaultInput: settings.pickerDefaultInput)
            settings.onPickerPolicyChange = { [settings, weak c] in
                c?.windowPickerPolicy = WindowPickerPolicy(routeDefaultInput: settings.pickerDefaultInput)
            }
        }
        // The Desktop test toggle paces a plain Desktop stream, which is the whole-Desktop mode's
        // own, so it is wired whatever the mode; the gate itself only ever attaches there.
        c.adaptiveDesktopFrames = settings.adaptiveDesktopFrames
        settings.onAdaptiveDesktopFramesChange = { [settings, weak c] in
            c?.adaptiveDesktopFrames = settings.adaptiveDesktopFrames
        }
        settings.onChange = { [settings, weak self, weak c] in
            guard let self else { return }
            c?.setTarget(self.exposureForCurrentMode(settings.config))
        }
        c.onDeviceSettingsChange = { [settings, weak self] change, away in
            settings.config = away ? settings.config.applyingAway(change) : settings.config.applying(change)
            return self?.exposureForCurrentMode(settings.config) ?? settings.config
        }
        remote.setAddressName(settings.remoteAddressName)
        settings.onAddressNameChange = { [settings, weak remote] in remote?.setAddressName(settings.remoteAddressName) }
        await c.prepareMacTerminals(enabled: settings.allowMacTerminal)
        await c.start(preselect: nil, promptForPermissions: false)
        ApprovalRelay.shared.start()
        return c
    }

    /// Shows the menu-bar microphone item for the feeding phone, named by its paired device.
    private func showPhoneMicrophone(_ session: ObjectIdentifier, name: String) {
        let key: Int
        if let known = phoneMicrophoneKeys[session] {
            key = known
        } else {
            key = nextPhoneMicrophoneKey
            nextPhoneMicrophoneKey += 1
            phoneMicrophoneKeys[session] = key
        }
        PhoneMicrophoneIndicator.shared.arm(PhoneMicrophoneSource(session: key, name: name))
    }

    /// Hides the item. A hide that follows the Mac's own stop never stops the feed again.
    private func hidePhoneMicrophone() {
        phoneMicrophoneKeys.removeAll()
        PhoneMicrophoneIndicator.shared.hide()
    }

    /// A phone's first arm has no saved microphone grant: ask the person once for that pairing. The
    /// question runs from a run-loop Timer, never from the host callback that reports it (the
    /// modal-loop rule, AppDelegate). Allow saves the grant through RemoteAccess; the phone's next
    /// arm reads it. Don't Allow saves nothing, so the next arm asks again, and the phone stays paired.
    private func askPhoneMicrophone(_ c: StreamCoordinator, session: ObjectIdentifier) {
        guard let fingerprint = c.phoneMicrophonePairingFingerprint(for: session),
              microphoneQuestions.insert(fingerprint).inserted else { return }
        scheduleMicrophoneQuestion(session: session, fingerprint: fingerprint)
    }

    /// Starts the next waiter, if any, when nothing is on screen. A skipped question and a finished
    /// one both call this, so a waiter whose session is gone never strands the ones behind it.
    private func scheduleNextMicrophoneQuestion() {
        guard !microphoneQuestionShowing else { return }
        guard let next = microphoneQuestionsWaiting.first else { return }
        microphoneQuestionsWaiting.removeFirst()
        scheduleMicrophoneQuestion(session: next.session, fingerprint: next.fingerprint)
    }

    private func scheduleMicrophoneQuestion(session: ObjectIdentifier, fingerprint: String) {
        let timer = Timer(timeInterval: 0.01, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Read the live coordinator: a waiter stores no host, so a retired one is not retained.
                guard let c = self.coordinator,
                      c.phoneMicrophonePairingFingerprint(for: session) != nil else {
                    self.microphoneQuestions.remove(fingerprint)
                    self.scheduleNextMicrophoneQuestion()
                    return
                }
                guard !self.microphoneQuestionShowing else {
                    self.microphoneQuestionsWaiting.append((session, fingerprint))
                    return
                }
                self.microphoneQuestionShowing = true
                defer {
                    self.microphoneQuestionShowing = false
                    self.microphoneQuestions.remove(fingerprint)
                    self.scheduleNextMicrophoneQuestion()
                }
                MicrophoneTrustPrompt(phone: c.phoneMicrophoneName(for: session), fingerprint: fingerprint) { [weak self, weak c] in
                    guard let self, let c, self.coordinator === c else { return "AppShare is no longer running." }
                    return c.remote?.allowMicrophone(fingerprint: fingerprint) ?? "The paired devices store is unavailable."
                }.present()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func recoverIdentity(_ store: KeychainIdentityStore, initial: HostIdentityStartup.IdentityLoad,
                                 pending: Task<HostIdentityStartup.IdentityLoad, Never>?, replacing old: StreamCoordinator) {
        Task { [weak self] in
            var loaded = await pending?.value ?? initial
            guard self?.quitting == false else { return }
            if HostIdentityStartup.needsApproval(loaded) {
                if case .failure(let error) = loaded { old.remote?.reportIdentityProblem(error) }
                loaded = await HostIdentityStartup.retry { HostIdentityStartup.load(store) }
            }
            guard let self, !quitting, coordinator === old else { return }
            do {
                _ = try loaded.get()
                let remote = makeRemoteAccess(store, loaded: loaded)
                _ = try await startHost(remote, replacing: old)
                if !quitting, showsTailscale { tailscale.restore(remote: remote) }
            } catch {
                guard !quitting else { return }
                old.remote?.reportIdentityProblem(error)
                print("Remote access unavailable: \(error)")
                if showsTailscale, let remote = old.remote { tailscale.restore(remote: remote) }
            }
        }
    }

    func quitBegins() {
        quitting = true
        coordinator?.quitBegins()
    }

    // MARK: Updates

    /// The update check's schedule and the Mac waking (its switch is wired from `init`).
    private func startUpdates() {
        guard !Self.isAppShare else { return }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updates.systemDidWake() }
        }
        updates.start()
        // An offer the last check stored, with the switch on: the rule decides at once (it never repeats an
        // attempt within its own spacing, so a relaunch is no loop). With Use nightly builds on, the nightly is
        // read first, only while the daily check is on.
        updater.checkAnswered(atLaunch: true)
    }

    // MARK: Pairing and remote access

    /// The Mac's identity and trust list, and Require pairing beside them: a keychain in Sill.app,
    /// picked by IdentityStorePlan (docs/keychain-plan.md). An entitled Developer ID build (a
    /// provisioning profile embedded, so it holds a `keychain-access-groups` entitlement) uses the
    /// data-protection keychain, which no other process can pre-create or read; any other real
    /// Sill.app — a development build, or a release with no profile — uses the legacy login keychain.
    /// A test never touches a keychain: `--synthetic` keeps them in memory, and so does the bare
    /// SillMenuBar binary, whose ad hoc signature changes with every build. TEST ONLY: the bare
    /// binary with `--synthetic` (a test host) keeps them in SILL_TEST_REMOTE_DIR (a 0700 directory)
    /// instead; a real Sill.app ignores it with a line (a caller could hand it a trust list of its
    /// own).
    private func makeRemoteAccess(_ store: IdentityStore, loaded: HostIdentityStartup.IdentityLoad) -> RemoteAccess {
        let remote = RemoteAccess(store: store, loaded: loaded, addressRoutingAllowed: !Self.isAppShare)
        if let problem = remote.identityProblem { print("Remote access unavailable: \(problem)") }
        remote.restoreSeen(settings.remoteDevicesSeen())
        remote.onSeen = { [weak self, weak remote] prefix, at, route in
            let keep = Set(remote?.pairedPrefixes ?? [])
            self?.settings.rememberRemoteDevice(prefix, at: at, route: route, keep: keep)
        }
        remote.onPairingOffer = { [weak self] offer in self?.pairingOffered(offer) }
        // A device paired by itself over the USB cable: the notice, once per pairing.
        remote.onCablePaired = { [weak self] name, fingerprint in self?.showCableNotice?(CableNotice(name: name, fingerprint: fingerprint)) }
        return remote
    }

    /// The identity store IdentityStorePlan names for this launch (docs/keychain-plan.md), and one
    /// log line saying which keychain the identity is in and why. SILL_TEST_REMOTE_DIR is honoured
    /// only for a test host and otherwise ignored with a line, as before.
    private func makeIdentityStore() -> IdentityStore {
        let dir = ProcessInfo.processInfo.environment["SILL_TEST_REMOTE_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        let choice = IdentityStorePlan.choose(bundled: Self.bundled, synthetic: synthetic,
                                              entitledAccessGroup: Self.entitledKeychainAccessGroup(), testRemoteDir: dir)
        if dir != nil, case .testDirectory = choice {} else if dir != nil {
            print("SILL_TEST_REMOTE_DIR ignored: only a test host takes it (one that does not advertise and is not AppShare.app itself).")
        }
        switch choice {
        case .dataProtection(let group):
            // The strong keychain: no other process can pre-create or read these items. Logged so a
            // release build can be confirmed hardened (and Noah's on-device pass can read it back).
            print("Remote access: the identity is in the data-protection keychain (access group \(group)).")
            return KeychainIdentityStore(accessGroup: group, appShare: Self.isAppShare)
        case .legacy:
            // No keychain-access-groups entitlement (a development build, or a release with no
            // embedded provisioning profile): the login keychain, the profile-free fallback. Said in
            // the log so a build that should have hardened but did not is visible.
            print("Remote access: the identity is in the login keychain (no keychain-access-groups entitlement — a development build, or a release with no embedded provisioning profile; docs/keychain-plan.md).")
            return KeychainIdentityStore(appShare: Self.isAppShare)
        case .memory:
            return MemoryIdentityStore()
        case .testDirectory(let path):
            do { return try FileIdentityStore(directory: URL(fileURLWithPath: path)) }
            catch { print("SILL_TEST_REMOTE_DIR=\(path) ignored: \(error)"); return MemoryIdentityStore() }
        }
    }

    /// The `keychain-access-groups` entitlement the running binary actually holds, from its own
    /// signature — the first group ending in the app's suffix, else the first. Nil for any build
    /// without an embedded provisioning profile (every development and ad hoc build reads its own
    /// entitlement as nil, measured 2026-09-27), which is exactly the signal to use the legacy store.
    /// This reads only this process's own entitlements; it authenticates nothing about other apps.
    static func entitledKeychainAccessGroup() -> String? {
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(task, "keychain-access-groups" as CFString, nil) else { return nil }
        if let groups = value as? [String], !groups.isEmpty {
            return groups.first { $0.hasSuffix(".me.saffer.sill.mac") } ?? groups.first
        }
        if let group = value as? String, !group.isEmpty { return group }
        return nil
    }

    /// Require pairing at launch, from the identity store beside the trust list: on when it was
    /// never saved (an existing install comes up on), and never from UserDefaults, where any process
    /// of this user could turn it off (docs/home-pairing-plan.md §6.5). The bare binary also takes
    /// `-requirePairing YES|NO` and saves it in its own store (memory, or the test directory);
    /// Sill.app ignores the argument with a line.
    private func launchRequirePairing(_ remote: RemoteAccess) -> Bool {
        let stored = remote.launchRequirePairing
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "requirePairing") != nil else { return stored }
        if Self.bundled {
            print("requirePairing ignored: AppShare.app keeps Require pairing with its paired devices, never in its defaults or arguments; change it in Settings › Devices.")
            return stored
        }
        let wanted = defaults.bool(forKey: "requirePairing")
        // Off only once saved; on in any case (the safe side).
        if remote.saveRequirePairing(wanted) != nil, !wanted { return stored }
        return wanted
    }

    /// Settings › Devices' Require pairing (and the bare binary's -SillSetAfter): saved with the
    /// trust list first, then applied through `settings.config`, the one path to the host (the TXT
    /// record's `p`, and a goodbye to every unpaired device when it turns on). Turning it off takes
    /// effect only once saved: a save that fails leaves it on, with the keychain line in the pane.
    /// Turning it on always takes effect, for this run at least.
    func setRequirePairing(_ on: Bool) {
        guard !localDesktopMode, on != settings.config.requirePairing else { requirePairingProblem = nil; return }
        guard let remote else { return }
        if let problem = remote.saveRequirePairing(on) {
            requirePairingProblem = RequirePairingProblem(wanted: on, reason: problem)
            guard on else { return }
        } else {
            requirePairingProblem = nil
        }
        settings.config.requirePairing = on
    }

    /// The host's remote access, once the coordinator is up.
    var remote: RemoteAccess? { coordinator?.remote }

    /// Pair Device… (the menu, the panes, -SillPairAfter): opens a pairing window, or
    /// brings the open one forward with its code (one a device opened becomes the remote door's too).
    func pairDevice() {
        // A window up already comes forward at once; the offer made again (with addresses, when a
        // device opened it) follows once the remote door's port and addresses are known.
        _ = bringPairingForward?()
        remote?.openPairing(requestedBy: nil)
    }

    func pairTailscaleDevice() {
        guard tailscale.state.connected, let identity = tailscale.identity else { return }
        remote?.openTailscalePairing(node: identity.node, name: identity.device)
    }

    /// The menu's "‹device› Wants to Pair": its window forward while it shows the code ("A code is
    /// showing."), else a window opened on the Mac, asked by that device ("Click to show a code.",
    /// or after the Mac was unlocked), which the request then follows (RemoteAccess: it ends when
    /// that window closes, or when the device pairs).
    func showPairingRequest(name: String, showing: Bool) {
        if showing, bringPairingForward?() == true { return }
        remote?.openPairing(requestedBy: name)
    }

    /// The pairing window was closed, or its Cancel clicked: the code dies with it.
    func cancelPairing() {
        // The pairing window is an authorization surface: Mirror control may return only after it.
        coordinator?.endLocalPrompt(.pairing)
        remote?.cancelPairing()
    }

    /// The pairing window's Trust or Don’t Trust, after a device proved the code and both show
    /// the comparison's six digits: the answer names the request the window rendered.
    func answerComparison(_ id: UUID, accept: Bool) {
        remote?.answerComparison(id: id, accept: accept)
    }

    /// Remove in the pane (and -SillUnpairAfter). Nil when done; otherwise why the device is still
    /// paired (the keychain could not be written), and its "last connected" stays too.
    @discardableResult
    func removeDevice(_ id: String) -> String? {
        let prefix = coordinator?.status.snapshot.remote?.paired.first { $0.id == id }?.keyPrefix
        if let problem = remote?.remove(fingerprint: id) { return problem }
        if let prefix { settings.forgetRemoteDevice(prefix) }
        return nil
    }

    /// Disconnect in the pane: ends this device's sessions, keeping it paired, so it can connect
    /// again without pairing.
    func disconnectDevice(_ id: String) {
        remote?.disconnect(fingerprint: id)
    }

    /// Renames a paired device. Nil when saved; otherwise why not, for the row to show and retry.
    @discardableResult
    func renameDevice(_ id: String, to name: String) -> String? {
        guard let remote else { return "The host is unavailable." }
        return remote.rename(fingerprint: id, to: name)
    }

    /// The pairing window's Turn On Remote Access: the Mac user's click. A pairing never turns it
    /// on by itself.
    func turnOnRemoteAccess() {
        guard !Self.isAppShare else { return }
        settings.config.remoteAccess = true
    }

    /// An offer from the host: the window shows it. TEST ONLY: with the file store (--synthetic
    /// and SILL_TEST_REMOTE_DIR) the link and the code are also left in its directory, mode 0600,
    /// for a test client to read. Never printed: the print shadow copies stdout into Sill.log.
    private func pairingOffered(_ offer: RemoteAccess.PairingOffer) {
        // Withdraw any Mirror control question or grant before a pairing window shows; it stays
        // excluded until the window closes (cancelPairing).
        coordinator?.beginLocalPrompt(.pairing)
        if !offer.tailscaleOnly, let dir = remote?.testDirectory {
            try? FileIdentityStore.writePrivate(Data(offer.url.utf8), to: dir.appendingPathComponent("pairing.url"))
            try? FileIdentityStore.writePrivate(Data(offer.code.utf8), to: dir.appendingPathComponent("pairing.code"))
        }
        showPairing?(offer)
    }

    // MARK: Status

    /// Recomputes the presentation now and again after anything it read changes: the host's
    /// snapshot, the coordinator appearing, the permissions, a startup error. Observation fires
    /// once, before the change lands, so each change hops to the next main-actor turn, re-reads
    /// the permissions (a revoked one shows with the status change it causes) and re-arms.
    private func observePresentation() {
        let next = withObservationTracking {
            currentPresentation()
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.permissions.refresh()
                self?.observePresentation()
            }
        }
        publish(next)
    }

    private func currentPresentation() -> StatusPresentation {
        StatusText.present(snapshot: coordinator?.status.snapshot ?? HostStatusSnapshot(),
                           permissions: PermissionState(screenRecording: permissions.screenRecording,
                                                        accessibility: permissions.accessibility),
                           startupError: startupError, hasCoordinator: coordinator != nil,
                           session: currentSession(), now: Date())
    }

    /// The live session for the card: its mode, recipient and who may act on this Mac. Each
    /// authority comes from the grant itself, never from the mode: a Terminal request still
    /// pending has granted nothing, a shared window says whether its grant carries control, and
    /// a virtual desktop is its own session. The coordinator's properties are read live; the open
    /// menu re-reads its commands while it shows, so a change made behind it cannot leave an
    /// action for a session that has ended.
    private func currentSession() -> SessionSummary? {
        guard let coordinator else { return nil }
        if localDesktopMode { return SessionSummary(mode: .desktop, authority: .desktop) }
        if let viewer = coordinator.mirrorRecipientName {
            return SessionSummary(mode: .mirror, recipient: viewer,
                                  authority: coordinator.mirrorControlActive ? .controlling : .viewing)
        }
        if let viewer = coordinator.virtualDesktopRecipientName {
            return SessionSummary(mode: .virtualDesktop, recipient: viewer,
                                  authority: coordinator.virtualDesktopControlActive ? .controlling : .viewing)
        }
        if coordinator.virtualDesktopActive {
            // The verified surface is still starting: no grant yet, so no viewer or authority.
            return SessionSummary(mode: .virtualDesktop, authority: .pending)
        }
        if let viewer = coordinator.publishedWindowRecipientName {
            return SessionSummary(mode: .windowShare, recipient: viewer,
                                  authority: coordinator.publishedWindowControlActive ? .controlling : .viewing)
        }
        if coordinator.screenSignInHandoffHeld { return SessionSummary(mode: .remoteSignIn) }
        if coordinator.singleWindowApprovalPending {
            // The device asked for one window and the Mac's chooser is what happens next: nothing
            // is granted yet, so the session says the Mac chooses.
            return SessionSummary(mode: .choosing, authority: .pending)
        }
        if coordinator.windowChoiceInProgress {
            return SessionSummary(mode: .choosing)
        }
        if coordinator.terminalSessions.contains(where: { $0.pending }) {
            return SessionSummary(mode: .terminal, authority: .pending)
        }
        if let terminal = coordinator.terminalSessions.first {
            return SessionSummary(mode: .terminal, recipient: terminal.recipientName, authority: .terminalAccess)
        }
        if coordinator.sharingOneWindow { return SessionSummary(mode: .finishing) }
        return nil
    }

    /// The older-device item ends 10 minutes after the connection it tells of, when nothing else
    /// need change: work the presentation out again then. (The "Wants to Pair" item's 5 minutes end
    /// in the host, which publishes.)
    private func scheduleExpiry() {
        let end = coordinator?.status.snapshot.remote?.olderDeviceAt?.addingTimeInterval(StatusText.olderDeviceShownFor)
        guard end != presentationExpiryAt else { return }       // the once-a-second stats change nothing here
        presentationExpiryAt = end
        presentationExpiry?.cancel()
        presentationExpiry = nil
        guard let end else { return }
        let left = end.timeIntervalSinceNow
        guard left > 0 else { return }
        presentationExpiry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(left + 0.5))
            guard !Task.isCancelled, let self else { return }
            self.publish(self.currentPresentation())
        }
    }

    private func publish(_ next: StatusPresentation) {
        if next != presentation || loggedStatus == nil {
            presentation = next
            onPresentation?(next)
        }
        // One line per change of header or explanation; tests grep for "Status:".
        let line = next.subtitle.map { "\(next.header) — \($0)" } ?? next.header
        if line != loggedStatus {
            loggedStatus = line
            print("Status: \(line)")
        }
        let snapshot = coordinator?.status.snapshot
        holdAppNapOff(devices: snapshot?.devices.count ?? 0, remote: snapshot?.remoteDeviceCount ?? 0,
                      lockWait: snapshot?.privacyLock.pending ?? false,
                      privacyDark: snapshot?.privacyDark ?? false)
        // A device restarts the automatic update's quiet wait (it installs only once none has been connected for a while).
        updater.devicesChanged(snapshot?.devices.count ?? 0)
        scheduleExpiry()
    }

    private enum NapHold { case none, connected, remote, lockWait, privacyDark }

    /// App Nap would coalesce this windowless app's timers once it is in the background, among
    /// them the 30 ms link keepalive ticks that keep a device's Wi-Fi out of power save, and the
    /// 2026-09-22 stutter would be back. So while a device is connected Sill holds a
    /// latency-critical activity, which still lets the Mac sleep when idle: a device at home can
    /// wake it (Bonjour Sleep Proxy) or walk over. A device connected from away cannot, so while
    /// one is, the activity is `.userInitiated`, which also keeps the Mac from idle sleep (the
    /// display may still sleep; docs/remote-access-plan.md §6.5). With no device left, while Lock
    /// this Mac when the last device leaves waits (or confirms its lock: `lockWait`), an activity
    /// that only keeps App Nap off, so the wait's half-second ticks are not coalesced into a late
    /// lock; the Mac may still sleep when idle. Switching ends one activity and begins the other.
    private func holdAppNapOff(devices: Int, remote: Int, lockWait: Bool, privacyDark: Bool) {
        let want: NapHold = remote > 0 ? .remote : (devices > 0 ? .connected : (lockWait ? .lockWait : (privacyDark ? .privacyDark : .none)))
        guard want != napHold else { return }
        if let activity = napActivity {
            ProcessInfo.processInfo.endActivity(activity)
            napActivity = nil
        }
        napHold = want
        switch want {
        case .remote:
            napActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                                reason: "AppShare is serving a device connected from away")
        case .connected:
            napActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                                reason: "AppShare is serving a connected device")
        case .lockWait:
            napActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                                reason: "AppShare locks this Mac shortly after the last device left")
        case .privacyDark:
            napActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                                reason: "AppShare keeps this Mac’s screen dark")
        case .none:
            break
        }
    }

    // Only at startup. Discovery changes and expired capture checks must never bring up a window.
    private func onboardIfNeeded() {
        let paired = coordinator?.status.snapshot.remote?.paired.isEmpty == false
        guard PermissionChecklist.shouldOnboard(firstUse: !settings.hasSeenSettings && !paired,
                                               resume: CommandLine.arguments.contains(PermissionsModel.resumeSetup),
                                               synthetic: synthetic, settingsVisible: settingsWindowVisible) else { return }
        permissions.refresh()
        showSettings?(.permissions)
    }
}
