import SwiftUI
import Network
import StreamProtocol

private extension ViewerMode {
    var title: String {
        switch self {
        case .mirror: "Full Screen Mirror"
        case .windows: "App Windows"
        case .terminal: "Terminal"
        }
    }

    var symbol: String {
        switch self {
        case .mirror: "display"
        case .windows: "macwindow.on.rectangle"
        case .terminal: "terminal"
        }
    }

    var summary: String {
        switch self {
        case .mirror: "View a Mac display and browse its window previews."
        case .windows: "Find and share one app window."
        case .terminal: "Open a shell session on your Mac."
        }
    }
}

private struct ViewerModeChooser: View {
    let mac: String
    let current: ViewerMode?
    let offered: [ViewerMode]
    let pending: ViewerMode?
    let notice: String?
    let select: (ViewerMode) -> Void

    @AppStorage("viewerModeChooserUsesTiles") private var usesTiles = true
    @Environment(\.duoEnvironment) private var duoEnvironment
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ScaledMetric(relativeTo: .body) private var minimumTileWidth: CGFloat = 152

    private let modes: [ViewerMode] = [.windows, .mirror, .terminal]
    private var gutter: CGFloat { CGFloat(AppShareDesign.Space.lg) }
    private var gap: CGFloat { CGFloat(AppShareDesign.Space.sm) }

    var body: some View {
        GeometryReader { geometry in
            // Already the safe-area frame. Do not ignore an edge or subtract the insets again.
            let page = DuoPosture.read(geometry, duoEnvironment).overlayPage(in: geometry.size)
            let room = ViewerSafeRoom.rect(bounds: geometry.size, page: page)
            let tiles = ViewerModeTiles(room: room.size,
                                        gutter: gutter, gap: gap, minimumTile: minimumTileWidth,
                                        count: modes.count, regularWidth: horizontalSizeClass != .compact)
            let width = usesTiles ? tiles.contentWidth : min(room.width, 560 + 2 * gutter)
            ScrollView {
                VStack(alignment: .leading, spacing: AppShareDesign.Space.md) {
                    header
                    if usesTiles {
                        tileBody(tiles)
                    } else {
                        VStack(spacing: gap) {
                            ForEach(modes, id: \.self) { modeButton($0, tile: false) }
                        }
                    }
                    if let notice {
                        Text(notice).font(.subheadline).foregroundStyle(Palette.muted)
                    }
                }
                .padding(.horizontal, gutter)
                .padding(.vertical, gutter)
                .frame(width: width, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .frame(width: room.width, height: room.height)
            .clipped()
            .position(x: room.midX, y: room.midY)
        }
        .foregroundStyle(Palette.text)
        .background(Palette.panel.ignoresSafeArea())
    }

    private var header: some View {
        HStack(alignment: .top, spacing: AppShareDesign.Space.sm) {
            VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
                Text(current == nil ? "Choose a view" : "Change view").font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                let host = ViewerHostLine.subtitle(mac)
                if !host.isEmpty { Text(host).font(.subheadline).foregroundStyle(Palette.muted) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Picker("View layout", selection: $usesTiles) {
                    Label("Tiles", systemImage: "square.grid.2x2").tag(true)
                    Label("List", systemImage: "list.bullet").tag(false)
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: AppShareDesign.MinTarget.ios, height: AppShareDesign.MinTarget.ios)
                    .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .accessibilityLabel("View layout")
        }
    }

    @ViewBuilder private func tileBody(_ layout: ViewerModeTiles) -> some View {
        if layout.wraps {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap, alignment: .top), count: layout.columns),
                      alignment: .leading, spacing: gap) {
                ForEach(modes, id: \.self) { modeButton($0, tile: true) }
            }
        } else {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: gap) {
                    ForEach(modes, id: \.self) { mode in
                        modeButton(mode, tile: true).frame(width: layout.tileWidth)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func modeButton(_ mode: ViewerMode, tile: Bool) -> some View {
        let available = offered.contains(mode)
        let icon = Image(systemName: mode.symbol)
            .font(.title2)
            .frame(width: AppShareDesign.MinTarget.ios, height: AppShareDesign.MinTarget.ios)
            .accessibilityHidden(true)
        let copy = VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
            Text(mode.title).font(.headline)
            Text(available ? mode.summary : "Unavailable on this connection.")
                .font(.subheadline).foregroundStyle(Palette.muted)
        }
        .fixedSize(horizontal: false, vertical: true)
        let shape = RoundedRectangle(cornerRadius: AppShareDesign.Layout.cardRadius)
        return Button { select(mode) } label: {
            Group {
                if tile {
                    VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
                        HStack {
                            icon
                            Spacer(minLength: 0)
                            indicator(for: mode)
                        }
                        copy
                    }
                    .padding(AppShareDesign.Space.md)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                } else {
                    HStack(spacing: AppShareDesign.Space.md) {
                        icon
                        copy
                        Spacer(minLength: AppShareDesign.Space.xs)
                        indicator(for: mode)
                    }
                    .padding(AppShareDesign.Space.md)
                }
            }
            .frame(maxWidth: .infinity, minHeight: AppShareDesign.MinTarget.ios, alignment: .leading)
            .background(Palette.bar, in: shape)
            .overlay { if current == mode { shape.strokeBorder(Palette.accent, lineWidth: 1) } }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!available || pending != nil)
        .opacity(available ? 1 : 0.55)
        .accessibilityAddTraits(current == mode ? .isSelected : [])
    }

    @ViewBuilder private func indicator(for mode: ViewerMode) -> some View {
        if pending == mode {
            ProgressView().accessibilityLabel("Switching view")
        } else if current == mode || offered.contains(mode) {
            Image(systemName: current == mode ? "checkmark" : "chevron.right")
                .accessibilityHidden(true)
        }
    }
}

struct ContentView: View {
    @StateObject private var client = StreamClient()
    /// Tells the host what this device sees, once a second while connected. Also covers the DEBUG
    /// harness's `-SillLive 1` session, which runs on this same client.
    @StateObject private var statsReporter = ClientStatsReporter()
    /// Whether this window is a pop-out of another window's picture (PopOutWindow.swift), asked once.
    @StateObject private var popOut = PopOutClaim()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.duoEnvironment) private var duoEnvironment
    @State private var choosingMode = false
    @State private var showingMirrorPreviews = false
    /// The Dock over the Mirror picture (MirrorDock.swift): hidden until its handle or the desktop control.
    @State private var mirrorDock = DockPresence()
    @State private var mirrorDockNow: TimeInterval = 0
    /// Taps on the windows-mode bar, which hide that screen's Dock (`StreamScreen.dismissingDock`).
    @State private var modeBarTaps = 0
    @State private var showingMirrorControls = false
    /// The controls sheet holds the Mirror keyboard from openMirrorControls until its dismissal ends (finishMirrorControl).
    /// Done drops showingMirrorControls before that, and the dismissal still restores the keyboard it saved.
    @State private var mirrorControlsHoldKeyboard = false
    @State private var pendingMirrorControl: (() -> Void)?
    @State private var mirrorControlsKeyboard: (picture: ViewerModeState.MirrorInputPicture, shown: Bool, automatic: Bool)?
    @State private var showingMirrorControlHelp = false
    @State private var mirrorZoom = StreamZoomModel()
    /// Fill or Fit for Full Screen Mirror, remembered on this device (StreamZoom.Framing).
    @AppStorage(StreamZoom.Framing.key) private var mirrorFramingName = StreamZoom.Framing.standard.rawValue
    @State private var mirrorOverlay = InputOverlayProxy()
    @State private var hiddenMirrorSession: Date?
    @State private var mirrorInputRevision = UUID()
    @State private var mirrorInputReleases = MirrorInputReleases()
    @State private var mirrorKeyboard = false
    @State private var mirrorKeyboardAutomatic = false
    /// The Mac's text hint that came while the Mirror controls sheet held the keyboard: the sheet's dismissal opens the
    /// keyboard for it if it is still current (finishMirrorControl). The stream's input view stays on screen under the sheet.
    @State private var mirrorKeyboardWaiting: ScopedFieldFocus?
    /// The person put the Mirror keyboard away themselves (its Hide key, the Keyboard button): a text hint answering a
    /// tap from before does not bring it back. Their next press on the picture, the Keyboard button, opening the controls
    /// or a new grant ends it. A Mac that echoes taps also forgets the tap before (`StreamClient.forgetMirrorTap`): only
    /// the hint answering a later release opens it, whatever else they press meanwhile.
    @State private var mirrorKeyboardPutAway = false
    @State private var mirrorTrackpad = false
    @State private var mirrorToolbarWidth = CGFloat.infinity
    /// iOS 27.1 reports a vertical bar edge for the Mirror screen (`toolbarVerticalEdge`, MirrorBarPlacement).
    @State private var mirrorSystemVerticalBar = false
    /// The Mirror screen's size and the hinge its fold implies, for MirrorBarPlacement.
    @State private var mirrorScreen = MirrorScreenShape()

    /// Shown while StreamScreen is not the presenter: mirror, terminal, landing, and the connect screen.
    private var phoneApprovalSheet: Binding<PhoneApprovalRequest?> {
        Binding(
            get: { client.approvalPresenterCount == 0 ? client.phoneApproval : nil },
            set: { if $0 == nil { client.approvalBindingDismissed() } }
        )
    }

    var body: some View {
        // A pop-out window shows another window's picture and nothing of its own: no session, no browsing.
        // Its activation says which ask it answers; until that arrives, a window made while an ask waits
        // shows black rather than start a viewer.
        Group {
            switch popOut.root {
            case .popOut(let source): PopOutScreen(source: source)
            case .undecided: Color.black.ignoresSafeArea()
            case .viewer: viewer
            }
        }
        .onContinueUserActivity(PopOutWindow.activityType) { popOut.adopt($0) }
    }

    private var viewer: some View {
        root.onAppear { statsReporter.attach(to: client) }
            .modifier(AppleFileExportSheet(receiver: client.fileReceiver))
            .sheet(item: phoneApprovalSheet) { request in
                ApprovalSheet(comparison: request.comparison, onApprove: { client.approvePhone(request) },
                              onDecline: { client.declinePhone(request) })
            }
            .fullScreenCover(item: Binding(get: { client.macSignIn }, set: { value in
                if value == nil { client.closeMacSignIn() }
            })) { signIn in
                MacSignInScreen(signIn: signIn) { client.closeMacSignIn(for: signIn) }
                    .interactiveDismissDisabled()
            }
            // This window's sound: a scene in the background is not heard, though another keeps the app
            // active (inactive is still on screen: Control Center over it, a headless simulator).
            .onChange(of: scenePhase, initial: true) { _, phase in
                client.viewerSceneChanged(isActive: phase == .active)
                client.sound.setSceneForeground(phase != .background, active: phase == .active)
                if phase != .active { client.suspendMacSignIn() }
                if phase == .background {
                    client.fileReceiver.interrupt(reason: FileTransfer.CancelReason.background, preservingExport: true)
                    client.revokeScopedVoice()
                }
            }
    }

