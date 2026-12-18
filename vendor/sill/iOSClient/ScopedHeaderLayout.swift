import CoreGraphics

/// The scoped window header's horizontal layout (issue #141). On a windowed iPad the leading inset
/// clears the system window buttons; the trailing edge keeps the ordinary 12 pt margin. A narrow
/// window also uses the compact pill so its buttons, Disconnect and the collapse handle included,
/// stay inside the window.
struct ScopedHeaderLayout: Equatable {
    /// The ordinary margin on full screen and on the trailing edge of a windowed header.
    static let minimumInset: CGFloat = 12
    /// The room the system window buttons take over a windowed iPad's leading edge (iOS 26 and later).
    static let windowButtonsInset: CGFloat = 64
    /// Below this window width the pill identity drops its title (existing behaviour).
    static let titleMinimumWindowWidth: CGFloat = 340

    struct Style: Equatable {
        let outerPadding: CGFloat
        let itemSpacing: CGFloat
        let dividerPadding: CGFloat
        let iconSide: CGFloat
        let iconSpacing: CGFloat
        let identityLeading: CGFloat
        let identityTrailing: CGFloat
        let buttonSide: CGFloat
        let collapseSide: CGFloat

        static let regular = Style(outerPadding: 6, itemSpacing: 4, dividerPadding: 4,
                                   iconSide: 28, iconSpacing: 10, identityLeading: 8,
                                   identityTrailing: 4, buttonSide: 42, collapseSide: 36)
        static let compact = Style(outerPadding: 4, itemSpacing: 2, dividerPadding: 2,
                                   iconSide: 22, iconSpacing: 6, identityLeading: 6,
                                   identityTrailing: 2, buttonSide: 36, collapseSide: 32)
    }

    let barWidth: CGFloat
    let leadingInset: CGFloat
    let trailingInset: CGFloat
    let style: Style
    let compact: Bool

    init(barWidth: CGFloat, systemLeadingInset: CGFloat) {
        let leading = max(Self.minimumInset, systemLeadingInset)
        let trailing = Self.minimumInset
        let available = max(0, barWidth - leading - trailing)
        let showsTitle = barWidth >= Self.titleMinimumWindowWidth
        let regularNeeded = Self.streamPillFixedWidth(style: .regular, showsTitle: showsTitle)
        let compact = available < regularNeeded
        self.barWidth = barWidth
        self.leadingInset = leading
        self.trailingInset = trailing
        self.compact = compact
        self.style = compact ? .compact : .regular
    }

    /// The leading inset the scoped header gets: 64 pt over the window buttons on a windowed iPad,
    /// 12 pt otherwise (full screen, phones and the Duo).
    static func leadingInset(windowButtons: Bool) -> CGFloat {
        windowButtons ? windowButtonsInset : minimumInset
    }

    var availableWidth: CGFloat { max(0, barWidth - leadingInset - trailingInset) }
    var showsTitle: Bool { barWidth >= Self.titleMinimumWindowWidth }

    var outerPadding: CGFloat { style.outerPadding }
    var itemSpacing: CGFloat { style.itemSpacing }
    var dividerPadding: CGFloat { style.dividerPadding }
    var iconSide: CGFloat { style.iconSide }
    var iconSpacing: CGFloat { style.iconSpacing }
    var identityLeading: CGFloat { style.identityLeading }
    var identityTrailing: CGFloat { style.identityTrailing }
    var buttonSide: CGFloat { style.buttonSide }
    var collapseSide: CGFloat { style.collapseSide }

    var dividerWidth: CGFloat { 1 + 2 * dividerPadding }
    var identityIconWidth: CGFloat { iconSide + identityLeading + identityTrailing }

    /// The stream pill with no title text (or with the title at zero width). Includes the gap before
    /// the title when the title is shown, since the title view remains in the row.
    var streamPillFixedWidth: CGFloat {
        Self.streamPillFixedWidth(style: style, showsTitle: showsTitle)
    }

    private static func streamPillFixedWidth(style: Style, showsTitle: Bool) -> CGFloat {
        let identity = style.iconSide + style.identityLeading + style.identityTrailing
            + (showsTitle ? style.iconSpacing : 0)
        let divider = 1 + 2 * style.dividerPadding
        return identity + 2 * divider + 4 * style.buttonSide + style.collapseSide
            + 7 * style.itemSpacing + 2 * style.outerPadding
    }

    /// The room the stream pill's title can take without pushing the pill past the trailing margin.
    /// Zero when the title is omitted or no room is left.
    func streamTitleLimit(nameLimit: CGFloat) -> CGFloat {
        guard showsTitle else { return 0 }
        return min(nameLimit, max(0, availableWidth - streamPillFixedWidth))
    }

    /// The picker pill's fixed parts, without its host name.
    var pickerPillFixedWidth: CGFloat {
        let divider = 1 + 2 * dividerPadding
        return 3 * buttonSide + divider + collapseSide + 5 * itemSpacing + 2 * outerPadding
    }

    /// The host name's maximum width in the picker pill, kept inside the window.
    func pickerTitleLimit(nameLimit: CGFloat) -> CGFloat {
        min(nameLimit, max(0, availableWidth - pickerPillFixedWidth))
    }

    /// Where the centered pill sits inside the window: left edge and right edge, for the title at
    /// `titleWidth` points. A pill wider than the content area overflows equally on both sides.
    func streamPillBounds(titleWidth: CGFloat = 0) -> (minX: CGFloat, maxX: CGFloat) {
        let width = streamPillFixedWidth + (showsTitle ? titleWidth : 0)
        let minX = leadingInset + (availableWidth - width) / 2
        return (minX, minX + width)
    }
}
