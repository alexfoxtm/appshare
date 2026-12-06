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

/// The Dock drawn: rounded tiles on a dark translucent bar, a small dot under the current tile, a divider
/// between the groups, sideways scrolling when the tiles do not fit. It is an overlay: the caller places
/// it over the bottom of the picture, and every touch on it stays here. The look follows Marionette's
/// ControlStrip (ideas only, MirrorDock.swift).
struct DockBar: View {
    let items: DockItems
    var shortcuts: [DockShortcut] = []
    var icon: (String) -> UIImage? = { _ in nil }
    /// A Mac Dock app's icon, by its catalog id (kind 218).
    var appIcon: (String) -> UIImage? = { _ in nil }
    /// Why the Mac's Dock is empty or partial, shown in the bar when it has no apps to show.
    var note: String? = nil
    let pick: (DockTile) -> Void
    /// A finger on the Dock, its scroll included: it restarts the Dock's 3 s. The Dock's own scroll to its
    /// current tile does not (DockScrollTouch).
    let touched: () -> Void
    /// A finger lifting off the Dock's scroll: always restarts the 3 s, so the Dock hides 3 s after the last finger.
    var lifted: () -> Void = {}

    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 46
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
        .background(DockGlass(radius: side * 0.5))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Dock")
    }

    private var row: some View {
        HStack(alignment: .top, spacing: 10) {
            if items.leading.isEmpty, let note {
                Text(note)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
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
        Rectangle().fill(Color.white.opacity(0.28))
            .frame(width: 1, height: side * 0.8)
            .padding(.top, side * 0.1)
            .accessibilityHidden(true)
    }

    private func tileButton(_ tile: DockTile) -> some View {
        Button { pick(tile) } label: {
            labelled(caption: caption(tile), current: tile.current || tile.running) {
                face(tile)
                    .frame(width: side, height: side)
                    .background(RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
                        .fill(tile.current ? Color.white.opacity(0.30) : Color.white.opacity(0.13)))
                    .overlay(RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
                        .strokeBorder(Color.white.opacity(tile.current ? 0.45 : 0.10), lineWidth: 1))
            }
        }
        .buttonStyle(.plain)
        .disabled(!tile.enabled)
        .opacity(tile.enabled || tile.current ? 1 : 0.5)
        .accessibilityLabel(tile.accessibilityLabel)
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
                .foregroundStyle(.white)
        case .display:
            Image(systemName: "display").font(.system(size: side * 0.46)).foregroundStyle(.white)
        case .window:
            AppIcon(image: tile.bundleID.flatMap(icon), name: tile.accessibilityLabel, size: side * 0.78,
                    radius: side * 0.18, fontSize: side * 0.28)
        case .otherApps:
            Image(systemName: "square.grid.2x2").font(.system(size: side * 0.44)).foregroundStyle(.white)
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
                    .foregroundStyle(shortcut.on ? Palette.accent : .white)
                    .frame(width: side, height: side)
                    .background(RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
                        .fill(Color.white.opacity(shortcut.on ? 0.30 : 0.13)))
            }
        }
        .buttonStyle(.plain)
        .disabled(!shortcut.enabled)
        .opacity(shortcut.enabled ? 1 : 0.5)
        .accessibilityLabel(shortcut.accessibilityLabel)
        .accessibilityAddTraits(shortcut.on ? .isSelected : [])
    }

    private func labelled<Face: View>(caption: String?, current: Bool, @ViewBuilder face: () -> Face) -> some View {
        VStack(spacing: 3) {
            face()
            if let caption {
                Text(caption)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                    .frame(maxWidth: side + 22)
            }
            Circle().fill(.white).frame(width: 4, height: 4)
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

/// The dark translucent capsule under the tiles and the handle.
struct DockGlass: View {
    let radius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.black.opacity(0.35)))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
    }
}

/// The small handle under a hidden Dock: a tap on it, or a swipe upward that starts on it, shows the Dock.
/// It sits above the screen's edge, which stays the system's Home gesture.
struct DockGrip: View {
    let visible: Bool
    let reveal: () -> Void

    var body: some View {
        Capsule().fill(Color.white.opacity(0.85))
            .frame(width: 36, height: 4)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(DockGlass(radius: 10))
            .environment(\.colorScheme, .dark)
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
    /// Full Screen Mirror (owner, 2026-12-06): a touch on the live picture with the Dock shown goes on to the
    /// picture's own input as it is, and the picture hides the Dock (`DockPresence.tappedOutside`); no catcher
    /// stands in its way. False: a tap outside the Dock only hides it, as in windows mode.
    var passesPictureTouches = false
    @Binding var presence: DockPresence
    @Binding var now: TimeInterval
    let pick: (DockTile) -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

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
                DockBar(items: items, shortcuts: shortcuts, icon: icon, appIcon: appIcon, note: note, pick: { tile in
                    update { $0.picked(at: $1) }
                    pick(tile)
                }, touched: {
                    if presence.wantsDockTouch(at: DockClock.now) { update { $0.touchedDock(at: $1) } }
                }, lifted: {
                    update { $0.touchedDock(at: $1) }
                })
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if offered {
                DockGrip(visible: presence.handleVisible(at: now, assistive: voiceOver)) {
                    update { $0.reveal(at: $1) }
                }
                .padding(.bottom, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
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