    @ViewBuilder private var root: some View {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "SillViewerChooser") {
            // The real Choose a view landing, without a Mac: `-SillViewerChooser 1`.
            // `-SillMockMacName` is the host line the cards sit under.
            viewerChooserPreview
        } else if let spec = LayoutHarness.Spec.fromLaunchArguments {
            // The harness gets the app's own client so `-SillLive 1` can put a real session inside
            // the fake screen; without that argument it never touches it.
            LayoutHarness(spec: spec, live: client)
        } else {
            app
        }
        #else
        app
        #endif
    }

    #if DEBUG
    private var viewerChooserPreview: some View {
        VStack(spacing: 0) {
            ViewerModeChooser(mac: UserDefaults.standard.string(forKey: "SillMockMacName") ?? "AppShare on Mac Studio",
                              current: nil, offered: Array(ViewerMode.allCases), pending: nil, notice: nil,
                              select: { _ in })
            Button("Disconnect", systemImage: "xmark.circle", action: {})
                .frame(minHeight: AppShareDesign.MinTarget.ios)
                .padding(.horizontal, AppShareDesign.Space.md)
        }
        .foregroundStyle(Palette.text)
        .background(Palette.panel.ignoresSafeArea())
    }
    #endif

    private var app: some View {
        let screens = ZStack {
            if client.connected {
                if mirrorViewerHidden {
                    hiddenMirrorViewer
                } else if let mode = client.viewerModePicked {
                    VStack(spacing: 0) {
                        // Mirror keeps its strip except when the system draws the vertical bar.
                        // Windows mode has no permanent row: StreamScreen floats one pill.
                        if mode != .windows && (mode != .mirror || mirrorBarPlacement == .topStrip) {
                            connectedModeBar(mode)
                        }
                        if mode == .mirror {
                            mirrorScreenStack
                        } else if mode == .terminal, client.lockShade != nil || client.lockWhy != nil {
                            connectedLock
                        } else if mode == .terminal, client.macTerminal == nil {
                            VStack(spacing: AppShareDesign.Space.sm) {
                                if let notice = client.macTerminalNotice {
                                    Text(notice).font(.subheadline).multilineTextAlignment(.center)
                                } else if !client.macTerminalOffered || !client.canOpenViewerTerminal {
                                    Text("Terminal is unavailable on this connection.")
                                        .font(.subheadline).foregroundStyle(Palette.muted)
                                }
                                Button("Open Terminal", systemImage: "terminal") { client.openMacTerminal() }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(!client.macTerminalOffered || !client.canOpenViewerTerminal)
                            }
                            .padding(AppShareDesign.Space.lg)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Palette.panel)
                        } else {
                            StreamScreen(client: client)
                                .dismissingDock(on: modeBarTaps)
                                .background(Color.black.ignoresSafeArea())
                        }
                    }
                    .onGeometryChange(for: MirrorScreenShape.self, of: { proxy in
                        MirrorScreenShape(size: proxy.size, hinge: DuoPosture.read(proxy, duoEnvironment).hinge)
                    }) { mirrorScreen = $0 }
                } else if client.sessionListed, !client.hasNegotiatedViewerModes {
                    StreamScreen(client: client)
                        .background(Color.black.ignoresSafeArea())
                } else {
                    connectedLanding
                }
            } else if client.reconnectingWindow {
                WindowSwitchProgress(cancel: client.cancelWindowSelection)
            } else {
                ConnectScreen(client: client)
            }
            if popOutOffered { popOutCommand }
        }
        let sheets = screens
            .environment(\.openViewerModeChooser) { choosingMode = true }
        .sheet(isPresented: $choosingMode) {
            ViewerModeChooser(mac: client.macName, current: client.viewerModePicked,
                              offered: client.viewerModeState?.offered ?? [],
                              pending: client.viewerModePending, notice: client.viewerModeNotice) { mode in
                client.selectViewerMode(mode)
                if client.viewerModePending != nil || client.viewerModePicked == mode { choosingMode = false }
            }
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingMirrorPreviews, onDismiss: {
            client.closeWindowPicker()
        }) {
            ScopedWindowPicker(client: client, mirrorGallery: true) { showingMirrorPreviews = false }
        }
        .sheet(isPresented: $showingMirrorControls, onDismiss: finishMirrorControl) {
            mirrorControlsSheet
        }
        let workspaceLifecycle = sheets.onChange(of: mirrorFramingName, initial: true) { _, name in
            mirrorZoom.setFraming(.saved(name))
        }
        let mirrorLifecycle = workspaceLifecycle.alert("Allow Control on the Mac", isPresented: $showingMirrorControlHelp) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("On your Mac, open System Settings, then Privacy & Security → Accessibility, and turn on AppShare.")
        }
        .onChange(of: client.connected) { _, connected in
            if !connected {
                mirrorDock = DockPresence()
                choosingMode = false
                showingMirrorPreviews = false
                showingMirrorControls = false
                showingMirrorControlHelp = false
            }
        }
        .onChange(of: client.viewerModePicked) { _, mode in
            if mode != .mirror {
                mirrorDock = DockPresence()
                showingMirrorPreviews = false
                showingMirrorControls = false
                showingMirrorControlHelp = false
                mirrorTrackpad = false
                mirrorZoom.reset()
            }
        }
        .onChange(of: client.viewerMirror?.display) { _, _ in mirrorZoom.reset() }
        .onChange(of: client.mirrorInputScope) { _, scope in
            mirrorInputReleases = MirrorInputReleases()
            // A new grant's hints answer taps on it alone: the old grant's put-away keyboard is not its own.
            mirrorKeyboardPutAway = false
            if scope == nil {
                mirrorKeyboardAutomatic = false
                mirrorOverlay.setKeyboard(shown: false)
            }
            mirrorOverlay.update(attached: scope != nil && HardwareKeyboardMonitor.shared.attached)
        }
        .onChange(of: client.mirrorFieldFocus) { _, hint in updateMirrorKeyboard(hint) }
        .onReceive(HardwareKeyboardMonitor.shared.$attached) { attached in
            mirrorOverlay.update(attached: attached && client.mirrorInputScope != nil)
        }
        .onChange(of: client.viewerModeState?.active) { _, active in
            if active != .mirror {
                showingMirrorPreviews = false
                showingMirrorControls = false
            }
        }
        .onChange(of: liveMirrorSession) { _, _ in hiddenMirrorSession = nil }
        .onChange(of: client.lockWhy) { _, why in
            if why != nil {
                mirrorDock = DockPresence()
                choosingMode = false
                showingMirrorPreviews = false
                showingMirrorControls = false
                showingMirrorControlHelp = false
            }
        }
        .onChange(of: client.lockShade != nil) { _, locked in
            if locked { mirrorDock = DockPresence() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { mirrorDock = DockPresence() }
        }
        // The live picture gone (the Mac's capture ended, the display is opening again, a sheet covers it):
        // the Dock goes with it, so the Display control never shows a Dock that is not on screen.
        .onChange(of: mirrorDockLive) { _, live in
            if !live { mirrorDock.emptied(at: DockClock.now) }
        }
        // The Mac's Dock is read fresh each time the Dock opens (at most every 2 s), and updates in place.
        .onChange(of: mirrorDock.shown) { _, shown in
            if shown { client.requestMacDock() }
        }
        // Tells MacMenuHub which window shows this session: the iPad's menu bar shows its menus while
        // it is the app's one window.
        return mirrorLifecycle.background(WindowSessionObserver(client: client))
        .onAppear {
            #if DEBUG
            SecondWindow.openFromLaunchArgument()   // -SillSecondWindow 1
            #endif
            client.startBrowsing()
            client.startRemote()                 // saved Macs without a key are cleared; DEBUG pairing arguments
            #if DEBUG
            client.connectFromLaunchArgument()   // -SillConnect host:port, for the off-Bonjour test hosts
            Self.orientFromLaunchArgument()      // -SillOrientation landscape|portrait
            #endif
        }
        .onOpenURL { client.handleOpenURL($0) }
        .alert(client.connectionLinkPrompt?.title ?? "AppShare Connection Link", isPresented: Binding(
            get: { client.connectionLinkPrompt != nil },
            set: { if !$0 { client.connectionLinkPrompt = nil } }
        ), presenting: client.connectionLinkPrompt) { prompt in
            if case .switchMac(let target, _, let owner) = prompt {
                Button("Cancel", role: .cancel) {}
                Button("Connect") { client.connectFromLink(target, replacing: owner) }
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { prompt in
            Text(prompt.message)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                client.continueConnectionLink()
                if client.hostScopedWindow || client.hasScopedBackgroundHold {
                    client.leaveScopedBackgroundHold()
                }
                EmbeddedNetwork.shared.foregroundIfNeeded(
                    hasDirectMac: { client.hasNearbyPairedMac },
                    forceNow: client.hasActiveEmbeddedSession
                )
            }
            if phase == .background {
                EmbeddedNetwork.shared.cancelDeferredStart()
                client.cancelWindowSelection()
                if client.hostScopedWindow { client.enterScopedBackgroundHold() }
            }
        }
        .onChange(of: client.macs) { _, _ in
            if client.hasNearbyPairedMac { EmbeddedNetwork.shared.cancelDeferredStart() }
        }
        .onReceive(EmbeddedNetwork.shared.$disconnectRevision.dropFirst()) { _ in
            client.stopEmbeddedConnections()
        }
    }

    private var connectedLanding: some View {
        VStack(spacing: 0) {
            if client.lockShade != nil || client.lockWhy != nil {
                connectedLock
            } else if client.sessionListed {
                ViewerModeChooser(mac: client.macName, current: nil,
                                  offered: client.viewerModeState?.offered ?? [],
                                  pending: client.viewerModePending, notice: client.viewerModeNotice,
                                  select: client.selectViewerMode)
            } else {
                ProgressView("Connecting to Mac…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Button("Disconnect", systemImage: "xmark.circle", action: client.disconnect)
                .frame(minHeight: AppShareDesign.MinTarget.ios)
                .padding(.horizontal, AppShareDesign.Space.md)
        }
        .foregroundStyle(Palette.text)
        .background(Palette.panel.ignoresSafeArea())
    }

    private var connectedLock: some View { connectedLock(extending: .all) }

    /// `extending`: the safe-area edges its background fills (`mirrorBackgroundEdges`).
    private func connectedLock(extending edges: Edge.Set) -> some View {
        Group {
            if client.lockShade != nil {
                LockedMacShade(client: client)
            } else if let why = client.lockWhy {
                // An older Mac's lock: the locked shade's card (C17, C8) with its featured icon and why.
                VStack(spacing: AppShareDesign.Space.sm) {
                    AppShareFeaturedIcon(why == .otherUser ? "person.2" : "lock", size: .md)
                    Text(LockedMac.title(mac: client.macName, shade: .locked(why)))
                        .font(.appShare(.headline))
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.center)
                .accessibilityElement(children: .combine)
                .appShareCard()
                .frame(maxWidth: 440)
                .padding(AppShareDesign.Space.lg)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.panel, ignoresSafeAreaEdges: edges)
    }

    /// The safe-area edges the Mirror picture's own background fills: all of them beside the top strip, as
    /// ever; none beside the vertical bar, which is drawn behind the picture (`mirrorScreenStack`) and would
    /// be covered, its controls hidden and their touches taken.
    private var mirrorBackgroundEdges: Edge.Set { mirrorBarPlacement == .verticalBar ? [] : .all }

    private var liveMirrorSession: Date? {
        guard client.connected, client.viewerMirror != nil, client.active == .desktop,
              client.lockWhy == nil, client.lockShade == nil else { return nil }
        return client.connectedAt
    }

    private var mirrorViewerHidden: Bool {
        hiddenMirrorSession != nil && hiddenMirrorSession == liveMirrorSession
    }

    /// Hide Mac Desktop's privacy cover (C17): the picture goes at once, the mark and words fade in over
    /// `slow`, and its one primary is the explicit reveal.
    private var hiddenMirrorViewer: some View {
        GeometryReader { geometry in
            let page = DuoPosture.read(geometry, duoEnvironment).overlayPage(in: geometry.size)
            AppSharePrivacyCover(title: "Hidden", message: "The Mac desktop is hidden on this screen.", fades: true) {
                Button { hiddenMirrorSession = nil } label: {
                    AppShareButtonLabel(title: "Show Mac Desktop", systemImage: "desktopcomputer")
                }
                .buttonStyle(AppShareButtonStyle(.primary, size: .lg))
            }
            .frame(width: page.width, height: page.height)
            .position(x: page.midX, y: page.midY)
        }
        .background(Palette.panel.ignoresSafeArea())
    }

    private func hideMirrorViewer(session: Date) {
        guard session == liveMirrorSession, !mirrorBarBusy, !mirrorViewerHidden else { return }
        if let scope = client.mirrorInputScope {
            mirrorInputReleases.events(for: scope).forEach { client.sendViewerMirrorInput($0, scope: scope) }
        }
        mirrorInputReleases = MirrorInputReleases()
        mirrorInputRevision = UUID()
        putAwayMirrorKeyboard()
        mirrorKeyboardAutomatic = false
        mirrorControlsKeyboard = nil
        mirrorDock = DockPresence()
        hiddenMirrorSession = session
    }

    private var mirrorPicture: some View {
        let revision = mirrorInputRevision
        return Group {
            if client.lockShade != nil || client.lockWhy != nil {
                connectedLock(extending: mirrorBackgroundEdges)
            } else if (client.viewerModeState?.active == .mirror && client.active == .desktop) || openingMirrorDisplay {
                GeometryReader { geometry in
                    let posture = DuoPosture.read(geometry, duoEnvironment)
                    let page = posture.scopedLaptop(size: geometry.size, glass: nil, headerHeight: 0, keysHeight: 0)?.picture
                        ?? posture.bookPicturePage(in: geometry.size)
                    VStack(spacing: 0) {
                        mirrorDesktopSurface
                        if mirrorTrackpad, let scope = client.mirrorInputScope {
                            Trackpad(send: { sendMirrorInput($0, scope: scope, revision: revision) },
                                     setPointer: {
                                         if mirrorViewerAcceptsInput(revision) { client.setOwnPointer($0, from: .trackpad) }
                                     },
                                     feed: { let feed = client.pointerFeedState; return (feed.anchor, feed.reseeds) },
                                     onFingers: { client.trackpadFingers($0) }, latched: [], onModifiersConsumed: {},
                                     sendGesture: { sendMirrorGesture($0, fingers: $1, scope: scope, revision: revision) },
                                     acceptsNewPointer: { mirrorViewerAcceptsInput(revision) && client.mirrorInputScope == scope },
                                     readZoom: { [mirrorZoom] in mirrorZoom.zoom })
                                .frame(height: min(130, page.height / 3))
                                // While the Dock is shown a tap on the trackpad only hides it, as on the picture.
                                .overlay { if mirrorGlassDock && mirrorDock.shown { DockOutsideCatcher(tappedOutside: mirrorTappedOutsideDock) } }
                                .padding(AppShareDesign.Space.sm)
                                .id(scope)
                        }
                    }
                    .frame(width: page.width, height: page.height)
                    .position(x: page.midX, y: page.midY)

                }
                // The rest of the screen around the picture's page (the other page of a folded screen, the
                // trackpad's margin): a tap there hides a shown Dock too.
                .background { if mirrorGlassDock && mirrorDock.shown { DockOutsideCatcher(tappedOutside: mirrorTappedOutsideDock) } }
            } else {
                Text("Mirroring has stopped.")
                    .foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Palette.panel, ignoresSafeAreaEdges: mirrorBackgroundEdges)
    }

    private var openingMirrorDisplay: Bool {
        client.viewerModeState?.active == nil && client.viewerModeState?.note == nil
            && client.viewerModeState?.offered.contains(.mirror) == true
    }

    @ViewBuilder private var mirrorDesktopSurface: some View {
        if openingMirrorDisplay {
            ProgressView("Opening display…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            mirrorSurface
        }
    }

    /// The Dock's tiles: with a Mac that serves its Dock, the Mac's apps first, and the displays and desktops on
    /// the second page behind Display; with an older Mac, display tiles with more than one display, then the
    /// shown display's desktops. A locked Mac and a scene in the background show none.
    private var mirrorDockItems: DockItems {
        guard scenePhase == .active, client.lockWhy == nil, client.lockShade == nil, !openingMirrorDisplay else { return .none }
        return DockModel.page(apps: DockModel.apps(client.macDock, enabled: client.viewerModePending == nil
                                                      && client.mirrorInputScope != nil),
                              navigation: mirrorDockNavigation, served: client.macDockAdvertised,
                              secondary: mirrorDock.secondary, windows: false)
    }

    /// The displays and desktops (the older Mac's Dock, the newer one's second page).
    private var mirrorDockNavigation: DockItems {
        guard scenePhase == .active, client.lockWhy == nil, client.lockShade == nil, !openingMirrorDisplay else { return .none }
        return DockModel.mirror(client.viewerMirror, canPickDisplay: client.viewerModePending == nil,
                                canSwitchDesktop: client.viewerModePending == nil && client.mirrorInputScope != nil)
    }

    /// The display tiles shown without control (5b6ce4d1's view-only display picks): while the Mirror has no
    /// input, each display tile carries the gray "View only" badge (design-tokens S5).
    private var mirrorDockViewOnly: Set<String> {
        guard client.viewerMirror != nil, client.mirrorInputScope == nil else { return [] }
        let items = mirrorDockItems
        return Set((items.leading + items.trailing).compactMap { tile in
            if case .display = tile.action { return tile.id }
            return nil
        })
    }

    /// A display tile does what the display picks do; a desktop tile what Mirror Controls' Spaces do.
    private func pickMirrorDock(_ tile: DockTile) {
        guard let mirror = client.viewerMirror, client.viewerModePending == nil else { return }
        switch tile.action {
        case .display(let display):
            if display != mirror.display { client.selectMirrorDisplay(display) }
        case .desktop(let display, let space):
            guard display == mirror.display else { return }
            let catalog = mirror.workspaces.flatMap { $0.valid ? $0.revision : nil }
            guard let revision = catalog ?? mirror.spaces?.revision else { return }
            client.selectMirrorWorkspace(display: display, space: space, revision: revision)
        case .app(let id):
            client.openMacDockApp(id)
        case .window, .otherApps:
            break
        }
    }

    /// The toolbar's actions, reachable from the Dock as well and offered as the toolbar offers them now
    /// (MirrorDockShortcut): Fill or Fit, the keyboard, and Mirror Controls; while busy the Dock keeps
    /// Settings and adds Disconnect beside it. Mirror Controls cannot open while the Mac is locked, so the
    /// Dock disables it there too.
    private var mirrorDockShortcuts: [DockShortcut] {
        let fill = mirrorFraming == .fill
        // With the Mac's apps on the first page, Display turns to the displays and desktops, and Apps back.
        let page: [DockShortcut] = client.macDockAdvertised && DockModel.hasSecondPage(mirrorDockNavigation, windows: false)
            ? [DockShortcut(id: "page", symbol: mirrorDock.secondary ? "square.grid.3x3.fill" : "desktopcomputer",
                            label: mirrorDock.secondary ? "Apps" : "Display",
                            accessibilityLabel: mirrorDock.secondary ? "Show the Mac’s Dock apps" : "Show desktops and displays",
                            on: mirrorDock.secondary) {
                let now = DockClock.now
                mirrorDock.flipPage(at: now)
                mirrorDockNow = now
            }] : []
        return page + MirrorDockShortcut.offers(busy: mirrorBarBusy, keyboard: client.mirrorInputScope != nil,
                                               locked: mirrorControlsLocked).map { offer in
            switch offer.shortcut {
            case .framing:
                DockShortcut(id: "framing", symbol: mirrorFramingSymbol, label: fill ? "Fit" : "Fill",
                             accessibilityLabel: fill ? "Fit the whole Mac display" : "Fill the screen with the Mac display",
                             enabled: offer.enabled) {
                    mirrorDock.touchedDock(at: DockClock.now)
                    toggleMirrorFraming()
                }
            case .keyboard:
                DockShortcut(id: "keyboard", symbol: "keyboard", label: "Keyboard",
                             accessibilityLabel: mirrorKeyboard ? "Hide Keyboard" : "Show Keyboard", on: mirrorKeyboard,
                             enabled: offer.enabled) {
                    mirrorDock.picked(at: DockClock.now)
                    toggleMirrorKeyboard()
                }
            case .settings:
                DockShortcut(id: "settings", symbol: "gearshape", label: "Settings", accessibilityLabel: "Mirror controls",
                             on: showingMirrorControls, enabled: offer.enabled) {
                    mirrorDock.picked(at: DockClock.now)
                    openMirrorControls()
                }
            case .disconnect:
                DockShortcut(id: "disconnect", symbol: "xmark.circle", label: "Disconnect", accessibilityLabel: "Disconnect",
                             enabled: offer.enabled) {
                    mirrorDock.picked(at: DockClock.now)
                    client.disconnect()
                }
            }
        }
    }

    /// The live Mirror picture the Dock shows over (MirrorDockSurface). The same test mounts the DockLayer
    /// in `mirrorSurface` and enables the toolbar's Display control.
    /// Full Screen Mirror is full-screen: the glass dock, its grip, and its catcher do not render.
    private var mirrorGlassDock: Bool {
        GlassDock.renders(fullScreenMirror: true, chromeHidden: false, appWindow: false)
    }

    private var mirrorDockLive: Bool {
        mirrorGlassDock &&
            MirrorDockSurface.live(picture: client.viewerModePicked == .mirror && client.viewerModeState?.active == .mirror
                                   && client.active == .desktop,
                               opening: openingMirrorDisplay, locked: client.lockWhy != nil || client.lockShade != nil,
                               sceneActive: scenePhase == .active, covered: showingMirrorPreviews || choosingMode)
    }

    /// The Dock is there to open on the live picture, while it has tiles or a shortcut that can act.
    private var mirrorDockOffered: Bool {
        MirrorDockSurface.offered(live: mirrorDockLive, items: mirrorDockItems,
                                  shortcutsEnabled: mirrorDockShortcuts.map(\.enabled))
    }

    /// Any touch on the picture brings the Dock's handle back (at most one update a second).
    private func noteMirrorTouch() {
        let now = DockClock.now
        guard mirrorDock.wantsScreenTouch(at: now) else { return }
        mirrorDock.touchedScreen(at: now)
        mirrorDockNow = now
    }

    private var mirrorSurface: some View {
        let scope = client.mirrorInputScope
        let revision = mirrorInputRevision
        return ZStack {
            ZoomedStreamView(client: client, zoom: mirrorZoom, picture: client.videoSize)
                .accessibilityLabel("Mac display")
            if scenePhase == .active, !showingMirrorPreviews, !choosingMode {
                InputOverlay(videoSize: client.videoSize,
                             send: { if let scope { sendMirrorInput($0, scope: scope, revision: revision) } },
                             setOwnPointer: { point, origin in
                                 guard mirrorViewerAcceptsInput(revision) else { return }
                                 noteMirrorTouch()
                                 if scope != nil { client.setOwnPointer(point, from: origin) }
                             },
                             proxy: mirrorOverlay, isKeyboardShown: $mirrorKeyboard,
                             sendGesture: { gesture, fingers in
                                 guard let scope else { return false }
                                 return sendMirrorGesture(gesture, fingers: fingers, scope: scope, revision: revision)
                             }, hostKeyRepeat: { scope == nil ? nil : client.hostKeyRepeat },
                             readZoom: { mirrorZoom.zoom }, writeZoom: { noteMirrorTouch(); mirrorZoom.set($0) },
                             acceptsNewPointer: { mirrorViewerAcceptsInput(revision) && client.displayView.acceptsNewPointer },
                             inputGrantToken: { mirrorViewerAcceptsInput(revision) && scope == client.mirrorInputScope ? scope : nil },
                             // Owner, 2026-12-06: a touch on the live picture with the Dock shown hides the Dock and
                             // goes on to the Mac as it is, once, through this overlay's own grant and gestures.
                             onPictureTouch: { mirrorTappedOutsideDock() })
                    .id(scope ?? client.viewerModeState?.generation)
            }
            // The Dock floats over the picture's bottom edge and reserves no room: the picture keeps its
            // size under it. Its own touches never reach the Mac; a touch on the picture beside it does.
            if mirrorDockLive && mirrorGlassDock {
                DockLayer(items: mirrorDockItems, shortcuts: mirrorDockShortcuts, icon: { _ in nil },
                          appIcon: { client.macDockIcons[$0] },
                          note: client.macDockAdvertised && !mirrorDock.secondary ? client.macDock?.note : nil,
                          viewOnly: mirrorDockViewOnly,
                          passesPictureTouches: scenePhase == .active && !showingMirrorPreviews && !choosingMode,
                          presence: $mirrorDock, now: $mirrorDockNow, pick: pickMirrorDock)
            }
            // The picture popped out into Picture in Picture: its place says so, with Return (S11).
            PictureInPicturePlaceholder(pictureInPicture: client.pictureInPicture)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onAppear {
            client.onCaretMayMove = { [weak mirrorOverlay] in mirrorOverlay?.caretMayHaveMoved() }
            mirrorOverlay.onPersonPutAway = putAwayMirrorKeyboard
        }
        .confirmationDialog("Which \(client.macDockCopies?.name ?? "app")?",
                            isPresented: mirrorCopyChooserPresented, titleVisibility: .visible) {
            if let pending = client.macDockCopies, !pending.choosesWindow {
                ForEach(pending.copies, id: \.id) { copy in
                    Button(client.macDockCopyChoiceTitle(copy)) { client.openMacDockCopy(copy.id) }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// Full Screen Mirror's copy list. Cancel, and the dialog closing, clear it on the next turn so a row
    /// picked in this turn still reads the list. Cancel sends nothing.
    private var mirrorCopyChooserPresented: Binding<Bool> {
        Binding(get: { client.macDockCopies?.choosesWindow == false }, set: { shown in
            guard !shown else { return }
            DispatchQueue.main.async { client.cancelMacDockCopies() }
        })
    }

    /// What the picture and its trackpad send the Mac. A press is the person's fresh tap: a field it lands on opens
    /// the keyboard again after they put it away (`mirrorKeyboardPutAway`).
    private func sendMirrorInput(_ event: InputEvent, scope: String, revision: UUID) {
        guard mirrorViewerAcceptsInput(revision), client.mirrorInputScope == scope else { return }
        if case .pointer(.leftDown, _, _, _) = event { mirrorKeyboardPutAway = false }
        mirrorInputReleases.record(event, scope: scope)
        client.sendViewerMirrorInput(event, scope: scope)
    }

    private func sendMirrorGesture(_ gesture: TrackpadGestures.Gesture, fingers: Int, scope: String, revision: UUID) -> Bool {
        guard mirrorViewerAcceptsInput(revision) else { return false }
        return client.sendViewerMirrorGesture(TrackpadGesture(gesture: gesture.rawValue, fingers: fingers), scope: scope)
    }

    private func mirrorViewerAcceptsInput(_ revision: UUID) -> Bool {
        !mirrorViewerHidden && revision == mirrorInputRevision
    }

    private func putAwayMirrorKeyboard() {
        mirrorKeyboardPutAway = true
        mirrorKeyboardWaiting = nil
        client.forgetMirrorTap()
    }

    /// The Keyboard button, wherever it is: the person's own say. Hidden here, a text hint from an earlier tap leaves it
    /// down; shown here, it is theirs again.
    private func toggleMirrorKeyboard() {
        if mirrorKeyboard { putAwayMirrorKeyboard() } else { mirrorKeyboardPutAway = false }
        mirrorKeyboardAutomatic = false
        mirrorOverlay.toggleKeyboard()
    }

    private var mirrorFraming: StreamZoom.Framing { .saved(mirrorFramingName) }

    /// The toggle's symbol shows what a tap does: fit the whole display, or fill the screen.
    private var mirrorFramingSymbol: String {
        mirrorFraming == .fill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
    }

    /// Fill and Fit swap with one tap, and the choice is remembered (owner, 2026-12-05).
    private func toggleMirrorFraming() {
        mirrorFramingName = mirrorFraming.toggled.rawValue
    }

    private func changeMirrorZoom(_ factor: CGFloat) {
        var zoom = mirrorZoom.zoom
        let middle = CGPoint(x: zoom.pane.width / 2, y: zoom.pane.height / 2)
        zoom.pinch(factor: factor, from: middle, to: middle, in: zoom.pane)
        mirrorZoom.set(zoom)
    }

    private func updateMirrorKeyboard(_ hint: ScopedFieldFocus?) {
        mirrorKeyboardWaiting = nil
        if hint?.state != .text {
            if mirrorKeyboardAutomatic { mirrorOverlay.setKeyboard(shown: false) }
            mirrorKeyboardAutomatic = false
            return
        }
        guard let hint, !mirrorViewerHidden, client.mirrorInputScope == hint.scope, scenePhase == .active,
              !choosingMode, !showingMirrorPreviews,
              !HardwareKeyboardMonitor.shared.attached, !mirrorKeyboard, !mirrorKeyboardPutAway,
              client.mirrorHintAnswersLatestTap(hint) else { return }
        guard !mirrorControlsHoldKeyboard else {
            mirrorKeyboardWaiting = hint
            return
        }
        mirrorKeyboardAutomatic = true
        mirrorOverlay.setKeyboard(shown: true)
    }

    /// The controls sheet went: a waiting text hint opens the keyboard, once, if it is still the client's current hint
    /// for the Mirror grant. A later hint, a closed grant or the person's own keyboard drops it.
    private func resumeMirrorKeyboard() {
        guard let hint = mirrorKeyboardWaiting else { return }
        guard client.mirrorFieldFocus == hint else {
            mirrorKeyboardWaiting = nil
            return
        }
        updateMirrorKeyboard(hint)
    }

    private var mirrorControlsSheet: some View {
        GeometryReader { geometry in
            let page = DuoPosture.read(geometry, duoEnvironment).overlayPage(in: geometry.size)
            mirrorControlsList
                .frame(width: page.width, height: page.height)
                .clipped()
                .position(x: page.midX, y: page.midY)
        }
        .background(Palette.panel.ignoresSafeArea())
        .tint(Palette.accent)
        .presentationDragIndicator(.visible)
    }

    private var mirrorControlsList: some View {
        NavigationStack {
            List {
                if let mirror = client.viewerMirror {
                    mirrorInputControls(mirror)
                    Section("Displays") {
                        ForEach(mirror.displays) { display in
                            // design-tokens S5: with no control, each display pick carries the gray
                            // "View only" badge here too (Full Screen Mirror shows no Dock).
                            mirrorControlRow(SafeText.label(display.name, limit: 64),
                                             icon: "display", selected: display.id == mirror.display,
                                             viewOnly: client.mirrorInputScope == nil) {
                                client.selectMirrorDisplay(display.id)
                            }
                        }
                    }
                    if let scope = client.mirrorInputScope {
                        mirrorSpaceControls(mirror, scope: scope)
                    }
                }
                Section("Zoom") {
                    mirrorControlRow(mirrorFraming == .fill ? "Fit Display" : "Fill Screen",
                                     icon: mirrorFramingSymbol, action: toggleMirrorFraming)
                    mirrorControlRow("Zoom In", icon: "plus.magnifyingglass") { changeMirrorZoom(1.25) }
                    mirrorControlRow("Zoom Out", icon: "minus.magnifyingglass") { changeMirrorZoom(0.8) }
                }
                if client.canPlayScopedAudio {
                    Section("Audio") {
                        mirrorControlRow(client.scopedAudioPlaying ? "Mute Mac Audio" : "Hear Mac Audio",
                                         icon: client.scopedAudioPlaying ? "speaker.slash" : "speaker.wave.2") {
                            client.setScopedAudioPlaying(!client.scopedAudioPlaying)
                        }
                    }
                }
                Section {
                    if let session = liveMirrorSession {
                        mirrorControlRow("Hide Mac Desktop", icon: "eye.slash") { hideMirrorViewer(session: session) }
                            .disabled(mirrorBarBusy)
                    }
                    mirrorControlRow("Window Previews", icon: "magnifyingglass") { showingMirrorPreviews = true }
                    mirrorControlRow("Change View", icon: "rectangle.3.group") { choosingMode = true }
                    mirrorControlRow("Disconnect", icon: "rectangle.portrait.and.arrow.right", action: client.disconnect)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Palette.panel)
            .navigationTitle("Mirror Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showingMirrorControls = false }
                }
            }
        }
    }

    private func mirrorInputControls(_ mirror: ViewerMirrorState) -> some View {
        Section("Input") {
            if client.mirrorInputScope != nil, let picture = client.viewerModeState?.mirrorInputPicture {
                let keyboardWasShown = mirrorControlsKeyboard?.shown == true
                mirrorControlRow(keyboardWasShown ? "Hide Keyboard" : "Show Keyboard", icon: "keyboard") {
                    if keyboardWasShown { putAwayMirrorKeyboard() }
                    mirrorControlsKeyboard = (picture, !keyboardWasShown, false)
                }
                mirrorControlRow(mirrorTrackpad ? "Hide Trackpad" : "Show Trackpad", icon: "rectangle.dashed") {
                    mirrorTrackpad.toggle()
                }
            }
            if !mirror.canControl {
                mirrorControlRow("Allow Control on the Mac", icon: "cursorarrow") { showingMirrorControlHelp = true }
            } else if mirror.inputPaused == true, mirror.controlScope != nil {
                mirrorControlRow("Close Mission Control", icon: "escape", action: client.dismissMirrorOverview)
            } else if mirror.controlScope == nil {
                mirrorControlRow("Start Control", icon: "cursorarrow") {
                    client.changeViewerMirror(display: mirror.display, control: true)
                }
            } else if client.mirrorInputScope == nil {
                Label("Waiting for Control…", systemImage: "cursorarrow").foregroundStyle(Palette.muted)
            }
            if mirror.automaticControl != true, mirror.controlScope != nil {
                mirrorControlRow("Stop Control", icon: "cursorarrow") {
                    client.changeViewerMirror(display: mirror.display, control: false)
                }
            }
        }
    }

    private func mirrorSpaceControls(_ mirror: ViewerMirrorState, scope: String) -> some View {
        Section("Spaces") {
            if let spaces = mirror.spaces, spaces.valid {
                ForEach(Array(spaces.ids.enumerated()), id: \.element) { index, id in
                    mirrorControlRow("Space \(index + 1)", icon: "rectangle", selected: id == spaces.current) {
                        client.sendViewerMirrorGesture(TrackpadGesture(gesture: TrackpadGesture.selectSpace,
                                                                        space: id, spaceRevision: spaces.revision), scope: scope)
                    }
                }
            }
            mirrorControlRow("Previous Space", icon: "chevron.left") {
                client.sendViewerMirrorGesture(TrackpadGesture(gesture: TrackpadGesture.swipeRight), scope: scope)
            }
            mirrorControlRow("Next Space", icon: "chevron.right") {
                client.sendViewerMirrorGesture(TrackpadGesture(gesture: TrackpadGesture.swipeLeft), scope: scope)
            }
            mirrorControlRow("Mission Control", icon: "rectangle.3.group") {
                client.sendViewerMirrorGesture(TrackpadGesture(gesture: TrackpadGesture.swipeUp), scope: scope)
            }
        }
    }

    private func mirrorControlRow(_ title: String, icon: String, selected: Bool = false, viewOnly: Bool = false,
                                  action: @escaping () -> Void) -> some View {
        Button {
            pendingMirrorControl = action
            showingMirrorControls = false
        } label: {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                // Read by VoiceOver as part of the row's label ("<display>, View only").
                if viewOnly { Self.viewOnlyBadge }
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(selected)
    }

    private func finishMirrorControl() {
        let action = pendingMirrorControl
        pendingMirrorControl = nil
        mirrorOverlay.update(takers: [])
        if client.viewerMirror != nil, client.lockWhy == nil, client.lockShade == nil { action?() }
        let keyboard = mirrorControlsKeyboard
        mirrorControlsKeyboard = nil
        if let keyboard, client.mirrorInputScope != nil,
           client.viewerModeState?.mirrorInputPicture == keyboard.picture {
            let shown = keyboard.shown && (!keyboard.automatic || client.mirrorFieldFocus?.state == .text)
            mirrorKeyboardAutomatic = shown && keyboard.automatic
            mirrorOverlay.setKeyboard(shown: shown)
            // The keyboard that was up before the sheet came back, as it was: a hint that came meanwhile changes it no more
            // than it would have with the keyboard up.
            if shown { mirrorKeyboardWaiting = nil }
        }
        // After the sheet's own restore, once it has gone (its dismissal ends here, not when Done drops the flag): the
        // waiting hint is checked again against the current hint, the grant and a hardware keyboard.
        mirrorControlsHoldKeyboard = false
        resumeMirrorKeyboard()
    }

    private func openMirrorControls() {
        // A locked Mac drops whatever the sheet would choose (finishMirrorControl), so do not open it.
        guard client.lockWhy == nil, client.lockShade == nil else { return }
        mirrorControlsKeyboard = client.mirrorInputScope != nil
            ? client.viewerModeState?.mirrorInputPicture.map { ($0, mirrorKeyboard, mirrorKeyboardAutomatic) } : nil
        mirrorOverlay.setKeyboard(shown: false)
        mirrorOverlay.update(takers: [.settings])
        // The person's own new step, like a press on the picture: a hint the sheet's dismissal replays answers it.
        mirrorKeyboardPutAway = false
        mirrorControlsHoldKeyboard = true
        showingMirrorControls = true
    }

    /// The pop-out is offered while this window shows a Mac's picture, where the system makes windows.
    private var popOutOffered: Bool {
        guard client.connected, PopOutWindow.supported else { return false }
        if let mode = client.viewerModePicked { return mode != .terminal }
        return client.sessionListed && !client.hasNegotiatedViewerModes
    }

    /// Pop Out Picture (⌥⌘P): a new window that shows this window's picture, which it reads from this
    /// window's display layer (PopOutWindow.swift). The Mac sends nothing more for it.
    private var popOutCommand: some View {
        Button("Pop Out Picture", systemImage: "rectangle.on.rectangle") {
            let source = client
            PopOutWindow.open(beside: source.displayView.window?.windowScene) { [weak source] in
                guard let source, source.connected else { return nil }
                return source.displayView.sampleBufferLayer
            }
        }
        .keyboardShortcut("p", modifiers: [.command, .option])
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func connectedModeBar(_ mode: ViewerMode) -> some View {
        if mode == .mirror {
            mirrorModeBar
        } else {
            otherConnectedModeBar(mode)
        }
    }

    /// Where the Mirror controls are now: the top strip, or the system's vertical bar (MirrorBarPlacement). The
    /// hinge iOS reported wins; before its first report, the one the screen's fold implies.
    private var mirrorBarPlacement: MirrorBarPlacement {
        let hinge = duoEnvironment.hinge != .unknown ? duoEnvironment.hinge : mirrorScreen.hinge
        return .of(systemVerticalBar: mirrorSystemVerticalBar, hinge: hinge, size: mirrorScreen.size)
    }

    /// The Mirror picture in front of a navigation container, whose bar holds the controls while they are in the
    /// system's vertical bar (iOS lays its items out below the status pill) and is hidden while they are in
    /// the top strip. The same structure in every posture, so a posture change never rebuilds the picture, its
    /// input view or its keyboard.
    ///
    /// The picture is in front, not the container's content: the bar's glass takes touches some way past the
    /// controls it draws (on the iOS 27.1 Duo, over the picture's last column of points beside them), and a
    /// bar drawn over the content gets to claim them first. In front, the picture answers for every point it
    /// draws, and the bar keeps the points beside it, its own gutter. The picture keeps the old strip's
    /// height: the container's empty top inset, left with its items on the vertical axis, is the container's.
    ///
    /// A finger is placed by the area it covers, not only its centre, and the container's empty page fills the
    /// screen behind the picture: at the picture's corner, where most of a fingertip lies off the picture, the
    /// page would win it. So the container takes touches only in the columns beside the picture, where the
    /// bar is, and none while its bar is hidden.
    private var mirrorScreenStack: some View {
        ZStack {
            NavigationStack {
                Color.clear
                    .toolbar { mirrorRailItems }
                    .toolbar(mirrorBarPlacement == .verticalBar ? .visible : .hidden, for: .navigationBar)
                    .navigationBarTitleDisplayMode(.inline)
                    .modifier(SystemVerticalBarReader(available: $mirrorSystemVerticalBar))
            }
            .contentShape(BesideSafeArea())
            .allowsHitTesting(mirrorBarPlacement == .verticalBar)
            mirrorPicture
                .overlay(alignment: .top) {
                    // The vertical bar draws only symbols, so the mode word sits over the picture's top edge.
                    if mirrorBarPlacement == .verticalBar, mirrorViewOnly || mirrorNoticeText != nil {
                        VStack(spacing: AppShareDesign.Space.xs) {
                            if mirrorViewOnly { Self.viewOnlyBadge }
                            if let notice = mirrorNoticeText {
                                Text(notice).font(.caption).foregroundStyle(Palette.text)
                                    .padding(.horizontal, AppShareDesign.Space.sm)
                                    .padding(.vertical, AppShareDesign.Space.xs)
                                    .background(Palette.bar.opacity(0.9), in: Capsule())
                            }
                        }
                        .padding(.top, AppShareDesign.Space.xs)
                        .allowsHitTesting(false)
                    }
                }
        }
        #if DEBUG
        .onChange(of: "\(mirrorBarPlacement) \(Int(mirrorScreen.size.width))×\(Int(mirrorScreen.size.height)) \(mirrorScreen.hinge.rawValue)",
                  initial: true) { _, line in print("mirror bar: \(line)") }
        #endif
    }

    /// The top strip's controls as toolbar items: navigation (Views) first, then the rest in the strip's
    /// order. Views, Fit or Fill, Display, Settings and, while busy, Disconnect, plus the Keyboard when the
    /// Mirror has one. The fold layout reserves room for the trailing group only; Views and the view-only
    /// badge sit before the spacer. Each has a title and a symbol, which is what the system needs to put it
    /// on the vertical axis.
    @ToolbarContentBuilder private var mirrorRailItems: some ToolbarContent {
        if mirrorBarPlacement == .verticalBar {
            ToolbarItem(placement: .topBarLeading) {
                mirrorRailButton(open: choosingMode, symbol: "rectangle.3.group", label: "Views",
                                 accessibilityLabel: "Change view") { choosingMode = true }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                let fill = mirrorFraming == .fill
                mirrorRailButton(open: false, symbol: mirrorFramingSymbol, label: fill ? "Fit" : "Fill",
                                 accessibilityLabel: fill ? "Fit the whole Mac display" : "Fill the screen with the Mac display",
                                 action: toggleMirrorFraming)
                // View only (S10): the keyboard is hidden, not shown disabled.
                if client.mirrorInputScope != nil {
                    mirrorRailButton(open: mirrorKeyboard, symbol: "keyboard", label: "Keyboard",
                                     accessibilityLabel: mirrorKeyboard ? "Hide Keyboard" : "Show Keyboard",
                                     action: toggleMirrorKeyboard)
                }
                let face = mirrorDisplayFace
                mirrorRailButton(open: mirrorDock.shown, symbol: "desktopcomputer", label: "Display",
                                 accessibilityLabel: mirrorDisplayAccessibilityLabel, opensDock: true,
                                 action: toggleMirrorDockFromToolbar)
                    .disabled(!mirrorDockOffered)
                    // The strip's dots under the symbol, the shown display filled, as the item's badge: a bar
                    // item draws only its symbol.
                    .badge(Self.displayBadge(face).map { Text($0) })
                    .accessibilityValue(face.accessibilityValue ?? "")
                    .accessibilityHint(face.accessibilityHint ?? "")
                mirrorRailButton(open: showingMirrorControls, symbol: "gearshape", label: "Settings",
                                 accessibilityLabel: "Mirror controls", availableWhileBusy: true, action: openMirrorControls)
                    .disabled(mirrorControlsLocked)
                if mirrorBarBusy {
                    mirrorRailButton(open: false, symbol: "xmark.circle", label: "Disconnect",
                                     accessibilityLabel: "Disconnect", availableWhileBusy: true, action: client.disconnect)
                }
            }
        }
    }

    /// A vertical bar item: the same action, Dock rule and busy rule as `mirrorToolbarButton`.
    private func mirrorRailButton(open: Bool, symbol: String, label: String, accessibilityLabel: String,
                                  availableWhileBusy: Bool = false, opensDock: Bool = false,
                                  action: @escaping () -> Void) -> some View {
        Button {
            if !opensDock { mirrorTappedOutsideDock() }
            action()
        } label: {
            // The bar draws its own label colour (an accent or tint is not shown, iOS 27.1 Duo), so an open
            // control shows as its filled symbol instead of the strip's accent.
            Label(label, systemImage: symbol)
                .symbolVariant(open ? .fill : .none)
        }
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(open ? .isSelected : [])
        .disabled(mirrorBarBusy && !availableWhileBusy)
    }

    /// The line under the top strip's buttons; over the picture's top edge while the controls are in the
    /// vertical bar.
    private var mirrorNoticeText: String? {
        if let notice = client.viewerModeNotice { return notice }
        if client.viewerMirror?.inputPaused == true { return "Input paused while Mission Control is open." }
        return nil
    }

    private var mirrorBarMetrics: BarMetrics {
        UIDevice.current.userInterfaceIdiom == .pad || duoEnvironment.hinge == .fullyOpen
            || duoEnvironment.hinge == .partiallyOpen ? .regular : .compact
    }

    private var mirrorModeBar: some View {
        let metrics = mirrorToolbarWidth < 600 ? BarMetrics.compact : mirrorBarMetrics
        let height = metrics.height
        return VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
            GeometryReader { geometry in
                let posture = DuoPosture.read(geometry, duoEnvironment)
                let workspace = posture.toolbar(in: CGRect(origin: .zero, size: geometry.size))
                let room = workspace.room
                // The trailing group after the spacer: Fit or Fill, Display and Settings, plus the Keyboard
                // when there is one, plus Disconnect while busy. Views and the view-only badge are before it.
                let buttons = 3 + (client.mirrorInputScope != nil ? 1 : 0) + (mirrorBarBusy ? 1 : 0)
                let (bar, _) = metrics.clearing(workspace.fold, width: room.width, buttons: buttons)
                // The row at this width: the labelled one while it fits, else symbols with one menu
                // (MirrorTopStrip). Resizing only changes which row is drawn; the picture and the
                // session stay mounted.
                let strip = MirrorTopStrip.layout(
                    width: room.width, input: client.mirrorInputScope != nil, viewOnly: mirrorViewOnly,
                    busy: mirrorBarBusy,
                    metrics: .init(buttonWidth: bar.buttonWidth, buttonHeight: bar.buttonHeight,
                                   gap: bar.gap, padding: bar.padding))
                let row = mirrorStripItems.filter { strip.shows($0.id) }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: strip.metrics.gap) {
                        if let views = row.first { mirrorStripButton(views, strip: strip, bar: bar) }
                        // The bar's identity slot: the mode word while the Mirror has no control (S10).
                        if strip.badgeInline { Self.viewOnlyBadgeInRow }
                        // The desktops moved to the Dock over the picture (MirrorDock.swift).
                        Spacer(minLength: 0)
                        ForEach(row.dropFirst()) { item in
                            mirrorStripButton(item, strip: strip, bar: bar)
                        }
                        if !strip.menu.isEmpty { mirrorStripMenu(strip) }
                    }
                    .frame(height: strip.labelled ? bar.height : MirrorTopStrip.symbolTarget)
                    // A word does not fit beside the symbol row: it goes under it.
                    if strip.badgeOnItsOwnLine {
                        Self.viewOnlyBadge.padding(.top, AppShareDesign.Space.xs)
                    }
                }
                .frame(width: max(0, room.width - 2 * bar.padding), height: height)
                .padding(.horizontal, bar.padding)
                .position(x: room.midX, y: room.midY)
            }
            .frame(height: height)
            .onGeometryChange(for: CGFloat.self, of: { geometry in
                DuoPosture.read(geometry, duoEnvironment).toolbar(in: CGRect(origin: .zero, size: geometry.size)).room.width
            }) { mirrorToolbarWidth = $0 }
            // The notice lines take no touch of their own: a tap on them reaches the catcher below.
            if let notice = mirrorNoticeText {
                Text(notice).font(.caption).foregroundStyle(Palette.muted)
                    .padding(.horizontal, metrics.padding)
                    .padding(.bottom, AppShareDesign.Space.xs)
                    .allowsHitTesting(false)
            }
        }
        // A tap anywhere on the toolbar outside its buttons (between them, its side padding, the notice) is a
        // tap outside the Dock too; each button hides the Dock itself and still acts in the same tap.
        .background(Color.clear.contentShape(Rectangle()).onTapGesture(perform: mirrorTappedOutsideDock))
        .background(Palette.bar.ignoresSafeArea(edges: .top))

    }

    /// One of the Mirror top strip's actions: what the row's control and its one menu draw.
    private struct MirrorStripItem: Identifiable {
        let id: MirrorTopStrip.Action
        let open: Bool
        let symbol: String
        let label: String
        let accessibilityLabel: String
        let availableWhileBusy: Bool
        let opensDock: Bool
        let disabled: Bool
        let run: () -> Void
    }

    /// The top strip's actions in MirrorTopStrip.Action's order: Views, Fit or Fill, the Keyboard when the
    /// Mirror has one, Display, Settings, and Disconnect while busy. The plan says which the row keeps and
    /// which its menu holds.
    private var mirrorStripItems: [MirrorStripItem] {
        let fill = mirrorFraming == .fill
        var items: [MirrorStripItem] = [
            MirrorStripItem(id: .views, open: choosingMode, symbol: "rectangle.3.group", label: "Views",
                            accessibilityLabel: "Change view", availableWhileBusy: false, opensDock: false,
                            disabled: false) { choosingMode = true },
            MirrorStripItem(id: .framing, open: false, symbol: mirrorFramingSymbol, label: fill ? "Fit" : "Fill",
                            accessibilityLabel: fill ? "Fit the whole Mac display" : "Fill the screen with the Mac display",
                            availableWhileBusy: false, opensDock: false, disabled: false, run: toggleMirrorFraming),
        ]
        // View only (S10): the keyboard is hidden, not shown disabled.
        if client.mirrorInputScope != nil {
            items.append(MirrorStripItem(id: .keyboard, open: mirrorKeyboard, symbol: "keyboard", label: "Keyboard",
                                         accessibilityLabel: mirrorKeyboard ? "Hide Keyboard" : "Show Keyboard",
                                         availableWhileBusy: false, opensDock: false, disabled: false,
                                         run: toggleMirrorKeyboard))
        }
        items.append(MirrorStripItem(id: .display, open: mirrorDock.shown, symbol: "desktopcomputer", label: "Display",
                                     accessibilityLabel: mirrorDisplayAccessibilityLabel, availableWhileBusy: false,
                                     opensDock: true, disabled: !mirrorDockOffered, run: toggleMirrorDockFromToolbar))
        // Settings stays enabled during an unlocked mode change; Disconnect is its own control beside it.
        items.append(MirrorStripItem(id: .settings, open: showingMirrorControls, symbol: "gearshape", label: "Settings",
                                     accessibilityLabel: "Mirror controls", availableWhileBusy: true,
                                     opensDock: false, disabled: mirrorControlsLocked, run: openMirrorControls))
        if mirrorBarBusy {
            items.append(MirrorStripItem(id: .disconnect, open: false, symbol: "xmark.circle", label: "Disconnect",
                                         accessibilityLabel: "Disconnect", availableWhileBusy: true,
                                         opensDock: false, disabled: false, run: client.disconnect))
        }
        return items
    }

    /// A strip control: the labelled button or its symbol alone, at the row's metrics, with the same
    /// disabled state and Dock rule the row always had.
    @ViewBuilder private func mirrorStripButton(_ item: MirrorStripItem, strip: MirrorTopStrip,
                                                bar: BarMetrics) -> some View {
        let button = mirrorToolbarButton(open: item.open, symbol: item.symbol, label: item.label,
                                         accessibilityLabel: item.accessibilityLabel, metrics: bar,
                                         labelled: strip.labelled, availableWhileBusy: item.availableWhileBusy,
                                         opensDock: item.opensDock, action: item.run)
            .disabled(item.disabled)
        if item.id == .display {
            button.desktopStops(mirrorDisplayFace, inset: bar.buttonHeight >= 60 ? 5 : 3.5)
        } else {
            button
        }
    }

    /// The one menu for the actions the row could not hold: the same controls, labels and disabled states.
    private func mirrorStripMenu(_ strip: MirrorTopStrip) -> some View {
        let items = mirrorStripItems.filter { strip.menu.contains($0.id) }
        return Menu {
            ForEach(items) { item in
                Button {
                    if !item.opensDock { mirrorTappedOutsideDock() }
                    item.run()
                } label: {
                    Label(item.label, systemImage: item.symbol)
                }
                .accessibilityLabel(item.accessibilityLabel)
                .disabled(item.disabled)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 20))
                .foregroundStyle(Palette.text)
                .frame(width: MirrorTopStrip.symbolTarget, height: MirrorTopStrip.symbolTarget)
                .background(RoundedRectangle(cornerRadius: AppShareDesign.Radius.lg, style: .continuous)
                    .fill(Palette.control))
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More controls")
    }

    /// The Mirror shows its display without control (no input scope): the bar says "View only" and offers
    /// no keyboard or trackpad (design-tokens S10).
    private var mirrorViewOnly: Bool {
        client.viewerMirror != nil && client.mirrorInputScope == nil
    }

    /// The mode word (C7 gray icon badge). Never empty.
    static var viewOnlyBadge: some View {
        AppShareBadge("View only", kind: .icon("eye")).fixedSize()
    }

    /// The row's view-only badge: one line, and shortenable rather than pushing the controls off a
    /// narrow pane. Under the row it keeps its whole word (`viewOnlyBadge`).
    static var viewOnlyBadgeInRow: some View {
        AppShareBadge("View only", kind: .icon("eye")).lineLimit(1)
    }

    private var mirrorBarBusy: Bool {
        client.viewerModePending != nil || client.lockWhy != nil || client.lockShade != nil
    }

    /// Mirror Controls' choices are dropped while the Mac is locked (finishMirrorControl), so Settings is disabled.
    private var mirrorControlsLocked: Bool {
        client.lockWhy != nil || client.lockShade != nil
    }

    /// A tap outside the Dock (the Mirror toolbar, the trackpad, a blank part of the screen) hides a shown Dock;
    /// on the toolbar its action still runs in the same tap.
    private func mirrorTappedOutsideDock() {
        guard mirrorDock.shown else { return }
        let now = DockClock.now
        mirrorDock.tappedOutside(at: now)
        mirrorDockNow = now
    }

    /// `opensDock`: the desktop control, which opens and closes the Dock itself. `labelled`: the row has
    /// room for each control's word; the symbol row draws the symbol alone, in a finger's target.
    private func mirrorToolbarButton(open: Bool, symbol: String, label: String, accessibilityLabel: String,
                                     metrics: BarMetrics, labelled: Bool = true, availableWhileBusy: Bool = false,
                                     opensDock: Bool = false, action: @escaping () -> Void) -> some View {
        BarButton(open: open, width: labelled ? metrics.buttonWidth : MirrorTopStrip.symbolTarget,
                  height: labelled ? metrics.buttonHeight : MirrorTopStrip.symbolTarget,
                  accessibilityLabel: accessibilityLabel, action: {
                      if !opensDock { mirrorTappedOutsideDock() }
                      action()
                  }) {
            VStack(spacing: labelled ? metrics.buttonSpacing : 0) {
                Image(systemName: symbol).font(.system(size: 22))
                    .foregroundStyle(open ? Palette.accent : Palette.text)
                if labelled {
                    Text(label).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(open ? Palette.accent : Palette.barLabel)
                }
            }
        }
        .disabled(mirrorBarBusy && !availableWhileBusy)
    }

    /// The Display control's place among the Mac's displays (its dots in the top strip, its value in both).
    private var mirrorDisplayFace: DesktopDisplays.Button {
        let mirror = client.viewerMirror
        let index = mirror.flatMap { state in state.displays.firstIndex(where: { $0.id == state.display }) }
        return DesktopDisplays.button(displays: mirror?.displays.count, current: index.map { $0 + 1 },
                                      names: mirror?.displays.map(\.name), desktopStreams: mirror != nil)
    }

    /// The shown display's place on a Mac with two or more ("2/3"), the strip's dots or counter in words; nil
    /// with one, or before the Mac says which.
    static func displayBadge(_ face: DesktopDisplays.Button) -> String? {
        if let counter = face.counter { return counter }
        return face.dots > 1 && face.lit > 0 ? "\(face.lit)/\(face.dots)" : nil
    }

    private var mirrorDisplayAccessibilityLabel: String {
        mirrorDock.shown ? "Hide Dock" : client.macDockAdvertised ? "Show Dock" : "Show desktops and displays"
    }

    /// The Display control opens and closes the Dock, whose tiles pick displays and desktops; one display with
    /// no Spaces still has a Dock for the toolbar's actions.
    private func toggleMirrorDockFromToolbar() {
        guard mirrorDockOffered else { return }
        mirrorDock.toggle(at: DockClock.now)
        mirrorDockNow = DockClock.now
    }

    private func otherConnectedModeBar(_ mode: ViewerMode) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: AppShareDesign.Space.sm) {
                Button {
                    choosingMode = true
                } label: {
                    HStack(spacing: AppShareDesign.Space.xs) {
                        Label(mode.title, systemImage: mode.symbol)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .frame(minHeight: AppShareDesign.MinTarget.ios)
                }
                .accessibilityHint("Switch mode")
                .disabled(client.viewerModePending != nil || client.lockWhy != nil || client.lockShade != nil)
                Spacer(minLength: 0)
                if client.viewerModePending != nil { ProgressView().accessibilityLabel("Switching mode") }
                if mode == .terminal && client.macTerminal == nil {
                    Button(action: client.disconnect) {
                        Image(systemName: "xmark.circle")
                            .frame(width: AppShareDesign.MinTarget.ios, height: AppShareDesign.MinTarget.ios)
                    }
                    .accessibilityLabel("Disconnect")
                }
            }
            if let notice = client.viewerModeNotice {
                Text(notice).font(.caption).foregroundStyle(Palette.muted)
                    .padding(.bottom, AppShareDesign.Space.xs)

            }
        }
        .padding(.horizontal, AppShareDesign.Space.md)
        .foregroundStyle(Palette.text)
        .background(Palette.bar)
        // A tap anywhere on the bar, its blank part included, hides the windows Dock below; the mode button still
        // opens the chooser in the same tap.
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { modeBarTaps &+= 1 })
    }

    #if DEBUG
    /// `-SillOrientation landscape|portrait`: the normal app asks its window scene for that
    /// orientation at launch, so a phone simulator shows the real layout sideways, its safe areas
    /// included, with no hand on the simulator (the harness's fake screen has no insets).
    private static func orientFromLaunchArgument() {
        guard let raw = UserDefaults.standard.string(forKey: "SillOrientation") else { return }
        let mask: UIInterfaceOrientationMask = raw == "portrait" ? .portrait : .landscapeRight
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
                print("orientation: \(raw) refused: \(error.localizedDescription)")
            }
        }
    }
    #endif
}

/// Release active input before removing both input surfaces. Their later teardown callbacks are fenced out.
private final class MirrorInputReleases {
    private var scope: String?
    private var keys: [UInt16] = []
    private var buttons: Set<PointerAction> = []
    private var scrollEnd: InputEvent?
    private var momentumEnd: InputEvent?
    private var point = (x: 0.5, y: 0.5)

    func record(_ event: InputEvent, scope: String) {
        if self.scope != scope {
            self.scope = scope
            keys.removeAll()
            buttons.removeAll()
            scrollEnd = nil
            momentumEnd = nil
        }
        switch event {
        case .pointer(let action, let x, let y, _):
            point = (x, y)
            switch action {
            case .leftDown: buttons.insert(.leftUp)
            case .rightDown: buttons.insert(.rightUp)
            case .leftUp, .rightUp: buttons.remove(action)
            case .move: break
            }
        case .key(let usage, let down, _):
            if down {
                if !keys.contains(usage) { keys.append(usage) }
            } else {
                keys.removeAll { $0 == usage }
            }
        case .scrollGesture(let phase, let x, let y):
            switch phase {
            case .began: scrollEnd = .scrollGesture(.ended, x: x, y: y)
            case .momentumBegan: momentumEnd = .scrollGesture(.momentumEnded, x: x, y: y)
            case .ended: scrollEnd = nil
            case .momentumEnded: momentumEnd = nil
            }
        default: break
        }
    }

    func events(for scope: String) -> [InputEvent] {
        guard self.scope == scope else { return [] }
        return buttons.map { .pointer($0, x: point.x, y: point.y) }
            + [scrollEnd, momentumEnd].compactMap { $0 }
            + keys.reversed().map { .key(hidUsage: $0, down: false, modifiers: 0) }
    }
}

/// The connected screen's size and the hinge its fold implies (DuoPosture.read), for MirrorBarPlacement.
struct MirrorScreenShape: Equatable {
    var size: CGSize = .zero
    var hinge: DuoPosture.Hinge = .unknown
}

/// The columns left and right of a view's frame, as tall as it: where the system's vertical bar sits beside the
/// safe area that the view fills (`mirrorScreenStack`). Not the strips above or below it.
struct BesideSafeArea: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.addRect(CGRect(x: rect.minX - rect.width, y: rect.minY, width: rect.width, height: rect.height))
            path.addRect(CGRect(x: rect.maxX, y: rect.minY, width: rect.width, height: rect.height))
        }
    }
}

/// Whether iOS places a vertical bar in this context (iOS 27.1's `toolbarVerticalEdge` is not nil), whether
/// or not one shows now. False before iOS 27.1 and wherever the system never uses one.
struct SystemVerticalBarReader: ViewModifier {
    @Binding var available: Bool

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.background(Reader(available: $available))
        } else {
            content
        }
    }

    @available(iOS 27.1, *)
    private struct Reader: View {
        @Environment(\.toolbarVerticalEdge) private var edge
        @Binding var available: Bool

        var body: some View {
            Color.clear
                .accessibilityHidden(true)
                .onChange(of: edge != nil, initial: true) { _, now in
                    #if DEBUG
                    print("mirror bar: system vertical bar edge \(edge.map { "\($0)" } ?? "none")")
                    #endif
                    available = now
                }
        }
    }
}


