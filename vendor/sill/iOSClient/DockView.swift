import SwiftUI
import UIKit
import StreamProtocol

/// A Dock action after the tiles (Full Screen Mirror's Fill/Fit, Keyboard and Settings): the same action
/// as the toolbar's button, so every one stays reachable while the toolbar is out of reach.
struct DockShortcut: Identifiable {
    let id: String
    let symbol: String
    let label: String
    let accessibilityLabel: String
    var on = false
    var enabled = true
    let action: () -> Void
}

/// The Dock's monotonic clock (MirrorDock.swift's `DockPresence` counts in its seconds).
enum DockClock {
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// The Dock's colour roles (design-tokens S5 and C15), each read from a StreamProtocol `AppShareDesign` role.
enum DockInk {
    /// Tile glyphs and a desktop's number: `fg.primary`.
    static var glyph: Color { Color(hex: ViewerTheme.palette.textPrimary) }
    /// A tile at rest: `bg.control`; the current tile or a shortcut that is on: `bg.controlOpen`.
    static var tile: Color { Color(hex: ViewerTheme.palette.bgControl) }
    static var tileOpen: Color { Color(hex: ViewerTheme.palette.bgControlOpen) }
    /// A tile's outline: `border.secondary`; the current tile's ring: `border.brand`.
    static var tileEdge: Color { Color(hex: ViewerTheme.palette.borderSecondary) }
    static var tileRing: Color { Color(hex: ViewerTheme.palette.borderBrand) }
    /// The dot under the current tile or a running app: `fg.brand`.
    static var active: Color { Palette.fgBrand }
    /// The divider between the groups: `border.primary`.
    static var divider: Color { Color(hex: ViewerTheme.palette.borderPrimary) }
    /// The handle's bar: `fg.secondary`.
    static var grip: Color { Palette.fgSecondary }
}

/// The Dock drawn: rounded tiles on the bar's glass, a brand dot under the current tile, a divider
/// between the groups, sideways scrolling when the tiles do not fit. It is an overlay: the caller places
/// it over the bottom of the picture, and every touch on it stays here. The layout follows Marionette's
/// ControlStrip (ideas only, MirrorDock.swift); the look is design-tokens S5.
struct DockBar: View {
    let items: DockItems
    var shortcuts: [DockShortcut] = []
    var icon: (String) -> UIImage? = { _ in nil }
    /// A Mac Dock app's icon, by its catalog id (kind 218).
    var appIcon: (String) -> UIImage? = { _ in nil }
    /// Why the Mac's Dock is empty or partial, shown in the bar when it has no apps to show.
    var note: String? = nil
    /// Tiles (by id) that show their display without control: each carries a gray "View only" badge.
    var viewOnly: Set<String> = []
    let pick: (DockTile) -> Void
    /// A finger on the Dock, its scroll included: it restarts the Dock's 3 s. The Dock's own scroll to its
    /// current tile does not (DockScrollTouch).
    let touched: () -> Void
    /// A finger lifting off the Dock's scroll: always restarts the 3 s, so the Dock hides 3 s after the last finger.
    var lifted: () -> Void = {}

