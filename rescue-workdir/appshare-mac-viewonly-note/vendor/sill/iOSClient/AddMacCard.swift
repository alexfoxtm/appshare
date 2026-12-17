import SwiftUI
import StreamProtocol

/// How the connect screen's column sits on this screen (docs/remote-access-plan.md §7.10).
struct ConnectLayout {
    let size: CGSize
    /// The Duo's fold across this screen (iOS 27.1, DuoPosture); `.inferred` before it, and on every
    /// other device, where the rules below are what they were.
    var fold: FoldInfo = .inferred

    var columnWidth: CGFloat {
        let width = leadingPage ?? size.width
        return max(1, min(width - (width >= 700 ? 80 : 36), 680))
    }
    /// The column's leading edge: where the workspace sits centred, or, across the book pose's
    /// fold, centred in the leading page. What widens the column (the side-by-side card) grows
    /// towards the trailing edge, so the title never moves sideways.
    var columnX: CGFloat { DuoPosture.columnX(columnWidth: columnWidth, screenWidth: size.width, fold: fold) }
    /// The card side by side (a short screen): the viewfinder's 260 pt and its words, from the
    /// column's leading edge to 24 pt short of the screen's trailing one, at most 620 pt.
    var sideBySideWidth: CGFloat { max(columnWidth, min(size.width - columnX - 24, 620)) }
    var fitsScannerBesideText: Bool { short && sideBySideWidth >= 500 }
    /// The Duo half-folded upright (the laptop pose): the room above the fold, where the column
    /// lives, so nothing crosses it and the keyboard has the lower half. Before iOS 27.1 the fold
    /// is the middle of a 710×1000-like screen (DuoPosture.crease); open flat there is none.
    var topRoom: CGFloat? { DuoPosture.crease(size, fold)?.top }
    var topHalf: Bool { topRoom != nil }
    /// The laptop pose as the device reports it (iOS 27.1): the room above the fold, all the
    /// connect screen's column has; it scrolls there. Nil elsewhere, the inferred crease included.
    var roomAboveFold: CGFloat? { DuoPosture.roomAboveFold(size, fold) }
    /// The book pose: the leading page's width, which holds what would cross the fold.
    var leadingPage: CGFloat? { DuoPosture.leadingPage(fold) }
    /// Any height under 520 pt (the Duo's outer display on its side, an iPhone in landscape), or a
    /// room above the laptop pose's fold under that (373.5 pt with the status bar): the card goes
    /// side by side.
    var short: Bool { size.height < 520 || (roomAboveFold ?? .infinity) < 520 }
    /// The Duo's outer display upright (500×710) and phones: the column anchors to the top while a
    /// field has the keyboard.
    var compactPortrait: Bool { size.height > size.width && size.width < 600 }
}

/// Add a Mac (docs/remote-access-plan.md §7.7–7.8, §7.10), unfolded in the connect screen's column
/// in place of the rows. Scanning the code on the Mac is the default; Enter Code Instead types its
/// address and 6-digit code. Pairing progress and every error show inline, never in an alert.
///
/// The home card (docs/home-pairing-plan.md §7.5, §7.7–7.8) is the same card for a row whose Mac
/// shows its code because a tap asked (`home`, the row's name): the scanner, or the code alone,
/// both going to the door the ask reached (StreamClient.pairHome, the scanner through `scanned`);
/// one line of words, which is also its collapsed line; every layout rule as above.
struct AddMacCard: View {
    @ObservedObject var client: StreamClient
    let layout: ConnectLayout
    /// The scanner, or the typed path; the connect screen keeps it so the harness can start there.
    @Binding var typed: Bool
    let scannerMode: CodeScanner.Mode
    /// Folds the card back (Cancel, Esc, the VoiceOver escape gesture).
    let close: () -> Void
    /// A field has the keyboard: the column collapses its words to one line.
    @Binding var editing: Bool
    /// The home card's Mac, as its row names it; nil for Add a Mac.
    var home: String? = nil

    @State private var address = ""
    @State private var code = ""
    @FocusState private var focus: Field?
    @Environment(\.dynamicTypeSize) private var typeSize
    enum Field: Hashable { case address, code }

    private var device: String { StreamClient.deviceWord }
    private var working: Bool { if case .working = client.pairing { return true }; if case .paired = client.pairing { return true }; return false }
    private var problem: PairingProblem? { if case .failed(let p) = client.pairing { return p }; return nil }