#if DEBUG

// MARK: - Layout harness (DEBUG only)

/// Renders `StreamScreen` at an exact point size so an iPad simulator can stand in for the iPhone
/// Duo's screens — 951×669 for the inner display sideways (open flat, or the book pose), 669×951
/// upright (open flat, or the laptop pose), 466×678 and 678×466 for the cover (the first guesses,
/// 1000×710, 710×1000, 500×710 and 710×500, still work as before).
///
/// Only a launch argument turns it on. The whole contract:
///
/// * `-SillLayout 1000x710` — required; the fake screen's size in points. At the Duo's four sizes
///   (951x669, 669x951, 466x678, 678x466) the fake screen has the safe area that display gives Sill
///   (DuoPosture.displayInsets: the home indicator's 34 at the bottom; on the inner display the
///   status bar's strip, 84 pt at the right sideways and 82 at the top upright, but on the stream
///   screen upright with `-SillHinge half` or `flat`, which hides it; on the cover the camera's
///   84 pt strip, at the right upright and the left on its side); every other size has none, as
///   before. `-SillSafeArea T,L,B,R` sets it (`none` for none).
/// * `-SillHinge closed|half|flat` — stands in for the Duo's hinge (iOS 27.1's `onHingeChange`) and
///   its fold (the `.division` reserved region): `half` the fold in the way, 40 pt across the middle
///   of the fake screen's longer side (the book pose sideways, the laptop pose upright); `flat` the
///   same fold, open flat; `closed` none, as on the cover. Without it the harness knows no hinge,
///   on the Duo's simulator too, and every layout is what the size alone gives, as before.
/// * `-SillDrawer 1` — start with the app drawer open. This, `-SillScaleOpen 1` and `-SillSettings 1`
///   also work in a live session (the normal app with `-SillConnect`, and `-SillLive 1`), where each
///   opens 1.5 s after the stream screen shows, once the Desktop has started (StreamScreen); the Aa
///   ruler only while a window streams, so never over a synthetic host's Desktop.
///   `-SillDrawerSearch <text>`: the open drawer searches for that text with the keyboard up for its
///   field (in a live session the real keyboard), so a photo shows what the keyboard leaves in view.
/// * `-SillScaleOpen 1` — start with the Aa slider unfolded (as while a finger holds it), where Aa
///   can be used: while a window streams (`-SillActive desktop` or `none`: Aa dimmed, no ruler;
///   TextScale.selectable); `-SillScale 1.5` sets the scale it opens at (none, or 0.25, Off's place: Off).
///   `-SillScaleScript '<s> <scale|off>[; …]'`, in a live session, sets Aa's value s seconds in as the
///   ruler's release does, whatever streams (a synthetic host streams only its Desktop): the console's
///   `viewport: …` lines, and the host's `win.fitOff` in its `[1s]` lines for a scale then Off (issue #179).
/// * `-SillWindowMenu 1` — open the first thumbnail's traffic lights and keep them open.
/// * `-SillKeyboard 1` — start with the software keyboard shown: in the mock only the Keyboard
///   button lights (a real keyboard upsets the fake screen); under `-SillLive 1` and in the normal
///   app (with `-SillConnect`) the input view takes first responder half a second after the stream
///   screen shows, so the keyboard really comes up. A simulator shows it only while UIKit there
///   counts no hardware keyboard: a fresh one (Tests/keyrig's keys make it count one for good).
/// * `-SillKeyboardToggle <s>[,<s>…]` — at each of these seconds after the stream screen shows, the
///   keyboard toggles as the Keyboard button does (the Settings panel put away, then the input
///   view's first responder toggled): a stand-in for a tap, since no gate drives the UI. In the
///   normal app too, and in the mock (where a real keyboard then upsets the fake screen, but where
///   the fake screen is the simulator's own: `-SillLayout 669x951 -SillHinge half` on the iPhone Duo
///   simulator folded into the laptop pose draws the key row above the real keyboard, #215).
/// * `-SillKeyboardProbe 1` — every software keyboard notification on the console ("keyboard probe
///   12.345: UIKeyboardWillChangeFrameNotification: begin 0,555 669×396, end 0,455.5 669×495.5; a reading"),
///   and the keyboard's views when a look tells nothing: how the inner display's numbers were measured
///   (KeyboardFrameMonitor, DuoPosture.keyboardGlass). In the normal app too. `-SillKeyboardReadDelays
///   '0.05,0.1'` sets when the input views are reloaded after every change instead of
///   DuoPosture.keyboardReadDelays (empty: never), `-SillKeyboardReloadCap N` another cap than 40 in ten
///   seconds: tests only (reloads under typing, the world with no reloads).
/// * `-SillHardwareKeyboard 1|0` — a hardware keyboard is attached, or not, for this run, whatever
///   GameController says (HardwareKeyboardMonitor; docs/hardware-keyboard-plan.md). A simulator's
///   GameController always counts the simulator's own keyboard, so without it the stream's input view
///   takes the keyboard by itself there (an empty input view: nothing drawn). The console says
///   "keyboard: …" for what the rule does, and "hwkey: usage 41 down via pressesBegan: to the Mac"
///   (or `keyCommand`) for every hardware key the input view sees.
/// * `-SillKeyProbe 1` — GameController's keyboard handler prints every key it sees as well
///   ("hwkey: usage 41 down via GameController"), beside UIKit's channels.
/// * `-SillEscViaCommand 1` — the input view hands a hardware Esc on from pressesBegan, as a device
///   that keeps it from there would, so its Esc key commands take it (UIKit's own dispatch).
/// * `-SillTurnAt <s>[,<s>…]` — at each of these seconds after the stream screen shows, the scene is
///   asked for the other orientation, a turn mid-session (an iPhone's; iPadOS's windowing refuses).
/// * `-SillInputTest 1` — with `-SillConnect` on this Mac's loopback (127.0.0.1, ::1, [::1] or
///   localhost), once per launch, in the portrait key row's and trackpad's own code: the key row
///   taps cmd, esc, shift and ctrl through its caps' action 1.0, 1.4, 1.8 and 2.0 s after it shows
///   (⌘esc goes out; shift and ctrl stay latched), then the trackpad checks that a touch at its
///   centre lands on it and strokes 60 pt right and 40 down (2.6 s), taps with shift and ctrl held
///   around the click (3.2 s) and scrolls five 8 pt steps (3.8 s); in every layout, the stream's
///   input view sends Esc and ⇧Esc through its key command's own action (4.4 s, only while it holds
///   the keyboard), a trackpad's two-finger scroll of 40 pt down with its coast (5 s) and a wheel's
///   30 pt up (7.2 s). Each event goes out as the
///   controls send it, and the console says what ran ("input test: …"). A synthetic host counts
///   what it gets as `in.dry` and posts nothing; a real host (Sill.app, SillHost without
///   `--synthetic`) posts it on this Mac, and the test does not check which it reached: point it
///   only at a synthetic host, or put a relay that drops kind 8 (input) in front of the host.
/// * `-SillActive none` — start with nothing streaming (also `desktop`, or a window ID like `104`).
///   The mock otherwise starts on Code's window, as the boards draw it.
/// * `-SillDesktopDisplays 3,2` — the mock's Mac has three stops, the Desktop on the second: the
///   Desktop button reads "Desktop 2", with three dots while the Desktop streams (`-SillActive desktop`)
///   and "2/7" from seven stops (DesktopDisplays, issue #91, docs/virtual-desktop-plan.md §1). `2` alone
///   is the first. The stops are named as a MacBook with monitors would name them ("Built-in Retina
///   Display", "DELL U2723QE", …), for VoiceOver's value; `-SillDesktopDisplayNames 'A|B|C'` names them.
/// * `-SillIdiom pad` — draw a screen taller than wide and narrower than 600 pt as an iPad draws
///   such a window (the compact halves), not as a phone does (`DuoLayout.phoneArrangement`), so an
///   iPhone simulator can photograph it; `phone` the other way round. Also in the normal app. The
///   Settings panel's "This iPad" or "This iPhone" follows it too (#291's photos, one simulator).
/// * `-SillLive 1` — host the app's *real* `StreamClient` in the frame instead of the mock, so the
///   simulator can connect to a Mac over Bonjour at a Duo size. Not connected yet shows the normal
///   connect screen inside the frame. Without it nothing touches the network, exactly as before.
/// * `-SillHUD 1` — not a harness argument, but it combines with these: the fps / frame age / RTT
///   readout on the display view (see `DiagnosticsHUDView`). It works with or without the harness.
/// * `-SillConnect 127.0.0.1:PORT` — connect straight to that address, in the normal app and under
///   `-SillLive 1`. The synthetic test hosts (`SillHost --synthetic`, the bare `SillMenuBar
///   --synthetic`) stay off Bonjour, so this is how the simulator reaches them.
/// * `-SillMoveTest 1` — with `-SillConnect`: that session counts as a direct (AWDL) one, and a
///   second later the same address is listed as the Mac's network row, so the move to the network
///   runs for real (a second connection shows the same host in its first window list and takes the
///   session over once the fence is down; the host logs a second "Client connected" and the first
///   "Client left", and streams on). `refused` lists port 1 instead: each try is given up after
///   5 s and the session stays direct. `other:PORT` lists that port of the same address under the
///   same name: another synthetic host there is refused at its first window list (another launch)
///   and not tried again while it stays listed; the first host's own port, with `-SillConnect`
///   going through a proxy that delays each direction, moves once the fence has waited out the
///   proxy's round trip. `to:HOST:PORT` lists that address under the same name, read as
///   `-SillConnect`'s is (`to:[::1]:P` works too): the same host reached another way, so the
///   Settings panel's route word changes at the hand-over (from `127.0.0.1`, none, to this Mac's
///   `fe80::…%en0`, "Wi-Fi"). The console says what happened
///   ("discovery: …", "move to the network …", "session: …" for the route;
///   `xcrun simctl launch --console-pty`).
/// * `-SillWiredTest HOST:PORT` — a "Wired" row's dial goes to the cable first and falls back to
///   the row as listed; this puts that fallback under test. `-SillConnect`'s dial, any network
///   row's (each counts as Wired) and a move's under `-SillMoveTest` go to HOST:PORT first, with
///   the address they would have dialled as the fallback: `192.0.2.1:9` (never answers) gives way
///   after 2.5 s, `127.0.0.1:1` (nothing listens) at once, and the session comes up on the
///   address as before ("wired dial … dialing unconstrained" on the console).
/// * `-SillPathTest '<spec>'` — with `-SillConnect`: the session's Mac is listed as a network row
///   whose interfaces change on cue, so the session follows the best path for real
///   (`StreamClient.followBestPath`). The spec: `wifi=HOST:PORT cable=HOST:PORT` (where a dial to
///   the row's Wi-Fi and to its cable goes), then events `SECONDS:WHAT` from the first `.ready`:
///   `+cable` (the row gains anpi0), `-cable` (it loses it, and a session on the cable is reported
///   unsatisfied, as iOS reports a pulled cable), `cut` (it loses it, and a session on the cable is
///   closed at once), `close` (the session's connection closed at once, the row as it is: the Mac
///   evicting the device), `-row` (it loses it, nothing more), `mute` (pongs stop counting),
///   `-wifi`, `+wifi`. A `cable=` that never answers (`192.0.2.1:9`), refuses (`127.0.0.1:1`) or
///   is another synthetic host fails each move to the cable (tried less often each time, and
///   another host's listing not again). `direct` counts the session as one over AWDL, so the row
///   is where the move from AWDL takes it. With the iPad on this Mac's cable, this Mac's own
///   `fe80::…%en14` reads "Wired" and `fe80::…%en0` "Wi-Fi": `-SillConnect fe80::…%en0:PORT
///   -SillPathTest 'wifi=fe80::…%en0:PORT cable=fe80::…%en14:PORT 3:+cable'` moves the session to
///   the cable 2 s after the cable is listed, and the host logs "Client connected: …%en14" and
///   "Client left: …%en0". The console says what happened ("path: …").
/// * `-SillScoped 1` — show the scoped viewer in the mock, without opening any connection.
/// * `-SillSettings 1` — start with the Settings panel open (a real Mac's state under `-SillLive 1`).
/// * `-SillSettingsEnd 1` — with `-SillSettings 1`: the panel's rows start scrolled to their end,
///   so a photo of a short screen shows the last groups (Direct Wireless, Away from home, This
///   iPad, Take the Tour, the version). `-SillSettingsScroll gestures` starts them at the This iPad group
///   instead (its switches and rows, which the footnotes under them push out of the end's view on a
///   short screen), `-SillSettingsScroll sound` at the Send Audio row, `-SillSettingsScroll mute` at
///   the Mute row under Send Audio, `-SillSettingsScroll reverse` at its Reverse Scrolling switch, and
///   `-SillSettingsScroll hold` at its Hold to Show Window Controls stepper.
///   `-SillSettingsScroll clipboardgroup` at the clipboard group's first row (its switches, Include Images among them),
///   `-SillSettingsScroll clipboard` at the clipboard's Paste row (it and the group's footnote, which
///   a short screen's `gestures` leaves under the two switches above them).
///   `-SillSettingsScroll pip` at the This iPad group's title over its first row, the Picture in Picture
///   switch and its footnote (#291).
/// * `-SillSettingsCase <case>` — what the mock Mac's settings look like: `default` (Sill.app),
///   `cli`, `software`, `custom`, `vdproblem`, `vdstream`, `legacy`, `pending`, `timeout`,
///   `direct`, `directlink` (connected over it), `nodirect` (a host without it), `wired` or
///   `noroute`; and for the Away from home group, away from home: `remote` (through Tailscale,
///   48 ms, saved: "Paired"), `remoteinternet` or `remoteslow` (the slow-link callout); at home:
///   `remotepair` (over a plain door, not saved: Pair This iPad…), `remoteoff` (the footnote only)
///   or `noremote` (no kind 18: no group); pairing at home, a session over TLS: `paired`
///   (saved: "Paired", Remote Access on), `pairedoff` (the same with Remote Access off) or
///   `openpair` (not saved, on a Mac that lets any device in, Remote Access off: Pair This iPad…);
///   away from home and the link (docs/remote-bundle-plan.md): `away` (the away quality runs:
///   "Away: Low · Standard"), `awaymixed` (a device at home keeps the home quality), `awayhome` (at
///   home: the footnote says what runs away), `linkbehind` (the callout and its button), `linkmixed`
///   (the callout without one), `linklow` ("even at Low") and `linkstalled` (no callout: stalled is
///   the Mac's alone) (see `MockCatalog.SettingsCase`). The mock answers a pick after 0.35 s. The
///   session's route, the readout's last word: Wi-Fi, except `directlink` (Direct), `wired`
///   (Wired), `noroute` (none, as a connection whose path says nothing), and `remote`,
///   `remoteinternet`, `remoteslow` and the away and link cases but `awayhome` (none: the route line
///   under it says how instead).
/// * `-SillLinkLine behind` — the mock Mac reports this connection's link behind, whatever the
///   settings case: the stream screen's line shows (the panel closed; with it open, the callout).
/// * `-Sill.trackpadGestures 0` — not a harness argument either: this device's switch for
///   three-finger gestures (the Settings panel's last group, This iPad) off for one run, in the
///   normal app too. The mock Mac takes gestures (`WindowList.gestures` 1) in every settings case
///   but `legacy`, whose group then says to update Sill on the Mac.
/// * `-Sill.thumbnailHold 0.3` — not a harness argument either: how long a window's thumbnail is held
///   before its lights show and it can be dragged (ThumbnailHold, issue #113; the Settings panel's This
///   iPad group, 0.2 to 3 s, 0.5 s unless changed) held at 0.3 s for one run, in the normal app too (the
///   stepper's changes are saved for the next run; this one keeps 0.3). The console says
///   "thumbnails: hold 0.3 s" when a bar's thumbnails first read it and at each change.
/// * `-Sill.shareClipboard 0` — not a harness argument either: this device's Share Clipboard (the
///   Settings panel's This iPad group) off for one run, in the normal app too; `-Sill.clipboardImages 1`
///   its Include Images on for one run (off unless turned on), in the normal app too. The mock Mac shares
///   its clipboard (`WindowList.clipboard` 2, text and images) in every settings case but `legacy`, whose
///   group then has no clipboard rows; `-SillMockClipboard 1` makes it a Mac that shares text alone (one
///   before images, or with its Include images off: no Include Images row). `-SillClipboardChip 1` offers the clipboard's chip over the mock's stream (as
///   after a copy on this device; it stays; `-SillMockMacName <name>` gives the mock Mac another name), and `-SillClipboardNote sent|long|notsent|pasted|sending|unreadable` shows a
///   Paste's note in its place and under the group's Paste (`pasted`: "Pasted on ‹Mac›.", the note
///   after ⌘V; docs/clipboard-plan.md).
/// * `-SillRecording count|starting|on|low` — the mock's recording of the stream (#284, docs/recording-plan.md;
///   no recorder runs): the count's "3", "Starting…", the light ("0:42 · 126 MB"), the light low on space ("1:42 ·
///   230 MB · 4 min left"), each over the picture and, with `-SillSettings 1`, as the row pinned at the top of
///   Settings; `-SillRecordingNote saved|parts|left|ended|space|failed|gaveup|nospace` the note after one, kept (over
///   the stream in the clipboard chip's corner, in Settings' top row, on the connect screen); `-SillSettingsScroll
///   recording` the panel at the This iPad group's recording rows (Start Recording, Record Sound, the footnote; the
///   mock Mac says `recordings` 1 in every settings case but `legacy`, whose footnote says it runs an older Sill;
///   `soundoff` dims Record Sound). Live (`-SillLive 1` or the normal app with `-SillConnect`): `-SillRecordFor S`
///   taps Start Recording 3 s after the stream screen shows and Stop S s after the light (the movie in the simulated
///   device's Documents/Sill Recordings; the console's "recording: …" lines say what happened), and
///   `-SillRecordingSpace <bytes>` is the free space the recording's space rule reads (in the normal app too).
/// * `-SillMacLocked 1|2|unlocking|view` — the mock Mac's screen is locked (1) or it is switched to another
///   user (2) (docs/locked-mac-plan.md): its list has no windows, apps or clipboard and says `locked` (and
///   `offConsole` for 2), its placeholder streams as the Desktop, the cover over the stream says why
///   (`LockedMac.title` and `detail`), and the Apps drawer and the Settings panel's header show the line
///   ("Mac mini is locked. Unlock it to see its windows."); `unlocking` shows the cover's "Unlocking…". A
///   live session against a locked test host (SILL_TEST_LOCKED=1, or SILL_TEST_LOCKED_FILE holding 1 or
///   2) shows the same. `view`: the off-console view (docs/off-console-plan.md): switched to another user, the
///   Mac showing this session anyway, its user's switch on: the mock's windows and picture as they are, no
///   cover, the line over the stream ("Your account’s own desktop, not this Mac’s screen. …"), the drawer's
///   and the Settings panel's line, Aa dimmed, no Menus button or Paste; a live session against a test host
///   with --off-console-view and SILL_TEST_LOCKED_FILE holding 2 shows the same.
/// * `-Sill.pasteRightAway 0` — not a harness argument either: this device's Paste on ‹Mac› Right Away
///   (the This iPad group, under Share Clipboard) off for one run, in the normal app too: a Paste's
///   receipt then presses no ⌘V on the Mac, and the chip, the note and the group's footnote say what
///   they said before paste right away ("Then press ⌘V there."). `-SillPasteDelay <s>` (DEBUG) sends
///   that ⌘V s seconds after the receipt instead of ClipboardPolicy.pasteDelay (0: right behind it),
///   for the race between it and the Mac's write of the text (docs/clipboard-plan.md, "Paste right
///   away").
/// * `-Sill.largerPicture 1` — not a harness argument either: this device's Larger Picture switch
///   (the Settings panel's This iPhone group; docs/larger-picture-plan.md) on for one run, in the
///   normal app too. A phone held upright then has, while a window streams, no thumbnails, the
///   picture's room down to the keyboard's estimated top less the rows (PhonePortraitLayout), and the
///   Menus button in row 1; with the Desktop or nothing streaming (`-SillActive desktop|none` in the
///   mock, whose default is a window) the usual arrangement, and the console's `larger picture: the
///   switch on, the Desktop streams: the standard arrangement` says so.
///   `-SillVideoSize 848x844` gives the mock's frame another shape (2800x1800 otherwise), so the
///   pane at the top of that room can be drawn as a window the Mac fitted to it, or a taller one.
///   `-SillLargerPictureToggle <s>[,<s>…]` switches it at those seconds after the stream screen
///   shows, as the Settings panel's switch does (saved; leave out `-Sill.largerPicture`, which would
///   hold it), so a live run shows the one new viewport each switch sends.
/// * `-Sill.pictureInPicture 1` — not a harness argument either: this device's Picture in Picture switch
///   (the Settings panel's This iPad group; docs/picture-in-picture-plan.md, #291) on for one run, in the
///   normal app too. `-SillPiPSupported 1|0` says iOS has Picture in Picture here, or not, for one run: the
///   switch shows (or not) whatever the simulator says, for the harness's photos (`-SillSettings 1
///   -SillSettingsScroll pip`); AVKit's own answer still decides whether a controller is made. In a live
///   session (the normal app with `-SillConnect`, or `-SillLive 1`), with the switch on:
///   `-SillPiPStartAt <s>` starts Picture in Picture s seconds after the picture is first offered, as iOS
///   starts it as Sill leaves (a stand-in for leaving, which a test cannot do: then `xcrun simctl launch
///   UDID com.apple.Preferences` sends Sill to the background and `xcrun simctl launch UDID me.saffer.sill`
///   brings it back); `-SillPiPPauseAt <s>[,<s>…]` presses the window's pause or play button at those
///   seconds after it started; `-SillPiPLockAt <s>` locks the device then, as iOS says it (protected data
///   going away); `-SillPiPSession active|inactive` holds the app's audio session active while the picture
///   is offered or shows (a device's default), or never (the simulator's). The console's `pip:` lines say
///   what happened ("pip: offered …", "pip: playing (iOS starts Picture in Picture)", "pip: stopping: …").
/// * `-SillAXDump <s>` — `s` seconds after the stream screen shows, and after the connect screen
///   shows, the console lists its accessibility elements in the order the accessibility tree hands
///   them to VoiceOver ("ax: 1 Open the app list (33,463 55×50)"). SwiftUI builds that tree only for
///   an assistive technology: on a private simulator, `xcrun simctl spawn UDID defaults write
///   com.apple.Accessibility ApplicationAccessibilityEnabled -bool true` first. In the mock and the
///   normal app. Each line ends in the element's custom actions ("actions “Copy”").
///   `-SillAXAction '<label>|<action>'`, with it: half a second after the dump, the custom action of
///   that name on the first element whose label begins with that label, as VoiceOver's actions do
///   it, then what the clipboard holds ("ax: performed “Copy” on “Sill version 0.6.2, build 1400”:
///   true; the clipboard holds “Sill 0.6.2 (1400)”"): a private simulator only (it writes that
///   simulator's clipboard, and Simulator.app, while it runs, can share it with the Mac's).
/// * `-SillAppVersion <v>` and `-SillAppBuild <b>` — the version label at the bottom of the connect
///   screen and of the Settings panel (VersionLabel.shown) shows these instead of the bundle's
///   CFBundleShortVersionString and CFBundleVersion (an empty one: as if the bundle had none), so a
///   photo shows a long version or a missing one without another build. The label alone: the hello
///   still says the bundle's. In the mock and the normal app.
/// * `-SillVoiceOver 1` — the Settings panel acts as if VoiceOver were on: the This iPad group's
///   footnote says VoiceOver keeps three fingers and its rows do the gestures instead (they are
///   accessibility actions whether or not it is on).
/// * `-SillScanOverlay 1` — the stream screen under Pair This iPad…'s overlay (a drawn viewfinder).
///   `-SillOverlayLine asking|shown|openonmac|locked|noanswer`: the line under its title over a
///   session at home that speaks TLS, as the Mac's answer to the overlay's ask sets it
///   (DiscoveryPolicy.overlayLine; the mock never asks). Under `-SillLive 1` the overlay opens over
///   the live session as soon as it connects, and asks its Mac as Pair This iPad… does.
/// * `-SillNoAutoDesktop 1` — (also in the normal app) the device never picks the Desktop by
///   itself: a live gate's session streams nothing, so no host encodes while it runs.
/// * `-SillMacMenu <case>` — the mock Mac's menus (docs/menu-bar-plan.md §7.8; see
///   `MockCatalog.MenuCase`): `code` (the default: VS Code's ten, File with shortcuts, sections, a ✓,
///   a disabled item and Open Recent ▸, Code › Settings ▸ Themes ▸ three deep, View › Appearance
///   with a mixed mark), `blender` (Blender and Window), `long` (a Window menu of 300 windows, and a
///   History of 600: 500 rows and "100 more on the Mac"), `stale` (every menu disabled under "Code
///   isn’t responding."), `noaccess` (the Accessibility note, no menus), `none` (no Menus button),
///   `slow` (each menu answered after 1.5 s, UIKit's placeholder meanwhile), `timeout` (never
///   answered: "Mac mini didn’t answer. Open the menu again." after 4 s) or `refuse` (every choice
///   refused). The mock answers a menu and a choice 0.2 s after it is asked. Ignored with
///   `-SillLive 1`, whose session has the Mac's own menus.
/// * `-SillMenusOpen 1` — the Menus button's pull-down opens after launch, as a tap opens it
///   (`performPrimaryAction`, iOS 17.4); `-SillMenusOpen 'File'` or `'Code/Settings'` opens it on
///   that menu's own items instead, each level fetched on the way as a tap on it would fetch it;
///   `-SillMenusAt <s>` opens it `s` seconds after the button shows (not 0.8), and
///   `-SillMenusCloseAfter <s>` dismisses it `s` seconds later, as a tap outside it would.
///   `-SillMenuPress 'File/Save'` chooses that item once the first top level is in, as a tap would
///   (the menus on the way fetched, the kind 25 sent). Both run once per launch, in the normal app
///   and under `-SillLive 1` too, but only on the mock's menus or the test app's: against a
///   synthetic host started with SILL_TEST_MENU_PID, dialled by `-SillConnect` to a loopback
///   address, whose window list gives no version and whose top level is menufixture's
///   (`-SillMenuPress 'Probe/Set Label A'`; `StreamClient.menuHarnessRefusal`). Against anything
///   else they print "refused" and open and choose nothing: on a real Mac a choice would be made in
///   whatever app it streams. A headless run cannot tap; these stand in for the taps.
/// * The iPad's menu bar (iPadOS 26), in the normal app too: `-SillMenuBarLayout perMenu|replace|one`
///   (where the Mac's menus go, the plan's Q1, for one run), `-SillMenuDump 1` (the main menu's
///   root after each build, on the console), `-SillMenuBuildTwice 1` (the insertion made twice in
///   one build: the second inserts nothing), `-SillMenuNoView 1` (View removed before the
///   insertion) and `-SillSecondWindow 1` (a second window opens 2 s after launch: with two, the bar
///   gets none of the Mac's menus). The console's "menus: …" and "menubar: …" lines say what
///   happened.
/// * `-SillPointer <state>` — the pointer sprite in one of docs/pointer-visibility-plan.md's states,
///   over the mock's 2800×1800 frame, drawn as a dim rectangle so a photo shows where the frame is
///   (the mock never streams): `mac@0.40,0.30` (the Mac has the pointer, over the stream: its arrow
///   in every layout), `device@0.62,0.55` (this device's trackpad: its arrow in portrait only),
///   `hidden` (the Mac has it, off the stream: none) or `pencil@0.50,0.50` (this device's Pencil:
///   none, unless `-SillPencilPointer 1`, Q2's flip, draws it in every layout), or `pen@0.50,0.50`
///   (the Pencil hovering as a pen: its arrow in every layout). Ignored with
///   `-SillLive 1`, whose session shows the real thing.
/// * `-SillZoom 'S@X,Y[; T S@X,Y …]'` — the picture's pinch zoom (StreamZoom, issue #65), in the mock
///   and live, and in the normal app: at T seconds (1 without one) one pinch step of factor S about that
///   fraction of the picture's pane (its middle without one), then the lift's settle: `2.5@0.3,0.4; 3
///   0.1` zooms in, then pinches all the way out. The console's "harness: -SillZoom …" line gives the
///   zoom.
/// * `-SillDesktopTapAt <s>[,<s>…]` — live: the Desktop button tapped at those seconds, as a finger does (on a
///   Mac of two stops or more, with the Desktop streaming, its next stop; full screen's gate shows a hide keeping
///   it). The console says "harness: the Desktop button tapped at … (it read …)".
/// * `-SillMockHardware 1` — an iPhone 15 Pro's Dynamic Island (where the fake safe area puts the sensor
///   housing), rounded corners and home indicator drawn over the fake screen (MockHardware), for photos of
///   where full screen's hidden picture goes.
/// * `-SillFullScreen 1` — full screen (docs/full-screen-plan.md): Sill's controls hidden from the start, the
///   picture in the screen's room, in the mock and live, and in the normal app. With it,
///   `-SillFullScreenReveal P` catches the swipe in from the left edge P of the way (0…1), so the preview of the
///   controls coming in can be photographed. `-SillFullScreenHint 1` shows the hint every time the controls
///   hide (`hold`: and keeps it up, for a photo; with `-SillFullScreen 1` from the start).
///   `-SillFullScreenRoom screen|housing|safe` sets where the hidden picture goes (FullScreenPolicy.Room;
///   `housing`, clear of the sensor housing and down under the home indicator, is the default).
///   `-SillFullScreenToggle <s>[,<s>…]` hides or shows the controls at those seconds after the stream screen
///   shows, as Settings › Full Screen and the swipe in do (only while a hide may start: something open, or
///   nothing streaming, keeps them); `-SillFullScreenSwipe <s>[,<s>…]` plays a swipe in at those seconds (its
///   progress in steps, then its lift), `-SillFullScreenTakeBack <s>[,<s>…]` one taken back (in 60 % of the
///   width, then lifted moving back, so it springs back), and `-SillRevealSlow F` makes the swipe in's own
///   animations F times slower (1 to 50), for photos of them mid-way; `-SillShakeAt <s>[,<s>…]` a shake (the
///   window's notification, which Shake to Show Controls, `-Sill.shakeToShowControls 0`, turns off). The
///   console says "full screen: hidden by …" and "full screen: shown by …", and in a Debug build every touch the
///   swipe in judged at the left edge, "reveal: …" with its numbers (RevealEdgePan), and each lift's travel,
///   speed and verdict.
/// * `-SillInputScript '<t> <step>; …'` — with `-SillLive 1` only: input for the simulator gates,
///   which have no finger (`InputScript`): `t` is seconds since the session's first window list, and
///   a step is `down`, `pad DX,DY`, `lift`, `click` or `padscroll DX,DY` on the portrait pad, `tap
///   X,Y` (a frame fraction) or `drag DX,DY` on the stream, `key USAGE` (a hardware key), `type TEXT`
///   (the on-screen keyboard's typing) or `row USAGE` (a key of the portrait key row), `esc [MODS]`,
///   `scroll DX,DY`, `wheel DX,DY`, `keyboard
///   attach|detach`, `orient landscape|portrait`, or `pen hover|down|move|up,X,Y[,P[,ALT,AZ]]` and
///   `pen away` (an Apple Pencil over the stream; InputScript has them all). The console says
///   "input script: …" at each.
///   It runs only when the session was dialled by `-SillConnect` to a loopback address and the
///   host's first window list has no version
///   (Sill.app's always has, and would post the input to this Mac): else "input script: refused:
///   …" and nothing is sent. Point it only at `--synthetic` hosts.
/// * `-SillSettingsScript '<t> <step>; …'` — the Settings panel's controls for the simulator gates,
///   in the normal app too: `set K=V[,K=V]` (a control's change), `suggestion` (the link
///   callout's button), `paste TEXT` (the clipboard's Paste with TEXT, as the system's Paste control
///   hands it over, and with Paste on ‹Mac› Right Away on the ⌘V after its receipt) or `disconnect`
///   (the panel's Disconnect: with tiles on, the fresh keyframe first), `t` seconds after the
///   session's first window list, under `-SillInputScript`'s guard (a session dialled to a loopback
///   address whose host sends no version: never Sill.app).
///   The console says "settings script: …" (`SettingsScript`).
/// * `-SillMoveHomeTest to:HOST:PORT|refused|other:PORT` — with `-SillDialSaved 1`: a second after the
///   remote session's first window list, its saved Mac is listed as a network row with its Mac ID
///   (named "‹Mac› (home test)", so Sill.app's own row on this Mac never hides it) at a home door that
///   speaks TLS, so the move home runs for real against `SillHost --synthetic --remote --pairing`
///   with SILL_TEST_REMOTE_ORIGIN=vpn (one identity for both doors, SILL_TEST_REMOTE_DIR), dialed
///   pinned to the saved Mac's key, never plain: `to:` the host's home door, `refused` port 1 of the
///   remote session's host (each try fails), `other:` another synthetic host (another launch, or
///   another key). `-SillDialSaved remotely` dials the first saved Mac as Connect Remotely does (a
///   session that never moves home). The console says "remote: …".
/// * `-SillConnectCase <case>` — show the connect screen instead, in a discovery state: `looking`,
///   `hint` (nothing listed: the hint and Search Nearby), `nearby` (a Wi-Fi row and Direct
///   rows), `methods` (a row ending in each word: Wired, Wi-Fi, none, Direct, and long names) or
///   `denied` (Local Network access denied: the status says what to do, no hint); `update` (a Mac
///   refused this version: "Update Sill on your iPad to keep using Mac mini. It needs version 1.2
///   or later." as the status line above a Wi‑Fi row, and "Update Sill in the App Store" under it
///   when `-SillAppStoreURL https://apps.apple.com/app/id000000000` gives the link an address) or
///   `notice` (a goodbye reason this build does not know: the Mac's two-line message, no link);
///   or remote access's: `remote` (Remote rows), `addmac`, `addcode`, `addcodeerror`, `pairing`,
///   `remotedial`, `remotefail` (with `-SillRemoteFailure vpnoff|timeout|timeoutip|refused|dns|
///   wrongmac|revoked|notsill|gaveup|quit|removed|remoteoff`), `camera` (refused),
///   `externalpair` (an outside link's confirmation) or `addaddress` (a saved Mac's Add a Local
///   Address card over its Remote rows; `-SillAddressProblem address|zone|notkeepable|notlocal|
///   alreadydialed|full|ineligible|pendingpairing|missing` gives it a problem line,
///   `-SillAddressAdded 1` the added one); or pairing at home's
///   (docs/home-pairing-plan.md §7.9): `homerows` (a saved Wi-Fi row, "Not paired", an unpaired
///   "Wired" over the cable, a Wired row through a USB Ethernet adapter reading "Not paired", an
///   open door's row reading "Not paired", "Update Sill", and long names), `homeasking` (a tap's ask: "Pairing with Mac mini…", the row
///   lit), `homecard` (the home card, scanning), `homecode` (its typed path), `homecodeerror` (a
///   wrong code), `homelocked`, `homeopenonmac`, `homerevoked`, `homecabledone`, `homeolder` (a tap
///   on an "Update Sill" row) or `pairingrequired`; or `asleep` (issue #69: a saved Mac's row stays
///   listed and the automatic reconnect's dials of it have not connected: "Mac mini isn’t answering.
///   It may be asleep. Sill keeps trying, or tap it to try now."); or `tiles` (issue #116: the Macs as
///   tiles, six of them in Home, Work and Other: the Mac mini twice, its Wired row taken for it by its
///   name and its Remote row, showing its one picture (ConnectionList.tileMac), two more saved Macs with
///   a picture each, and two with the placeholder, the Office iMac (not saved) and the Mac mini (2) (no
///   picture kept); the mock's groups unless `-Sill.macGroups` gives others, and its pictures 208×132
///   unless `-SillVideoSize WxH` gives them that shape, 320 pt wide as a session's end keeps them).
///   Ignored with `-SillLive 1`. The
///   mock never browses; Search Nearby and a row's tap only change what it shows (see
///   `MockCatalog.ConnectCase`).
/// * `-SillBrowserFail N` — in the normal app and under `-SillLive 1`: each of the first N network
///   browsers is reported failed with kDNSServiceErr_DefunctConnection (-65569) half a second after it
///   starts, as iOS reports a suspended app's, so the browser is made again after 1, 2, 4… s
///   (DiscoveryPolicy.rebuildBrowser): the simulator's browsers use the Mac's own mDNSResponder, which
///   never makes an app's connection defunct. The console says what happened ("browser: …"; the return
///   from the background makes the network browser again too, and the nearby one if it runs, "browser:
///   rebuilt … (back from the background)"), and the automatic reconnect its dials ("reconnect: …").
/// * `-SillLayerFail <s>[,<s>…]` — in the normal app and under `-SillLive 1`: at each of these seconds
///   after the launch's first picture, a frame that cannot decode goes onto the display layer, so the
///   picture's recovery runs for real (issue #101): the layer's own notification, the flush, the one
///   ask for a keyframe (kind 44, KeyframeRecovery; a repeat within 10 s waits 4, 8, 16, then 32 s
///   from the last ask, "the ask waits N s for the spacing") and the Mac's keyframe. The console says what happened
///   ("display: the picture was interrupted …", "keyframe: … asked the Mac for a keyframe", "display:
///   the picture is back, N ms after it was interrupted"), and the host "Keyframe for ‹device›: its
///   picture was interrupted." A synthetic host with `SILL_TEST_STILL_AFTER=<s>` stands in for a
///   still window, whose picture comes back only through that ask; with `SILL_TEST_KEYFRAME_IGNORE=<n>`
///   it ignores the first n asks, as a Mac from before kind 44 ignores every one, and the device asks
///   again once its keyframe is overdue ("keyframe: no keyframe 4.0 s after the last ask; asked
///   again").
/// * `-SillKeyframeLost <n>` — with `-SillLayerFail`: the first n keyframes that end a wait after an
///   interruption are thrown away by the layer's flush, as though the layer still read failed when they
///   came (as it can while another app holds the decoder): the console's "flushed with the keyframe it
///   waited for", the picture counted back and lost again, and the next ask a repeat's 4 s later.
/// * Pairing at home, in the normal app and under `-SillLive 1` (§7.9): `-SillServiceType
///   _appsharetest._tcp` (the browsers look for that type: a test host registered with
///   SILL_TEST_SERVICE_TYPE is a real row, and no real Mac is; the Debug build's Info.plist
///   declares it); `-SillHomeDoor paired|open|plain` (what a `-SillConnect` address counts as: an
///   address has no TXT record; `paired` is the one saved Mac when exactly one is saved, else an
///   unsaved Mac whose door asks for pairing); `-SillForgetHomeTLS 1` (dial an older Sill.app
///   plainly again); `-SillCableTest 1` (this device's path counts as the USB cable for the ask);
///   and for the gates, which drive no UI: `-SillTapRow <name prefix>` (taps that row once, as soon
///   as it is listed), `-SillHomeCode <digits>` and `-SillHomeLink <appshare://pair…>` (typed into, or
///   scanned by, the home card once the Mac shows its code), `-SillOverlayCode <digits>` (Pair This
///   iPad… with that code, once, over a session at home over TLS).
/// * Real pairing, in the normal app and under `-SillLive 1` (not the mock): `-SillPairURL
///   '<appshare://pair…>'` pairs with that link at launch, without the confirmation, at the link's own
///   addresses only, as Add a Mac… does (a link with none, a home-only one, pairs nothing): a
///   confirmed link tries the home rows first, which the gates reach with `-SillTapRow` and
///   `-SillHomeLink` above; `-SillPairCode
///   <6 digits> -SillPairAddress host:port` the typed path; `-SillDialSaved 1` dials the first
///   saved Mac as a tap on its Remote row would; `-SillForgetMacs 1` clears the saved Macs and
///   this device's key; `-SillDeviceKeySE 1` makes and uses a Secure Enclave device key under its
///   own tag (R0-a: a real device only, the simulator has no Secure Enclave);
///   `-Sill.savedMacs '<JSON>'` seeds the saved Macs for one run (never written; `'[]'` empties);
///   `-SillRemoteRoute vpn|internet` makes a remote session to a test host on loopback count as
///   one through Tailscale or over the internet (the 60 fps request, the slow-link callout), and
///   `-SillScreenFPS 120` makes the simulator's screen count as a 120 Hz one (also in the mock).
/// * `-Sill.directWirelessMacs '("Mac mini")'` — not a harness argument either: the device's saved
///   memory of Macs seen with Direct Wireless on, which a launch argument sets for one run (`'()'`
///   empties it), in the normal app and under `-SillLive 1`. Unlike `-Sill.savedMacs`, what the
///   run learns is still saved.
/// * `-Sill.connectionStyle tiles|list` and `-Sill.macGroups '{"HOMEPAIRING6":"Home"}'` — not harness
///   arguments either: the connect screen's arrangement and the saved Macs' groups (ConnectionList),
///   by Mac ID, for one run, in the mock, under `-SillLive 1` and in the normal app. Without either, and
///   with nothing stored, the arrangement is tiles, the default since 2026-10-27
///   (ConnectionList.defaultStyle); `-Sill.connectionStyle list` shows the list as main did by default.
///   `-Sill.macGroups` writes nothing back (`'{}'` empties). A launch argument outranks what the app
///   saves, so under `-Sill.connectionStyle` the switch beside the title changes nothing until the next
///   run: to try the switch, write the default instead (with Sill not running, `plutil -replace
///   Sill.connectionStyle -string list "$(xcrun simctl get_app_container <udid> me.saffer.sill
///   data)/Library/Preferences/me.saffer.sill.plist"`; a `simctl spawn … defaults write` never reaches
///   the app), or let `-SillStyleToggleAt <s>[,<s>…]` toggle it at
///   those seconds after the connect screen shows, as the switch does (it stores the choice; the
///   console says "connect: tiles → list at 4.0 s, …", and "connect: tiles (Sill.connectionStyle unset)"
///   as each connect screen shows). With tiles, a saved Mac's session that ends keeps its picture in
///   Library/Caches/SillPreviews (none is taken while the list shows, which hides the kept ones and keeps
///   their files until tiles come back: ConnectionList.previewPlan, StreamClient.syncPreviews): the session's
///   last keyframe, decoded (KeyframePicture), never a snapshot of the screen, and Disconnect asks the
///   Mac for a fresh one first (kind 44, every Mac) and waits up to 300 ms for it; the console's `tiles:`
///   lines say what came of it.
/// * Versions, in the normal app too: `-SillHelloVersion <v>` is the version this device's hello
///   (kind 23) gives, for a host's device floor under test (`SILL_TEST_MIN_DEVICE_VERSION`);
///   `-SillAppStoreURL <https url>` adds an App Store link for testing.
/// * The first-run tour (TourPolicy, TourOverlay), in the mock, under `-SillLive 1` and in the
///   normal app. Without one of these no Debug build ever shows it by itself, so every other photo
///   and live test looks as it did; Release and TestFlight builds always follow its rule.
///   `-SillTourState fresh|landscape|done|skipped|upgrade|saved` turns the automatic tour on in the
///   whole-Mac viewer. The fixtures cover a fresh install, sideways basics completed, all cards
///   completed, Skip, and an upgrade with only What's New pending. `saved` uses and migrates the app's
///   existing `Sill.tourSeen`, `Sill.tourSkipped` and `Sill.tourVersion` defaults as Release does.
///   Without `saved` the harness leaves the stored version alone. In the mock the picture counts
///   from launch. Each card's rows, and what
///   they looked at (TourFeatures), are a "tour: card …" line. `-SillTour
///   touch|bar|settings|laptop` starts the tour
///   at that step as Take the Tour shows it (the layout's basics, from that one; a step the layout
///   lacks starts at the first), and `-SillTour whatsNew` What's New as Settings › What's New shows
///   it, with no beat, at the first picture. Stand-ins for what the
///   gates may not do: `-SillTourPress next@S|skip@S` presses Next (Done on the last card) S
///   seconds after each card appears, or Skip once; `-SillTourActivityAt S` is a touch S seconds
///   after the picture of the app run's first session (the automatic reconnect's session after
///   it gets none); `-SillTakeTourAt S` opens the Settings panel S seconds after the picture and
///   presses its Take the Tour a second later; `-SillTourVoiceOver 1` gives the run and its words
///   as under VoiceOver. The console says what happened ("tour: …").
/// * `-SillOrientation landscape|portrait` — the normal app only: asks the window scene for that
///   orientation at launch (a phone simulator sideways, with its real safe areas). The Duo's inner
///   display refuses it (UISceneErrorDomain 101): fold and turn its simulator with Tests/duorig.
/// * The Mac's sound (docs/audio-plan.md §7.8): the Settings panel's two switches, Send Audio (the
///   Mac's, for every device) and Mute right under it (this device's own). In the mock: `-SillSound
///   on|muted` makes the mock Mac send its sound and this device play it or have it muted (Mute off or
///   on; the mock plays nothing), and `-SillSettingsCase sound|soundoff|soundnote|nosound` the Send
///   Audio row on, off, on with the Mac's note (why no sound comes), or a Mac without sound (the row
///   disabled, "Update Sill…", no Mute). In the normal app and under `-SillLive 1`: `-SillSoundSink
///   manual|device` (the engine renders offline and opens no output device, the simulator's default
///   in every build, or it plays to the output; `device` in the simulator plays through the Mac's
///   speakers: never in a gate), `-SillSoundVolume 0` (the player's volume, a second guard),
///   `-SillSoundToggle <s>[,<s>…]` (Mute flipped at those seconds after the stream screen shows, as
///   a tap on the switch would) and `-SillSoundSwitchAt <s>` (Mute on, then off a second later);
///   `-SillSettingsScript`'s `set sendAudio=1` is the Send Audio switch. The console's "audio: …"
///   lines say what happened: the format, the engine and its latencies, a line a second while sound
///   plays (how far it trails the picture, the need, late packets, the error, frames added and
///   dropped, jumps, duplicates), and in manual rendering where each click of a synthetic host's test
///   tone was heard, against where it was placed and when it was due.
///
/// A fake screen too wide for the simulator but fitting on its side (1133×744 on an iPad Pro 13"
/// held upright) is drawn a quarter turn clockwise: rotate the screenshot back
/// (`sips -r 270 shot.png`). Touches follow the rotation. One that fits neither way (the Duo's
/// 710×1000 on an iPhone) is drawn scaled down to fit, upright or turned, whichever is larger
/// (`Fit`); only the drawing shrinks, the stream screen still lays out at the fake size, and the
/// console says so ("harness: 710x1000 drawn at 0.62"). A fake screen that reaches into the
/// simulator's own safe area (a phone's whole container on that phone: 440x894 on an iPhone 18 Pro
/// Max, 402x812 on an 18 Pro) passes the stream screen the simulator's bottom inset, which it
/// ignores, so the trackpad runs past the fake screen's bottom edge: photograph such a size on a
/// larger simulator, or in the normal app.
///
/// Console lines for the gates, in the harness and the normal app alike: `viewport: 386×241 pt,
/// scale off, 60 fps` for each viewport the stream screen sends the Mac (StreamScreen); on a phone
/// held upright `trackpad: 412×389 pt, vertical span 257.5 pt` whenever the pad or its span changes,
/// and `keyboard: up, 320 pt tall, its top at 574 pt in the stream screen; the key row ends 10 pt
/// above it, …` each time the software keyboard moves (PortraitStreamScreen); `keyboard frame: top
/// 455.5, 495.5 pt tall` (or `none`) each time UIKit reports the keyboard elsewhere
/// (KeyboardFrameMonitor); and on the Duo's inner display upright `keyboard: the row 500–551 (51 pt): the
/// glass at 555, 59 pt under the fold's edge at 496 (read: 0,555 669×396; reported 455.5)`, under a tall
/// keyboard `keyboard: the toggle at 14,395 (44 pt): …`, `keyboard: nothing yet (a reading on its way)`,
/// or `keyboard: none`, as the key row or the toggle stands in for the rows and goes (#215), with the
/// monitor's `keyboard: looked: …`, `keyboard: assumed …`, `keyboard: reload …`, `keyboard: read …` and
/// `keyboard: remembered: …` lines that say where each reading came from.
///
/// Launch arguments land in `NSArgumentDomain`, which is not persisted, so a normal launch is
/// exactly the app it was before. None of this is built in Release.
///
/// The fake screen is a fixed frame centred on black with a 1 pt #333 ring so its bounds are
/// visible in a screenshot. The ring sits *outside* the frame, so the interior is exactly W×H.
/// The container ignores the safe area, and since the frame is centred and smaller than the
/// device's safe area, the iPad's own insets never reach `StreamScreen`: the fake screen behaves
/// like a device screen with zero insets.
/// DEBUG `-SillMockHardware 1` (ContentView's contract): the parts of an iPhone 15 Pro the fake screen does not
/// have, drawn over it for full screen's photos (docs/full-screen-plan.md, open question 5): the Dynamic Island
/// (126×37 pt, 11 pt from the edge) on the side the fake safe area says the sensor housing is (its top inset
/// upright, its left inset sideways), the display's rounded corners (55 pt, the clip), and the home indicator
/// (134×5 pt, 8 pt from the bottom). Nothing here touches the stream screen's own layout.
struct MockHardware: View {
    let size: CGSize
    let insets: EdgeInsets?
    static let wanted = UserDefaults.standard.bool(forKey: "SillMockHardware")
    static let cornerRadius: CGFloat = 55

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let insets, insets.top > 40 {
                Capsule().fill(Color.black)
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
                    .frame(width: 126, height: 37)
                    .offset(x: (size.width - 126) / 2, y: 11)
            } else if let insets, insets.leading > 40 {
                Capsule().fill(Color.black)
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
                    .frame(width: 37, height: 126)
                    .offset(x: 11, y: (size.height - 126) / 2)
            }
            Capsule().fill(Color.white.opacity(0.85))
                .frame(width: 134, height: 5)
                .offset(x: (size.width - 134) / 2, y: size.height - 8 - 5)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The fake screen's clip: the display's rounded corners with the mock hardware, else the plain clip the
    /// harness always had (so every photo without it is pixel for pixel as before).
    struct Clip: ViewModifier {
        @ViewBuilder func body(content: Content) -> some View {
            if MockHardware.wanted {
                content.clipShape(RoundedRectangle(cornerRadius: MockHardware.cornerRadius, style: .continuous))
            } else {
                content.clipped()
            }
        }
    }
}