    /// The tile's visual side (design-tokens C15 Dock tile: 48).
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 48
    private let tileRadius = CGFloat(AppShareDesign.Radius.md)
    private let hairline = CGFloat(AppShareDesign.Layout.hairline)
    /// When the Dock last scrolled itself to its current tile.
    @State private var revealedAt: TimeInterval?
    /// A finger on the Dock's scroll view, as iOS 18 and later report it (DockScrollPhase), or as the scroll
    /// view's own pan reports it on iOS 17 (DockScrollPan).
    @State private var fingerOnScroll = false
    /// iOS 17: the scroll view's pan is observed, so `fingerOnScroll` is known there too.
    @State private var panObserved = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    row.background(GeometryReader { geometry in
                        Color.clear.preference(key: DockScroll.self, value: geometry.frame(in: .named("dock")).minX)
                    })
                    .background {
                        if !DockScrollPhase.reported {
                            DockScrollPan(attached: { panObserved = true }) { down in
                                fingerOnScroll = down
                                if down { touched() } else { lifted() }
                            }
                        }
                    }
                }
                .coordinateSpace(.named("dock"))
                .onPreferenceChange(DockScroll.self) { _ in
                    let known = DockScrollPhase.reported || panObserved
                    if DockScrollTouch.counts(finger: known ? fingerOnScroll : nil,
                                              revealedAt: revealedAt, now: DockClock.now) { touched() }
                }
                .modifier(DockScrollPhase(finger: $fingerOnScroll, touched: touched, lifted: lifted))
                .onChange(of: items.current?.id, initial: true) { _, id in
                    guard let id else { return }
                    revealedAt = DockClock.now
                    scroll.scrollTo(id, anchor: .center)
                }
            }
        }
        .background(DockGlass(radius: CGFloat(AppShareDesign.Radius.xl)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Dock")
    }

    private var row: some View {
        HStack(alignment: .top, spacing: 10) {
            if items.leading.isEmpty, let note {
                Text(note)
                    .font(.appShare(.caption))
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(2)
                    .frame(maxWidth: 220, minHeight: side, alignment: .leading)
                    .accessibilityLabel(note)
            }
            ForEach(items.leading) { tile in tileButton(tile) }
            if items.divided { divider }
            ForEach(items.trailing) { tile in tileButton(tile) }
            if !shortcuts.isEmpty, !items.isEmpty { divider }
            ForEach(shortcuts) { shortcut in shortcutButton(shortcut) }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .contentShape(Rectangle())
        .onTapGesture { touched() }
    }

    private var divider: some View {
        Rectangle().fill(DockInk.divider)
            .frame(width: hairline, height: side * 0.8)
            .padding(.top, side * 0.1)
            .accessibilityHidden(true)
    }

    private func tileButton(_ tile: DockTile) -> some View {
        let viewOnly = viewOnly.contains(tile.id)
        return Button { pick(tile) } label: {
            labelled(caption: caption(tile), current: tile.current || tile.running, viewOnly: viewOnly) {
                face(tile)
                    .frame(width: side, height: side)
                    .background(RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
                        .fill(tile.current ? DockInk.tileOpen : DockInk.tile))
                    .overlay(RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
                        .strokeBorder(tile.current ? DockInk.tileRing : DockInk.tileEdge, lineWidth: hairline))
            }
        }
        .buttonStyle(.plain)
        .disabled(!tile.enabled)
        .opacity(tile.enabled || tile.current ? 1 : 0.5)
        .accessibilityLabel(tile.accessibilityLabel)
        .accessibilityValue(viewOnly ? "View only" : "")
        .accessibilityAddTraits(tile.current ? .isSelected : [])
        .id(tile.id)
    }

    private func caption(_ tile: DockTile) -> String? {
        if case .desktop = tile.action { return nil }
        return tile.label
    }

    @ViewBuilder private func face(_ tile: DockTile) -> some View {
        switch tile.action {
        case .desktop:
            Text(tile.label)
                .font(.system(size: side * 0.42, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .foregroundStyle(DockInk.glyph)
        case .display:
            Image(systemName: "display").font(.system(size: side * 0.46)).foregroundStyle(DockInk.glyph)
        case .window:
            AppIcon(image: tile.bundleID.flatMap(icon), name: tile.accessibilityLabel, size: side * 0.78,
                    radius: side * 0.18, fontSize: side * 0.28)
        case .otherApps:
            Image(systemName: "square.grid.2x2").font(.system(size: side * 0.44)).foregroundStyle(DockInk.glyph)
        case .app(let id):
            AppIcon(image: appIcon(id), name: tile.label, size: side * 0.86,
                    radius: side * 0.2, fontSize: side * 0.3)
        }
    }

    private func shortcutButton(_ shortcut: DockShortcut) -> some View {
        Button(action: shortcut.action) {
            labelled(caption: shortcut.label, current: false) {
                Image(systemName: shortcut.symbol)
                    .font(.system(size: side * 0.42))
                    .foregroundStyle(shortcut.on ? Palette.fgBrand : DockInk.glyph)
                    .frame(width: side, height: side)
                    .background(RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
                        .fill(shortcut.on ? DockInk.tileOpen : DockInk.tile))
                    .overlay(RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
                        .strokeBorder(DockInk.tileEdge, lineWidth: hairline))
            }
        }
        .buttonStyle(.plain)
        .disabled(!shortcut.enabled)
        .opacity(shortcut.enabled ? 1 : 0.5)
        .accessibilityLabel(shortcut.accessibilityLabel)
        .accessibilityAddTraits(shortcut.on ? .isSelected : [])
    }

    private func labelled<Face: View>(caption: String?, current: Bool, viewOnly: Bool = false,
                                      @ViewBuilder face: () -> Face) -> some View {
        VStack(spacing: 3) {
            face()
            if let caption {
                Text(caption)
                    .font(.appShare(.barLabel))
                    .foregroundStyle(Palette.barLabel)
                    .lineLimit(1)
                    .frame(maxWidth: side + 22)
            }
            if viewOnly {
                // design-tokens S5: a view-only display pick carries the gray C7 badge; the tile's
                // accessibility value says it, so the badge itself stays silent.
                AppShareBadge("View only").fixedSize().accessibilityHidden(true)
            }
            Circle().fill(DockInk.active).frame(width: 4, height: 4)
                .opacity(current ? 1 : 0)
                .accessibilityHidden(true)
        }
        .frame(minWidth: max(44, side), minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// iOS 18 and later report when a finger is on the Dock's scroll view (tracking or interacting): it going
/// down and lifting count as touches on the Dock, and its scroll in between does. Earlier systems cannot
/// tell; DockScrollTouch then goes by the time since the Dock's own scroll.
private struct DockScrollPhase: ViewModifier {
    @Binding var finger: Bool
    let touched: () -> Void
    let lifted: () -> Void

    static var reported: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase in
                let down = phase == .tracking || phase == .interacting
                guard down != finger else { return }
                finger = down
                if down { touched() } else { lifted() }
            }
        } else {
            content
        }
    }
}

/// iOS 17 has no scroll phases: the Dock's scroll view's own pan tells when a finger goes down and lifts
/// (DockScrollFinger). The Dock's own scroll to its current tile and a fling's coasting after the lift are no pan,
/// so they never count. The probe takes no touch of its own.
private struct DockScrollPan: UIViewRepresentable {
    let attached: () -> Void
    let changed: (Bool) -> Void

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ view: Probe, context: Context) {
        view.attached = attached
        view.changed = changed
    }

    final class Probe: UIView {
        var attached: () -> Void = {}
        var changed: (Bool) -> Void = { _ in }
        private var finger = DockScrollFinger()
        private weak var scrollView: UIScrollView?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attach()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            attach()
        }

        private func attach() {
            guard scrollView == nil, window != nil else { return }
            var view = superview
            while let current = view, !(current is UIScrollView) { view = current.superview }
            guard let found = view as? UIScrollView else { return }
            scrollView = found
            found.panGestureRecognizer.addTarget(self, action: #selector(pan(_:)))
            DispatchQueue.main.async { [attached] in attached() }
        }

        @objc private func pan(_ recognizer: UIPanGestureRecognizer) {
            let event: DockScrollFinger.Event
            switch recognizer.state {
            case .began: event = .began
            case .ended, .cancelled, .failed: event = .ended
            default: return
            }
            switch finger.handle(event) {
            case .restart: changed(finger.down)
            case .touch, .none: break
            }
        }

        deinit { scrollView?.panGestureRecognizer.removeTarget(self, action: nil) }
    }
}

private struct DockScroll: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// The shelf under the tiles and the handle, the stream bar's glass (design-tokens §2.5 Elevation, S5):
/// `bg.surface` at 92 % over the existing material, a hairline `border.secondary` (on video) edge, and no
/// drop shadow on OLED. The shelf takes `radius.xl`; the handle a capsule.
struct DockGlass: View {
    let radius: CGFloat
    /// `bg.surface` at 92 %.
    static let surfaceAlpha = 0.92

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Palette.bar.opacity(Self.surfaceAlpha)))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Palette.edgeOnVideo, lineWidth: CGFloat(AppShareDesign.Layout.hairline)))
    }
}

