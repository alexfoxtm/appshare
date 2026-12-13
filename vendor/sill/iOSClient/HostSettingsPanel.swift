import SwiftUI
import UIKit
import StreamProtocol
import UniformTypeIdentifiers

/// In-session Settings for the connected Mac and this viewer.
struct HostSettingsPanel: View {
    @ObservedObject var client: StreamClient
    /// Share Microphone, the app's one switch (MicrophoneSwitch; docs/microphone-plan.md).
    @ObservedObject private var microphoneSwitch = MicrophoneSwitch.shared
    /// Done, Esc or ⌘., and the VoiceOver escape gesture.
    let close: () -> Void
    let disconnect: () -> Void
    /// Pair This iPad…: the stream screen puts the panel away and covers the stream with the
    /// pairing overlay.
    var pairThisDevice: () -> Void = {}
    /// Take the Tour: the stream screen puts the panel away and shows the tour of its layout.
    var takeTour: () -> Void = {}
    /// What's New: the same, with What's New's one card (TourPolicy.whatsNewRun).
    let whatsNew: () -> Void
    let tourAvailable: Bool
    /// Full Screen in This iPad (docs/full-screen-plan.md): the stream screen puts the panel away and hides
    /// its controls; nil where the panel shows no such row.
    var fullScreen: FullScreenRow? = nil
    var bottomInset: CGFloat = 0
    @Environment(\.duoFold) private var duoFold
    @Environment(\.layoutDirection) private var layoutDirection

    /// Full Screen's row: whether a hide can start now (FullScreenPolicy.hideAllowed, the panel itself not
    /// counted), whether Sill's window covers the screen (FullScreenPolicy.offered: the footnote says why the
    /// row is dimmed when it does not), and the hide.
    struct FullScreenRow {
        let offered: Bool
        let coversScreen: Bool
        let hide: () -> Void
    }

    @AccessibilityFocusState private var headerFocused: Bool
    /// Two seconds on this connection and still no state: the Mac runs a Sill without settings.
    @State private var olderMac = false
    /// Bumped when Low Power Mode toggles, so the frame rate note is read again.
    @State private var powerState = 0
    /// This device's switch for three-finger gestures (docs/trackpad-gestures-plan.md §8): on unless
    /// turned off, read by `StreamClient.sendGesture` at each gesture, never sent.
    @AppStorage(StreamClient.gesturesKey) private var gesturesOn = true
    /// This device's switch for Reverse Scrolling (issue #143): off unless turned on, read by the
    /// picture's input view and the on-screen trackpad as each scroll begins (`ScrollDirection`), never
    /// sent.
    @AppStorage(PhoneKeyRow.arrowKeysKey) private var arrowKeys = PhoneKeyRow.arrowKeysDefault
    @AppStorage(SoftNewlines.switchKey) private var softNewlines = SoftNewlines.defaultOn
    @AppStorage(PhoneKeyboardLift.switchKey) private var hideThumbnailsWhileTyping = PhoneKeyboardLift.defaultOn
    @AppStorage(StreamZoom.followPointerKey) private var followTrackpadPointer = false
    @AppStorage(TouchHold.key) private var holdThenDrag = TouchHold.defaultOn
    @AppStorage(StreamClient.reverseScrollKey) private var reverseScroll = false
    /// This device's choice of what a two-finger pinch on the picture does, Zoom Picture (false, the
    /// picture) or Zoom on ‹Mac› (true, the Mac's own pinch): Zoom Picture unless chosen, read by the input
    /// view at each touch, never sent. A shared app or window keeps the picture's pinch either way.
    @AppStorage(PinchRouting.zoomOnMacKey) private var pinchZoomsMac = PinchRouting.zoomOnMacDefault
    /// This device's Rotate on ‹Mac› (PinchRouting): off unless turned on, read as each stroke begins and as a
    /// trackpad's turn begins, never sent.
    @AppStorage(PinchRouting.rotateKey) private var rotateOnMac = PinchRouting.rotateDefault
    /// This device's switch for Picture in Picture (#291, docs/picture-in-picture-plan.md): off unless turned
    /// on (`PictureInPicturePolicy.defaultOn`), read by PictureInPictureHub, never sent.
    @AppStorage(StreamClient.pictureInPictureKey) private var pictureInPicture = PictureInPicturePolicy.defaultOn
    @AppStorage(StreamClient.keepInBackgroundKey) private var keepInBackground = false
    /// This device's switch for Larger Picture (docs/larger-picture-plan.md): off unless turned on,
    /// read by the stream screen, never sent.
    @AppStorage(StreamClient.largerPictureKey) private var largerPicture = false
    /// Shake to Show Controls (full screen, docs/full-screen-plan.md): on unless turned off, never sent.
    @AppStorage(FullScreenPolicy.shakeKey) private var shakeShowsControls = true
    /// Record Sound (#284, #303's key): the Mac's sound in the next recording, while it sends it; on unless turned
    /// off, never sent.
    @AppStorage(StreamClient.recordSoundKey) private var recordSound = true
    /// Whether the switch is offered here, the stream screen's say (`largerPictureOffered`): only on an
    /// iPhone without a hinge whose picture it makes larger.
    @Environment(\.largerPictureOffered) private var offersLargerPicture
    /// This device's switch for the clipboard (docs/clipboard-plan.md): off unless turned on, as the
    /// One session's switch starts, read by StreamClient+Clipboard at each decision; a change subscribes
    /// or stops at once.
    @AppStorage(StreamClient.clipboardKey) private var clipboardOn = false
    /// This device's switches for the Apple Pencil (docs/pencil-pressure-plan.md §5.4, PencilSettings):
    /// Pencil Pressure and Tilt, off unless turned on (Noah, 2026-11-18: new behaviour is off unless
    /// turned on), and under it Ignore Fingers While Drawing (on), Smooth Pencil Lines and Brush Outline
    /// While Hovering (both off). Read as each stroke or hover begins, never sent.
    @AppStorage(PencilSettings.pressureKey) private var pencilOn = false
    @AppStorage(PencilSettings.ignoreFingersKey) private var pencilIgnoresFingers = true
    @AppStorage(PencilSettings.smoothingKey) private var pencilSmooths = false
    @AppStorage(PencilSettings.brushOutlineKey) private var pencilOutline = false
    /// This device's hold before a thumbnail's lights (issue #113, ThumbnailHold): 0.5 s unless changed,
    /// read by every bar's thumbnails at once, never sent. Read for its changes; the length through
    /// `ThumbnailHold.seconds(stored:)`, which takes `-Sill.thumbnailHold 0.3`'s string too.
    @AppStorage(ThumbnailHold.key) private var storedThumbnailHold = ThumbnailHold.standard
    private var thumbnailHold: Double {
        _ = storedThumbnailHold
        return ThumbnailHold.seconds(stored: UserDefaults.standard.object(forKey: ThumbnailHold.key))
    }
    /// Paste on ‹Mac› Right Away (paste right away, ClipboardPolicy.pastesOnReceipt): on unless turned
    /// off, read by StreamClient+Clipboard at each receipt, never sent.
    @AppStorage(StreamClient.pasteRightAwayKey) private var pasteRightAway = true
    /// Include Images (the clipboard's generation 2, StreamClient.clipboardImagesOn): off unless turned on,
    /// shown under Paste on ‹Mac› Right Away while the Mac says it takes images; a change subscribes again.
    @AppStorage(StreamClient.clipboardImagesKey) private var clipboardImages = false
    /// VoiceOver is on: it keeps three-finger swipes and taps for itself, so the This iPad group says
    /// its rows do the gestures instead.
    @State private var voiceOver = HostSettingsPanel.voiceOverRunning