struct LayoutHarness: View {
    struct Spec {
        let size: CGSize
        let drawerOpen: Bool
        let keyboardShown: Bool
        let scaleOpen: Bool
        let textScale: Double?
        let live: Bool
        /// What the mock should be streaming. Ignored when `live`.
        let mockActive: StreamSource
        let settingsOpen: Bool
        /// The mock Mac's settings. Ignored when `live`.
        let settingsCase: MockCatalog.SettingsCase
        /// The connect screen in a discovery state, instead of the stream screen. Ignored when `live`.
        let connectCase: MockCatalog.ConnectCase?
        /// The stream screen under the pairing overlay.
        let scanOverlay: Bool
        /// The mock Mac's menus. Ignored when `live`, whose session has the Mac's own.
        let macMenu: MockCatalog.MenuCase
        /// The mock's pointer state (`-SillPointer`), and Q2's flip (`-SillPencilPointer 1`). Ignored
        /// when `live`.
        let pointer: String?
        let pencilPointer: Bool
        /// The Duo's hinge stand-in (`-SillHinge`), nil for none; the fake screen's safe area.
        let hinge: DuoPosture.Hinge?
        let insets: EdgeInsets?

        /// What the screens read of the hinge here: the stand-in, or nothing (never the device's:
        /// without `-SillHinge`, a stand-in of no hinge and no fold, so that the Duo simulator's own
        /// fold, which DuoPosture.read goes by before a hinge is reported, never reaches the screen).
        var duoEnvironment: DuoEnvironment {
            guard let hinge else { return DuoEnvironment(hinge: .unknown, source: .standIn(nil)) }
            return DuoEnvironment(hinge: hinge, source: .standIn(hinge == .closed ? nil : DuoPosture.standInFold(size)))
        }