/// How far the Dock shelf rises to clear the window's bottom safe area (the Home indicator), from where the
/// Dock layer's bottom edge sits in the window: nothing when the layer already stops above that area.
enum DockSafeArea {
    static func clearance(windowInset: CGFloat, windowHeight: CGFloat, layerBottom: CGFloat) -> CGFloat {
        max(0, windowInset - max(0, windowHeight - layerBottom))
    }
}

/// Reports the Dock layer's clearance (DockSafeArea) whenever the layer or its window's safe area moves.
/// The pictures under the Dock ignore the safe area, so SwiftUI's own insets read zero there.
private struct DockSafeAreaProbe: UIViewRepresentable {
    let changed: (CGFloat) -> Void

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ view: Probe, context: Context) { view.changed = changed }

    final class Probe: UIView {
        var changed: (CGFloat) -> Void = { _ in }
        private var last: CGFloat?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }

        private func report() {
            guard let window else { return }
            let value = DockSafeArea.clearance(windowInset: window.safeAreaInsets.bottom,
                                               windowHeight: window.bounds.height,
                                               layerBottom: convert(bounds, to: window).maxY)
            guard value != last else { return }
            last = value
            DispatchQueue.main.async { [changed] in changed(value) }
        }
    }
}

/// The small handle under a hidden Dock: a tap on it, or a swipe upward that starts on it, shows the Dock.
/// It sits above the screen's edge, which stays the system's Home gesture.
struct DockGrip: View {
    let visible: Bool
    let reveal: () -> Void

