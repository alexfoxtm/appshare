import SwiftUI
import StreamProtocol

// Surfaces and chrome: card, list row, badge, avatar, tabs and navigation bar. Each is drawn from
// token roles, with the hairline separator the design language calls for.

// MARK: - Card

/// A grouped surface: `bg.surface`, card radius, a hairline outline and one grid-step of padding.
public struct KitCard<Content: View>: View {
    public enum Colors: KitTokenReading {
        public static var fill: KitColorRole { KitTokens.surface }
        public static var border: KitColorRole { KitTokens.borderPrimary }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { [fill, border] }
    }

    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        content
            .padding(AppShareDesign.Space.lg)
            .background(RoundedRectangle(cornerRadius: KitMetrics.Corner.card, style: .continuous)
                .fill(Colors.fill.color))
            .overlay(RoundedRectangle(cornerRadius: KitMetrics.Corner.card, style: .continuous)
                .strokeBorder(Colors.border.color, lineWidth: KitMetrics.hairline))
    }
}

// MARK: - List row

/// A row with a fixed leading icon slot, a title and detail, a fixed trailing accessory slot and a
/// hairline separator. The slots stay even when empty, so rows align down the list.
public struct KitListRow<Accessory: View>: View {
    public enum Colors: KitTokenReading {
        public static var fill: KitColorRole { KitTokens.surface }
        public static var pressed: KitColorRole { KitTokens.pressOverlay }
        public static var icon: KitColorRole { KitTokens.fgSecondary }
        public static var title: KitColorRole { KitTokens.textPrimary }
        public static var detail: KitColorRole { KitTokens.textSecondary }
        public static var separator: KitColorRole { KitTokens.borderPrimary }
        public static var selection: KitColorRole { KitTokens.brandSubtle }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { [fill, pressed, icon, title, detail, separator, selection] }
    }

    private let icon: KitIconKind?
    private let title: String
    private let detail: String?
    private let accessory: Accessory
    private let isSelected: Bool
    private let showsSeparator: Bool
    private let onTap: (() -> Void)?

    public init(_ title: String, detail: String? = nil, icon: KitIconKind? = nil,
                isSelected: Bool = false, showsSeparator: Bool = true,
                onTap: (() -> Void)? = nil,
                @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.detail = detail
        self.icon = icon
        self.isSelected = isSelected
        self.showsSeparator = showsSeparator
        self.onTap = onTap
        self.accessory = accessory()
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: KitMetrics.iconGap) {
                Group {
                    if let icon {
                        KitIcon(icon, size: AppShareDesign.Component.Icon.md, role: Colors.icon)
                    }
                }
                .frame(width: KitMetrics.iconSlot, alignment: .leading)
                VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                    Text(title)
                        .font(KitType.font(.headline))
                        .foregroundStyle(Colors.title.color)
                    if let detail {
                        Text(detail)
                            .font(KitType.font(.callout))
                            .foregroundStyle(Colors.detail.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: KitMetrics.iconGap)
                accessory
                    .frame(minWidth: KitMetrics.accessorySlot, alignment: .trailing)
            }
            .padding(.horizontal, KitMetrics.gutter)
            .frame(minHeight: KitMetrics.rowMinHeight)
            .background(isSelected ? Colors.selection.color : Colors.fill.color)
            .contentShape(Rectangle())
            .onTapGesture { onTap?() }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(onTap == nil ? [] : .isButton)
            if showsSeparator {
                Rectangle()
                    .fill(Colors.separator.color)
                    .frame(height: KitMetrics.hairline)
                    .padding(.leading, KitMetrics.gutter)
            }
        }
    }
}

extension KitListRow where Accessory == EmptyView {
    public init(_ title: String, detail: String? = nil, icon: KitIconKind? = nil,
                isSelected: Bool = false, showsSeparator: Bool = true,
                onTap: (() -> Void)? = nil) {
        self.init(title, detail: detail, icon: icon, isSelected: isSelected,
                  showsSeparator: showsSeparator, onTap: onTap) { EmptyView() }
    }
}

// MARK: - Badge

/// The tone family of a badge. A status tone is only reached through its case, and the badge always
/// carries a word, so hue never stands alone.
public enum KitBadgeTone: String, CaseIterable, Sendable {
    case gray, brand, success, warning, error

    public struct Swatch: Equatable, Sendable {
        public let fill: KitColorRole
        public let border: KitColorRole
        public let label: KitColorRole
        public let mark: KitColorRole
    }