        static var fromLaunchArguments: Spec? {
            let defaults = UserDefaults.standard
            guard let raw = defaults.string(forKey: "SillLayout") else { return nil }
            let parts = raw.lowercased().split(separator: "x")
            guard parts.count == 2,
                  let width = Double(parts[0]), let height = Double(parts[1]),
                  width > 0, height > 0 else { return nil }
            return Spec(size: CGSize(width: width, height: height),
                        drawerOpen: defaults.bool(forKey: "SillDrawer"),
                        keyboardShown: defaults.bool(forKey: "SillKeyboard"),
                        scaleOpen: defaults.bool(forKey: "SillScaleOpen"),
                        textScale: defaults.double(forKey: "SillScale") > 0 ? TextScale.scale(at: defaults.double(forKey: "SillScale")) : nil,
                        live: defaults.bool(forKey: "SillLive"),
                        mockActive: mockActive(defaults.string(forKey: "SillActive")),
                        settingsOpen: defaults.bool(forKey: "SillSettings"),
                        settingsCase: MockCatalog.SettingsCase(rawValue: defaults.string(forKey: "SillSettingsCase") ?? "") ?? .default,
                        connectCase: MockCatalog.ConnectCase(rawValue: defaults.string(forKey: "SillConnectCase") ?? ""),
                        scanOverlay: defaults.bool(forKey: "SillScanOverlay"),
                        macMenu: MockCatalog.MenuCase(rawValue: defaults.string(forKey: "SillMacMenu") ?? "") ?? .code,
                        pointer: defaults.string(forKey: "SillPointer"),
                        pencilPointer: defaults.bool(forKey: "SillPencilPointer"),
                        hinge: DuoPosture.hinge(argument: defaults.string(forKey: "SillHinge")),
                        insets: insets(defaults.string(forKey: "SillSafeArea"), size: CGSize(width: width, height: height),
                                       streamScreen: defaults.bool(forKey: "SillLive")
                                           || MockCatalog.ConnectCase(rawValue: defaults.string(forKey: "SillConnectCase") ?? "") == nil,
                                       hinge: DuoPosture.hinge(argument: defaults.string(forKey: "SillHinge"))))
        }