    private var mac: String { client.macName.isEmpty ? "the Mac" : client.macName }
    /// DEBUG `-SillSettingsEnd 1`: the rows start scrolled to their end, so a photo of a short
    /// screen shows the last groups (Direct Wireless, Away from home, This iPad, Take the Tour, the version).
    private static var startsAtEnd: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "SillSettingsEnd")
        #else
        return false
        #endif
    }
    /// DEBUG `-SillSettingsScroll gestures`: the rows start scrolled to the This iPad group, so a
    /// photo of a short screen shows its switches and rows, which the footnote under them pushes out
    /// of `-SillSettingsEnd`'s view; `sound`, to the Send Audio row; `mute`, to the Mute row
    /// under it; `reverse`, to Reverse Scrolling's switch, so a photo of the panel in the lower half shows
    /// it and its footnote, which the clipboard's rows above it push out of `gestures`' view there;
    /// `hold`, to Hold to Show Window Controls, the same for its row and footnote.
    /// `clipboard`, to the clipboard's Paste row, so that photo shows it and the group's footnote under
    /// it (the review of #242: `gestures` shows only the two switches above them there).
    /// `pinch`, to Pinch's row, Rotate on ‹Mac› under it, and their footnote (PR #261); `clipboardgroup`,
    /// to the group's first row, Share Clipboard, so a photo shows its switches, Include Images among them.
    /// `pip`, to the Picture in Picture switch, so a photo shows the switch and its footnote (with `-SillPiPSupported 1` on a simulator that
    /// says it has no Picture in Picture).
    /// `keys`, `typing` and `holddrag`, to Keys, Hide Thumbnails While Typing and Hold, Then Drag.
    /// `fullscreen`, to Full Screen's row and its footnote (docs/full-screen-plan.md).
    /// `mic`, to Share Microphone's row and its footnote (docs/microphone-plan.md; `-SillMicCase` sets its state).
    /// `pencil`, to the iPad's Pencil Pressure and Tilt row and the rows under it.
    private static var startsAt: String? {
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "SillSettingsScroll") {
        case "gestures"?: return gesturesGroupID
        case "sound"?: return sendAudioID
        case "mute"?: return muteID
        case "reverse"?: return reverseScrollRowID
        case "hold"?: return thumbnailHoldRowID
        case "clipboard"?: return clipboardRowsID
        case "pinch"?: return pinchRowID
        case "clipboardgroup"?: return clipboardGroupID
        case "pip"?: return pictureInPictureRowID
        case "keys"?: return keysGroupID
        case "typing"?: return hideThumbnailsRowID
        case "holddrag"?: return holdThenDragRowID
        case "fullscreen"?: return fullScreenRowID
        case "mic"?: return microphoneRowID
        case "recording"?: return recordingRowsID
        case "pencil"?: return pencilRowID
        default: return nil
        }
        #else
        return nil
        #endif
    }
    private static let pictureInPictureRowID = "pictureInPicture"
    private static let gesturesGroupID = "thisDevice"
    private static let keysGroupID = "keys"
    private static let hideThumbnailsRowID = "hideThumbnails"
    private static let pencilRowID = "pencil"
    private static let holdThenDragRowID = "holdThenDrag"
    private static let sendAudioID = "sendAudio"
    private static let muteID = "mute"
    private static let reverseScrollRowID = "reverseScroll"
    private static let thumbnailHoldRowID = "thumbnailHold"
    private static let clipboardRowsID = "clipboardPaste"
    private static let pinchRowID = "pinch"
    private static let clipboardGroupID = "clipboardGroup"
    private static let fullScreenRowID = "fullScreen"
    private static let microphoneRowID = "microphone"
    private static let recordingRowsID = "recording"
    /// `UIAccessibility.isVoiceOverRunning`; DEBUG `-SillVoiceOver 1` says it is, for the harness's
    /// photos of the group's VoiceOver footnote.
    static var voiceOverRunning: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "SillVoiceOver") { return true }
        #endif
        return UIAccessibility.isVoiceOverRunning
    }

    /// The rows grow with Dynamic Type to the third accessibility size: the screen has the room the panel
    /// lacked, and each row stacks its control under its words when they need the width. The pinned header
    /// and Disconnect stop at xxLarge, as the panel did, so on a phone on its side they never take the room
    /// the rows scroll in.
    private static let largestRowType = DynamicTypeSize.accessibility3
    private static let largestPinnedType = DynamicTypeSize.xxLarge

    var body: some View {
        GeometryReader { geo in
            // The safe area beside the stream screen, by the sensor housing of an iPhone on its side or the Duo's
            // cover's camera: this reader's own, which follows a turn in the same layout as the scroll views that
            // reach into it (`part`'s `ignoresSafeArea`); leading and trailing, as the layout counts from the
            // leading edge.
            let layout = SettingsPane.Layout(size: geo.size, bottomInset: bottomInset,
                                             leadingInset: geo.safeAreaInsets.leading, trailingInset: geo.safeAreaInsets.trailing,
                                             fold: duoFold, rightToLeft: layoutDirection == .rightToLeft)
            arranged(layout)
                #if DEBUG
                // The console's line for the photo gates: how the pane sits on this screen, at each change.
                .onChange(of: layout.description, initial: true) { _, line in print("settings: " + line) }
                #endif
        }
        // The bars' colour over the whole screen: under the status bar and into the side insets too, as the
        // top bar's runs; the content keeps to the safe area.
        .background(WorkspacePalette.canvas.ignoresSafeArea())
        // C5: a switch's on track is `fg.brand`; plain buttons take the brand too (inline actions).
        .tint(Palette.fgBrand)
        // VoiceOver stays inside while it is open, the escape gesture closes it, and focus starts
        // on the Mac's name.
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
        // Esc on a hardware keyboard closes it, with priority over the text and focus systems, as the
        // tour's and the pairing overlay's do: SwiftUI's `.cancelAction` shortcut on Done (kept for
        // ⌘.) does not ask for priority (docs/hardware-keyboard-plan.md §1).
        .background(EscapeKey(action: close))
        .onAppear { headerFocused = true }
        // A refused change: the control has already gone back to the Mac's value, and the reason
        // is in the footer or the note. The haptic is a no-op on an iPad.
        .sensoryFeedback(.warning, trigger: client.settingsRefusals)
        .onChange(of: client.settingsRefusals) { _, _ in
            AccessibilityNotification.Announcement("\(mac) kept its setting").post()
        }
        .onChange(of: client.settingsProblem) { _, problem in
            if let problem { AccessibilityNotification.Announcement(problem).post() }
        }
        .task(id: client.connectedAt) {
            olderMac = false
            let elapsed = client.connectedAt.map { Date().timeIntervalSince($0) } ?? 0
            if elapsed < 2 { try? await Task.sleep(for: .seconds(2 - elapsed)) }
            if !Task.isCancelled { olderMac = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            powerState += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification).receive(on: RunLoop.main)) { _ in
            voiceOver = Self.voiceOverRunning
        }
    }

    // MARK: The pane's arrangement (SettingsPane.Layout)

    /// The header, the two parts and Disconnect where the layout puts them, in the leading-edge space (so right
    /// to left mirrors them): one column on every screen without a fold to keep to, the header pinned over both
    /// parts and Disconnect under them, as the panel had them; the book pose's column on each page, the header
    /// across both (its words over the leading page's column, Done at the trailing page's column's end), the
    /// Mac's part with Disconnect under it on the leading page and this device's on the trailing one; or the
    /// laptop pose's two pages, the header, the Mac's part and Disconnect above the fold and this device's part
    /// below it. Nothing on the fold's band. Each part is laid out on its page (`page(macScroll)`, the whole
    /// screen in one column) and its scroll view goes on into the safe area beside the screen, so it takes a drag
    /// anywhere on the pane (`macScroll`, `deviceScroll`); the header, the rows and Disconnect keep to their
    /// column inside it (`inColumn`, and the scroll view's content margins).
    @ViewBuilder private func arranged(_ l: SettingsPane.Layout) -> some View {
        let macPage = l.page(l.macScroll), devicePage = l.page(l.deviceScroll)
        let edges = l.systemEdgeEffectHidden
        switch l.arrangement {
        case .oneColumn:
            VStack(spacing: 0) {
                header(words: nil).inColumn(x: l.header.x - macPage.minX, width: l.header.width)
                withDisconnect(footBottom: l.footBottom, column: l.mac, scroll: l.macScroll, page: macPage, systemEdges: edges) {
                    macPart
                    devicePart
                }
            }
            .frame(width: macPage.width, height: macPage.height)
            .paneAt(x: macPage.minX, y: macPage.minY, in: l.size)
        case .twoColumns:
            // The book pose: the header across both pages, each page's scroll view up to the fold's band.
            VStack(spacing: 0) {
                header(words: l.headerWords).inColumn(x: l.header.x - macPage.minX, width: l.header.width)
                HStack(alignment: .top, spacing: devicePage.minX - macPage.maxX) {
                    withDisconnect(footBottom: l.footBottom, column: l.mac, scroll: l.macScroll, page: macPage, systemEdges: edges) {
                        macPart
                    }
                    .frame(width: macPage.width)
                    part(bottom: l.bottom, column: l.device, scroll: l.deviceScroll, systemEdges: edges) { devicePart }
                        .frame(width: devicePage.width)
                }
            }
            .frame(width: devicePage.maxX - macPage.minX, height: l.size.height)
            .paneAt(x: macPage.minX, y: 0, in: l.size)
        case .twoPages:
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    header(words: nil).inColumn(x: l.header.x - macPage.minX, width: l.header.width)
                    withDisconnect(footBottom: l.footBottom, column: l.mac, scroll: l.macScroll, page: macPage, systemEdges: edges) {
                        macPart
                    }
                }
                .frame(width: macPage.width, height: macPage.height)
                .paneAt(x: macPage.minX, y: macPage.minY, in: l.size)
                part(bottom: l.bottom, column: l.device, scroll: l.deviceScroll, systemEdges: edges) { devicePart }
                    .frame(width: devicePage.width, height: devicePage.height)
                    .paneAt(x: devicePage.minX, y: devicePage.minY, in: l.size)
            }
        }
    }

    /// Rows, then Disconnect, in reach either way, as the panel had them: right under the rows while they fit
    /// (an iPad's tall column), else pinned under the rows' scroll view; `footBottom` under it either way
    /// (SettingsPane.Layout's: the home indicator's room at the screen's foot, 12 pt over the laptop pose's
    /// fold), so it never sits in that room or on the fold: the rows fit only if it is left under Disconnect too.
    /// The rows and Disconnect in `column`, on the part's `page`; the rows' scroll view, where they scroll, is
    /// `scroll` (`part`).
    private func withDisconnect<Content: View>(footBottom: CGFloat, column: CGRect, scroll: CGRect, page: CGRect,
                                               systemEdges: SettingsPane.Edges,
                                               @ViewBuilder _ content: () -> Content) -> some View {
        let rows = content()
        let x = column.minX - page.minX
        return ViewThatFits(in: .vertical) {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) { rows }
                    .padding(.top, ScrollEdgeFade.height)
                    .dynamicTypeSize(...Self.largestRowType)
                    .inColumn(x: x, width: column.width)
                foot.inColumn(x: x, width: column.width)
                Spacer(minLength: footBottom)
            }
            VStack(spacing: 0) {
                part(bottom: 0, column: column, scroll: scroll, systemEdges: systemEdges) { rows }
                foot.inColumn(x: x, width: column.width).padding(.bottom, footBottom)
            }
        }
    }

    /// One part's rows in a scroll view of their own, which bounces only where they do not fit. The scroll view
    /// spans `scroll` (SettingsPane.Layout's: the part's page, the whole screen in one column, out to the screen's
    /// edges through the safe area beside it), and the rows keep to `column` inside it, so a drag beside them
    /// scrolls them too (Noah, 2026-11-23: "on iPad in landscape, you have to touch the middle 3rd of the display
    /// to scroll instead of anywhere on the screen"). The pane lays the scroll view out on its page and
    /// `ignoresSafeArea` takes it on to the screen's edge wherever the page meets one: inside, no safe area is
    /// left, so the column's place is measured from `scroll`'s leading edge, as the scroll view's content margins.
    /// Its indicator is at its trailing edge, as in a system list whose rows keep a readable width. `bottom`: the
    /// room kept under the rows where the scroll view reaches the screen's bottom edge (the home indicator's), so
    /// they scroll under it and their last line rests above it. Its edges fade (`ScrollEdgeFade`), so a row cut by
    /// the header, Disconnect or the fold reads as scrolled away; the rows begin under the top's fade. iOS's own
    /// scroll edge effect stays off it at `systemEdges` (SettingsPane.Layout's `systemEdgeEffectHidden`: every
    /// edge), so the fade is the only one it has (`SystemEdgeEffect`).
    private func part<Content: View>(bottom: CGFloat, column: CGRect, scroll: CGRect, systemEdges: SettingsPane.Edges,
                                     @ViewBuilder _ content: () -> Content) -> some View {
        let rows = content()
        // The column as the scroll view's content margins at its sides, not as padding round the rows: the scroll
        // view lays the rows out at the column's width and places them, pixel for pixel as when it was the column's
        // width wherever the column falls on whole points (the book pose, an upright iPhone, the cover); padded,
        // they were drawn a fraction of a pixel off there. Full Screen's footnote breaks "them back." onto a second
        // line at 600 pt either way: its words need a little more than the 572 pt the column leaves them
        // (docs/steps/2026-11-18-settings-pane.md, 2026-11-24).
        let margins = EdgeInsets(top: 0, leading: max(0, column.minX - scroll.minX), bottom: bottom,
                                 trailing: max(0, scroll.maxX - column.maxX))
        return ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { rows }
                    .padding(.top, ScrollEdgeFade.height)
            }
            .scrollIndicatorsFlash(onAppear: true)
            .scrollBounceBehavior(.basedOnSize)
            .modifier(StartAnchor(atEnd: Self.startsAtEnd))
            .contentMargins([.leading, .bottom, .trailing], margins, for: .scrollContent)
            .modifier(SystemEdgeEffect(hidden: systemEdges))
            .modifier(ScrollEdgeFade())
            .modifier(ScrollAreaOutline())
            .ignoresSafeArea(edges: .horizontal)
            .dynamicTypeSize(...Self.largestRowType)
            .onAppear { if let id = Self.startsAt { reader.scrollTo(id, anchor: .top) } }
        }
    }

    // MARK: Header and foot (pinned)

    private func header(words: CGFloat?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRow(words: words)
            // While this window counts or records (#284): Cancel or Stop, pinned under the header in every pose,
            // never a scroll away (set-070-b: the recording branch's top row, in the whole-screen pane's header).
            recordingTopRow
                .padding(.horizontal, SettingsPane.Layout.headerInset)
        }
    }

    private func headerRow(words: CGFloat?) -> some View {
        HStack(alignment: .center, spacing: 12) {
            AppShareFeaturedIcon("gearshape", size: .md)
            VStack(alignment: .leading, spacing: 2) {
                Text("Settings")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Palette.text)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($headerFocused)
                Text(mac)
                    .font(.appShare(.callout))
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                // A locked Mac's lists have no windows while it shows nothing of itself (its LockPolicy,
                // docs/locked-mac-plan.md): why, under the readout, its own element for VoiceOver.
                if let why = client.lockWhy {
                    // The off-console view's own (docs/off-console-plan.md): the picture is this account's, live.
                    Text(client.lockView ? LockedMac.viewPanelLine : LockedMac.line(mac: client.macName, why: why))
                        .font(.footnote)
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: words, alignment: .leading)
            Spacer(minLength: 8)
            // A 44 pt tall tap area (the word alone is about 42×22) without moving the header: the
            // padding and the shape sit inside the label, which is what the button hit-tests, and
            // the layout takes them back outside.
            Button(action: close) {
                Text("Done")
                    .padding(.vertical, 11)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
            }
            .padding(.vertical, -11)
            .padding(.horizontal, -4)
            .font(.body.weight(.semibold))
            // ⌘. (and Esc where SwiftUI gets it first); Esc itself is the panel's EscapeKey.
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, SettingsPane.Layout.headerInset)
        .padding(.top, AppShareDesign.Space.lg)
        .padding(.bottom, 4)
        .dynamicTypeSize(...Self.largestPinnedType)
    }

    /// Disconnect, in Leave's old place of honour: the bar's last slot is Settings now.
    private var foot: some View {
        Button(role: .destructive, action: disconnect) {
            // The header already names the Mac: when a long name leaves no room, "Disconnect"
            // alone says enough (a truncated "Disconnect from…ah's MacBook Pro" read badly).
            ViewThatFits(in: .horizontal) {
                Label("Disconnect from \(mac)", systemImage: "xmark.circle").lineLimit(1)
                Label("Disconnect", systemImage: "xmark.circle").lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // The Settings screen's destructive button: `destructiveSecondary` (C1), confirmed by the stream
        // screen's Disconnect alert as before.
        .buttonStyle(AppShareButtonStyle(.destructiveSecondary, fullWidth: true))
        .accessibilityLabel("Disconnect from \(mac)")
        .padding(.top, 10)
        .dynamicTypeSize(...Self.largestPinnedType)
    }

    // MARK: Middle (scrolls when short)

    @ViewBuilder private var macPart: some View {
        VStack(alignment: .leading, spacing: 0) {
            if client.hostScopedWindow {
                deviceAudio
                deviceClipboard
            } else if let state = client.settings.host, let shown = client.settings.displayed {
                settingsHeading("Mac Streaming")
                if state.softwareEncoder {
                    // Neither a restart nor a return is promised: hosts before 2026-09-25 keep the
                    // software encoder until they relaunch, newer ones go back by themselves.
                    Callout(text: "\(mac)’s hardware encoder is busy or not responding, so for now streams run at up to 60 fps at Standard.")
                }
                if let problem = client.settingsProblem {
                    Callout(text: problem)
                }
                // The link cannot carry the quality (the Mac's own judgement, docs/remote-bundle-plan.md
                // §6.7): what it recommends, with a button that picks it. From an older Mac, which
                // judges nothing, the round-trip test away from home as before.
                if let callout = AwayCopy.callout(link: state.link, away: state.away, mac: mac) {
                    Callout(text: callout.text, button: callout.button.map { b in
                        Callout.Action(title: b.title, spoken: b.spoken) { client.changeSettings(b.change) }
                    })
                } else if AwayCopy.showsRttCallout(away: state.away, remote: remoteRoute != nil, slowLink: client.slowLink) {
                    Callout(text: "The picture is arriving slowly from \(mac). Choose Low quality or Standard resolution.")
                }
                streamRows(shown)
                Footnote(text: streamFooter)
                // Which quality these rows set, away from home or at home.
                if let note = AwayCopy.footnote(state.away, mac: mac, remoteAccessOn: client.macInfo?.remoteAccess == true) {
                    Footnote(text: note, top: 0)
                }
                // Full Screen and Shake to Show Controls, right after Frame Rate and its words (Noah, 2026-11-12).
                if fullScreenPlace == .afterFrameRate { fullScreenRows }
                // As in the Mac's Settings › Streaming: its own group, the Mac's name for it, and
                // what it trades away.
                Rows {
                    Toggle(isOn: binding(shown.prioritizeSpeed) { HostSettingsChange(prioritizeSpeed: $0) }) {
                        RowTitle(title: "Prioritize Encoding Speed", since: client.settings.pendingSince(.prioritizeSpeed))
                    }
                    .rowFrame()
                }
                Footnote(text: "Lower latency when \(mac) is busy, at a softer picture.")
                Rows {
                    let unavailable = !state.virtualDisplayAvailable && !shown.virtualDisplay
                    Toggle(isOn: binding(shown.virtualDisplay) { HostSettingsChange(virtualDisplay: $0) }) {
                        RowTitle(title: "Virtual Display", since: client.settings.pendingSince(.virtualDisplay))
                    }
                    // Off and impossible on this host: disabled, the reason under it. On, it can
                    // always be turned off, as from the Mac's own menu.
                    .disabled(unavailable)
                    .accessibilityHint(state.virtualDisplayNote ?? "")
                    .rowFrame()
                }
                if let note = state.virtualDisplayNote {
                    Footnote(text: note, warning: true)
                } else {
                    Footnote(text: "The window you pick moves onto an invisible display on \(mac) while it streams, so it keeps updating when covered.")
                }
                Footnote(text: "Applies to every device streaming from \(mac). The stream restarts for a moment.")
                // Send Audio (docs/audio-plan.md §7.7): after the closing footer, whose "the stream restarts"
                // is not true of it (the sound has a stream of its own), like Direct Wireless after it. Set
                // from here for every device, as Quality is (Noah, 2026-10-27: the plan's Q8 revised): the
                // Mac saves it and tells every device; an older Mac that refuses it sends it back, with the
                // warning haptic. Why no sound comes, when the Mac says, under it. A beta: a tag after its
                // title ("Send Audio, beta" to VoiceOver) and the footnote's first word; Mute, right under it,
                // this device's own, carries none. A Mac without sound (nil: Sill for Mac 0.5.1 and older)
                // shows the row off and disabled, its footnote saying to update Sill there, as the panel
                // says for what else an older Mac lacks.
                let send = shown.sendAudio
                Rows {
                    Toggle(isOn: binding(send ?? false) { HostSettingsChange(sendAudio: $0) }) {
                        HStack(spacing: 8) {
                            Text("Send Audio").foregroundStyle(Palette.text)
                            BetaTag()
                            PendingSpinner(since: client.settings.pendingSince(.sendAudio))
                        }
                    }
                    .disabled(send == nil)
                    .accessibilityLabel("Send Audio, beta")
                    .accessibilityInputLabels(["Send Audio"])
                    .accessibilityHint(send == nil ? "Update AppShare on \(mac) to use this." : "")
                    .rowFrame()
                    // Mute, right under Send Audio (Noah, 2026-10-27): this device's own (`soundMuted`,
                    // off by default, remembered, never sent), the only control of the Mac's sound on the
                    // device since the bars' Sound button went. For every Mac with sound, Send Audio on
                    // or off, so a device can keep itself silent before any device turns the sound on,
                    // and the row never comes and goes with the switch above it; none for a Mac without
                    // sound, whose Send Audio row says to update it.
                    if client.macHasSound {
                        RowDivider()
                        Toggle(isOn: Binding(get: { client.soundMuted }, set: { client.setSoundMuted($0) })) {
                            Text("Mute").foregroundStyle(Palette.text)
                        }
                        .accessibilityLabel("Mute sound from \(mac)")
                        .accessibilityInputLabels(["Mute", "Mute sound from \(mac)"])
                        .rowFrame()
                        .id(Self.muteID)
                    }
                }
                .id(Self.sendAudioID)
                if send == true, let note = state.audioNote {
                    Footnote(text: note, warning: true)
                }
                Footnote(text: Self.sendAudioFooter(send, muted: client.soundMuted, mac: mac, device: device))
                // Direct Wireless Connection: how devices reach the Mac, not how it streams; after the
                // closing footer, whose "the stream restarts" is not true of it, and last, the least
                // changed row with the longest footer (the compact halves' 259 pt shows the rest
                // first). Disabled away from home (the Mac refuses it from a remote connection) and on
                // a session the Mac says is not paired (it takes it only from a paired device:
                // `takesDirectWireless`, 2026-10-29): off from a directly connected device is
                // allowed, as on the Mac, and its consequence is written beside it. No row for a host
                // without it.
                if let direct = shown.directWireless {
                    let locked = Self.directWirelessLock(remote: remoteRoute != nil, takes: state.takesDirectWireless, mac: mac)
                    Rows {
                        Toggle(isOn: binding(direct) { HostSettingsChange(directWireless: $0) }) {
                            RowTitle(title: "Direct Wireless Connection", since: client.settings.pendingSince(.directWireless))
                        }
                        // A warning about turning it off, so only while the switch shows on and works.
                        .accessibilityHint(locked == nil && client.connectedDirectly && direct ? "Turning this off disconnects this \(device)." : "")
                        // From afar, or unpaired, the Mac refuses it anyway: how devices near the Mac
                        // reach it is the Mac's and its paired devices' to change.
                        .disabled(locked != nil)
                        .rowFrame()
                    }
                    Footnote(text: locked ?? directFooter(on: direct))
                }
                if !state.persistent {
                    Footnote(text: "These settings reset when the Mac host closes.")
                }
                awayFromHome
            } else if olderMac {
                Label("Update AppShare on \(mac) to change these from here.", systemImage: "arrow.down.circle")
                    .font(.body)
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 4)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(Palette.fgSecondary)
                    Text("Loading settings…")
                }
                .font(.appShare(.footnote))
                .foregroundStyle(Palette.textSecondary)
                .frame(maxWidth: .infinity, minHeight: AppShareDesign.MinTarget.ios, alignment: .leading)
                .padding(.horizontal, AppShareDesign.Layout.gutter)
            }
            connectionSettings
        }
    }

    @ViewBuilder private var devicePart: some View {
        // Recording the stream (#284): this device's action, its first rows, in every mode (it keeps only what
        // this device already shows; the Mac's menu says so).
        settingsHeading("Recording")
        recordingRows
        if !client.hostScopedWindow {
            deviceAudio
            if client.hostFileReceiveOffered {
                Button("Send File to Mac…") {
                    close()
                    client.fileSender.pick()
                }
            }
            deviceClipboard
        }
        displaySettings
        ViewerAppearancePicker()
            .padding(.horizontal, AppShareDesign.Layout.gutter)
        inputSettings
        settingsHeading("About")
        tour
            .disabled(!tourAvailable)
        settingsHeading("App Icon")
        if AppIconPicker.offered {
            Rows { AppIconPicker() }
            Footnote(text: "Choose the AppShare icon on this device’s Home Screen.")
        } else {
            Footnote(text: AppIconPicker.unsupported)
        }
        versionLine
    }

    private func settingsHeading(_ title: String) -> some View {
        Text(title)
            .font(.appShare(.footnote))
            .textCase(nil)
            .foregroundStyle(Palette.textSecondary)
            .padding(.horizontal, AppShareDesign.Layout.gutter)
            .padding(.top, AppShareDesign.Space.lg)
            .padding(.bottom, AppShareDesign.Space.sm)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var connectionSettings: some View {
        let state = client.settings.host
        if client.connected {
            settingsHeading("Connection")
            Rows {
                VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
                    if let stream = state?.stream {
                        Text(Self.readout(stream, route: client.route))
                            .accessibilityLabel(Self.spokenReadout(stream, route: client.route))
                        if stream.onVirtualDisplay {
                            Text("On the virtual display").accessibilityHidden(true)
                        }
                    } else if remoteRoute == nil {
                        Text(client.route.map { "Connected · \($0.word)" } ?? "Connected")
                    }
                    if let route = remoteRoute {
                        Text("Connected \(route.phrase) · \(Self.rttText(client.linkStats))")
                    }
                    if let line = AwayCopy.headerLine(state?.away) {
                        Text(line.text).accessibilityLabel(line.spoken)
                    }
                }
                .font(.appShare(.footnote).monospacedDigit())
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AppShareDesign.Layout.gutter)
                .padding(.vertical, AppShareDesign.Space.md)
            }
        }
    }

    /// The last line, after Take the Tour's footnote (Noah, 2026-11-11: "at the bottom of settings";
    /// docs/version-label-plan.md): this app's version and build, "Sill 0.6.2 (1400)" (VersionLine),
    /// in the footnotes' size, colour and inset, the gap between groups above it (the footnote's own)
    /// and below it. In the part that scrolls, so the header and Disconnect stay as they are.
    @ViewBuilder private var versionLine: some View {
        if let label = VersionLabel.shown {
            VersionLine(label: label, workspace: true)
                .font(.appShare(.caption))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AppShareDesign.Layout.gutter)
                .padding(.bottom, 12)
        }
    }

    /// The last group: this device's, not the Mac's, so after everything about the Mac, and there
    /// whatever the Mac is (while settings load, and for a Mac without them). It sends nothing. It
    /// comes after This iPad's gestures and Pencil, under their footnote, so it needs no space of its own above
    /// it even while the Mac's settings load. Take the Tour, then What's New (tour version 3), one
    /// footnote for both.
    @ViewBuilder private var tour: some View {
        Rows {
            tourButton(TourPolicy.takeTourTitle,
                       hint: client.hostScopedWindow ? "Walks through the shared window and session controls."
                                                     : TourPolicy.takeTourHint(device: device),
                       action: takeTour)
            RowDivider()
            tourButton(TourPolicy.whatsNewTitle, hint: TourPolicy.whatsNewHint, action: whatsNew)
        }
        Footnote(text: TourPolicy.takeTourFootnote(device: device))
    }

    private func tourButton(_ title: String, hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .foregroundStyle(WorkspacePalette.textBrand)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(hint)
        .rowFrame()
    }

    /// Full Screen (docs/full-screen-plan.md) and Shake to Show Controls, each with its words under it: the one
    /// way in (a button, not a switch: nothing is remembered, and the interface is shown whenever this row is
    /// seen) and whether a shake brings the controls back. Two groups, a footnote under each, so they never touch.
    @ViewBuilder private var fullScreenRows: some View {
        if let fullScreen {
            Rows {
                Button(action: fullScreen.hide) {
                    HStack(spacing: 10) {
                        Text(FullScreenPolicy.Copy.rowTitle)
                            .foregroundStyle(fullScreen.offered ? WorkspacePalette.textBrand : WorkspacePalette.textDisabled)
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .foregroundStyle(fullScreen.offered ? WorkspacePalette.textBrand : WorkspacePalette.textDisabled)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!fullScreen.offered)
                .accessibilityHint(FullScreenPolicy.Copy.rowHint)
                .rowFrame()
            }
            .id(Self.fullScreenRowID)
            Footnote(text: fullScreen.coversScreen ? FullScreenPolicy.Copy.footnote : FullScreenPolicy.Copy.notOffered)
            Rows {
                Toggle(isOn: $shakeShowsControls) {
                    Text(FullScreenPolicy.Copy.shakeTitle).foregroundStyle(Palette.text)
                }
                .rowFrame()
                .onChange(of: shakeShowsControls) { _, on in
                    client.noteAction()
                    #if DEBUG
                    print("full screen: Shake to Show Controls \(on ? "on" : "off")")
                    #endif
                }
            }
            Footnote(text: FullScreenPolicy.Copy.shakeFootnote(device: device))
        }
    }

    /// Where those rows go: after Frame Rate while the Mac's settings show, in This iPad's group while not.
    private var fullScreenPlace: FullScreenPolicy.RowsPlace {
        FullScreenPolicy.rowsPlace(macSettingsShown: client.settings.host != nil && client.settings.displayed != nil)
    }

    /// Most-changed first, so the compact halves' 259 pt shows Quality, Resolution and Frame Rate
    /// before anything scrolls.
    private func streamRows(_ shown: StreamSettings) -> some View {
        Rows {
            AdaptiveRow(title: "Quality", since: client.settings.pendingSince(.bitrate)) {
                qualityPicker(shown)
            }
            RowDivider()
            AdaptiveRow(title: "Resolution", since: client.settings.pendingSince(.captureScale)) {
                Picker("Resolution", selection: binding(shown.captureScale) { HostSettingsChange(captureScale: $0) }) {
                    Text("Retina").tag(2.0)
                    Text("Standard").tag(1.0)
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            RowDivider()
            AdaptiveRow(title: "Frame Rate", since: client.settings.pendingSince(.maxFPS)) {
                // A Mac-held value such as 90 selects no segment, as on the Mac.
                Picker("Frame Rate", selection: binding(shown.maxFPS) { HostSettingsChange(maxFPS: $0) }) {
                    Text("60 fps").tag(60)
                    Text("120 fps").tag(120)
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
        }
    }

    /// Quality's menu. The row shows the quality's name alone ("Extreme"; "12 Mbps" for a bitrate set by hand on
    /// the Mac) and the menu lists each quality with its rate ("Extreme — 150 Mbps"): with the rate in the row
    /// too, Extreme's did not fit beside the title on an iPhone on its side and the row stacked (Noah,
    /// 2026-11-12: "just showing the Mbps in the menu itself would work to solve this"). A menu's own label can
    /// differ from its choices from iOS 18 on; before that the row shows the whole title, as it did.
    @ViewBuilder private func qualityPicker(_ shown: StreamSettings) -> some View {
        let selection = binding(shown.bitrate) { HostSettingsChange(bitrate: $0) }
        if #available(iOS 18.0, *) {
            Picker("Quality", selection: selection) {
                qualityChoices(shown)
            } currentValueLabel: {
                Text(QualityPreset.name(forBitrate: shown.bitrate))
            }
            .pickerStyle(.menu)
            .tint(Palette.textSecondary)   // the row's trailing value
            .fixedSize()     // one line; the row stacks instead when it does not fit beside the title
        } else {
            Picker("Quality", selection: selection) { qualityChoices(shown) }
                .pickerStyle(.menu)
                .tint(Palette.textSecondary)
                .fixedSize()
        }
    }

    @ViewBuilder private func qualityChoices(_ shown: StreamSettings) -> some View {
        ForEach(QualityPreset.allCases) { Text($0.title).tag($0.rawValue) }
        if QualityPreset(rawValue: shown.bitrate) == nil {
            // Set by hand on the Mac: shown, never offered (the Mac's menu does the same).
            Text(QualityPreset.title(forBitrate: shown.bitrate)).tag(shown.bitrate)
        }
    }

    /// Shows the value the panel displays; moving the control sends that one field. Nothing else
    /// ever sends (not `onChange(of:)`, not a state arriving).
    private func binding<V>(_ value: V, _ change: @escaping (V) -> HostSettingsChange) -> Binding<V> {
        Binding(get: { value }, set: { client.changeSettings(change($0)) })
    }

    // MARK: Away from home

    /// This connection's way in from afar, when it is one.
    private var remoteRoute: RemoteRoute? { client.remoteRoute }

    /// The Mac's last group (docs/remote-access-plan.md §7.11, docs/home-pairing-plan.md §7.6):
    /// whether this device is paired with the Mac and can reach it away from home, from the Mac's
    /// kind 18 (DiscoveryPolicy.awayFromHome). "Paired" for a saved Mac, however it paired; Pair This
    /// iPad… only in an unpaired session: at home over TLS on a Mac that lets any device in (it pairs
    /// at this session's own door, Remote Access on or not), or over a plain door with Remote Access
    /// on (through the remote door, as before). None from an older Mac (no kind 18 on this
    /// connection).
    @ViewBuilder private var awayFromHome: some View {
        if let info = client.macInfo {
            Text("Away from home")
                .font(.appShare(.footnote))
                .textCase(nil)
                .foregroundStyle(Palette.textSecondary)
                .padding(.horizontal, AppShareDesign.Layout.gutter)
                .padding(.top, 6)
                .padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            switch DiscoveryPolicy.awayFromHome(saved: client.macInfoSaved, remoteSession: remoteRoute != nil,
                                                remoteAccess: info.remoteAccess, tlsAtHome: client.sessionAtHomeOverTLS) {
            case .paired(let reach):
                Rows {
                    Label("Paired", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Palette.text)
                        .rowFrame()
                }
                switch reach {
                case .connected:
                    if let r = remoteRoute { Footnote(text: "Connected \(r.phrase).") }
                case .reaches:
                    Footnote(text: "Away from home, AppShare reaches \(mac) \(Self.reach(info)).")
                case .turnOnRemoteAccess:
                    Footnote(text: Self.turnOnRemoteAccess(mac))
                }
            case .pairThisDevice(let atHome):
                Rows {
                    Button(action: pairThisDevice) {
                        Text("Pair This \(device)…")
                            .foregroundStyle(WorkspacePalette.textBrand)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .rowFrame()
                }
                Footnote(text: atHome ? DiscoveryPolicy.HomeCopy.pairThisDeviceAtHome(mac: mac, device: device)
                                      : "Pair once to reach \(mac) through your VPN or the internet. \(mac) shows a code; scan it with this \(device).")
            case .turnOnRemoteAccess:
                Footnote(text: Self.turnOnRemoteAccess(mac))
            }
        }
    }

    /// With Remote Access off on the Mac: how to reach it away from home.
    static func turnOnRemoteAccess(_ mac: String) -> String {
        "To reach \(mac) away from home, turn on Remote Access in AppShare’s Settings on the Mac."
    }

    // MARK: This device

    // MARK: Recording the stream (#284, docs/recording-plan.md)

    /// This iPad's (This iPhone's) first rows: Start Recording (Settings closes for the count over the picture;
    /// Cancel Recording during the count, Stop Recording while it records, both also pinned at the top), Record
    /// Sound (shown while the Mac has sound, dimmed and off while Send Audio is off), and the footnote: what is
    /// recorded, where it goes, what the Mac says. For every Mac, an older one too (it records; the footnote says
    /// its menu won't show it); dimmed, with its hint, while nothing streams. When the whole-screen Settings pane
    /// (#393) landed, these went into its device part and the Stop row into its header (set-070-b).
    @ViewBuilder private var recordingRows: some View {
        let row = client.recordingRow
        let soundRow = RecordingPolicy.soundRow(macHasSound: client.macHasSound, sendAudio: client.settings.displayed?.sendAudio)
        let dimmed: Bool = { if case .startDimmed = row { return true } else { return false } }()
        Rows {
            switch row {
            case .cancel, .stop:
                // Ending it is the row's destructive action: `destructiveSecondary` (C1), whose word takes
                // `text.error` from the shared style.
                Button { recordingTapped(row) } label: {
                    Text(Self.recordingTitle(row)).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(AppShareButtonStyle(.destructiveSecondary, size: .sm, fullWidth: true))
                .rowFrame()
            case .start, .startDimmed:
                Button { recordingTapped(row) } label: {
                    Text(Self.recordingTitle(row))
                        .foregroundStyle(dimmed ? WorkspacePalette.textDisabled : WorkspacePalette.textBrand)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .disabled(dimmed)
                .accessibilityHint(dimmed ? RecordingPolicy.Copy.dimmedHint : "")
                .rowFrame()
            }
            if soundRow != .hidden {
                RowDivider()
                // Dimmed shows off, not its stored value: no sound can be recorded while Send Audio is off.
                Toggle(isOn: soundRow == .dimmed ? .constant(false) : $recordSound) {
                    Text(RecordingPolicy.Copy.recordSound).foregroundStyle(Palette.text)
                }
                .disabled(soundRow == .dimmed)
                .rowFrame()
                .onChange(of: recordSound) { _, _ in client.noteAction() }
            }
        }
        .id(Self.recordingRowsID)
        Footnote(text: (dimmed ? RecordingPolicy.Copy.dimmedHint + " " : "")
                 + RecordingPolicy.Copy.footnote(mac: client.macName.isEmpty ? nil : client.macName, device: device,
                                                 macShowsIt: RecordingPolicy.Copy.macShowsIt(recordings: client.hostRecordings),
                                                 soundRow: soundRow))
    }

    private func recordingTapped(_ row: RecordingPolicy.Row) {
        switch row {
        case .start:
            client.startRecording()
            if case .counting = client.recording.phase { close() }
        case .cancel:
            client.stopRecording(.cancel)
        case .stop:
            client.stopRecording(.stop)
        case .startDimmed:
            break
        }
    }

    static func recordingTitle(_ row: RecordingPolicy.Row) -> String {
        switch row {
        case .start, .startDimmed: return RecordingPolicy.Copy.start
        case .cancel: return RecordingPolicy.Copy.cancel
        case .stop: return RecordingPolicy.Copy.stop
        }
    }

    /// Pinned under the header while this window counts or records: Cancel Recording, or Stop Recording with the
    /// light's words under it ("Recording · 1:42 · 230 MB"); after a recording ends, its note in its place while
    /// the note lasts (Stop tapped here: its "Saved…" right where it was tapped; a Start refused for space: why).
    @ViewBuilder private var recordingTopRow: some View {
        let r = client.recording
        switch r.phase {
        case .counting, .starting, .recording:
            let counting: Bool = { if case .counting = r.phase { return true } else { return false } }()
            let seconds: Double? = r.phase == .recording ? r.seconds ?? 0 : nil
            Button {
                client.stopRecording(counting ? .cancel : .stop)
            } label: {
                HStack(spacing: AppShareDesign.Space.sm) {
                    // The dot and the word take `text.error` from the destructiveSecondary style (C1): the word
                    // beside it, so the hue never carries it alone.
                    Circle().fill(.foreground)
                        .frame(width: AppShareDesign.Space.sm, height: AppShareDesign.Space.sm)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                        Text(counting ? RecordingPolicy.Copy.cancel : RecordingPolicy.Copy.stop)
                            .font(.appShare(.headline))
                        if !counting {
                            let line = RecordingPolicy.Copy.topRow(seconds: seconds, bytes: r.bytes, minutesLeft: r.minutesLeft)
                            if r.minutesLeft == nil {
                                Text(line)
                                    .font(.appShare(.footnote).monospacedDigit())
                                    .foregroundStyle(Palette.textSecondary)
                            } else {
                                // Space running low: a warning badge whose words say so ("… · 4 min left").
                                AppShareBadge(line, tone: .warning, kind: .dot)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, AppShareDesign.Space.xs)
            }
            .buttonStyle(AppShareButtonStyle(.destructiveSecondary, fullWidth: true))
            .accessibilityLabel(counting ? RecordingPolicy.Copy.cancel
                                         : RecordingPolicy.Copy.topRowSpoken(seconds: seconds, bytes: r.bytes, minutesLeft: r.minutesLeft))
            .padding(.bottom, 10)
        case .idle, .finishing:
            if let note = client.recordingNote {
                Footnote(text: note.text, warning: note.warning, top: 0)
            }
        }
    }

    @ViewBuilder private var scopedAudioRows: some View {
        if client.canPlayScopedAudio {
            Rows {
                if client.canUseScopedVoiceChat {
                    let voiceOn = client.scopedVoiceChatOn
                    Button {
                        client.setScopedVoiceChat(!voiceOn)
                    } label: {
                        Text(voiceOn ? "Stop Voice Chat" : "Use This Device for Voice Chat")
                            .foregroundStyle(WorkspacePalette.textBrand)
                    }
                    .accessibilityHint(voiceOn ? "Turns off sharing your microphone and playing audio." :
                        "Shares your microphone with the Mac and plays the shared app’s audio.")
                    .disabled(client.scopedMicrophoneRequest != nil)
                    .rowFrame()
                    RowDivider()
                }
                Toggle(isOn: Binding(get: { client.scopedAudioPlaying }, set: { client.setScopedAudioPlaying($0) })) {
                    Text("Play Shared App Audio").foregroundStyle(Palette.text)
                }
                .rowFrame()
                if client.scopedAudioPlaying {
                    RowDivider()
                    Toggle(isOn: Binding(get: { client.soundMuted }, set: { client.setSoundMuted($0) })) {
                        Text("Mute").foregroundStyle(Palette.text)
                    }
                    .accessibilityLabel("Mute shared app audio")
                    .rowFrame()
                }
            }
            .padding(.bottom, AppShareDesign.Space.sm)
        }
    }

    /// Share Microphone (docs/microphone-plan.md §7, §8; #191's name): this device's microphone as Sill Microphone
    /// on the Mac, a beta. After the clipboard's rows, with the other Share switch, until the whole-screen
    /// Settings (#393) gives it its place in This ‹device›. Shown as MicrophonePolicy.row says: none for a Mac
    /// that cannot take it (the CLI) or a locked one (the header says why); off and dimmed with the Mac's word
    /// while it cannot; "Update Sill" for an older Sill.app. Turning it on asks for the permission the first time;
    /// refused, the switch goes back off and the footnote says so, with Open Settings.
    @ViewBuilder private var microphoneRows: some View {
        if case .shown(let enabled, let footnote) = client.microphoneRow {
            Rows {
                Toggle(isOn: Binding(get: {
                    client.hostScopedWindow ? client.scopedMicrophoneConsent != nil : microphoneSwitch.on || microphoneSwitch.asking
                }, set: { on in
                    if client.hostScopedWindow {
                        client.setScopedMicrophone(on)
                    } else {
                        client.noteAction()
                        microphoneSwitch.set(on)
                    }
                })) {
                    HStack(spacing: 8) {
                        Text(MicrophonePolicy.Copy.rowTitle).foregroundStyle(Palette.text)
                        BetaTag()
                        // While this device's microphone is on: the error dot badge with its word (S6, C7).
                        if client.microphoneOn(microphoneSwitch) {
                            AppShareBadge(MicrophoneSwitch.onBadge, tone: .error, kind: .dot).fixedSize()
                        }
                    }
                }
                .disabled(!enabled || client.hostScopedWindow && (client.scopedMicrophoneGrant == nil || client.scopedMicrophoneRequest != nil))
                .accessibilityLabel("\(MicrophonePolicy.Copy.rowTitle), beta")
                .accessibilityInputLabels([MicrophonePolicy.Copy.rowTitle])
                .accessibilityHint(MicrophonePolicy.Copy.rowSpoken(mac: mac, device: device))
                .rowFrame()
                if microphoneSwitch.permission == .denied {
                    RowDivider()
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    } label: {
                        Label(MicrophonePolicy.Copy.openSettings, systemImage: "mic")
                            .foregroundStyle(WorkspacePalette.textBrand)
                    }
                    .accessibilityLabel("Open Settings for Microphone")
                    .rowFrame()
                } else if microphoneSwitch.permission == .granted {
                    RowDivider()
                    Label("Microphone allowed", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(WorkspacePalette.text)
                        .rowFrame()
                }
            }
            .id(Self.microphoneRowID)
            Footnote(text: footnote)
        }
    }

    @ViewBuilder private var deviceAudio: some View {
        if client.canPlayScopedAudio || showsMicrophoneSetting {
            settingsHeading("Audio & Microphone")
            scopedAudioRows
            if client.canCheckSessionSound {
                Rows {
                    Button("Check Sound", action: client.checkSessionSound).rowFrame()
                    if let result = client.soundCheckResult {
                        RowDivider()
                        Text(result).font(.footnote).foregroundStyle(Palette.text).rowFrame()
                        RowDivider()
                        Button("Copy Diagnostics") {
                            UIPasteboard.general.setItems([[UTType.plainText.identifier: result]], options: [.localOnly: true])
                        }
                        .rowFrame()
                    }
                }
                .padding(.bottom, AppShareDesign.Space.sm)
            }
            microphoneRows
        }
    }

    private var showsMicrophoneSetting: Bool {
        if case .shown = client.microphoneRow { return true }
        return false
    }

    @ViewBuilder private var deviceClipboard: some View {
        if ClipboardPolicy.hostTakes(client.hostClipboard) {
            settingsHeading("Clipboard")
            Rows {
                Toggle(isOn: $clipboardOn) {
                    Text(ClipboardPolicy.Copy.switchTitle).foregroundStyle(Palette.text)
                }
                .rowFrame()
                .onChange(of: clipboardOn) { _, _ in client.clipboardSwitchChanged() }
                if clipboardOn {
                    RowDivider()
                    // Paste right away (2026-10-29): with it on, a Paste's receipt presses ⌘V on the Mac.
                    if !client.hostScopedWindow {
                        Toggle(isOn: $pasteRightAway) {
                            Text(ClipboardPolicy.Copy.rightAwayTitle(mac: mac)).foregroundStyle(Palette.text)
                        }
                        .padding(.vertical, 6)          // a long Mac name takes two lines
                        .rowFrame()
                        RowDivider()
                    }
                    // Include Images (generation 2): only while the Mac says it takes images.
                    if ClipboardPolicy.hostTakesImages(client.hostClipboard) {
                        Toggle(isOn: $clipboardImages) {
                            Text(ClipboardPolicy.Copy.imagesTitle).foregroundStyle(Palette.text)
                        }
                        .rowFrame()
                        .onChange(of: clipboardImages) { _, _ in client.clipboardImagesSwitchChanged() }
                        RowDivider()
                    }
                    ClipboardPasteRow(client: client, title: ClipboardPolicy.Copy.rowTitle(mac: mac))
                        .id(Self.clipboardRowsID)
                }
            }
            .id(Self.clipboardGroupID)
            if clipboardOn, let note = client.clipboardNote {
                Footnote(text: note.text, warning: note.warning, top: 6)
                    .padding(.bottom, -6)
                    .accessibilityHidden(true)      // announced as it came
            }
            Footnote(text: ClipboardPolicy.Copy.footnote(on: clipboardOn, rightAway: !client.hostScopedWindow && pasteRightAway,
                                                         images: ClipboardPolicy.hostTakesImages(client.hostClipboard) ? clipboardImages : nil,
                                                         mac: mac, device: device))
        }
    }

    @ViewBuilder private var displaySettings: some View {
        if !client.hostScopedWindow || fullScreenPlace == .thisDevice && fullScreen != nil || offersLargerPicture {
            settingsHeading("Display")
        }
        // Picture in Picture (#291, docs/picture-in-picture-plan.md): where iOS has it. The group's first row:
        // the newest, and the one the issue names. The hub looks again when it changes.
        if PictureInPicture.supported && !client.hostScopedWindow {
            Rows {
                Toggle(isOn: $pictureInPicture) {
                    Text(PictureInPicturePolicy.Copy.title).foregroundStyle(Palette.text)
                }
                .rowFrame()
                .onChange(of: pictureInPicture) { _, on in
                    client.noteAction()
                    PictureInPictureHub.shared.update()
                    #if DEBUG
                    print("pip: the switch \(on ? "on" : "off")")
                    #endif
                }
            }
            .id(Self.pictureInPictureRowID)
            Footnote(text: PictureInPicturePolicy.Copy.footnote(mac: mac))
        }
        if !client.hostScopedWindow {
            Rows {
                Toggle(isOn: $keepInBackground) {
                    Text("Stay Connected in the Background")
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, AppShareDesign.Space.xs)
                }
                .rowFrame()
                .onChange(of: keepInBackground) { _, _ in client.noteAction() }
            }
            Footnote(text: "\(mac) can keep streaming briefly when you leave AppShare. iOS decides how long the session can stay connected.")
        }
        // Full Screen and Shake to Show Controls here only while the Mac's settings do not show (loading, or a
        // Mac without them): FullScreenPolicy.rowsPlace.
        if fullScreenPlace == .thisDevice { fullScreenRows }
        if offersLargerPicture {
            Rows {
                Toggle(isOn: $largerPicture) {
                    Text("Larger Picture").foregroundStyle(Palette.text)
                }
                .rowFrame()
            }
            Footnote(text: Self.largerPictureFooter)
        }
        if !client.hostScopedWindow, PhoneKeyboardLift.offered(phoneArrangement: DuoLayout.phoneArrangement) {
            Rows {
                Toggle(isOn: $hideThumbnailsWhileTyping) {
                    Text(PhoneKeyboardLift.Copy.title)
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 6)
                }
                .rowFrame()
            }
            .id(Self.hideThumbnailsRowID)
            Footnote(text: PhoneKeyboardLift.Copy.footnote)
        }
        keys
    }

    @ViewBuilder private var inputSettings: some View {
        settingsHeading("Input").id(Self.gesturesGroupID)
        Rows {
            Toggle(isOn: $softNewlines) {
                Text(SoftNewlines.Copy.title)
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .rowFrame()
        }
        Footnote(text: SoftNewlines.Copy.footnote)
        if !client.hostScopedWindow {
            Rows {
                Toggle(isOn: $holdThenDrag) {
                    Text(TouchHold.title).foregroundStyle(Palette.text)
                }
                .rowFrame()
            }
            .id(Self.holdThenDragRowID)
            Footnote(text: TouchHold.footnote)
        }
        Rows {
            Toggle(isOn: $reverseScroll) {
                Text("Reverse Scrolling").foregroundStyle(Palette.text)
            }
            .rowFrame()
        }
        .id(Self.reverseScrollRowID)
        Footnote(text: Self.reverseScrollFooter(device: device))
        Rows {
            Toggle("Follow Trackpad Pointer", isOn: $followTrackpadPointer)
                .foregroundStyle(Palette.text)
                .rowFrame()
        }
        Footnote(text: "Pan a zoomed picture when its trackpad pointer approaches an edge.")

        // How long a thumbnail is held before its window's lights show and it can be dragged (issue #113;
        // Noah, 2026-10-29).
        Rows {
            ThumbnailHoldRow(seconds: thumbnailHold) { storedThumbnailHold = $0 }
        }
        .id(Self.thumbnailHoldRowID)
        Footnote(text: ThumbnailHold.footnote)
        Rows {
            Toggle(isOn: $gesturesOn) {
                Text("Three-Finger Gestures").foregroundStyle(Palette.text)
            }
            .rowFrame()
            if gesturesOn, macTakesGestures {
                ForEach(Self.gestureRows, id: \.gesture) { row in
                    RowDivider()
                    GestureRow(symbol: row.symbol, gesture: row.gesture, action: row.action, does: row.does) {
                        _ = client.sendGesture($0, fingers: 3)
                    }
                }
            }
        }
        Footnote(text: gesturesFooter)
        // Pinch (PinchRouting; issue #260, PR #261 and its review of 2026-11-18): Zoom Picture or Zoom on ‹Mac›, this
        // device's own, never sent, and Rotate on ‹Mac› under it while Zoom on ‹Mac› is. For every Mac: one that cannot
        // take the pinch shows Zoom Picture, dimmed, whatever is stored (the picture zooms there). AppShare: not for a
        // shared app or window, whose pinch stays the picture's zoom.
        if !client.hostScopedWindow {
            Rows {
                AdaptiveRow(title: PinchRouting.title, since: nil) {
                    Picker(PinchRouting.title, selection: Binding(
                        get: { PinchRouting.shownZoomOnMac(stored: pinchZoomsMac, macTakesPinch: macTakesPinch) },
                        set: { pinchZoomsMac = $0 })) {
                        Text(PinchRouting.zoomPictureTitle).tag(false)
                        Text(PinchRouting.zoomOnMacTitle(mac: mac)).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .disabled(!PinchRouting.enabled(macTakesPinch: macTakesPinch))
                }
                if PinchRouting.rotateRowShown(zoomOnMac: pinchZoomsMac, macTakesPinch: macTakesPinch) {
                    RowDivider()
                    Toggle(isOn: $rotateOnMac) {
                        Text(PinchRouting.rotateTitle(mac: mac)).foregroundStyle(Palette.text)
                    }
                    .padding(.vertical, 6)          // a long Mac name takes two lines
                    .rowFrame()
                }
            }
            .id(Self.pinchRowID)
            Footnote(text: PinchRouting.footnote(mac: mac, device: device, macTakesPinch: macTakesPinch)
                     + (PinchRouting.rotateRowShown(zoomOnMac: pinchZoomsMac, macTakesPinch: macTakesPinch) ? " " + PinchRouting.rotateFootnote : ""))
        }
        // The Apple Pencil's switches (an iPad's, #175): after the touch rows. Not for a shared app or window, where
        // the Pencil stays the pointer inside the window's fence (AppShare's app-only list never says `pencil`).
        if !client.hostScopedWindow { pencil }
    }

    /// Keys, this device's key row: on an iPhone, Arrow Keys (#287, PhoneKeyRow), off unless turned on, with
    /// what it does under it (PhoneKeyRow.Copy); nothing on an iPad, whose key row has the arrows. Its own
    /// group under This iPhone, after the gestures and before Take the Tour, where the key row's other
    /// switches are to join it. For every Mac: the row is this device's own, and the Mac sees only its keys.
    @ViewBuilder private var keys: some View {
        if !client.hostScopedWindow, PhoneKeyRow.offered(phoneArrangement: DuoLayout.phoneArrangement) {
            settingsHeading(PhoneKeyRow.Copy.group).id(Self.keysGroupID)
            Rows {
                Toggle(isOn: $arrowKeys) {
                    Text(PhoneKeyRow.Copy.title).foregroundStyle(Palette.text)
                }
                .rowFrame()
            }
            Footnote(text: PhoneKeyRow.Copy.footnote)
        }
    }

    /// The Mac's window list said it takes a two-finger pinch and turn (`WindowList.pinch`).
    private var macTakesPinch: Bool { PinchRouting.macTakes(client.hostPinch) }

    /// Under Send Audio's switch and the Mute row below it (docs/audio-plan.md §7.7): on, that every
    /// device hears it and that Mute silences this one alone; off, what turning it on does, and Mute
    /// the same; either way, that this device is muted while it is; for a Mac without sound (nil), what
    /// to update (no Mute row then). Each starts with "Beta.".
    static func sendAudioFooter(_ send: Bool?, muted: Bool, mac: String, device: String) -> String {
        let mute = " Mute silences it on this \(device) alone; \(mac) keeps sending and playing it."
            + (muted ? " This \(device) is muted." : "")
        switch send {
        case true?:
            return "Beta. Every connected device hears what streams, and \(mac) keeps playing it too." + mute
        case false?:
            return "Beta. Turn this on to hear what streams on every connected device; \(mac) keeps playing it too." + mute
        case nil:
            return "Beta. Update AppShare on \(mac) to hear its sound on this \(device)."
        }
    }

    /// Under Reverse Scrolling's switch: what it turns around, a finger's drag over the picture and two
    /// fingers on the on-screen trackpad, their coast too (`ScrollDirection`); and, on an iPad, that a
    /// trackpad or mouse connected to it keeps the direction iPadOS's own Natural Scrolling gives it
    /// (with the trackpad's and the mouse's settings, under Settings › General), which the switch
    /// leaves alone.
    static func reverseScrollFooter(device: String) -> String {
        "Turns a finger’s drag and the trackpad’s two-finger scroll around."
            + (device == "iPad" ? " A trackpad or mouse connected to the iPad follows its own Natural Scrolling setting." : "")
    }

    /// The Mac's window list said it takes the gestures (`WindowList.gestures`).
    private var macTakesGestures: Bool { (client.hostGestures ?? 0) >= TrackpadGesture.generation }

    /// Under Larger Picture's switch: that it is a window's picture (the Desktop, which Aa never
    /// resizes, keeps the thumbnails: `PhonePortraitLayout.largerPicture(switchOn:streaming:)`), what
    /// it gives up, where windows come from instead, that the Mac fits a window to the taller picture
    /// once Aa sets its text size (or on the virtual display), and that a change applies as the panel
    /// closes (StreamScreen's `largerPictureHeld`).
    static let largerPictureFooter = "Held upright, a window’s picture takes the place of the window thumbnails and reaches down to where the keyboard comes up. The Desktop keeps the thumbnails. Switch windows with Apps: tap an open app again for its next window. To fill the taller picture with a window, set its text size with Aa. A change applies when you close Settings."

    /// This iPad's switches for the Apple Pencil, under the gestures' footnote and in the same group (an
    /// iPhone has no Pencil, so none there; they move into the whole-screen Settings pane with the rest
    /// of This iPad). Pencil Pressure and Tilt off, a Pencil is the mouse, as on a Mac that does not take
    /// a pen; on, with a Mac that takes one, the three under it show, each with its words
    /// (PencilSettings). None reaches the Mac, and a stroke under way keeps the way it began (PenStrokes).
    @ViewBuilder private var pencil: some View {
        if device == "iPad" {
            Rows {
                Toggle(isOn: $pencilOn) {
                    Text(PencilSettings.pressureTitle).foregroundStyle(Palette.text)
                }
                .rowFrame()
            }
            .id(Self.pencilRowID)
            Footnote(text: PencilSettings.pressureFootnote(on: pencilOn, hostPencil: client.hostPencil, mac: mac))
            if PencilSettings(pressure: pencilOn).showsRowsUnder(hostPencil: client.hostPencil) {
                pencilRow(PencilSettings.ignoreFingersTitle, $pencilIgnoresFingers, PencilSettings.ignoreFingersFootnote)
                pencilRow(PencilSettings.smoothingTitle, $pencilSmooths, PencilSettings.smoothingFootnote)
                pencilRow(PencilSettings.brushOutlineTitle, $pencilOutline, PencilSettings.brushOutlineFootnote)
            }
        }
    }

    /// One of the switches under Pencil Pressure and Tilt, with its words.
    @ViewBuilder private func pencilRow(_ title: String, _ isOn: Binding<Bool>, _ words: String) -> some View {
        Rows {
            Toggle(isOn: isOn) {
                Text(title).foregroundStyle(Palette.text)
            }
            .rowFrame()
        }
        Footnote(text: words)
    }

    /// What each gesture does on the Mac, and what the row does as an accessibility action: its one
    /// gesture, or, for the Spaces, one action each way (natural direction: a swipe left brings the
    /// Space on the right). The pinch opens Launchpad on macOS 14 and 15, from the same key.
    private static let gestureRows: [(symbol: String, gesture: String, action: String, does: [GestureRow.Action])] = [
        ("arrow.up", "Swipe Up", "Mission Control", [GestureRow.Action(name: "Mission Control", gesture: .swipeUp)]),
        ("arrow.down", "Swipe Down", "App Exposé", [GestureRow.Action(name: "App Exposé", gesture: .swipeDown)]),
        ("arrow.left.and.right", "Swipe Left or Right", "Spaces", [GestureRow.Action(name: "Space on the Right", gesture: .swipeLeft),
                                                                   GestureRow.Action(name: "Space on the Left", gesture: .swipeRight)]),
        ("arrow.down.right.and.arrow.up.left", "Pinch", "Apps", [GestureRow.Action(name: "Apps", gesture: .pinch)]),
        ("arrow.up.left.and.arrow.down.right", "Spread", "Show Desktop", [GestureRow.Action(name: "Show Desktop", gesture: .spread)]),
    ]

    /// Under the switch: where the gestures go and what they do, or why nothing happens.
    private var gesturesFooter: String {
        guard gesturesOn else { return "Three-finger strokes do nothing while this is off." }
        guard macTakesGestures else { return "Update AppShare on \(mac) to use these." }
        // VoiceOver keeps three-finger swipes and taps for itself, and no touch of them reaches Sill.
        var text = voiceOver ? "VoiceOver keeps three-finger gestures for itself, so the rows above do them on \(mac) instead."
            : "Three fingers on the trackpad or over the stream."
        text += " While a window streams, a gesture shows the Desktop first, and the opposite gesture closes what one opened. \(mac) does these with its own keyboard shortcuts: one turned off in its Keyboard settings does nothing."
        if device == "iPad" { text += " Four-finger swipes and a Magic Keyboard trackpad’s gestures stay with iPadOS." }
        return text
    }

    /// "through Tailscale (mac-mini.tail1234.ts.net)": the first VPN or internet address the Mac
    /// gave; otherwise "through your VPN or the internet".
    static func reach(_ info: MacInfo) -> String {
        guard let a = info.addresses.first(where: { $0.kind == MacAddress.vpn || $0.kind == MacAddress.internet }) else {
            return "through your VPN or the internet"
        }
        if a.kind == MacAddress.internet { return "over the internet (\(a.host))" }
        let name = a.via.isEmpty || a.via.hasPrefix("VPN (") ? "your VPN" : a.via
        return "through \(name) (\(a.host))"
    }

    // MARK: Copy

    /// Under the Mac's name: what actually runs, which confirms a change took effect and shows
    /// what the software encoder caps, then how this device's connection reaches the Mac
    /// ("… · 15 Mbps · Wi-Fi"; StreamClient.route), when its path says (never on a remote session:
    /// its route line says how instead). Whether it runs on the virtual display is a line of its
    /// own (see `header`). A no-break space before each "·" keeps it with the value before it, so a
    /// wrap at larger text never starts a line with one.
    static func readout(_ stream: RunningStream?, route: DiscoveryPolicy.Method? = nil) -> String {
        let values = stream.map { ["\($0.width)×\($0.height)", "\($0.fps)\u{00A0}fps", "\($0.mbps)\u{00A0}Mbps"] } ?? ["Not streaming"]
        return (values + [route?.word].compactMap { $0 }).joined(separator: "\u{00A0}· ")
    }

    /// "48 ms", the last second's median round trip; "–" for a second without a pong.
    static func rttText(_ stats: StreamClient.LinkStats?) -> String {
        stats?.rtt.map { "\($0.median)\u{00A0}ms" } ?? "–"
    }

    /// The readout as VoiceOver says it, ending in how this device reaches the Mac: its link, or
    /// from afar the remote route with the round trip, which wins (a remote session has no link
    /// word; see `header`).
    static func spokenReadout(_ stream: RunningStream?, route: DiscoveryPolicy.Method? = nil, remote: RemoteRoute? = nil,
                              rttMs: Int? = nil) -> String {
        var link = route.map { ", " + spoken($0) } ?? ""
        if let remote {
            link = ", connected \(remote.phrase)" + (rttMs.map { ", \($0) millisecond round trip" } ?? "")
        }
        guard let s = stream else { return "Not streaming" + link }
        return "Streaming \(s.width) by \(s.height), \(s.fps) frames per second, \(s.mbps) megabits per second"
            + (s.onVirtualDisplay ? ", on the virtual display" : "") + link
    }

    /// The route as VoiceOver says it: a sentence's end rather than the bare word.
    private static func spoken(_ route: DiscoveryPolicy.Method) -> String {
        switch route {
        case .wired: return "connected by cable"
        case .wifi: return "connected over Wi-Fi"
        case .direct: return "connected directly"
        }
    }

    /// "iPhone" or "iPad", for copy about this device.
    /// "iPhone" or "iPad", by the idiom the layouts read (`DuoLayout.phoneArrangement`: the device's own, or
    /// DEBUG `-SillIdiom phone|pad`, so one simulator photographs the panel as either says it).
    private var device: String { DuoLayout.phoneArrangement ? "iPhone" : "iPad" }

    /// Why the Direct Wireless Connection switch is disabled, as its footnote says it, or nil while
    /// this device may change it: away from home (`remote`) the Mac refuses it from a remote
    /// connection, and on a session it says is not paired (`takes` false:
    /// `HostSettingsState.takesDirectWireless`) from any device it did not pair.
    static func directWirelessLock(remote: Bool, takes: Bool, mac: String) -> String? {
        if remote { return "Change this on \(mac), or from a device near it." }
        if !takes { return "Change this on \(mac), or from a device paired with it." }
        return nil
    }

    /// Under the Direct Wireless Connection row: what it does and costs, and, while the switch shows
    /// on and this device is connected over it, what turning it off does to this device: the Mac
    /// disconnects every device on peer-to-peer Wi-Fi once its listener has changed (1.5 s), and a
    /// device still connected directly shares no network the Mac is listed on (one that does moves
    /// to it by itself), so it cannot come back until it does. Once the switch shows off (turned
    /// off here or on the Mac, with this connection still up for that moment) the warning is moot.
    private func directFooter(on: Bool) -> String {
        var text = "Lets devices reach \(mac) without a shared Wi\u{2011}Fi network, the way AirDrop does. While it’s on, streaming over Wi\u{2011}Fi can stutter."
        if on, client.connectedDirectly { text += " This \(device) is connected directly: turning this off disconnects it." }
        return text
    }

    /// Under the stream rows: what Quality counts and what its top presets need (the Mac's
    /// Settings › Streaming says the same). A frame rate limit above what this screen shows changes
    /// nothing for it, which is worth saying on a 60 Hz device; away from home this device asks
    /// for 60 fps.
    private var streamFooter: String {
        _ = powerState
        var text = "Quality is per 60 fps; a 120 fps stream gets twice as much. " + QualityPreset.fastLinkNote
        let away = client.awayCapsFrameRate
        let wanted = StreamClient.wantedFPS(remote: away)
        guard wanted < 120 else { return text }
        if away, StreamClient.wantedFPS() > wanted {
            text += " Away from home, this \(device) asks for \(wanted) fps, which halves the data your Mac sends."
        } else if ProcessInfo.processInfo.isLowPowerModeEnabled, StreamClient.screenMaximumFPS() >= 120 {
            text += " Low Power Mode holds this \(device) to \(wanted) fps."
        } else {
            text += " This \(device) shows up to \(wanted) fps."
        }
        return text
    }
}

// MARK: - Rows

/// A group of rows as a card on the canvas (C8): `bg.surface` at `radius.md`, outlined in `border.primary`.
private struct Rows<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        let card = RoundedRectangle(cornerRadius: AppShareDesign.Radius.md, style: .continuous)
        VStack(spacing: 0) { content }
            .background(card.fill(WorkspacePalette.surface))
            .overlay(card.strokeBorder(WorkspacePalette.divider, lineWidth: AppShareDesign.Layout.hairline)
                .allowsHitTesting(false))
    }
}

/// "Beta" after a row's title, for a feature still being tried (Send Audio): small, muted, in a thin
/// capsule, and grows with the text. Hidden from VoiceOver: the row's label says "beta".
private struct BetaTag: View {
    var body: some View {
        AppShareBadge("Beta")
            .fixedSize()
            .accessibilityHidden(true)
    }
}

/// A row's title with the pending spinner beside it.
private struct RowTitle: View {
    let title: String
    let since: Double?
    var body: some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(Palette.text)
            PendingSpinner(since: since)
        }
    }
}

/// A title with its control beside it, or under it when larger text leaves no room beside.
private struct AdaptiveRow<Control: View>: View {
    let title: String
    let since: Double?
    let control: Control
    /// A text size change while the panel is open left the menu picker measured at the old size
    /// (seen going from accessibility sizes back to Large: the row stayed stacked), so the row is
    /// rebuilt, and measured afresh, whenever it changes.
    @Environment(\.dynamicTypeSize) private var typeSize
    init(title: String, since: Double?, @ViewBuilder control: () -> Control) {
        self.title = title; self.since = since; self.control = control()
    }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                label
                Spacer(minLength: 8)
                control
            }
            VStack(alignment: .leading, spacing: 8) {
                label
                control
            }
            .padding(.vertical, 8)
        }
        .id(typeSize)
        .rowFrame()
    }
    /// The control carries the same title for VoiceOver, so this one is not read twice.
    private var label: some View { RowTitle(title: title, since: since).accessibilityHidden(true) }
}

/// One gesture and what it does on the Mac: the words side by side when they fit and stacked when
/// larger text leaves no room, never cut off; one VoiceOver element ("Swipe Up, Mission Control").
/// A touch does nothing here; activated by VoiceOver, Voice Control or Switch Control (which cannot
/// make three-finger strokes, or keep them) it does its gesture: a button for one, a named action
/// each way for the Spaces.
private struct GestureRow: View {
    struct Action { let name: String; let gesture: TrackpadGestures.Gesture }
    let symbol: String
    let gesture: String
    let action: String
    let does: [Action]
    let perform: (TrackpadGestures.Gesture) -> Void
    /// Measured afresh when the text size changes, as `AdaptiveRow` is.
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        if let only = does.first, does.count == 1 {
            row.accessibilityAddTraits(.isButton).accessibilityAction { perform(only.gesture) }
        } else {
            row.accessibilityActions {
                ForEach(does, id: \.name) { item in Button(item.name) { perform(item.gesture) } }
            }
        }
    }
    private var row: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                icon
                Text(gesture).foregroundStyle(Palette.text)
                Spacer(minLength: 8)
                Text(action).foregroundStyle(Palette.textSecondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                icon
                VStack(alignment: .leading, spacing: 2) {
                    Text(gesture).foregroundStyle(Palette.text)
                    Text(action).foregroundStyle(Palette.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 8)
        }
        .id(typeSize)
        .rowFrame()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(gesture), \(action)")
    }
    private var icon: some View {
        Image(systemName: symbol)
            .foregroundStyle(Palette.textSecondary)
            .frame(width: 24)
            .accessibilityHidden(true)
    }
}