    var body: some View {
        Group {
            if layout.fitsScannerBesideText && !typeSize.isAccessibilitySize && !typed {
                HStack(alignment: .top, spacing: 16) {
                    CodeScanner(mode: scannerMode, onLink: { client.scanned($0, tapped: $1, overlay: false) },
                                retryNeedsTap: client.scanRetryNeedsTap, mac: home)
                        .frame(width: 260, height: 200)
                    VStack(alignment: .leading, spacing: 8) {
                        sheetHeading
                        words
                        progress
                        links
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    sheetHeading
                    words
                    if typed {
                        fields
                    } else if !working {
                        // Gone while a pairing runs, back after a failure: the new scanner finds the
                        // code still in view, which StreamClient.scanned holds until it is tapped.
                        CodeScanner(mode: scannerMode, onLink: { client.scanned($0, tapped: $1, overlay: false) },
                                    retryNeedsTap: client.scanRetryNeedsTap, mac: home)
                            .frame(height: layout.short ? 200 : 230)
                    }
                    progress
                    links
                }
            }
        }
        .onChange(of: focus) { _, f in editing = f != nil }
        .accessibilityAction(.escape, close)
        .background(EscapeKey(action: close))
    }

    // MARK: Words

    /// Featured icon for this step. Decorative: the title and the prompt carry the words.
    private var sheetHeading: some View {
        AppShareFeaturedIcon(typed ? "keyboard" : "qrcode.viewfinder", size: .md, emphasis: .brand)
    }

    @ViewBuilder private var words: some View {
        if let mac = home {
            // The home card has one line, the same whether or not the code has the keyboard: the
            // Mac shows its code now, and the typed path needs no address.
            Text(typed ? DiscoveryPolicy.HomeCopy.typeCode(mac: mac) : DiscoveryPolicy.HomeCopy.showing(mac: mac, device: device))
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        } else if editing && (layout.compactPortrait || layout.short) {
            Text("Type the address and code from your Mac.")
                .font(.footnote)
                .foregroundStyle(WorkspacePalette.muted)
        } else {
            Text(typed ? "Enter the address and pairing code shown in AppShare on your Mac."
                       : "On your Mac, choose Pair Device… in the AppShare menu, then scan the code.")
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: The typed path

    private var fields: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.md) {
            // The home card dials the door its ask reached: the code alone.
            if home == nil {
                labeledField("Address") {
                    PairingField(prompt: "Local IP address or .local name", label: "Address", text: $address,
                                 keyboard: .URL, submit: .next, focusFromPadding: { focus = .address })
                        .focused($focus, equals: .address)
                        .onSubmit { focus = .code }
                }
                if let problem, problem.field == .address { ProblemLine(text: problem.text) }
            }
            labeledField("Pairing code") {
                AppSharePairingCodeField(text: $code, focus: $focus, focusValue: .code,
                                         error: problem?.field == .code ? problem?.text : nil, working: working)
                    .onSubmit(pair)
            }
        }
        .disabled(working)
    }

    /// Label above the control, 4 pt gap. The field keeps the spoken name, so the visible label is decorative.
    private func labeledField<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
            Text(label)
                .font(.appShare(.callout))
                .foregroundStyle(WorkspacePalette.supporting)
                .accessibilityHidden(true)
            control()
        }
    }

    private func pair() {
        guard !working else { return }
        focus = nil
        if home != nil {
            client.pairHome(code: code)
        } else {
            client.pairTyped(code: code, address: address, overlay: false)
        }
    }

    // MARK: Progress and errors

    @ViewBuilder private var progress: some View {
        switch client.pairing {
        case .working where client.pairingCompare != nil:
            if let comparison = client.pairingCompare {
                PairingCompareView(comparison: comparison, accept: client.acceptComparison, decline: client.declineComparison)
            }
        case .working(let text):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(WorkspacePalette.muted)
                Text(text)
            }
            .font(.footnote)
            .foregroundStyle(WorkspacePalette.muted)
            .frame(minHeight: 24)
            .accessibilityElement(children: .combine)
        case .paired(let name):
            Label("Paired with \(name).", systemImage: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(.primary)
        case .failed(let p) where p.field == .card || !typed:
            ProblemLine(text: p.text)
        default:
            EmptyView()
        }
    }

    // MARK: Links

    /// One row: secondary actions, then Pair trailing on the typed path. Narrow widths stack the same group.
    private var links: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppShareDesign.Space.sm) { linkButtons }
            VStack(spacing: AppShareDesign.Space.sm) { linkButtons }
        }
    }

    @ViewBuilder private var linkButtons: some View {
        pathToggle
        cancelButton
        if typed {
            Button("Pair", action: pair)
                .buttonStyle(AppShareButtonStyle(.primary, size: .lg, fullWidth: true))
                .disabled(working)
                .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private var pathToggle: some View {
        if CodeScanner.isSupported || scannerMode != .live {
            Button(typed ? "Scan Code Instead" : "Enter Code Instead") {
                client.pairing = .idle
                focus = nil
                typed.toggle()
            }
            .buttonStyle(AppShareButtonStyle(.secondary, fullWidth: true))
            .disabled(working)
        }
    }

    private var cancelButton: some View {
        Button("Cancel", action: close)
            .buttonStyle(AppShareButtonStyle(.secondary, fullWidth: true))
            .keyboardShortcut(.cancelAction)
    }
}

private struct WorkspaceAppearanceKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var workspaceAppearance: Bool {
        get { self[WorkspaceAppearanceKey.self] }
        set { self[WorkspaceAppearanceKey.self] = newValue }
    }
}

