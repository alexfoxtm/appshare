import Foundation
#if !HIDDEN_PILL_CHECK
import SwiftUI
import StreamProtocol
#endif

/// The Hidden capsule for a minimized or other-Space window in the main list.
///
/// The grid places `HiddenWindowPillSlot` under that row's labels. A single-window app row uses
/// `HiddenWindowPillSlot(appWindows:)`. The capsule does not take the tap, and this file does not
/// choose, raise, or unminimize a window. The row's existing pick still does.
///
/// Porthole's open capsule (1156×112) and tucked handle (154×64) are the stream bar on a 1668×2420
/// portrait iPad. This badge keeps that capsule and its 1 pt edge. It does not reuse those frames:
/// the bar fill would disappear on the list's card, so the fill is the control step.
enum HiddenWindowMarker {
    static let title = "Hidden"
    /// Wire values from `WindowPickerState.Choice`. The check compares these with Switcher.swift.
    static let windowKind = "window"
    static let minimizedDetail = "Minimized"
    static let offscreenDetail = "Off-screen"

    /// A window row. An on-screen window has no detail. A hidden app's detail is "Hidden", and its kind is "app".
    static func shows(kind: String?, detail: String?) -> Bool {
        kind == windowKind && (detail == minimizedDetail || detail == offscreenDetail)
    }

    /// An app row in the main list. Several windows stay a count. The capsule appears on each hidden window after that app opens.
    static func shows(onAppWindows windows: [(kind: String?, detail: String?)]) -> Bool {
        guard windows.count == 1, let only = windows.first else { return false }
        return shows(kind: only.kind, detail: only.detail)
    }
}

#if !HIDDEN_PILL_CHECK
struct HiddenWindowPill: View {
    var body: some View {
        Text(HiddenWindowMarker.title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Palette.text)
            .lineLimit(1)
            .padding(.horizontal, AppShareDesign.Space.sm)
            .padding(.vertical, AppShareDesign.Space.xs)
            .background(Palette.control, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: AppShareDesign.Layout.hairline))
            .fixedSize()
            .allowsHitTesting(false)
            .accessibilityLabel(HiddenWindowMarker.title)
    }
}

/// What the main-list grid shows on a minimized or off-screen row. Empty for every other row.
struct HiddenWindowPillSlot: View {
    private let visible: Bool

    init(_ choice: WindowPickerState.Choice) {
        visible = HiddenWindowMarker.shows(kind: choice.kind, detail: choice.detail)
    }

    init(appWindows: [WindowPickerState.Choice]) {
        visible = HiddenWindowMarker.shows(onAppWindows: appWindows.map { (kind: $0.kind, detail: $0.detail) })
    }

    var body: some View {
        if visible {
            HiddenWindowPill()
        }
    }
}
#endif