/// Hold to Show Window Controls (issue #113; ThumbnailHold): the title, the length beside it ("0.5 s")
/// and the system's stepper, − and + a tenth of a second a press from 0.2 to 2 s (the capsule on iOS 26
/// and later), counting whole tenths so no sum of presses drifts off the grid. The title wraps beside the
/// stepper, as a switch's does, rather than the row stacking: in a panel 340 or 360 pt wide it never fits
/// on one line beside the value and the stepper (two lines there, three at the larger text sizes). It stays
/// beside them only while it has room for three lines with every word whole (`ThumbnailHold.titleLines`):
/// in a narrower panel (a 320 pt iPhone with Display Zoom, an iPad window as narrow as Slide Over) the row
/// stacks, the title over the length and the stepper, as `AdaptiveRow` does; beside them it ran to four
/// lines there, and at the larger text sizes to seven, "Win-dow" and "Con-trols" broken (the review,
/// 2026-10-29).
///
/// For VoiceOver one adjustable element: "Hold to show window controls, 0.5 seconds", a swipe up or down a
/// tenth (`ThumbnailHold.adjusted`). The system's stepper on iOS 27 is two buttons instead, each read with
/// the whole label and the visible "0.5 s" ("…, 0.5 s, Hold to show window controls, Decrement"), which
/// says neither the value in words nor what the row is.
private struct ThumbnailHoldRow: View {
    let seconds: Double
    let set: (Double) -> Void
    /// Measured afresh when the text size changes, as `AdaptiveRow` is.
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        ViewThatFits(in: .horizontal) {
            stepper {
                HStack(spacing: 8) {
                    WrappingTitle {
                        // Never shown: what the title must have room for beside the stepper.
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(ThumbnailHold.titleLines, id: \.self) { Text($0) }
                        }
                        .hidden()
                        title
                    }
                    Spacer(minLength: 8)
                    value
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                title.fixedSize(horizontal: false, vertical: true)
                stepper { value }
            }
            .padding(.vertical, 8)
        }
        .id(typeSize)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ThumbnailHold.spokenTitle)
        .accessibilityValue(ThumbnailHold.spokenValue(seconds))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(ThumbnailHold.adjusted(seconds, up: true))
            case .decrement: set(ThumbnailHold.adjusted(seconds, up: false))
            @unknown default: break
            }
        }
        .padding(.vertical, 4)
        // Never wider than the panel offers it. At the edge of fitting the title beside the stepper, its lines'
        // widths, rounded to the pixel, can come to a third of a point more than the row was offered (the Duo's
        // cover upright at xxLarge: 298.333 pt in 298), and `rowFrame`'s frame, a maximum alone, passes that on:
        // every row of the panel grew by it and the panel's edge moved a pixel past main's (the review,
        // 2026-10-29). With a minimum too, the frame takes what it is offered, whatever the row asks.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .rowFrame()
    }

    private var title: some View { Text(ThumbnailHold.title).foregroundStyle(Palette.text) }

    private var value: some View {
        Text(ThumbnailHold.valueText(seconds))
            .monospacedDigit()
            .foregroundStyle(Palette.textSecondary)
            .fixedSize()
    }

    /// The system's stepper over whole tenths, with its label beside it.
    private func stepper<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Stepper(value: Binding(get: { ThumbnailHold.tenths(seconds) }, set: { set(ThumbnailHold.seconds(tenths: $0)) }),
                in: ThumbnailHold.tenthsRange, label: label)
    }
}