    public var swatch: Swatch {
        switch self {
        case .gray:
            return Swatch(fill: KitTokens.control, border: KitTokens.borderPrimary,
                          label: KitTokens.textSecondary, mark: KitTokens.grayMark)
        case .brand:
            return Swatch(fill: KitTokens.brandSubtle, border: KitTokens.borderBrand,
                          label: KitTokens.brandLabel, mark: KitTokens.brandMark)
        case .success:
            return Swatch(fill: KitTokens.successSubtle, border: KitTokens.successBorder,
                          label: KitTokens.successLabel, mark: KitTokens.successMark)
        case .warning:
            return Swatch(fill: KitTokens.warningSubtle, border: KitTokens.warningBorder,
                          label: KitTokens.warningLabel, mark: KitTokens.warningMark)
        case .error:
            return Swatch(fill: KitTokens.errorSubtle, border: KitTokens.errorBorder,
                          label: KitTokens.errorLabel, mark: KitTokens.errorMark)
        }
    }
}

/// A pill with a word: Live, View only, Paired, Signed in, Offline, Update, a count.
public struct KitBadge: View {
    public enum Kind: Equatable, Sendable {
        case pill
        /// A leading dot in the tone's mark step.
        case dot
        /// A leading drawn glyph.
        case icon(KitIconKind)
    }

    public enum Size: String, Sendable { case sm, md }

    public enum Colors: KitTokenReading {
        public static var mark: KitColorRole { KitTokens.grayMark }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { KitBadgeTone.allCases.flatMap {
            [$0.swatch.fill, $0.swatch.border, $0.swatch.label, $0.swatch.mark]
        } }
    }

    private let label: String
    private let tone: KitBadgeTone
    private let kind: Kind
    private let size: Size

    public init(_ label: String, tone: KitBadgeTone = .gray, kind: Kind = .pill, size: Size = .sm) {
        self.label = label
        self.tone = tone
        self.kind = kind
        self.size = size
    }