        /// `-SillSafeArea T,L,B,R` (or `none`), else the Duo's display's own at its four sizes, with
        /// the status bar as this build shows it there: hidden on the stream screen with a hinge
        /// open, every pose (DuoPosture.hidesStatusBar), shown on every other screen and the cover.
        private static func insets(_ raw: String?, size: CGSize, streamScreen: Bool, hinge: DuoPosture.Hinge?) -> EdgeInsets? {
            if let raw {
                let n = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                guard n.count == 4 else { return nil }
                return EdgeInsets(top: n[0], leading: n[1], bottom: n[2], trailing: n[3])
            }
            let hidden = streamScreen && DuoPosture.hidesStatusBar(DuoPosture(hinge: hinge ?? .unknown).pose(size))
            return DuoPosture.displayInsets(size, statusBarHidden: hidden)
                .map { EdgeInsets(top: $0.top, leading: $0.leading, bottom: $0.bottom, trailing: $0.trailing) }
        }

        private static func mockActive(_ raw: String?) -> StreamSource {
            switch raw?.lowercased() {
            case "none": return .none
            case "desktop": return .desktop
            case let value?: return UInt32(value).map { StreamSource.window($0) } ?? .window(102)
            case nil: return .window(102)
            }
        }
    }

    let spec: Spec
    /// The app's real client, used only when `-SillLive 1` was passed.
    @ObservedObject var live: StreamClient
    @StateObject private var mock: StreamClient

    init(spec: Spec, live: StreamClient) {
        self.spec = spec
        self.live = live
        _mock = StateObject(wrappedValue: Self.withDisplays(spec.connectCase.map(MockCatalog.connectClient)
                                ?? MockCatalog.client(active: spec.mockActive, settings: spec.settingsCase,
                                                      menus: spec.live ? nil : spec.macMenu,
                                                      pointer: spec.pointer, pencilPointer: spec.pencilPointer)))
    }

    /// `-SillDesktopDisplays 3,2`: the mock's Mac has three stops and the Desktop is on the second
    /// (DesktopDisplays: the Desktop button reads "Desktop 2"); `2` alone, the first. Named as a MacBook's
    /// screens would be, or by `-SillDesktopDisplayNames 'A|B|C'`.
    private static func withDisplays(_ client: StreamClient) -> StreamClient {
        let parts = (UserDefaults.standard.string(forKey: "SillDesktopDisplays") ?? "").split(separator: ",").compactMap { Int($0) }
        if let count = parts.first {
            client.hostDesktopDisplays = count
            client.hostDesktopDisplay = parts.count > 1 ? parts[1] : 1
            let given = (UserDefaults.standard.string(forKey: "SillDesktopDisplayNames") ?? "").split(separator: "|").map(String.init)
            let mock = ["Built-in Retina Display", "DELL U2723QE", "LG HDR 4K", "Studio Display", "Sidecar Display (iPad)",
                        "BenQ PD2705U", "SAMSUNG", "PHL 346B1C", "ASUS PA279CV"]
            client.hostDesktopDisplayNames = given.count == count ? given : (0..<max(0, count)).map { mock[$0 % mock.count] }
        }
        return client
    }

    var body: some View {
        GeometryReader { geo in
            let fit = Fit(screen: spec.size, room: geo.size)
            ZStack {
                Color.black
                insetScreen
                    .environment(\.duoEnvironment, spec.duoEnvironment)
                    // The fake screen's safe area, which full screen measures its room by (a device: the window's).
                    .environment(\.harnessSafeArea, spec.insets ?? EdgeInsets())
                    .frame(width: spec.size.width, height: spec.size.height)
                    .coordinateSpace(.named(DuoPosture.displaySpace))
                    // `-SillMockHardware 1`: an iPhone's Dynamic Island, rounded corners and home indicator drawn
                    // over the fake screen, for full screen's photos of where the hidden picture goes.
                    .overlay { if MockHardware.wanted { MockHardware(size: spec.size, insets: spec.insets) } }
                    .modifier(MockHardware.Clip())
                    .padding(1)
                    .background(Color(hex: 0x333333))
                    .rotationEffect(.degrees(fit.turned ? 90 : 0))
                    // Only the drawing shrinks: the stream screen still lays out at the fake size.
                    .scaleEffect(fit.scale)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                if fit.scale < 1 {
                    print("harness: \(Int(spec.size.width))x\(Int(spec.size.height)) drawn at "
                          + String(format: "%.2f", fit.scale) + (fit.turned ? ", turned" : ""))
                }
            }
        }
        .ignoresSafeArea()
        .statusBar(hidden: true)
        // The iPad's menu bar follows the client this frame shows, as the app's does.
        .background(WindowSessionObserver(client: spec.live ? live : mock))
        .onAppear {
            SecondWindow.openFromLaunchArgument()   // -SillSecondWindow 1
            if spec.live {
                live.startBrowsing()
                live.startRemote()
                live.connectFromLaunchArgument()
            }
        }
    }

    /// How the fake screen goes on the simulator's: as it is when it fits, a quarter turn when it
    /// fits only on its side, and otherwise scaled down, upright or turned, whichever is larger (the
    /// Duo's and the iPad's sizes on an iPhone simulator). The ring is counted in the scaled case.
    struct Fit: Equatable {
        let turned: Bool
        let scale: CGFloat
        init(screen: CGSize, room: CGSize) {
            if screen.width <= room.width && screen.height <= room.height {
                turned = false; scale = 1
            } else if screen.height <= room.width && screen.width <= room.height {
                turned = true; scale = 1
            } else {
                let w = screen.width + 2, h = screen.height + 2
                let upright = min(room.width / w, room.height / h)
                let onItsSide = min(room.width / h, room.height / w)
                turned = onItsSide > upright
                scale = max(0.01, max(upright, onItsSide))
            }
        }
    }

    /// The fake screen with the safe area it stands for: what the simulator's own already gives it
    /// where they overlap (the Duo's simulator at the display's size), and the rest added.
    @ViewBuilder private var insetScreen: some View {
        if let want = spec.insets {
            GeometryReader { g in
                let have = g.safeAreaInsets
                screen.safeAreaPadding(EdgeInsets(top: max(0, want.top - have.top), leading: max(0, want.leading - have.leading),
                                                  bottom: max(0, want.bottom - have.bottom),
                                                  trailing: max(0, want.trailing - have.trailing)))
                    // Black under the insets too, as the app's own root is (ContentView's `app`).
                    .background(Color.black)
            }
        } else {
            screen
        }
    }

    @ViewBuilder private var screen: some View {
        if spec.live {
            ZStack {
                Color.black
                if live.connected {
                    StreamScreen(client: live,
                                 drawerOpen: spec.drawerOpen,
                                 keyboardShown: spec.keyboardShown,
                                 scaleOpen: spec.scaleOpen, textScale: spec.textScale,
                                 settingsOpen: spec.settingsOpen,
                                 pairingOverlay: spec.scanOverlay, scannerOverride: spec.scanOverlay ? .placeholder : nil)
                } else {
                    ConnectScreen(client: live)
                }
            }
        } else if let c = spec.connectCase {
            let options = MockCatalog.connectScreenOptions(c)
            ZStack {
                Color.black
                ConnectScreen(client: mock, adding: options.adding, typed: options.typed, scannerOverride: options.scanner,
                              addressCard: options.addressCard)
            }
        } else {
            StreamScreen(client: mock,
                         drawerOpen: spec.drawerOpen,
                         keyboardShown: spec.keyboardShown,
                         scaleOpen: spec.scaleOpen, textScale: spec.textScale,
                         settingsOpen: spec.settingsOpen,
                         pairingOverlay: spec.scanOverlay, scannerOverride: .placeholder)
        }
    }
}

/// `-SillInputScript '<t> <step>; …'` (with `-SillLive 1`): input for the simulator gates of
/// docs/pointer-visibility-plan.md (S2–S5), which cannot put a finger on the simulator. `t` is
/// seconds since the session's first window list; a step is
/// * `down` — a finger lands on the portrait pad: a stroke starts, its cursor from the anchor;
/// * `pad DX,DY` — that finger moves DX, DY points (a stroke starts first if none is down);
/// * `lift` — it comes up;
/// * `click` — a tap on the pad: a click where its cursor is;
/// * `padscroll DX,DY` — two fingers on the pad: a scroll of DX, DY points in five steps, lifted at
///   600 pt/s (so it coasts), through the pad's own scroll path (Reverse Scrolling turns it around);
/// * `tap X,Y` — a finger's tap on the stream at that fraction of the frame (where the picture's zoom
///   shows it);
/// * `touch X,Y` — a finger's tap at that fraction of the picture's pane on screen, whatever the zoom
///   shows there; the console says where in the frame it went out (StreamZoom);
/// * `pinch FACTOR[@X,Y]` — two fingers 60 pt apart about that fraction of the pane (its middle without
///   one) moving to FACTOR times that apart, then lifted, through the stroke rule's own path (who owns
///   the stroke, the pinch, the settle at the lift: StreamZoom.Stroke); the console gives the zoom after;
/// * `drag DX,DY` — a finger dragged over the stream: a scroll of DX, DY points in five steps at the
///   picture's middle, lifted at 600 pt/s (so it coasts), through the finger pan's scroll path
///   (Reverse Scrolling turns it around);
/// * `key USAGE` — a hardware key (a HID usage), down and up: this device's pointer hides;
/// * `type TEXT` — the on-screen keyboard's typing: TEXT (one word) handed to the input view as the
///   keyboard hands it its keys (`insertText`), typed text for the Mac;
/// * `row USAGE` — a key of the portrait key row: what the sprite shows stays;
/// * `gesture NAME[,FINGERS]` — a three-finger (or four-finger) gesture a surface decided, through
///   `StreamClient.sendGesture` as a surface's decision goes (the switch, the Mac's `gestures`, the
///   Desktop first while a window streams): swipeUp, swipeDown, swipeLeft, swipeRight, pinch or
///   spread; the console says whether it went ("input script: t=… gesture swipeUp: sent");
/// * `esc [MODS]` — Esc through the stream's key command, as UIKit hands it the command, with MODS
///   (`shift+command` and the like), only while the input view takes Esc (it holds the keyboard and no
///   EscapeKey is on screen in its window); the console says whether it went;
/// * `scroll DX,DY` — the iPad's trackpad: a two-finger scroll of DX, DY points in five steps, lifted at
///   600 pt/s (so it coasts), through the scroll path its recognizer takes (iPadOS's own Natural
///   Scrolling has set its direction: Reverse Scrolling leaves it);
/// * `wheel DX,DY` — a mouse's wheel: the same steps as plain deltas, no gesture, no coast (and, as a
///   trackpad's, never turned around);
/// * `keyboard attach|detach` — a hardware keyboard attaching or going, as GameController says it;
/// * `orient landscape|portrait` — the scene asked for that orientation (an iPhone's);
/// * `pen hover|down|move|up,X,Y[,P[,ALT,AZ]]` and `pen away` — an Apple Pencil over the stream at
///   that fraction of the frame, with a pressure (0…1) and its altitude and azimuth in radians,
///   through the overlay's own Pencil path under its touch callbacks (docs/pencil-pressure-plan.md
///   §5.2): as a pen's (kind 45) or, with the switch off or a Mac that takes no pen, as the mouse
///   events those callbacks send; `away` ends its hover. The console says which ("input script:
///   t=… pen down,0.3,0.5,0.2: a pen's").
/// The pad and the overlay register themselves as they join a window, and each step calls their
/// own methods, so the feed, the anchor and the sprite get what a finger would give them. The
/// console prints "input script: t=… <step>" as each runs. Once per launch.
///
/// Only against a test host on this Mac (`refusal`): the steps send real input, and Sill.app, whose
/// home door admits loopback, would post it, clicking, typing and moving the Mac's real pointer. So
/// the session must have been dialled to a loopback address, and its first window list must carry
/// no `hostVersion` (Sill.app always sends one; SillHost and the bare SillMenuBar never do). The
/// gates start only `--synthetic` hosts, which post nothing; SillHost or the bare SillMenuBar without
/// `--synthetic` would post the input, so never point a script at one.
enum InputScript {
    enum Step: Equatable, CustomStringConvertible {
        case down, pad(dx: Double, dy: Double), lift, click, padScroll(dx: Double, dy: Double)
        case tap(x: Double, y: Double), drag(dx: Double, dy: Double), key(UInt16), type(String), row(UInt16)
        case touch(x: Double, y: Double), pinch(factor: Double, x: Double, y: Double)
        case gesture(TrackpadGestures.Gesture, fingers: Int)
        case esc(modifiers: String), scroll(dx: Double, dy: Double), wheel(dx: Double, dy: Double)
        case keyboard(attached: Bool), orient(String)
        /// hover, down, move, up or away, then X, Y and optionally P, ALT, AZ.
        case pen(String, [Double])

        var description: String {
            switch self {
            case .down: return "down"
            case .pad(let dx, let dy): return "pad \(dx),\(dy)"
            case .lift: return "lift"
            case .click: return "click"
            case .padScroll(let dx, let dy): return "padscroll \(dx),\(dy)"
            case .tap(let x, let y): return "tap \(x),\(y)"
            case .touch(let x, let y): return "touch \(x),\(y)"
            case .pinch(let factor, let x, let y): return "pinch \(factor)@\(x),\(y)"
            case .drag(let dx, let dy): return "drag \(dx),\(dy)"
            case .key(let usage): return "key \(usage)"
            case .type(let text): return "type \(text)"
            case .row(let usage): return "row \(usage)"
            case .gesture(let g, let fingers): return "gesture \(g.rawValue)" + (fingers == 3 ? "" : ",\(fingers)")
            case .esc(let modifiers): return "esc" + (modifiers.isEmpty ? "" : " \(modifiers)")
            case .scroll(let dx, let dy): return "scroll \(dx),\(dy)"
            case .wheel(let dx, let dy): return "wheel \(dx),\(dy)"
            case .keyboard(let attached): return "keyboard \(attached ? "attach" : "detach")"
            case .orient(let orientation): return "orient \(orientation)"
            case .pen(let what, let values): return "pen \(([what] + values.map { "\($0)" }).joined(separator: ","))"
            }
        }

        /// `esc`'s modifiers, "shift+command" and the like, as the key command's flags; nil when a name
        /// does not read.
        static func flags(_ names: String) -> UIKeyModifierFlags? {
            var flags = UIKeyModifierFlags()
            for name in names.split(separator: "+") where !name.isEmpty {
                switch name {
                case "shift": flags.insert(.shift)
                case "control", "ctrl": flags.insert(.control)
                case "option", "opt": flags.insert(.alternate)
                case "command", "cmd": flags.insert(.command)
                default: return nil
                }
            }
            return flags
        }
    }

    /// The portrait pad and the stream's overlay now in a window (TrackpadSurface, InputOverlayView).
    static weak var pad: TrackpadSurface?
    static weak var overlay: InputOverlayView?
    private static var started = false