/// A title that wraps in the width it is given, as a Text does (the second view), but whose ideal width,
/// which `ViewThatFits` measures a row by, is the first view's (never shown): the narrowest it may be.
private struct WrappingTitle: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        guard let width = proposal.width else {
            let floor = subviews[0].sizeThatFits(.unspecified).width
            return CGSize(width: floor, height: subviews[1].sizeThatFits(ProposedViewSize(width: floor, height: nil)).height)
        }
        return subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        subviews[0].place(at: bounds.origin, proposal: .zero)
        subviews[1].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// "Paste on ‹Mac›" with the system's Paste button (ClipboardPasteButton): beside it when they fit,
/// under it when larger text leaves no room, as `AdaptiveRow` does. The title is the row's words for
/// VoiceOver; the button reads "Paste" with its hint.
private struct ClipboardPasteRow: View {
    @ObservedObject var client: StreamClient
    let title: String
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(title).foregroundStyle(Palette.text)
                Spacer(minLength: 8)
                ClipboardPasteButton(client: client)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(title).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                ClipboardPasteButton(client: client)
            }
            .padding(.vertical, 8)
        }
        .id(typeSize)
        .rowFrame()
    }
}

/// A hairline between rows, inset like the system's.
private struct RowDivider: View {
    var body: some View {
        Rectangle().fill(WorkspacePalette.divider).frame(height: AppShareDesign.Layout.hairline)
            .padding(.leading, AppShareDesign.Layout.gutter)
    }
}