/// A pairing field in the chooser or over the live viewer.
struct PairingField: View {
    @Environment(\.workspaceAppearance) private var workspace
    let prompt: String
    let label: String
    @Binding var text: String
    var keyboard: UIKeyboardType = .default
    var submit: SubmitLabel = .done
    var focusFromPadding: (() -> Void)? = nil

    var body: some View {
        TextField("", text: $text, prompt: Text(prompt).foregroundColor(workspace ? WorkspacePalette.muted : Palette.muted))
            .font((workspace ? Font.body : .system(size: 15)).monospacedDigit())
            .foregroundStyle(workspace ? Color.primary : Palette.text)
            .textFieldStyle(.plain)
            .keyboardType(keyboard)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(submit)
            .accessibilityLabel(label)
            .padding(.vertical, workspace ? 8 : 0)
            .frame(minHeight: 48)
            .padding(.horizontal, 14)
            .background {
                let surface = RoundedRectangle(cornerRadius: workspace ? AppShareDesign.Layout.controlRadius : 12)
                    .fill(workspace ? WorkspacePalette.control : Palette.control)
                if let focusFromPadding {
                    surface.onTapGesture(perform: focusFromPadding).accessibilityHidden(true)
                } else {
                    surface
                }
            }
            .dynamicTypeSize(...(workspace ? DynamicTypeSize.accessibility5 : .xxLarge))
    }

    /// The number pad on a phone (the Duo's is what the digits are for). On an iPad the number pad
    /// floats as a popover that swallows the next tap outside it, so Pair took two taps (measured
    /// on the simulator): the docked keyboard's numbers and punctuation instead, whose Return
    /// pairs.
    static var codeKeyboard: UIKeyboardType {
        UIDevice.current.userInterfaceIdiom == .pad ? .numbersAndPunctuation : .numberPad
    }
}

/// One native input drives the six cells (3 + 3), so paste, autofill and hardware keys target the whole code.
struct AppSharePairingCodeField<Focus: Hashable>: View {
    @Binding var text: String
    let focus: FocusState<Focus>.Binding
    let focusValue: Focus
    var error: String?
    var working: Bool

    private var phase: AppShareCodeCells.Phase {
        if working { return .verifying }
        if let error { return .error(error) }
        return .entry
    }

    var body: some View {
        AppShareCodeCells(text, length: PairingCode.length, phase: phase, focused: focus.wrappedValue == focusValue)
            .contentShape(Rectangle())
            .onTapGesture { focus.wrappedValue = focusValue }
            .overlay(alignment: .topLeading) {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .keyboardType(PairingField.codeKeyboard)
                    .textContentType(.oneTimeCode)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .foregroundStyle(.clear)
                    .tint(.clear)
                    .accessibilityLabel("Code")
                    .focused(focus, equals: focusValue)
                    .frame(height: AppShareDesign.Component.CodeCell.height)
            }
            .onChange(of: text) { _, typed in
                let digits = AppShareCodeEntry(typed, length: PairingCode.length).code
                if digits != typed { text = digits }
            }
            .disabled(working)
    }
}

/// An inline problem under the field it belongs to. VoiceOver announces it.
struct ProblemLine: View {
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.footnote)
        .foregroundStyle(WorkspacePalette.text)
        .accessibilityElement(children: .combine)
        .onAppear { AccessibilityNotification.Announcement(text).post() }
        .onChange(of: text) { _, t in AccessibilityNotification.Announcement(t).post() }
    }
}

/// Esc on a hardware keyboard, also while a field has the keyboard. The text system may claim a
/// key before any key command sees it, and SwiftUI's `.cancelAction` shortcut does not ask for
/// priority, so while this view is on screen a key command that does sits on the hosting
/// controller, which every responder chain in the window passes through. ⌘. stays with the
/// Cancel buttons' shortcuts (verified in the simulator). XCUITest's Escape never reaches the app on
/// the iPadOS 27 simulator, but a virtual keyboard's does (Tests/keyrig): there this command closed the
/// Settings panel and skipped the tour, with nothing sent to the Mac (docs/hardware-keyboard-plan.md).
/// A real keyboard on a device decides (R12).
struct EscapeKey: UIViewRepresentable {
    let action: () -> Void