    /// The steps of a script, in its order; nil when a step does not read.
    static func parse(_ text: String) -> [(at: Double, step: Step)]? {
        var steps: [(at: Double, step: Step)] = []
        for item in text.split(separator: ";") {
            let words = item.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard words.count >= 2, let at = Double(words[0]), at.isFinite, at >= 0 else { return nil }
            let pair = words.count == 3 ? words[2].split(separator: ",").compactMap { Double($0) } : []
            let step: Step
            switch (words[1], words.count) {
            case ("down", 2): step = .down
            case ("lift", 2): step = .lift
            case ("click", 2): step = .click
            case ("pad", 3) where pair.count == 2: step = .pad(dx: pair[0], dy: pair[1])
            case ("padscroll", 3) where pair.count == 2: step = .padScroll(dx: pair[0], dy: pair[1])
            case ("tap", 3) where pair.count == 2: step = .tap(x: pair[0], y: pair[1])
            case ("touch", 3) where pair.count == 2: step = .touch(x: pair[0], y: pair[1])
            case ("pinch", 3):
                let parts = words[2].split(separator: "@")
                guard parts.count <= 2, let factor = Double(parts[0]), factor > 0 else { return nil }
                let xy = parts.count == 2 ? parts[1].split(separator: ",").compactMap { Double($0) } : [0.5, 0.5]
                guard xy.count == 2 else { return nil }
                step = .pinch(factor: factor, x: xy[0], y: xy[1])
            case ("drag", 3) where pair.count == 2: step = .drag(dx: pair[0], dy: pair[1])
            case ("key", 3): guard let usage = UInt16(words[2]) else { return nil }; step = .key(usage)
            case ("type", 3): step = .type(words[2])
            case ("row", 3): guard let usage = UInt16(words[2]) else { return nil }; step = .row(usage)
            case ("gesture", 3):
                let parts = words[2].split(separator: ",").map(String.init)
                guard let g = TrackpadGestures.Gesture(rawValue: parts[0]), parts.count <= 2 else { return nil }
                let fingers = parts.count == 2 ? Int(parts[1]) : 3
                guard let fingers, fingers == 3 || fingers == 4 else { return nil }
                step = .gesture(g, fingers: fingers)
            case ("esc", 2): step = .esc(modifiers: "")
            case ("esc", 3): guard Step.flags(words[2]) != nil else { return nil }; step = .esc(modifiers: words[2])
            case ("scroll", 3) where pair.count == 2: step = .scroll(dx: pair[0], dy: pair[1])
            case ("wheel", 3) where pair.count == 2: step = .wheel(dx: pair[0], dy: pair[1])
            case ("keyboard", 3) where words[2] == "attach" || words[2] == "detach": step = .keyboard(attached: words[2] == "attach")
            case ("orient", 3) where words[2] == "landscape" || words[2] == "portrait": step = .orient(words[2])
            case ("pen", 3):
                let parts = words[2].split(separator: ",").map(String.init)
                let values = parts.dropFirst().compactMap { Double($0) }
                guard let what = parts.first, ["hover", "down", "move", "up", "away"].contains(what), values.count == parts.count - 1,
                      what == "away" ? values.isEmpty : [2, 3, 5].contains(values.count), values.allSatisfy(\.isFinite) else { return nil }
                step = .pen(what, values)
            default: return nil
            }
            steps.append((at, step))
        }
        return steps
    }

    /// Why the script must not run against this session, or nil when it may: it runs only when the
    /// session was dialled to a loopback address (`-SillConnect 127.0.0.1:PORT`, `::1:PORT`,
    /// `[::1]:PORT` or `localhost:PORT`; a Bonjour row, a saved Mac or any other address never is)
    /// and the host's first window list carries no `hostVersion`, which Sill.app always sends.
    /// (UserDefaults drops `[::1]:PORT`, a launch argument that starts like a property list but is
    /// not one; StreamClient.init puts it back from the command line.)
    static func refusal(endpoint: NWEndpoint?, hostVersion: String?) -> String? {
        guard let endpoint, isLoopback(endpoint) else {
            return "the session was not dialled to a loopback address (-SillConnect 127.0.0.1:PORT)"
        }
        if let hostVersion { return "the host reports version \(hostVersion) and posts input to this Mac" }
        return nil
    }

    /// An address on this Mac's loopback: 127.0.0.0/8, ::1 (also as an IPv4-mapped address), or
    /// the name localhost.
    static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address): return address.isLoopback
        case .ipv6(let address): return address.isLoopback || address.asIPv4?.isLoopback == true
        case .name(let name, _): return name.lowercased() == "localhost"
        @unknown default: return false
        }
    }

    /// The session's first window list is in (StreamClient): the script starts, once per launch,
    /// if `refusal` lets it.
    static func sessionListed(_ client: StreamClient) {
        let defaults = UserDefaults.standard
        guard !started, defaults.bool(forKey: "SillLive"), let text = defaults.string(forKey: "SillInputScript") else { return }
        started = true
        if let why = refusal(endpoint: client.connection?.endpoint, hostVersion: client.hostVersion) {
            print("input script: refused: \(why)")
            return
        }
        guard let steps = parse(text) else {
            print("input script: cannot read it: \(text)")
            return
        }
        print("input script: \(steps.count) steps")
        for (at, step) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { [weak client] in
                guard let client else { return }
                run(step, at: at, client: client)
            }
        }
    }

    private static func run(_ step: Step, at: Double, client: StreamClient) {
        var done = true
        switch step {
        case .down: if let pad { pad.scriptDown() } else { done = false }
        case .pad(let dx, let dy): if let pad { pad.scriptMove(dx: dx, dy: dy) } else { done = false }
        case .lift: if let pad { pad.scriptLift() } else { done = false }
        case .click: if let pad { pad.scriptClick() } else { done = false }
        case .padScroll(let dx, let dy): if let pad { pad.scriptScroll(dx: dx, dy: dy) } else { done = false }
        case .tap(let x, let y): if let overlay { overlay.scriptTap(x: x, y: y) } else { done = false }
        case .touch(let x, let y):
            guard let overlay else { done = false; break }
            let went = overlay.scriptTouch(x: x, y: y)
            print(String(format: "input script: t=%.2f ", at) + "\(step): "
                  + (went.map { String(format: "went out at (%.4f, %.4f) of the frame", $0.x, $0.y) } ?? "the letterbox, or no picture: nothing sent")
                  + ", the zoom " + StreamScreen.zoomLine(overlay.zoom))
            return
        case .pinch(let factor, let x, let y):
            guard let overlay else { done = false; break }
            let zoom = overlay.scriptPinch(factor: factor, x: x, y: y)
            print(String(format: "input script: t=%.2f ", at) + "\(step): the zoom " + StreamScreen.zoomLine(zoom))
            return
        case .drag(let dx, let dy): if let overlay { overlay.scriptScroll(dx: dx, dy: dy, from: .finger) } else { done = false }
        case .key(let usage): if let overlay { overlay.scriptKey(usage) } else { done = false }
        case .type(let text): if let overlay { overlay.scriptType(text) } else { done = false }
        case .row(let usage):
            client.sendFromKeyRow(.key(hidUsage: usage, down: true, modifiers: 0))
            client.sendFromKeyRow(.key(hidUsage: usage, down: false, modifiers: 0))
        case .pen(let what, let v):
            guard let overlay else { done = false; break }
            let went = overlay.scriptPen(what, x: v.count > 1 ? v[0] : 0, y: v.count > 1 ? v[1] : 0, pressure: v.count > 2 ? v[2] : nil,
                                         altitude: v.count > 4 ? v[3] : nil, azimuth: v.count > 4 ? v[4] : nil)
            print(String(format: "input script: t=%.2f ", at) + "\(step): \(went)")
            return
        case .gesture(let g, let fingers):
            let went = client.sendGesture(g, fingers: fingers)
            print(String(format: "input script: t=%.2f ", at) + "\(step): " + (went ? "sent" : "not sent (the switch is off, or the Mac takes none)"))
            return
        case .esc(let names):
            let taken = overlay?.scriptEscape(Step.flags(names) ?? []) ?? false
            print(String(format: "input script: t=%.2f ", at) + "\(step): "
                  + (taken ? "the stream's key command sent it" : "not the stream's (it does not hold the keyboard, or an EscapeKey is on screen in its window)"))
            return
        case .scroll(let dx, let dy): if let overlay { overlay.scriptScroll(dx: dx, dy: dy, from: .trackpad) } else { done = false }
        case .wheel(let dx, let dy): if let overlay { overlay.scriptScroll(dx: dx, dy: dy, from: .wheel) } else { done = false }
        case .keyboard(let attached): HardwareKeyboardMonitor.shared.scriptSet(attached: attached)
        case .orient(let orientation):
            let mask: UIInterfaceOrientationMask = orientation == "portrait" ? .portrait : .landscapeRight
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
                    print("input script: orient \(orientation) refused: \(error.localizedDescription)")
                }
            }
        }
        print(String(format: "input script: t=%.2f ", at) + (done ? "\(step)" : "\(step): nothing to take it in this layout"))
    }
}

/// `-SillSettingsScript '<t> <step>; …'`: the Settings panel's controls for the simulator gates, which
/// have no finger (docs/remote-bundle-plan.md S3): `t` is seconds since the session's first window
/// list; a step is `set K=V[,K=V]` (maxFPS, bitrate, captureScale, prioritizeSpeed, virtualDisplay,
/// sendAudio: a control's change, through `changeSettings` as the panel sends it), `suggestion` (the link
/// callout's button: the Mac's suggestion as the panel offers it, or nothing when it offers none),
/// `paste TEXT` (the clipboard's Paste, as the system's Paste control hands TEXT over, through
/// `sendClipboard`, the receipt, the ⌘V after it while Paste on ‹Mac› Right Away is on, and the note
/// included: docs/clipboard-plan.md) or `disconnect` (the panel's Disconnect, through `disconnect`:
/// with tiles on, the tile's fresh keyframe first). The console says "settings script: …" at each.
/// It runs in the normal app too, under InputScript's
/// guard: only a session dialled to a loopback address (a remote dial's winner through a relay
/// counts) whose host's first window list has no version, so never Sill.app's settings.
enum SettingsScript {
    private static var started = false

    static func sessionListed(_ client: StreamClient) {
        guard !started, let text = UserDefaults.standard.string(forKey: "SillSettingsScript") else { return }
        started = true
        if let why = InputScript.refusal(endpoint: client.connection?.endpoint, hostVersion: client.hostVersion) {
            print("settings script: refused: \(why)")
            return
        }
        for item in text.split(separator: ";") {
            let words = item.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard words.count >= 2, let at = Double(words[0]), at >= 0 else { print("settings script: cannot read \(item)"); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { [weak client] in
                guard let client else { return }
                run(Array(words.dropFirst()), at: at, client: client)
            }
        }
    }

    private static func run(_ words: [String], at: Double, client: StreamClient) {
        let when = String(format: "settings script: t=%.2f ", at)
        switch words[0] {
        case "suggestion":
            let host = client.settings.host
            guard let callout = AwayCopy.callout(link: host?.link, away: host?.away, mac: client.macName), let button = callout.button else {
                print(when + "suggestion: the panel offers none now")
                return
            }
            print(when + "suggestion: the callout's button, “\(button.title)”")
            client.changeSettings(button.change)
        case "disconnect":
            // The panel's Disconnect, as its button calls it: with tiles on, the fresh keyframe first
            // (ConnectionList.freshPicture), then the session's end and the tile's picture.
            print(when + "disconnect")
            client.disconnect()
        case "paste" where words.count >= 2:
            // The Settings group's Paste (or the chip's), as the system's Paste control hands over
            // what it read: the rest of the step is the text (docs/clipboard-plan.md, the receipt).
            let text = words.dropFirst().joined(separator: " ")
            print(when + "paste \(text.utf8.count) bytes")
            client.sendClipboard([text])
        case "set" where words.count == 2:
            var change = HostSettingsChange()
            for pair in words[1].split(separator: ",") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard kv.count == 2 else { continue }
                let on = ["1", "true", "on"].contains(kv[1])
                switch kv[0] {
                case "maxFPS": change.maxFPS = Int(kv[1])
                case "bitrate": change.bitrate = Int(kv[1])
                case "captureScale": change.captureScale = Double(kv[1])
                case "prioritizeSpeed": change.prioritizeSpeed = on
                case "virtualDisplay": change.virtualDisplay = on
                case "sendAudio": change.sendAudio = on
                default: print(when + "no setting \(kv[0])")
                }
            }
            print(when + "set \(words[1])")
            client.changeSettings(change)
        default:
            print(when + "cannot read \(words.joined(separator: " "))")
        }
    }
}
#endif

/// Before a Mac is picked: the Macs the browsers found and the saved ones they do not list, as
/// drawer-style rows that end in how each is reachable ("Wired", "Wi-Fi", or "Direct" for one
/// reached over peer-to-peer Wi-Fi; "Remote" for a saved Mac dialed through its VPN or the internet;
/// nothing when the device cannot tell), or, at home, in what a tap does first: "Not paired" (the
/// Mac shows a code), "Wired" for an unpaired Mac on the USB cable (it pairs by itself), "Update
/// Sill" (its Sill is too old for this build) (docs/home-pairing-plan.md §7.3); when none turns up
/// on the network, why, with Search Nearby; and Add a Mac… last, which unfolds the pairing card in
/// the column's place (docs/remote-access-plan.md §7.8, §7.10). When a tap's ask makes the Mac show
/// its code, the home card unfolds there instead, for that row (§7.5, §7.8). A saved Mac's row has a
/// menu: Connect or Connect Remotely, and Forget. The footer shows the Mac app requirement and the
/// viewer's version. The stream screen takes this one's place while connected.
struct ConnectScreen: View {
    @ObservedObject var client: StreamClient
    @State private var adding: Bool
    /// The home card's Mac: a tap on its row asked, and the Mac shows its code (`homeAsk`). Kept
    /// through the pairing's end, "Paired with…", while the session after it comes up.
    @State private var homeCard: String?
    @State private var typed: Bool
    /// A field of the card has the keyboard.
    @State private var editing = false
    /// The DEBUG harness's stand-in for the camera (the simulator has none); nil on a device.
    let scannerOverride: CodeScanner.Mode?
    @AccessibilityFocusState private var titleFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The Duo's hinge (iOS 27.1): with the fold, where the column goes (ConnectLayout).
    @Environment(\.duoEnvironment) private var duoEnvironment
    /// Rows or tiles on the connect screen (ConnectionList): what the switch beside the title or a saved
    /// Mac's menu stored, nil until the person chooses a style. Written only by `toggleStyle`.
    @AppStorage(ConnectionList.styleKey) private var styleRaw: String?
    /// The saved Mac whose New Group… alert is up, and the name typed there.
    @State private var newGroupFor: String?
    @State private var newGroupName = ""
    /// The pairing that opened Add a Local Address from its row or tile menu.
    @State private var addressCard: SavedMacPairing?