/// A small spinner shown only once a pick has waited 300 ms for its answer: a quick Mac never
/// makes it flicker.
private struct PendingSpinner: View {
    let since: Double?
    @State private var shown = false
    var body: some View {
        ZStack {
            if shown { ProgressView().controlSize(.small).tint(Palette.fgSecondary) }
        }
        .frame(width: shown ? nil : 0)
        .accessibilityHidden(true)
        .task(id: since) {
            shown = false
            guard let since else { return }
            let wait = 0.3 - (ProcessInfo.processInfo.systemUptime - since)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            if !Task.isCancelled { shown = true }
        }
    }
}

/// A group's footer: small, muted, from the leading edge, with a warning sign for a problem.
/// `top` 0 continues the footer above it.
private struct Footnote: View {
    let text: String
    var warning = false
    var top: CGFloat = 6
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if warning { Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true) }
            Text(text)
        }
        .font(.appShare(.footnote))
        .foregroundStyle(warning ? Palette.text : Palette.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, AppShareDesign.Layout.gutter)
        .padding(.top, top)
        .padding(.bottom, 12)
    }
}

/// Something to know before touching anything: the Mac did not answer, its hardware encoder is
/// down, or the link cannot carry the quality, with a button that picks what the Mac recommends
/// (at least 44 pt tall, like the rows). Above the groups.
private struct Callout: View {
    struct Action {
        let title: String
        let spoken: String
        let perform: () -> Void
    }
    let text: String
    var button: Action? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.text).accessibilityHidden(true)
                Text(text).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if let button {
                Button(action: button.perform) {
                    Text(button.title)
                        .font(.appShare(.footnote).weight(.semibold))
                        .foregroundStyle(WorkspacePalette.textBrand)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: AppShareDesign.Radius.sm, style: .continuous).fill(Palette.control))
                .accessibilityLabel(button.spoken)
            }
        }
        .font(.footnote)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: AppShareDesign.Radius.md, style: .continuous)
            .fill(WorkspacePalette.surface))
        .overlay(RoundedRectangle(cornerRadius: AppShareDesign.Radius.md, style: .continuous)
            .strokeBorder(WorkspacePalette.divider, lineWidth: AppShareDesign.Layout.hairline)
            .allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .padding(.bottom, 10)
    }
}