    public var body: some View {
        let swatch = tone.swatch
        HStack(spacing: AppShareDesign.Space.xs) {
            switch kind {
            case .pill:
                EmptyView()
            case .dot:
                Circle()
                    .fill(swatch.mark.color)
                    .frame(width: AppShareDesign.Component.Badge.dot,
                           height: AppShareDesign.Component.Badge.dot)
            case .icon(let kind):
                KitIcon(kind, size: AppShareDesign.Component.Badge.glyph, role: swatch.mark)
            }
            Text(label)
                .font(KitType.font(.caption).weight(.medium))
        }
        .foregroundStyle(swatch.label.color)
        .padding(.horizontal, AppShareDesign.Component.Badge.padX)
        .frame(minHeight: size == .sm ? AppShareDesign.Component.Badge.sm : AppShareDesign.Component.Badge.md)
        .background(Capsule().fill(swatch.fill.color))
        .overlay(Capsule().strokeBorder(swatch.border.color, lineWidth: KitMetrics.hairline))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

// MARK: - Avatar

/// A round identity mark: initials, or a drawn person glyph.
public struct KitAvatar: View {
    public enum Size: String, CaseIterable, Sendable {
        case sm, md, lg

        public var diameter: Double {
            switch self {
            case .sm: return AppShareDesign.Component.FeaturedIcon.sm
            case .md: return AppShareDesign.Component.FeaturedIcon.md
            case .lg: return AppShareDesign.Component.FeaturedIcon.lg
            }
        }

        public var glyph: Double {
            switch self {
            case .sm: return AppShareDesign.Component.FeaturedIcon.glyphSm
            case .md: return AppShareDesign.Component.FeaturedIcon.glyphMd
            case .lg: return AppShareDesign.Component.FeaturedIcon.glyphLg
            }
        }
    }

    public enum Colors: KitTokenReading {
        public static var fill: KitColorRole { KitTokens.control }
        public static var border: KitColorRole { KitTokens.borderPrimary }
        public static var text: KitColorRole { KitTokens.textPrimary }
        public static var glyph: KitColorRole { KitTokens.fgSecondary }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { [fill, border, text, glyph] }
    }

    private let initials: String?
    private let size: Size

    public init(_ initials: String? = nil, size: Size = .md) {
        self.initials = initials
        self.size = size
    }

    public var body: some View {
        ZStack {
            Circle().fill(Colors.fill.color)
            if let initials, !initials.isEmpty {
                Text(initials)
                    .font(KitType.font(.callout).weight(.semibold))
                    .foregroundStyle(Colors.text.color)
                    .minimumScaleFactor(0.6)
                    .padding(AppShareDesign.Space.xs)
            } else {
                KitIcon(.person, size: size.glyph, role: Colors.glyph)
            }
        }
        .frame(width: size.diameter, height: size.diameter)
        .overlay(Circle().strokeBorder(Colors.border.color, lineWidth: KitMetrics.hairline))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(initials ?? "Avatar")
    }
}

// MARK: - Tabs

public struct KitTabItem<ID: Hashable>: Identifiable, Sendable where ID: Sendable {
    public let id: ID
    public let title: String
    public let badge: String?

    public init(id: ID, title: String, badge: String? = nil) {
        self.id = id
        self.title = title
        self.badge = badge
    }
}

/// A segmented tab strip drawn by the kit: a control track, an inset selected segment and a
/// brand underline for the active item.
public struct KitTabs<ID: Hashable>: View {
    public enum Colors: KitTokenReading {
        public static var track: KitColorRole { KitTokens.control }
        public static var segment: KitColorRole { KitTokens.controlOpen }
        public static var border: KitColorRole { KitTokens.borderPrimary }
        public static var selected: KitColorRole { KitTokens.textPrimary }
        public static var unselected: KitColorRole { KitTokens.textSecondary }
        public static var indicator: KitColorRole { KitTokens.fgBrand }
        public static var badge: KitColorRole { KitTokens.textBrand }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { [
            track, segment, border, selected, unselected, indicator, badge,
        ] }
    }

    private let items: [KitTabItem<ID>]
    @Binding private var selection: ID
    @Namespace private var segment

    public init(items: [KitTabItem<ID>], selection: Binding<ID>) {
        self.items = items
        self._selection = selection
    }

    public var body: some View {
        HStack(spacing: AppShareDesign.Component.Segment.inset) {
            ForEach(items) { item in
                Button { selection = item.id } label: {
                    HStack(spacing: AppShareDesign.Space.xs) {
                        Text(item.title)
                            .font(KitType.font(.callout).weight(.medium))
                        if let badge = item.badge {
                            Text(badge)
                                .font(KitType.font(.caption))
                                .foregroundStyle(Colors.badge.color)
                        }
                    }
                    .foregroundStyle((item.id == selection ? Colors.selected : Colors.unselected).color)
                    .padding(.horizontal, AppShareDesign.Space.md)
                    .frame(maxWidth: .infinity, minHeight: AppShareDesign.Component.Button.sm)
                    .background {
                        if item.id == selection {
                            RoundedRectangle(cornerRadius: AppShareDesign.Radius.xs, style: .continuous)
                                .fill(Colors.segment.color)
                                .matchedGeometryEffect(id: "segment", in: segment)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if item.id == selection {
                            Rectangle()
                                .fill(Colors.indicator.color)
                                .frame(height: KitMetrics.focusRing)
                        }
                    }
                    // The segment keeps its drawn height; the hit area reaches the target minimum.
                    .frame(maxWidth: .infinity,
                           minHeight: max(AppShareDesign.Component.Button.sm, KitMetrics.minTarget))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(item.id == selection ? [.isSelected] : [])
            }
        }
        .padding(AppShareDesign.Component.Segment.inset)
        .background(RoundedRectangle(cornerRadius: KitMetrics.Corner.control, style: .continuous)
            .fill(Colors.track.color))
        .overlay(RoundedRectangle(cornerRadius: KitMetrics.Corner.control, style: .continuous)
            .strokeBorder(Colors.border.color, lineWidth: KitMetrics.hairline))
        .animation(.easeOut(duration: AppShareDesign.Motion.base), value: selection)
    }
}

// MARK: - Navigation bar

/// A top bar: optional back button, a title, and a trailing slot, closed by a hairline.
public struct KitNavBar<Trailing: View>: View {
    public enum Colors: KitTokenReading {
        public static var fill: KitColorRole { KitTokens.surface }
        public static var title: KitColorRole { KitTokens.textPrimary }
        public static var back: KitColorRole { KitTokens.textSecondary }
        public static var separator: KitColorRole { KitTokens.borderPrimary }
        public static var pressed: KitColorRole { KitTokens.pressOverlay }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { [fill, title, back, separator, pressed] }
    }

    private let title: String
    private let onBack: (() -> Void)?
    private let trailing: Trailing

    public init(_ title: String, onBack: (() -> Void)? = nil,
                @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.onBack = onBack
        self.trailing = trailing()
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: AppShareDesign.Space.sm) {
                if let onBack {
                    Button(action: onBack) {
                        KitIcon(.chevronLeft, size: AppShareDesign.Component.Icon.lg, role: Colors.back)
                            .frame(width: max(AppShareDesign.Component.Button.sm, KitMetrics.minTarget),
                                   height: max(AppShareDesign.Component.Button.sm, KitMetrics.minTarget))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back")
                }
                Text(title)
                    .font(KitType.font(.headline))
                    .foregroundStyle(Colors.title.color)
                    .lineLimit(1)
                Spacer(minLength: AppShareDesign.Space.sm)
                trailing
            }
            .padding(.horizontal, KitMetrics.gutter)
            .frame(minHeight: max(AppShareDesign.Component.Button.md, KitMetrics.minTarget))
            Rectangle()
                .fill(Colors.separator.color)
                .frame(height: KitMetrics.hairline)
        }
        .background(Colors.fill.color)
    }
}

extension KitNavBar where Trailing == EmptyView {
    public init(_ title: String, onBack: (() -> Void)? = nil) {
        self.init(title, onBack: onBack) { EmptyView() }
    }
}