    var body: some View {
        Capsule().fill(DockInk.grip)
            .frame(width: 36, height: 4)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(DockGlass(radius: CGFloat(AppShareDesign.Radius.full)))
            .frame(width: 88, height: 44)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { drag in
                if DockHandle.reveals(dx: drag.translation.width, dy: drag.translation.height) { reveal() }
            })
            .opacity(visible ? 1 : 0)
            .animation(.easeInOut(duration: 0.25), value: visible)
            .allowsHitTesting(visible)
            .accessibilityElement()
            .accessibilityLabel("Show Dock")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { reveal() }
            .accessibilityHidden(!visible)
    }
}

/// A clear catcher for a place outside the Dock while it is shown: a touch on it only hides the Dock and
/// goes no further. Over an input surface beside the picture (a trackpad) nothing reaches the Mac, as on
/// the picture; behind the content it takes the blank parts of the screen.
struct DockOutsideCatcher: View {
    let tappedOutside: () -> Void

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { _ in tappedOutside() })
            .accessibilityHidden(true)
    }
}

/// The Dock and its handle over the bottom of a picture, with a full-size catcher behind a shown Dock: a
/// tap outside the Dock hides it and goes no further. `tick` keeps the 3 s and the handle's fade.
struct DockLayer: View {
    let items: DockItems
    var shortcuts: [DockShortcut] = []
    var icon: (String) -> UIImage? = { _ in nil }
    var appIcon: (String) -> UIImage? = { _ in nil }
    var note: String? = nil
    /// Tiles (by id) that show their display without control (DockBar.viewOnly).
    var viewOnly: Set<String> = []
    /// Full Screen Mirror (owner, 2026-12-06): a touch on the live picture with the Dock shown goes on to the
    /// picture's own input as it is, and the picture hides the Dock (`DockPresence.tappedOutside`); no catcher
    /// stands in its way. False: a tap outside the Dock only hides it, as in windows mode.
    var passesPictureTouches = false
    @Binding var presence: DockPresence
    @Binding var now: TimeInterval
    let pick: (DockTile) -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    /// How far the shelf rises to clear the bottom safe area (DockSafeArea).
    @State private var bottomClearance: CGFloat = 0

    /// The Dock is there to open while it has tiles or a shortcut that can act (MirrorDock.swift).
    private var offered: Bool { items.offered(shortcutsEnabled: shortcuts.map(\.enabled)) }

    var body: some View {
        ZStack(alignment: .bottom) {
            if presence.shown {
                if !passesPictureTouches {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onEnded { _ in update { $0.tappedOutside(at: $1) } })
                        .accessibilityHidden(true)
                }
                DockBar(items: items, shortcuts: shortcuts, icon: icon, appIcon: appIcon, note: note, viewOnly: viewOnly, pick: { tile in
                    update { $0.picked(at: $1) }
                    pick(tile)
                }, touched: {
                    if presence.wantsDockTouch(at: DockClock.now) { update { $0.touchedDock(at: $1) } }
                }, lifted: {
                    update { $0.touchedDock(at: $1) }
                })
                .padding(.horizontal, 12)
                .padding(.bottom, 10 + bottomClearance)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if offered {
                DockGrip(visible: presence.handleVisible(at: now, assistive: voiceOver)) {
                    update { $0.reveal(at: $1) }
                }
                .padding(.bottom, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background(DockSafeAreaProbe { if bottomClearance != $0 { bottomClearance = $0 } }
            .allowsHitTesting(false).accessibilityHidden(true))
        .animation(.spring(duration: 0.3), value: presence.shown)
        // The handle shows for a few seconds when the Dock comes, so it can be found, then fades.
        .onChange(of: offered, initial: true) { _, offered in
            if offered { update { $0.touchedScreen(at: $1) } } else { update { $0.emptied(at: $1) } }
        }
        .task(id: presence) {
            // Each deadline is applied when it comes and the next one scheduled, even when the model stays
            // the same: the handle's fade only moves `now`. A changed model restarts this task.
            while !Task.isCancelled {
                let start = DockClock.now
                now = start
                guard let next = presence.nextChange(after: start) else { return }
                try? await Task.sleep(nanoseconds: UInt64(max(0.05, next - start) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                presence.tick(at: DockClock.now)
            }
        }
    }

    private func update(_ change: (inout DockPresence, TimeInterval) -> Void) {
        let time = DockClock.now
        change(&presence, time)
        now = time
    }
}