private extension View {
    /// A row inside a group: at least the 44 pt target tall, inset by the gutter (16 pt), the text rail the
    /// section headers, dividers and footnotes keep to.
    func rowFrame() -> some View {
        frame(maxWidth: .infinity, minHeight: AppShareDesign.MinTarget.ios, alignment: .leading)
            .padding(.horizontal, AppShareDesign.Layout.gutter)
    }

    /// This view with its top-leading corner at (x, y) of the leading-edge space (SettingsPane.Layout's), in a
    /// view the stream screen's size: measured from the leading edge, so right to left mirrors it.
    func paneAt(x: CGFloat, y: CGFloat, in size: CGSize) -> some View {
        padding(.leading, x)
            .padding(.top, y)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    /// This view as wide as a column `x` from its container's leading edge, the container's whole width taken
    /// (SettingsPane.Layout's column on its part's page): the header, Disconnect, and the rows where they fit
    /// without scrolling keep to the column while the part spans its page (the rows that scroll keep to it by
    /// their scroll view's content margins, `part`). From the leading edge, so right to left mirrors it.
    func inColumn(x: CGFloat, width: CGFloat) -> some View {
        frame(width: max(0, width))
            .padding(.leading, max(0, x))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A part's top and bottom edges, where its rows scroll out of sight under the header, Disconnect or the fold:
/// 12 pt over which they fade, so a row cut there reads as scrolled away rather than cut off (the panel cut them
/// sharply). The rows begin 12 pt down and end in a footnote's 12 pt, so at rest nothing shows faded.
private struct ScrollEdgeFade: ViewModifier {
    static let height: CGFloat = 12
    func body(content: Content) -> some View {
        content.mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(0), .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.height)
                Color.black
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.height)
            }
        }
    }
}