    /// An EscapeKey is on screen in `window` (the tour, the pairing overlay, the Settings panel, the Add a
    /// Mac card): Esc pressed there is its, and the stream's input view in that window leaves Esc alone
    /// (InputOverlayView.keyCommands; docs/hardware-keyboard-plan.md §1). Only that window's: each Sill
    /// window has its own responder chain, and a key pressed in one never reaches an EscapeKey's command
    /// in another, so Settings open in a window behind leaves Esc to the stream in front.
    static func onScreen(in window: UIWindow?) -> Bool {
        guard let window else { return false }
        return Anchor.live.contains { $0.window === window }
    }

    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ anchor: Anchor, context: Context) { anchor.action = action }
    static func dismantleUIView(_ anchor: Anchor, coordinator: ()) { anchor.detach() }

    /// A zero-size view that finds its view controller when it joins a window.
    final class Anchor: UIView {
        var action: (() -> Void)?
        /// The anchors on screen in every Sill window, newest last: in one window the pairing overlay
        /// over a card answers first.
        fileprivate static var live: [Anchor] = []
        private weak var host: UIViewController?
        private let command: UIKeyCommand = {
            let command = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [],
                                       action: #selector(UIViewController.sillEscapeKey(_:)))
            command.wantsPriorityOverSystemBehavior = true
            return command
        }()

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }
        required init?(coder: NSCoder) { fatalError("not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() } else { attach() }
        }

        private func attach() {
            guard host == nil else { return }
            var responder: UIResponder? = next
            while let r = responder, !(r is UIViewController) { responder = r.next }
            guard let controller = responder as? UIViewController else { return }
            host = controller
            controller.addKeyCommand(command)
            Self.live.append(self)
        }

        func detach() {
            host?.removeKeyCommand(command)
            host = nil
            Self.live.removeAll { $0 === self }
        }

        /// Esc pressed in `window`: the newest anchor there answers, never one in another Sill window,
        /// whose panel the person is not looking at.
        fileprivate static func fire(in window: UIWindow?) {
            guard let window, let anchor = live.last(where: { $0.window === window }) else {
                #if DEBUG
                print("escape: Esc, and no EscapeKey in its window: nothing")
                #endif
                return
            }
            #if DEBUG
            let elsewhere = live.filter { $0.window !== window }.count
            print("escape: Esc to what is on screen in its window (its EscapeKey), not to the Mac"
                  + (elsewhere == 0 ? "" : "; \(elsewhere) in other windows, left alone"))
            #endif
            anchor.action?()
        }
    }
}

extension UIViewController {
    /// EscapeKey's command: the chain from whichever responder has the keyboard reaches a view
    /// controller in the window where the key was pressed, which hands the key to the newest anchor in
    /// that window.
    @objc fileprivate func sillEscapeKey(_ sender: UIKeyCommand) {
        EscapeKey.Anchor.fire(in: viewIfLoaded?.window)
    }
}

/// A sill://pair link from outside the app, waiting for the person (§7.7): shown in the card's
/// place on the connect screen, or over the stream. Never acted on by itself: a poster or a message
/// could otherwise add a look-alike "Mac" that collects keystrokes.
struct LinkConfirmation: View {
    @Environment(\.workspaceAppearance) private var workspace
    @Environment(\.dynamicTypeSize) private var typeSize
    let link: PairLink
    let pair: () -> Void
    let cancel: () -> Void

    private var at: String { link.addresses.first?.text ?? "its address" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pair with \(link.name) at \(at)?")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(workspace ? Color.primary : Palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text("Only pair with a code your own Mac shows.")
                .font(.footnote)
                .foregroundStyle(workspace ? WorkspacePalette.muted : Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    HStack(spacing: AppShareDesign.Space.lg) { actions }
                }
                VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) { actions }
            }
            .buttonStyle(.plain)
        }
        .accessibilityAction(.escape, cancel)
    }

    @ViewBuilder private var actions: some View {
        Button(action: pair) {
            Text("Pair")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WorkspacePalette.onAction)
                .frame(minWidth: 2 * AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios)
                .padding(.horizontal, AppShareDesign.Space.md)
                .background(WorkspacePalette.action, in: .rect(cornerRadius: AppShareDesign.Layout.controlRadius))
                .contentShape(Rectangle())
        }
        Button(action: cancel) {
            Text("Cancel")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WorkspacePalette.action)
                .frame(minWidth: AppShareDesign.MinTarget.ios, minHeight: AppShareDesign.MinTarget.ios, alignment: .leading)
                .contentShape(Rectangle())
        }
        .keyboardShortcut(.cancelAction)
    }
}