    private var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    private var style: ConnectionList.Style {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "SillConnectCase") == "tiles" { return .tiles }
        #endif
        return StreamClient.chooserStyle(styleRaw)
    }

    private var showsTiles: Bool {
        style == .tiles && (styleRaw != nil || client.macs.contains { mac in
            ConnectionList.tileMac(macID: mac.macID, savedByName: mac.savedByName).flatMap { client.macPreviews[$0] } != nil
        })
    }

    init(client: StreamClient, adding: Bool = false, typed: Bool = false, scannerOverride: CodeScanner.Mode? = nil,
         addressCard: String? = nil) {
        self.client = client
        self.scannerOverride = scannerOverride
        _adding = State(initialValue: adding)
        _homeCard = State(initialValue: client.homeAsk.flatMap { $0.phase == .shown ? $0.name : nil })
        _typed = State(initialValue: typed)
        _addressCard = State(initialValue: addressCard.flatMap { client.localAddressPairing(for: $0) })
    }

    /// True when any pairing flow is open or in flight, blocking Add a Local Address.
    private var pendingPairingForAddressCard: Bool {
        client.pendingLink != nil || adding || homeCard != nil || client.homeAsk != nil || client.isPairingActive
    }

    /// The live eligible saved Mac for the open Add a Local Address card, or nil if stale.
    private var activeAddressMac: SavedMac? {
        SavedMacs.activeTypedLocalTarget(addressCard, in: client.savedMacs, pendingPairing: pendingPairingForAddressCard)
    }

    /// A card is up in the rows' place: Add a Mac, the home card, or Add a Local Address.
    private var carded: Bool { adding || homeCard != nil || activeAddressMac != nil }

    /// A card with the scanner is up: its side-by-side layout on a wide short screen.
    /// Add a Local Address has no scanner: the column stays its own width.
    private var scannerCarded: Bool { adding || homeCard != nil }

    /// "Pair with Mac mini" over the home card; "Add a Mac" over Add a Mac and an outside link's
    /// confirmation; "Add a Local Address" over a saved Mac's local address card.
    private var title: String {
        if client.pendingLink != nil || adding { return "Add a Mac" }
        if let mac = homeCard { return DiscoveryPolicy.HomeCopy.cardTitle(mac: mac) }
        if activeAddressMac != nil { return "Add a Local Address" }
        return "Your Macs"
    }

    private var device: String { StreamClient.deviceWord }
    private var scannerMode: CodeScanner.Mode { scannerOverride ?? .live }
    /// Where the scanner cannot run (the simulator), the card starts on the typed path.
    private var scannerUsable: Bool { scannerOverride != nil || CodeScanner.isSupported }

    /// The least room between the column and the footer.
    private static let footerGap: CGFloat = 24

    /// A field has the keyboard on a phone: the chooser gives the keyboard its room and the footer
    /// steps aside, so the card's Pair action, its validation and Cancel scroll above the glass (a
    /// phone's number pad has no Return key). The Duo's half-fold keeps its column on the upper
    /// page: the keyboard takes the page below the fold, which the column never used.
    private var givesKeyboardRoom: Bool {
        PairingKeyboardRoom.givesRoom(isPhone: isPhone, editing: editing)
    }

    var body: some View {
        GeometryReader { geo in
            let posture = DuoPosture.read(geo, duoEnvironment)
            let layout = ConnectLayout(size: geo.size, fold: posture.info(in: geo.size))
            // Anchor the chooser at the top. The Duo's half-folded presentation stays centred in
            // the upper half, away from the keyboard. One scroll view keeps the same fields and camera
            // when the available height changes.
            let toTop = !layout.topHalf
            VStack(spacing: 0) {
                ScrollView(.vertical) {
                    ColumnOverFooter(
                        // The Duo half-folded: centred above the fold, at most 500 pt tall, so nothing
                        // crosses it and the keyboard has the lower half; where the device reports the
                        // fold (iOS 27.1) the room above it is the scroll view's, so a long list
                        // scrolls there rather than run onto it.
                        centreHeight: layout.topRoom.map { min($0, 500) } ?? geo.size.height,
                        visibleHeight: geo.size.height, scrollHeight: layout.roomAboveFold,
                        gap: Self.footerGap, atTop: toTop, reservesFooter: !givesKeyboardRoom) {
                        column(layout)
                            .frame(width: scannerCarded && layout.fitsScannerBesideText && !typeSize.isAccessibilitySize && !typed
                                   ? layout.sideBySideWidth : layout.columnWidth,
                                   alignment: .leading)
                            // Placed by its leading edge, not centred: the side-by-side card is wider
                            // than the rows, and centring it moved the title sideways as the card
                            // unfolded.
                            .padding(.leading, layout.columnX)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        // The footer's height, measured here; the one shown is the one below.
                        footer(layout)
                            .hidden()
                            .accessibilityHidden(true)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicatorsFlash(onAppear: true)
                // A column that scrolls fades out above the footer instead of being cut off at it, and
                // keeps a little room before it. Both are in the gap, which a column that fits keeps
                // clear, so neither ever reaches one.
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: Self.footerGap / 2)
                        Color.clear.frame(height: Self.footerGap / 2)
                    }
                }
                // The laptop pose: the room above the fold, and nothing between it and the footer.
                .frame(height: layout.roomAboveFold)
                if layout.roomAboveFold != nil { Spacer(minLength: 0) }
                if !givesKeyboardRoom { footer(layout) }
            }
            .duoLog(posture, size: geo.size, screen: "connect screen")
        }
        .background(WorkspacePalette.canvas.ignoresSafeArea())
        .tint(WorkspacePalette.accent)
        .environment(\.workspaceAppearance, true)
        // While a phone's card is being typed in, the keyboard is the screen's bottom edge and the
        // card scrolls above it. Otherwise (no keyboard, a hardware keyboard, an iPad) the layout
        // keeps the whole screen it had; the Duo's half-fold still centres its column on the page
        // above the fold.
        .ignoresSafeArea(.keyboard, edges: givesKeyboardRoom ? [] : .bottom)
        // After a session ended while this window recorded (#284): where the movie went, for a moment.
        .overlay(alignment: .top) {
            if let note = client.recordingNote {
                RecordingNoteView(note: note)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(.opacity)
            }
        }
        .alert("New Group", isPresented: Binding(get: { newGroupFor != nil }, set: { if !$0 { newGroupFor = nil } })) {
            TextField("Name", text: $newGroupName)
            // A blank name, or Other (where the Macs with no group already are), names no group: Add
            // would only take the Mac out of the one it is in.
            Button("Add") { if let id = newGroupFor { client.setGroup(newGroupName, for: id) } }
                .disabled(ConnectionList.cleanGroup(newGroupName) == nil)
            Button("Cancel", role: .cancel) {}
        }
        // The switch beside the title or a saved Mac's menu: the list hides the pictures and keeps their
        // files, and tiles show them again at once (ConnectionList.previewPlan); none is taken while the
        // list shows (ConnectionList.takesPreview).
        .onChange(of: style) { _, style in
            client.syncPreviews(to: style)
        }
        .onChange(of: client.pairing) { old, new in
            // Paired but no session came (10 s): the card closes, and the Mac is a saved row.
            if case .paired = old, new == .idle, !client.connected { fold() }
            if client.isPairingActive, addressCard != nil { addressCard = nil; editing = false }
        }
        .onChange(of: client.savedMacs) { _, _ in
            if addressCard != nil, activeAddressMac == nil { foldAddress() }
        }
        .onChange(of: client.pendingLink) { _, link in
            if link != nil, addressCard != nil {
                addressCard = nil
                editing = false
            }
        }
        .onChange(of: client.homeAsk) { _, ask in
            if ask != nil, addressCard != nil {
                addressCard = nil
                editing = false
            }
            if let ask, ask.phase == .shown {
                // The Mac shows its code: the home card for that row.
                if homeCard != ask.name { unfoldHome(ask.name) }
            } else if ask == nil, homeCard != nil {
                // The ask ended while the card was up. A pairing that went through keeps the card
                // ("Paired with…") until the session comes, or the 10 s above fold it.
                switch client.pairing {
                case .working, .paired: break
                case .idle, .failed: foldHome()
                }
            }
        }
        // VoiceOver hears each status line (§7.8): a remote dial and why it failed, a reconnect,
        // "Stopped trying…", "… is saved", Forget, and the line a session ended with (why the Mac
        // closed it), which is already set when this screen comes back. A changed Text alone is
        // never spoken, and the rows keep the focus.
        .onAppear {
            announce(client.status)
            // The style changed in another Sill window while this one streamed: its pictures follow it.
            client.syncPreviews(to: style)
            #if DEBUG
            print("connect: \(style.rawValue) (Sill.connectionStyle \(styleRaw ?? "unset"))")
            scheduleStyleToggles()
            // `-SillAXDump <s>`: the connect screen's accessibility elements too, s seconds after it shows,
            // and `-SillAXAction '<label>|<action>'` half a second later.
            // Not once a session has taken the screen: the stream screen dumps itself.
            let dump = UserDefaults.standard.double(forKey: "SillAXDump")
            if dump > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + dump) { [client] in
                    if !client.connected { StreamScreen.accessibilityDump() }
                }
            }
            if dump > 0, let spec = UserDefaults.standard.string(forKey: "SillAXAction") {
                DispatchQueue.main.asyncAfter(deadline: .now() + dump + 0.5) { [client] in
                    if !client.connected { StreamScreen.accessibilityPerform(spec) }
                }
            }
            #endif
        }
        .onChange(of: client.status) { _, line in announce(line) }
    }

    /// Not the idle "Looking for Macs…" lines, which change as the search does.
    private func announce(_ line: String) {
        guard !line.isEmpty, line != StreamClient.lookingOnNetwork, line != StreamClient.lookingNearby else { return }
        AccessibilityNotification.Announcement(line).post()
    }

    /// The switch beside the title, and Show as List/Tiles in a saved Mac's menu: stores the other style,
    /// the person's choice from then on (ConnectionList.storedStyle), in every Sill window.
    private func toggleStyle() {
        styleRaw = showsTiles ? ConnectionList.Style.list.rawValue : ConnectionList.Style.tiles.rawValue
    }

    #if DEBUG
    /// `-SillStyleToggleAt <s>[,<s>…]`: at each of these seconds after the connect screen shows, the
    /// style is toggled as the switch beside the title toggles it (`toggleStyle`), so the gates, which
    /// have no finger, store a choice and see it across a relaunch. Once per run.
    private static var styleTogglesScheduled = false

    private func scheduleStyleToggles() {
        guard !Self.styleTogglesScheduled, let spec = UserDefaults.standard.string(forKey: "SillStyleToggleAt") else { return }
        Self.styleTogglesScheduled = true
        let times = spec.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        for at in times {
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { [self] in
                let from = style
                toggleStyle()
                print("connect: \(from.rawValue) → \(from.toggled.rawValue) at \(at) s, as the switch beside the title does (Sill.connectionStyle \(UserDefaults.standard.string(forKey: ConnectionList.styleKey) ?? "unset"))")
            }
        }
    }
    #endif

    private func column(_ layout: ConnectLayout) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            // Page header card: featured icon, screen title, trailing style control.
            HStack(alignment: .center, spacing: AppShareDesign.Space.md) {
                AppShareFeaturedIcon("macwindow", size: .md, emphasis: .brand)
                Text(title)
                    .font(.appShare(.screenTitle))
                    .foregroundStyle(WorkspacePalette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !carded, client.pendingLink == nil, !client.macs.isEmpty {
                    Button(action: toggleStyle) {
                        Image(systemName: showsTiles ? "list.bullet" : "square.grid.2x2")
                            .font(.body.weight(.medium))
                            .frame(width: AppShareDesign.MinTarget.ios, height: AppShareDesign.MinTarget.ios)
                            .background(WorkspacePalette.control, in: .circle)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(WorkspacePalette.text)
                    .accessibilityLabel(showsTiles ? "Show as list" : "Show as tiles")
                }
            }
            .padding(.horizontal, AppShareDesign.Space.lg)
            .padding(.vertical, AppShareDesign.Space.sm)
            .background(WorkspacePalette.surface, in: RoundedRectangle(cornerRadius: AppShareDesign.Radius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppShareDesign.Radius.md, style: .continuous)
                    .strokeBorder(WorkspacePalette.rule, lineWidth: AppShareDesign.Layout.hairline)
            )

            if let link = client.pendingLink {
                LinkConfirmation(link: link, pair: {
                    // The card shows the pairing's progress; should it fail, the scanner (or the
                    // typed path where there is none) is there to try again. Add a Mac's card, even
                    // over the home card: the link may name another Mac.
                    typed = !scannerUsable
                    adding = true
                    addressCard = nil
                    editing = false
                    client.confirmPendingLink()
                }, cancel: { client.cancelPendingLink() })
                .padding(16)
                .background(WorkspacePalette.surface, in: .rect(cornerRadius: 18))
            } else if adding {
                AddMacCard(client: client, layout: layout, typed: $typed, scannerMode: scannerMode, close: fold, editing: $editing)
                    .padding(16)
                    .background(WorkspacePalette.surface, in: .rect(cornerRadius: 18))
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            } else if let pairing = addressCard, let mac = activeAddressMac {
                AddressCard(client: client, layout: layout, mac: mac, pairing: pairing, macName: client.displayName(mac.macID),
                            close: foldAddress, editing: $editing)
                    .id(pairing)
                    .padding(AppShareDesign.Layout.gutter)
                    .background(WorkspacePalette.surface, in: .rect(cornerRadius: 18))
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            } else if let mac = homeCard {
                AddMacCard(client: client, layout: layout, typed: $typed, scannerMode: scannerMode, close: fold, editing: $editing,
                           home: mac)
                    .padding(16)
                    .background(WorkspacePalette.surface, in: .rect(cornerRadius: 18))
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            } else {
                rows(layout)
            }
        }
    }

    @ViewBuilder private func rows(_ layout: ConnectLayout) -> some View {
        let savedRows = isPhone ? client.macs.filter { $0.savedID != nil } : client.macs
        let nearbyRows = isPhone ? client.macs.filter { $0.savedID == nil } : []
        let sections = ConnectionList.sections(for: savedRows, macID: \.savedID, groups: client.macGroups)
        let idle = [StreamClient.lookingOnNetwork, StreamClient.lookingNearby].contains(client.status)
        if !idle && client.status != StreamClient.allowLocalNetwork {
            Text(client.status)
                .font(.appShare(.callout))
                .foregroundStyle(WorkspacePalette.supporting)
                .fixedSize(horizontal: false, vertical: true)
        }

        if client.localNetworkDenied {
            // The permission guidance: an inline warning banner (C14). Its words carry the status;
            // the hue only repeats them.
            ChooserWarningBanner(text: StreamClient.allowLocalNetwork) {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(AppShareButtonStyle(.secondary, size: .sm))
                .accessibilityLabel("Open Settings for Local Network")
            }
        } else if client.localNetworkAccess == .ready {
            Label("Local Network available", systemImage: "checkmark.circle.fill")
                .font(.appShare(.footnote))
                .foregroundStyle(WorkspacePalette.supporting)
        }

        if let notice = client.notice, notice.storeLink, notice.text == client.status, let url = SillLinks.appStore {
            Link("Update AppShare in the App Store", destination: url)
                .frame(minHeight: 44)
                .accessibilityHint("Opens the App Store.")
        }

        if !sections.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                    VStack(alignment: .leading, spacing: 7) {
                        if let title = section.title {
                            Text(title)
                                .font(.appShare(.callout).weight(.semibold))
                                .foregroundStyle(WorkspacePalette.supporting)
                                .accessibilityAddTraits(.isHeader)
                        }
                        if showsTiles {
                            let cols = ConnectionList.columns(forWidth: layout.columnWidth, accessibleText: typeSize.isAccessibilitySize)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: cols), spacing: 10) {
                                ForEach(section.items) { mac in macTile(mac) }
                            }
                        } else {
                            macRows(section.items)
                        }
                    }
                }
            }
        } else if client.macs.isEmpty && idle {
            VStack(spacing: AppShareDesign.Space.xl) {
                AppShareFeaturedIcon("macwindow.on.rectangle", size: .lg)
                Text(client.status)
                    .font(.appShare(.title))
                    .foregroundStyle(WorkspacePalette.text)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: AppShareDesign.Component.EmptyState.maxWidth)
            .frame(maxWidth: .infinity)
            .padding(AppShareDesign.Space.xl)
            .background(WorkspacePalette.surface, in: RoundedRectangle(cornerRadius: AppShareDesign.Radius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppShareDesign.Radius.md, style: .continuous)
                    .strokeBorder(WorkspacePalette.rule, lineWidth: AppShareDesign.Layout.hairline)
            )
        }

        if !nearbyRows.isEmpty {
            macRows(nearbyRows)
        }

        EmbeddedNetworkSection(client: client)

        // Search Nearby is a link and Add a Mac… a secondary: the one primary on this screen is the
        // AppShare Network card's Sign In (surfaces.json chooser).
        VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
            if client.showsNearbyHint {
                if client.searchingNearby {
                    chooserActionLabel("Also looking nearby", symbol: "dot.radiowaves.left.and.right")
                        .font(.appShare(.callout).weight(.semibold))
                        .foregroundStyle(WorkspacePalette.supporting)
                } else {
                    Button {
                        client.searchNearby()
                        AccessibilityNotification.Announcement("Also looking nearby").post()
                    } label: {
                        AppShareButtonLabel(title: "Search Nearby", systemImage: "dot.radiowaves.left.and.right")
                    }
                    .buttonStyle(AppShareButtonStyle(.link))
                    .padding(.horizontal, AppShareDesign.Layout.gutter)
                    .accessibilityHint("Also looks for a Mac with Direct Wireless Connection turned on, without a Wi‑Fi network.")
                }
            }
            Button(action: unfold) {
                AppShareButtonLabel(title: "Add a Mac…", systemImage: "plus")
            }
            .buttonStyle(AppShareButtonStyle(.secondary, fullWidth: true))
            .accessibilityHint("Scan a code from your Mac or enter its address and pairing code.")
        }
    }

    private func macRows(_ macs: [FoundMac]) -> some View {
        VStack(spacing: 0) {
            ForEach(macs) { mac in
                if macs.first?.id != mac.id {
                    WorkspacePalette.rowSeparator.padding(.leading, AppShareDesign.Layout.textRail)
                }
                macRow(mac)
            }
        }
        .background(WorkspacePalette.surface, in: .rect(cornerRadius: AppShareDesign.Radius.md))
    }

    private func chooserActionLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: AppShareDesign.Layout.iconGap) {
            Image(systemName: symbol)
                .frame(width: AppShareDesign.Layout.iconSlot)
                .accessibilityHidden(true)
            Text(title)
        }
        .frame(maxWidth: .infinity, minHeight: AppShareDesign.MinTarget.ios, alignment: .leading)
        .padding(.horizontal, AppShareDesign.Layout.gutter)
        .contentShape(Rectangle())
    }

    /// A saved Mac's row or tile: Connect (a Remote row) or Connect Remotely (its network row, to
    /// try the VPN path at home), Group, Show as Tiles/List, Remove Preview Picture, and Forget.
    /// Other Macs' rows have no menu.
    @ViewBuilder private func menu(for mac: FoundMac) -> some View {
        if let id = mac.macID {
            if mac.route == .remote {
                Button { client.connect(to: mac) } label: { Label("Connect", systemImage: "globe") }
            } else if mac.route == .network {
                Button { client.connectRemotely(id) } label: { Label("Connect Remotely", systemImage: "globe") }
            }
            // Only an actively paired, non-embedded saved Mac can take a local fallback address.
            if let pairing = client.localAddressPairing(for: id) {
                Button { unfoldAddress(pairing) } label: { Label("Add a Local Address…", systemImage: "plus.circle") }
            }
            if let url = client.savedMac(id).flatMap(ConnectionLink.url(for:)) {
                Button { UIPasteboard.general.string = url.absoluteString } label: {
                    Label("Copy Connection Link", systemImage: "link")
                }
            }
            let currentGroup = ConnectionList.cleanGroup(client.macGroups[id])
            Menu {
                // One choice of None and the groups: the system's checkmark on the current one, and
                // VoiceOver's "selected".
                Picker("Group", selection: Binding(get: { currentGroup }, set: { client.setGroup($0, for: id) })) {
                    Text("None").tag(String?.none)
                    ForEach(ConnectionList.availableGroups(in: client.macGroups), id: \.self) { group in
                        Text(group).tag(String?.some(group))
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Button { newGroupName = ""; newGroupFor = id } label: {
                    Label("New Group…", systemImage: "folder.badge.plus")
                }
            } label: {
                Label(currentGroup.map { "Group: \($0)" } ?? "Group", systemImage: "folder")
            }
            Button {
                toggleStyle()
            } label: {
                Label(showsTiles ? "Show as List" : "Show as Tiles",
                      systemImage: showsTiles ? "list.bullet" : "square.grid.2x2")
            }
            if style == .tiles, client.macPreviews[id] != nil {
                Button(role: .destructive) { client.removePreview(for: id) } label: {
                    Label("Remove Preview Picture", systemImage: "photo.badge.minus")
                }
            }
            let name = client.savedMac(id) != nil ? client.displayName(id) : mac.name
            Button(role: .destructive) { client.forget(id) } label: { Label("Forget \(name)", systemImage: "trash") }
        }
    }

    private func macRow(_ mac: FoundMac) -> some View {
        let shown = MacRowStatus(rowDetail(mac))
        return Button {
            client.connect(to: mac)
        } label: {
            // Header row: featured icon, title, trailing status badge, then the chevron.
            HStack(spacing: AppShareDesign.Space.sm) {
                AppShareFeaturedIcon("desktopcomputer", size: .sm)
                VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                    Text(mac.name)
                        .font(.appShare(.headline))
                        .foregroundStyle(WorkspacePalette.text)
                        .lineLimit(1)
                    if let detail = shown.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.appShare(.callout))
                            .foregroundStyle(WorkspacePalette.supporting)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let badge = shown.badge, !badge.isEmpty {
                    AppShareBadge(badge)
                }
                Image(systemName: "chevron.right")
                    .font(.appShare(.callout).weight(.semibold))
                    .foregroundStyle(WorkspacePalette.fgSecondary)
                    .frame(width: AppShareDesign.Layout.accessorySlot)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, AppShareDesign.Layout.gutter)
            .padding(.vertical, AppShareDesign.Space.md)
            .frame(minHeight: AppShareDesign.Layout.rowMinHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(asking(mac) ? WorkspacePalette.brandSubtle : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(rowLabel(mac))
        .accessibilityHint(rowHint(mac))
        .contextMenu { menu(for: mac) }
    }

    private func rowDetail(_ mac: FoundMac) -> String {
        if mac.route == .remote {
            let addresses = mac.macID.flatMap { client.savedMac($0)?.allAddresses } ?? []
            return addresses.contains(where: StreamClient.localDialAddress) ? "Paired · Local address" : "Local network required"
        }
        if mac.macID != nil, case .method = mac.homeWord {
            return mac.word.map { "Paired · \($0)" } ?? "Paired"
        }
        return mac.word ?? "Available"
    }

    /// The row or tile a tap's ask is waiting on.
    private func asking(_ mac: FoundMac) -> Bool {
        client.homeAsk.map { $0.phase == .asking && $0.target.row == mac.id } ?? false
    }

    private func rowLabel(_ mac: FoundMac) -> String {
        mac.route == .remote ? "\(mac.name), Remote" : mac.homeWord.label(name: mac.name)
    }

    private func rowHint(_ mac: FoundMac) -> String {
        mac.route == .remote ? "Uses a local address. Choose AppShare Network to connect away from home."
            : mac.homeWord.hint(name: mac.name, device: device, direct: mac.direct)
    }

    private func macTile(_ mac: FoundMac) -> some View {
        let highlighted = asking(mac)
        // Every row of one Mac shows its one picture: Wired, Wi-Fi, Direct and Remote (ConnectionList.tileMac).
        let preview = ConnectionList.tileMac(macID: mac.macID, savedByName: mac.savedByName).flatMap { client.macPreviews[$0] }
        let shown = MacRowStatus(rowDetail(mac))
        return Button(action: { client.connect(to: mac) }) {
            VStack(alignment: .leading, spacing: 0) {
                // Header row first: featured icon, title, trailing status badge. The preview band sits under it.
                HStack(alignment: .center, spacing: AppShareDesign.Space.sm) {
                    AppShareFeaturedIcon("desktopcomputer", size: .sm)
                    Text(mac.name)
                        .font(.appShare(.headline))
                        .foregroundStyle(WorkspacePalette.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let badge = shown.badge {
                        AppShareBadge(badge)
                    }
                }
                .padding(.horizontal, AppShareDesign.Space.md)
                .padding(.vertical, AppShareDesign.Space.md)
                // The band sets the size; the picture fills it as an overlay, which never sizes the
                // tile, and is clipped to it. In the band's place, a picture wider than its cell (a
                // 16:9 or 2.39:1 screen) made the tile wider than its column.
                Rectangle()
                    .fill(WorkspacePalette.canvas)
                    .frame(height: 92)
                    .overlay {
                        if let preview {
                            Image(uiImage: preview)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Image(systemName: "desktopcomputer")
                                .font(.title2)
                                .foregroundStyle(WorkspacePalette.fgSecondary)
                        }
                    }
                    .clipped()
                if let word = mac.word, !word.isEmpty, word != shown.badge {
                    Text(word)
                        .font(.appShare(.callout))
                        .foregroundStyle(WorkspacePalette.supporting)
                        .lineLimit(1)
                        .padding(.horizontal, AppShareDesign.Space.md)
                        .padding(.vertical, AppShareDesign.Space.sm)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(RoundedRectangle(cornerRadius: AppShareDesign.Radius.md, style: .continuous).fill(highlighted ? WorkspacePalette.brandSubtle : WorkspacePalette.surface))
            .clipShape(RoundedRectangle(cornerRadius: AppShareDesign.Radius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppShareDesign.Radius.md, style: .continuous)
                    .strokeBorder(highlighted ? WorkspacePalette.borderBrand : WorkspacePalette.rule, lineWidth: AppShareDesign.Layout.hairline)
            )
            .contentShape(RoundedRectangle(cornerRadius: AppShareDesign.Radius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(rowLabel(mac))
        .accessibilityHint(rowHint(mac))
        .contextMenu { menu(for: mac) }
    }

    private func unfold() {
        client.cancelHomeAsk()      // a tap's ask still waiting for its answer: Add a Mac is another way
        client.pairing = .idle
        typed = !scannerUsable
        withAnimation(reduceMotion ? .easeOut(duration: 0.18) : .spring(duration: 0.3, bounce: 0.1)) {
            adding = true
            addressCard = nil
        }
        titleFocused = true
    }

    /// The Mac shows its code: its card, on the scanner (the typed path where there is none). The
    /// pairing is left as it is: the DEBUG gates type the code as the answer arrives.
    private func unfoldHome(_ mac: String) {
        typed = !scannerUsable
        editing = false
        withAnimation(reduceMotion ? .easeOut(duration: 0.18) : .spring(duration: 0.3, bounce: 0.1)) {
            adding = false
            homeCard = mac
            addressCard = nil
        }
        titleFocused = true
    }

    /// Cancel, Esc and the escape gesture, on either card: the ask or pairing in flight stops, and
    /// the rows come back.
    private func fold() {
        client.cancelPairing()
        editing = false
        withAnimation(.easeOut(duration: 0.18)) {
            adding = false
            homeCard = nil
            addressCard = nil
        }
        titleFocused = true
    }

    /// The home card's ask ended some other way: nothing left to cancel.
    private func foldHome() {
        editing = false
        withAnimation(.easeOut(duration: 0.18)) { homeCard = nil }
        titleFocused = true
    }

    /// A saved Mac's Add a Local Address card, from its row's or tile's menu: the rows fold away
    /// for it, and any tap ask still in flight stops so its reply cannot replace the card.
    private func unfoldAddress(_ pairing: SavedMacPairing) {
        guard client.localAddressPairing(for: pairing.macID) == pairing else { return }
        client.cancelHomeAsk()
        editing = false
        withAnimation(reduceMotion ? .easeOut(duration: 0.18) : .spring(duration: 0.3, bounce: 0.1)) {
            adding = false
            homeCard = nil
            addressCard = pairing
        }
        titleFocused = true
    }

    /// Cancel, Done, Esc and the escape gesture on the local address card: the rows come back.
    private func foldAddress() {
        editing = false
        withAnimation(.easeOut(duration: 0.18)) { addressCard = nil }
        titleFocused = true
    }

    // MARK: The footer

    /// The Mac requirement and copyable version, with room to wrap on a narrow device.
    private func footer(_ layout: ConnectLayout) -> some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.sm) {
            ViewerAppearancePicker()
            footerDetails
        }
        .frame(width: layout.columnWidth, alignment: .leading)
        .padding(.leading, layout.columnX)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, AppShareDesign.Space.lg)
    }

    private var footerDetails: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                needsMac
                if let version = VersionLabel.shown {
                    Spacer(minLength: 0)
                    VersionLine(label: version, workspace: true).font(.appShare(.caption))
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                needsMac
                if let version = VersionLabel.shown {
                    VersionLine(label: version, workspace: true).font(.appShare(.caption))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .font(.appShare(.footnote))
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private var needsMac: some View {
        Text("Requires AppShare on your Mac.")
            .foregroundStyle(WorkspacePalette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// This app's version and build, "AppShare 0.6.2 (1400)" (VersionLabel), at the bottom of the connect
/// screen's footer and as the Settings panel's last line (Noah, 2026-11-11; docs/version-label-plan.md),
/// in the muted colour, at the size of the text around it (the footnote style both give it). One
/// element for VoiceOver, "AppShare version 0.6.2, build 1400". A long press offers Copy (a context menu:
/// a tap and a scroll pass by), which puts the words shown on the clipboard for a bug report;
/// VoiceOver has it as an action. It wraps rather than truncate, on a screen too narrow for it.
struct VersionLine: View {
    let label: VersionLabel
    var workspace = false

    var body: some View {
        Text(label.text)
            .foregroundStyle(workspace ? WorkspacePalette.textTertiary : Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
            .contextMenu {
                Button("Copy", systemImage: "doc.on.doc", action: copy)
            }
            .accessibilityLabel(label.spoken)
            .accessibilityAction(named: "Copy", copy)
    }

    private func copy() {
        UIPasteboard.general.string = label.text
    }
}

extension VersionLabel {
    /// This app's, from its bundle's Info.plist. DEBUG: `-SillAppVersion <v>` and `-SillAppBuild <b>`
    /// stand in for the bundle's values in the label alone (not the hello), so the harness photographs
    /// a long version or a missing one (an empty value) without another build.
    static let shown: VersionLabel? = {
        var info = Bundle.main.infoDictionary ?? [:]
        #if DEBUG
        if let v = UserDefaults.standard.string(forKey: "SillAppVersion") { info["CFBundleShortVersionString"] = v }
        if let b = UserDefaults.standard.string(forKey: "SillAppBuild") { info["CFBundleVersion"] = b }
        #endif
        return VersionLabel(info: info)
    }()
}

/// The connect screen's column inside the scroll view that sits above its footer. The column sits
/// where it would without a footer: centred in `centreHeight` (the whole height, or the Duo's top
/// half) or, while a field has the keyboard, at the top. A column that would come within `gap` of
/// the footer rises to keep it, but never closer than 16 pt to the top. The content is then exactly
/// the scroll view's height, so nothing scrolls; a column that cannot keep both makes the content
/// taller, with the same 16 pt above it, and scrolls. So at the switch the column neither moves nor
/// jumps: it rises until it is 16 pt from the top, and from there it scrolls.
///
/// The second subview is the footer again, hidden, which only gives the footer's height: the scroll
/// view is `visibleHeight` less that, and its content never learns its container's height. When the
/// footer is left out for the keyboard (`reservesFooter`), the scroll view is the whole
/// `visibleHeight`. In the Duo's laptop pose the scroll view is the room above the fold instead
/// (`scrollHeight`).
private struct ColumnOverFooter: Layout {
    /// The height the column is centred in, from the top.
    let centreHeight: CGFloat
    /// The scroll view and the footer together: the screen's height.
    let visibleHeight: CGFloat
    /// The scroll view's own height when it is not the screen less the footer: the laptop pose's
    /// room above the fold.
    var scrollHeight: CGFloat? = nil
    let gap: CGFloat
    /// A field has the keyboard: the column at the top.
    let atTop: Bool
    /// The footer is shown under the scroll view, so its height comes out of the room. Left out for
    /// the keyboard, the scroll view has all of `visibleHeight`.
    var reservesFooter = true
    /// The least room above the column, however it sits: risen, at the top or scrolling.
    private let topRoom: CGFloat = 16

    /// The scroll view's height: the room above the fold, or what the footer leaves (all of it when
    /// the footer is left out).
    private func scrollRoom(footer: CGSize) -> CGFloat {
        scrollHeight ?? PairingKeyboardRoom.cardRoom(visibleHeight: visibleHeight, footer: footer.height,
                                                     reservesFooter: reservesFooter)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let (column, footer) = sizes(width: proposal.width, subviews) else { return .zero }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? max(column.width, footer.width)
        let room = scrollRoom(footer: footer)
        // A point short of the scroll view while it fits, so no rounding ever lets it scroll.
        return CGSize(width: width, height: fits(column: column.height, room: room) ? max(0, room - 1)
                                                                                   : topRoom + column.height + gap)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let (column, footer) = sizes(width: bounds.width, subviews) else { return }
        let room = scrollRoom(footer: footer)
        let y: CGFloat
        if !fits(column: column.height, room: room) || atTop {
            y = topRoom
        } else {
            let centred = centreHeight / 2 - column.height / 2
            let clear = room - gap - column.height
            y = max(topRoom, min(centred, clear))
        }
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY + y), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: column.height))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: footer.height))
    }

    /// Whether the column keeps the room above it and the gap below without scrolling.
    private func fits(column: CGFloat, room: CGFloat) -> Bool {
        topRoom + column + gap <= room
    }

    /// The column's and the footer's heights at this width, each as tall as it wants.
    private func sizes(width: CGFloat?, _ subviews: Subviews) -> (CGSize, CGSize)? {
        guard subviews.count == 2 else { return nil }
        let proposal = ProposedViewSize(width: width, height: nil)
        return (subviews[0].sizeThatFits(proposal), subviews[1].sizeThatFits(proposal))
    }
}