/// iOS's own scroll edge effect (iOS 26 and later: a blur that deepens toward an edge the system judges something
/// lies over) kept off a part's scroll view at `hidden` (SettingsPane.Layout's `systemEdgeEffectHidden`: every edge,
/// on every screen), so `ScrollEdgeFade` is its only edge. Nothing of the system's lies over these scroll views; the
/// pane's header and Disconnect sit beside them, not over them. Left on, the system's effect blurred all but the last
/// rows of the 13-inch iPad's sideways harness photos (2026-11-24): turned a quarter round to fill the upright
/// simulator, the scroll view lay along the simulator's own top and bottom edges, and the effect took its whole
/// height for the top's (docs/steps/2026-11-18-settings-pane.md). DEBUG `-SillSettingsSystemEdge 1` leaves it on,
/// as before, for photos of what it does. Before iOS 26 there is no such effect.
private struct SystemEdgeEffect: ViewModifier {
    let hidden: SettingsPane.Edges
    private static var keptForPhotos: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "SillSettingsSystemEdge")
        #else
        return false
        #endif
    }
    private var edges: Edge.Set {
        var set: Edge.Set = []
        if hidden.contains(.top) { set.insert(.top) }
        if hidden.contains(.leading) { set.insert(.leading) }
        if hidden.contains(.bottom) { set.insert(.bottom) }
        if hidden.contains(.trailing) { set.insert(.trailing) }
        return set
    }
    @ViewBuilder func body(content: Content) -> some View {
        if Self.keptForPhotos || hidden.isEmpty {
            content
        } else if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: edges)
        } else {
            content
        }
    }
}

/// DEBUG `-SillSettingsScrollArea 1`: each scroll view's frame drawn, an orange line just inside its edges, so a
/// still photo shows where a drag scrolls the rows (Noah, 2026-11-23: "anywhere on the screen"): the whole screen
/// in one column, out to its edges, and each page around the fold. Where the rows fit there is no scroll view,
/// and no line. Never in a release build.
private struct ScrollAreaOutline: ViewModifier {
    private static var shown: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "SillSettingsScrollArea")
        #else
        return false
        #endif
    }
    @ViewBuilder func body(content: Content) -> some View {
        if Self.shown {
            content.overlay {
                Rectangle().strokeBorder(Palette.text, lineWidth: 2).allowsHitTesting(false).accessibilityHidden(true)
            }
        } else {
            content
        }
    }
}

/// DEBUG `-SillSettingsEnd 1`: each part starts scrolled to its end and stays there as its size or its rows'
/// settle after the first layout (the review of #393: with the initial offset alone an upright iPhone's one column
/// stopped short of Take the Tour's footnote and the version, which the panel's plain anchor, every role, had
/// kept). Rows shorter than their room still sit at its top: iOS 18's initial-offset and size-change roles, not
/// the alignment's; before it the plain anchor, the panel's, only where its rows scrolled.
private struct StartAnchor: ViewModifier {
    let atEnd: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if !atEnd {
            content
        } else if #available(iOS 18.0, *) {
            content
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
        } else {
            content.defaultScrollAnchor(.bottom)
        }
    }
}

/// Whether the Settings panel offers Larger Picture (This iPhone's first switch, or its second after
/// Mute while the Mac has sound): the stream screen's say, true on an iPhone without a hinge whose
/// picture Larger Picture makes larger (`PhonePortraitLayout.offersLargerPicture`); false everywhere
/// else, the iPhone Duo and an iPad included, and on an iPhone that Display Zoom makes 320 pt wide.
private struct LargerPictureOfferedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var largerPictureOffered: Bool {
        get { self[LargerPictureOfferedKey.self] }
        set { self[LargerPictureOfferedKey.self] = newValue }
    }
}
