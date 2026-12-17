import Observation
import SwiftUI
import StreamProtocol

// AppShare's shared iPhone/iPad components, drawn from StreamProtocol's `AppShareDesign` tokens
// (design/tokens.json, contract in design/README.md): type roles, the button hierarchy, badges,
// featured icons, the empty state, chips and the six-digit code cells. Screens use these instead of
// drawing their own. This is the one iOS file that may read a status hue (success, warning, error),
// and each status component here requires a word, so hue never carries a status alone.

private typealias D = AppShareDesign

/// Shared by the viewer's SwiftUI windows. Reading a role during rendering observes the
/// selected appearance and, under System, the system scheme reported by the root.
@Observable
final class ViewerTheme {
    static let shared = ViewerTheme()
    static var palette: AppShareDesign.Palette { shared.palette }

    var selection = AppShareDesign.Appearance(
        rawValue: UserDefaults.standard.string(forKey: "viewerAppearance") ?? ""
    ) ?? .system {
        didSet { UserDefaults.standard.set(selection.rawValue, forKey: "viewerAppearance") }
    }
    var systemIsDark = true

    var palette: AppShareDesign.Palette {
        selection.palette(systemIsDark: selection == .system && systemIsDark)
    }

    var preferredColorScheme: ColorScheme? {
        switch selection {
        case .system: nil
        case .light: .light
        case .dark, .custom: .dark
        }
    }

    private init() {}
}

// MARK: - Type roles

extension Font {
    /// A type role in its Dynamic Type style. Sizes scale with the person's text size.
    static func appShare(_ role: AppShareDesign.TypeRole) -> Font {
        switch role {
        case .display: return .largeTitle.weight(.semibold).monospacedDigit()
        case .screenTitle: return .largeTitle.bold()
        case .title: return .title3.weight(.semibold)
        case .headline: return .headline
        case .body: return .body
        case .callout: return .subheadline
        case .footnote: return .footnote
        case .caption: return .caption
        case .barLabel: return .caption2.weight(.medium)
        case .mono: return .body.monospaced()
        }
    }
}

// MARK: - Tones

/// The colour family of a badge or featured icon. Gray and brand need no word of their own; a status
/// tone is reached only through initialisers that take one.
enum AppShareTone: CaseIterable, Sendable {
    case gray, brand, success, warning, error

    /// A component's colours as 0xRRGGBB tokens.
    struct Swatch: Equatable, Sendable {
        let fill: UInt32
        let border: UInt32
        let label: UInt32
        /// The badge dot, or the featured icon's glyph.
        let mark: UInt32
    }

    /// Badge: fill, border, label, dot.
    var badge: Swatch {
        let palette = ViewerTheme.palette
        switch self {
        case .gray: return Swatch(fill: palette.bgControl, border: palette.borderPrimary, label: palette.textSecondary, mark: palette.textSecondary)
        case .brand: return Swatch(fill: palette.bgBrandSubtle, border: palette.borderBrand, label: palette.textBrand, mark: palette.fgBrand)
        case .success: return Swatch(fill: D.Bg.successSubtle, border: D.Success.s800, label: D.Success.s200, mark: D.Success.s400)
        case .warning: return Swatch(fill: D.Bg.warningSubtle, border: D.Warning.s800, label: D.Warning.s200, mark: D.Warning.s400)
        case .error: return Swatch(fill: D.Bg.errorSubtle, border: D.Error.s800, label: D.Error.s200, mark: D.Error.s400)
        }
    }

    /// Featured icon: circle fill, ring, glyph (`mark`). `label` is unused.
    var featured: Swatch {
        let palette = ViewerTheme.palette
        switch self {
        case .gray: return Swatch(fill: palette.bgSurface, border: palette.borderPrimary, label: palette.textSecondary, mark: palette.textSecondary)
        case .brand: return Swatch(fill: palette.bgBrandSubtle, border: palette.borderBrand, label: palette.textBrand, mark: palette.fgBrand)
        case .success: return Swatch(fill: D.Bg.successSubtle, border: D.Success.s800, label: D.Text.success, mark: D.Text.success)
        case .warning: return Swatch(fill: D.Bg.warningSubtle, border: D.Warning.s800, label: D.Text.warning, mark: D.Text.warning)
        case .error: return Swatch(fill: D.Bg.errorSubtle, border: D.Error.s800, label: D.Text.error, mark: D.Text.error)
        }
    }
}

/// A status a component reports in words as well as hue.
enum AppShareStatus: CaseIterable, Sendable {
    case success, warning, error

    var tone: AppShareTone {
        switch self {
        case .success: return .success
        case .warning: return .warning
        case .error: return .error
        }
    }
}

// MARK: - Buttons

/// The button hierarchy. At most one `.primary` (or `.destructivePrimary`) per view, trailing in its
/// action row; on a narrow width or at large type the row stacks with the primary first.
///
///     Button("Pair") { … }.buttonStyle(AppShareButtonStyle(.primary, size: .lg, fullWidth: true))
struct AppShareButtonStyle: ButtonStyle {
    enum Hierarchy: CaseIterable, Sendable {
        case primary, secondary, tertiary, link, destructivePrimary, destructiveSecondary
    }

    enum Size: CaseIterable, Sendable {
        /// Rows and bars only. Draws 36 pt and pads its hit area to the 44 pt target.
        case sm
        case md
        /// Full-width primary in pairing, empty states and phone sheets.
        case lg

        var visualHeight: Double {
            switch self {
            case .sm: return D.Component.Button.sm
            case .md: return D.Component.Button.md
            case .lg: return D.Component.Button.lg
            }
        }
    }

    var hierarchy: Hierarchy
    var size: Size
    var fullWidth: Bool

    init(_ hierarchy: Hierarchy, size: Size = .md, fullWidth: Bool = false) {
        self.hierarchy = hierarchy
        self.size = size
        self.fullWidth = fullWidth
    }

    func makeBody(configuration: Configuration) -> some View {
        AppShareButtonBody(configuration: configuration, hierarchy: hierarchy, size: size, fullWidth: fullWidth)
    }
}

/// What a button draws for a hierarchy and state, as tokens. Disabled keeps the fill and dims only
/// the label, never the whole control.
struct AppShareButtonLook: Equatable, Sendable {
    var fill: UInt32?
    var fillAlpha: Double = 1
    var border: UInt32?
    var label: UInt32

    init(_ hierarchy: AppShareButtonStyle.Hierarchy, pressed: Bool, enabled: Bool) {
        let palette = ViewerTheme.palette
        let down = pressed && enabled
        switch hierarchy {
        case .primary:
            fill = down ? palette.actionPrimaryPressed : palette.actionPrimary
            label = palette.textOnAction
        case .secondary:
            fill = down ? palette.bgControlOpen : palette.bgControl
            border = palette.borderPrimary
            label = palette.textPrimary
        case .tertiary:
            if down {
                fill = palette.textPrimary
                fillAlpha = D.State.pressOverlayAlpha
            }
            label = palette.textPrimary
        case .link:
            label = down ? palette.actionLinkPressed : palette.textBrand
        case .destructivePrimary:
            fill = down ? D.Action.destructivePressed : D.Action.destructive
            label = D.Text.onAction
        case .destructiveSecondary:
            fill = down ? palette.bgControlOpen : palette.bgControl
            border = palette.borderPrimary
            label = palette.textError
        }
        if !enabled { label = palette.textDisabled }
    }
}

private struct AppShareButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let hierarchy: AppShareButtonStyle.Hierarchy
    let size: AppShareButtonStyle.Size
    let fullWidth: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let look = AppShareButtonLook(hierarchy, pressed: configuration.isPressed, enabled: isEnabled)
        let shape = RoundedRectangle(cornerRadius: D.Radius.sm, style: .continuous)
        let labelColor = Color(hex: look.label)
        let pad = hierarchy == .link ? 0 : (size == .sm ? D.Component.Button.padSm : D.Component.Button.pad)
        configuration.label
            .font(size == .sm ? .appShare(.callout).weight(.semibold) : .appShare(.headline))
            .foregroundStyle(labelColor)
            .tint(labelColor)
            .multilineTextAlignment(.center)
            .padding(.horizontal, pad)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: size.visualHeight)
            .background {
                if let fill = look.fill { shape.fill(Color(hex: fill, opacity: look.fillAlpha)) }
            }
            .overlay {
                if let border = look.border { shape.strokeBorder(Color(hex: border), lineWidth: D.Layout.hairline) }
            }
            .overlay {
                if isFocused {
                    let ring = D.Component.Focus.ring, offset = D.Component.Focus.offset
                    RoundedRectangle(cornerRadius: D.Radius.sm + offset + ring, style: .continuous)
                        .strokeBorder(Color(hex: ViewerTheme.palette.borderFocus), lineWidth: ring)
                        .padding(-(offset + ring))
                }
            }
            .frame(minHeight: D.MinTarget.ios)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .easeOut(duration: D.Motion.fast), value: configuration.isPressed)
    }
}

/// A button label with an optional leading symbol. While `isLoading`, a native spinner takes the
/// symbol's place and the words stay.
struct AppShareButtonLabel: View {
    let title: String
    var systemImage: String?
    var isLoading = false
    @ScaledMetric(relativeTo: .body) private var icon = D.Component.Button.icon

    var body: some View {
        HStack(spacing: D.Component.Button.iconGap) {
            if isLoading {
                ProgressView().frame(width: icon, height: icon)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .symbolRenderingMode(.monochrome)
                    .frame(width: icon, height: icon)
                    .accessibilityHidden(true)
            }
            Text(title)
        }
    }
}

// MARK: - Badges

/// A pill with a word: Live, View only, Paired, Signed in, Offline, Update, Mic on, Hidden, a count.
/// The word is required, so a status badge never relies on its hue.
struct AppShareBadge: View {
    enum Kind: Equatable, Sendable {
        case pill
        /// A leading dot in the tone's 400 step.
        case dot
        /// A leading SF Symbol.
        case icon(String)
    }

    enum Size: Sendable { case sm, md }

    let label: String
    var tone: AppShareTone
    var kind: Kind
    var size: Size
    @ScaledMetric(relativeTo: .caption) private var glyph = D.Component.Badge.glyph
    @ScaledMetric(relativeTo: .caption) private var dot = D.Component.Badge.dot

    init(_ label: String, tone: AppShareTone = .gray, kind: Kind = .pill, size: Size = .sm) {
        self.label = label
        self.tone = tone
        self.kind = kind
        self.size = size
    }

    var body: some View {
        let swatch = tone.badge
        HStack(spacing: D.Space.xs) {
            switch kind {
            case .pill:
                EmptyView()
            case .dot:
                Circle().fill(Color(hex: swatch.mark)).frame(width: dot, height: dot)
            case .icon(let name):
                Image(systemName: name).resizable().scaledToFit().frame(width: glyph, height: glyph)
            }
            Text(label).font(.appShare(.caption).weight(.medium))
        }
        .foregroundStyle(Color(hex: swatch.label))
        .padding(.horizontal, D.Component.Badge.padX)
        .frame(minHeight: size == .sm ? D.Component.Badge.sm : D.Component.Badge.md)
        .background(Capsule().fill(Color(hex: swatch.fill)))
        .overlay(Capsule().strokeBorder(Color(hex: swatch.border), lineWidth: D.Layout.hairline))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

// MARK: - Featured icons

/// A symbol in a circle, heading a sheet, an empty state or a pairing step.
struct AppShareFeaturedIcon: View {
    enum Size: Sendable {
        case sm, md, lg

        var circle: Double {
            switch self {
            case .sm: return D.Component.FeaturedIcon.sm
            case .md: return D.Component.FeaturedIcon.md
            case .lg: return D.Component.FeaturedIcon.lg
            }
        }

        var glyph: Double {
            switch self {
            case .sm: return D.Component.FeaturedIcon.glyphSm
            case .md: return D.Component.FeaturedIcon.glyphMd
            case .lg: return D.Component.FeaturedIcon.glyphLg
            }
        }
    }

    enum Emphasis: Sendable { case gray, brand }

    let systemName: String
    let size: Size
    let tone: AppShareTone
    /// nil: decorative, beside its own title. A status icon always has one.
    let label: String?

    /// A gray or brand icon. Decorative unless `label` is given.
    init(_ systemName: String, size: Size = .md, emphasis: Emphasis = .gray, label: String? = nil) {
        self.systemName = systemName
        self.size = size
        self.tone = emphasis == .brand ? .brand : .gray
        self.label = label
    }

    /// A status icon. Its word is required, for VoiceOver and so hue never stands alone.
    init(_ systemName: String, size: Size = .md, status: AppShareStatus, label: String) {
        self.systemName = systemName
        self.size = size
        self.tone = status.tone
        self.label = label
    }

    var body: some View {
        let swatch = tone.featured
        Image(systemName: systemName)
            .symbolRenderingMode(.monochrome)
            .resizable()
            .scaledToFit()
            .frame(width: size.glyph, height: size.glyph)
            .foregroundStyle(Color(hex: swatch.mark))
            .frame(width: size.circle, height: size.circle)
            .background(Circle().fill(Color(hex: swatch.fill)))
            .overlay(Circle().strokeBorder(Color(hex: swatch.border), lineWidth: D.Layout.hairline))
            .accessibilityHidden(label == nil)
            .accessibilityLabel(label ?? "")
    }
}

// MARK: - Empty state

/// AppShare's own empty state: featured icon, title, up to three lines of description, then the
/// caller's actions (one `.lg` primary and an optional `.link`). Centred, at most 360 pt wide.
struct AppShareEmptyState<Actions: View>: View {
    let systemImage: String
    let title: String
    let message: String
    let actions: Actions
    @Environment(\.dynamicTypeSize) private var typeSize

    init(systemImage: String, title: String, message: String, @ViewBuilder actions: () -> Actions) {
        self.systemImage = systemImage
        self.title = title
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        VStack(spacing: 0) {
            AppShareFeaturedIcon(systemImage, size: .lg)
                .padding(.bottom, D.Space.xxl)
            Text(title)
                .font(.appShare(.title))
                .foregroundStyle(Color(hex: ViewerTheme.palette.textPrimary))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, D.Space.sm)
            Text(message)
                .font(.appShare(.body))
                .foregroundStyle(Color(hex: ViewerTheme.palette.textSecondary))
                // Three lines at ordinary sizes; accessibility sizes reflow instead of truncating.
                .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: D.Space.sm) { actions }
                .padding(.top, D.Space.xl)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: D.Component.EmptyState.maxWidth)
        .frame(maxWidth: .infinity)
    }
}

extension AppShareEmptyState where Actions == EmptyView {
    /// An empty state with no action, such as no search results.
    init(systemImage: String, title: String, message: String) {
        self.init(systemImage: systemImage, title: title, message: message) { EmptyView() }
    }
}

// MARK: - Covers and cards

/// The privacy cover (C17): opaque `bg.canvas`, the two-window mark at 64 in `fg.secondary`, a `title` and
/// one `body` line in `text.secondary`, and at most one primary for an explicit reveal. No hue.
/// `fades`: the mark and words fade in over `Motion.slow` (a cross-fade, so Reduce Motion keeps it); false
/// for an app-switcher snapshot, which must be whole in the frame the system takes. The canvas is opaque
/// from the first frame either way, so nothing under the cover shows while its words fade in.
struct AppSharePrivacyCover<Action: View>: View {
    /// The two-window mark's size on the cover (design-tokens C17).
    static var markSize: Double { 64 }

    let title: String
    let message: String
    let fades: Bool
    let action: Action
    @State private var shown = false

    init(title: String, message: String, fades: Bool, @ViewBuilder action: () -> Action) {
        self.title = title
        self.message = message
        self.fades = fades
        self.action = action()
    }

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "macwindow.on.rectangle")
                .symbolRenderingMode(.monochrome)
                .resizable()
                .scaledToFit()
                .frame(width: Self.markSize, height: Self.markSize)
                .foregroundStyle(Color(hex: ViewerTheme.palette.textSecondary))
                .accessibilityHidden(true)
                .padding(.bottom, D.Space.xl)
            Text(title)
                .font(.appShare(.title))
                .foregroundStyle(Color(hex: ViewerTheme.palette.textPrimary))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, D.Space.sm)
            Text(message)
                .font(.appShare(.body))
                .foregroundStyle(Color(hex: ViewerTheme.palette.textSecondary))
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: D.Space.sm) { action }
                .padding(.top, D.Space.xl)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: D.Component.EmptyState.maxWidth)
        .padding(D.Space.lg)
        .opacity(fades && !shown ? 0 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: ViewerTheme.palette.bgCanvas).ignoresSafeArea())
        .onAppear {
            guard fades else { return }
            withAnimation(.easeInOut(duration: D.Motion.slow)) { shown = true }
        }
    }
}

extension AppSharePrivacyCover where Action == EmptyView {
    /// A cover whose reveal is the system's own (the app coming back to the front).
    init(title: String, message: String, fades: Bool) {
        self.init(title: title, message: message, fades: fades) { EmptyView() }
    }
}

extension View {
    /// A card (C8): `bg.surface`, `radius.md`, a `border.primary` hairline and `lg` inner padding.
    func appShareCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: D.Radius.md, style: .continuous)
        return padding(D.Space.lg)
            .background(shape.fill(Color(hex: ViewerTheme.palette.bgSurface)))
            .overlay(shape.strokeBorder(Color(hex: ViewerTheme.palette.borderPrimary), lineWidth: D.Layout.hairline))
    }
}

// MARK: - Chips

/// A floating chip (C14): symbol, a callout word or two, and an optional trailing action (a `.link`
/// button). `progress` (0...1) adds the C13 determinate bar under the words. It sits above the keyboard
/// or system inset, never over the stream bar.
struct AppShareChip<Trailing: View>: View {
    let systemImage: String
    let label: String
    var progress: Double?
    let trailing: Trailing
    @ScaledMetric(relativeTo: .subheadline) private var icon = D.Component.Icon.md

    init(systemImage: String, label: String, progress: Double? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.systemImage = systemImage
        self.label = label
        self.progress = progress
        self.trailing = trailing()
    }

    var body: some View {
        VStack(spacing: D.Space.xs) {
            HStack(spacing: D.Space.sm) {
                Image(systemName: systemImage)
                    .symbolRenderingMode(.monochrome)
                    .frame(width: icon, height: icon)
                    .foregroundStyle(Color(hex: ViewerTheme.palette.textSecondary))
                    .accessibilityHidden(true)
                Text(label)
                    .font(.appShare(.callout))
                    .foregroundStyle(Color(hex: ViewerTheme.palette.textPrimary))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
            .frame(minHeight: D.Component.Chip.height)
            if let progress {
                // Inset past the capsule's rounded ends.
                AppShareProgressBar(value: progress).padding(.horizontal, D.Space.xs)
            }
        }
        .padding(.horizontal, D.Space.md)
        .padding(.bottom, progress == nil ? 0 : D.Space.md)
        .background(Capsule(style: .continuous).fill(Color(hex: ViewerTheme.palette.bgSurface)))
        .overlay(Capsule(style: .continuous).strokeBorder(Color(hex: ViewerTheme.palette.borderPrimary), lineWidth: D.Layout.hairline))
    }
}

extension AppShareChip where Trailing == EmptyView {
    init(systemImage: String, label: String, progress: Double? = nil) {
        self.init(systemImage: systemImage, label: label, progress: progress) { EmptyView() }
    }
}

// MARK: - Progress

/// The determinate bar (C13): `bg.control` track, `fg.brand` fill, 4 pt, `radius.full`. Values clamp
/// to 0...1. Its words (a percent in `mono`, or a status line) are the caller's; the bar itself is
/// hidden from VoiceOver unless `label` is given.
struct AppShareProgressBar: View {
    let value: Double
    var label: String?

    var body: some View {
        let fraction = value.isFinite ? min(max(value, 0), 1) : 0
        Capsule(style: .continuous)
            .fill(Color(hex: ViewerTheme.palette.bgControl))
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule(style: .continuous)
                        .fill(Color(hex: ViewerTheme.palette.fgBrand))
                        .frame(width: geometry.size.width * fraction)
                }
            }
            .frame(height: D.Component.Progress.height)
            .accessibilityElement()
            .accessibilityHidden(label == nil)
            .accessibilityLabel(label ?? "")
            .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
    }
}

// MARK: - Banners

/// An inline status banner (C14): `bg.{status}Subtle`, the 800-step border, `radius.md`, a 20 pt glyph
/// in the 300 step and the words in the 200 step, then optional tertiary actions. The words are
/// required, so the hue never carries the status alone.
struct AppShareBanner<Actions: View>: View {
    let status: AppShareStatus
    let message: String
    let actions: Actions
    @ScaledMetric(relativeTo: .subheadline) private var icon = D.Component.Icon.md

    init(_ status: AppShareStatus, message: String, @ViewBuilder actions: () -> Actions) {
        self.status = status
        self.message = message
        self.actions = actions()
    }

    /// Fill, border, words and glyph as 0xRRGGBB tokens.
    static func swatch(_ status: AppShareStatus) -> AppShareTone.Swatch {
        switch status {
        case .success: return .init(fill: D.Bg.successSubtle, border: D.Success.s800, label: D.Success.s200, mark: D.Success.s300)
        case .warning: return .init(fill: D.Bg.warningSubtle, border: D.Warning.s800, label: D.Warning.s200, mark: D.Warning.s300)
        case .error: return .init(fill: D.Bg.errorSubtle, border: D.Error.s800, label: D.Error.s200, mark: D.Error.s300)
        }
    }

    static func symbol(_ status: AppShareStatus) -> String {
        switch status {
        case .success: return "checkmark.circle"
        case .warning: return "exclamationmark.triangle"
        case .error: return "exclamationmark.circle"
        }
    }

    var body: some View {
        let swatch = Self.swatch(status)
        let shape = RoundedRectangle(cornerRadius: D.Radius.md, style: .continuous)
        let words = HStack(spacing: D.Space.sm) {
            Image(systemName: Self.symbol(status))
                .symbolRenderingMode(.monochrome)
                .resizable()
                .scaledToFit()
                .frame(width: icon, height: icon)
                .foregroundStyle(Color(hex: swatch.mark))
                .accessibilityHidden(true)
            Text(message)
                .font(.appShare(.callout))
                .foregroundStyle(Color(hex: swatch.label))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: D.Space.sm) { words; actions }
            VStack(alignment: .trailing, spacing: D.Space.xs) {
                words
                HStack(spacing: D.Space.sm) { actions }
            }
        }
        .padding(.leading, D.Space.md)
        .padding(.trailing, D.Space.xs)
        .padding(.vertical, D.Space.xs)
        .frame(minHeight: D.MinTarget.ios)
        .background(shape.fill(Color(hex: swatch.fill)))
        .overlay(shape.strokeBorder(Color(hex: swatch.border), lineWidth: D.Layout.hairline))
        .accessibilityElement(children: .contain)
    }
}

extension AppShareBanner where Actions == EmptyView {
    /// A banner with no action, such as a note that leaves by itself.
    init(_ status: AppShareStatus, message: String) {
        self.init(status, message: message) { EmptyView() }
    }
}

// MARK: - Code cells

/// The ASCII digits to show in the code cells, in input order.
/// Pasting a whole code fills every cell; anything that is not an ASCII digit is dropped.
struct AppShareCodeEntry: Equatable, Sendable {
    static let count = AppShareDesign.Component.CodeCell.count
    /// Cell index ranges, two groups of three.
    static let groups: [Range<Int>] = [0..<(count / 2), (count / 2)..<count]

    let digits: [Character]
    let length: Int

    init(_ text: String, length: Int = Self.count) {
        self.length = length
        digits = Array(text.filter { $0.isASCII && $0.isNumber }.prefix(length))
    }

    var code: String { String(digits) }
    var isComplete: Bool { digits.count == length }
    /// The cell that takes the next digit, or nil when every cell is filled.
    var activeIndex: Int? { isComplete ? nil : digits.count }

    func digit(at index: Int) -> Character? {
        digits.indices.contains(index) ? digits[index] : nil
    }
}

/// Code cells in six-cell rows (3 + 3). Pair them with one hidden real `TextField` using
/// `.textContentType(.oneTimeCode)` and `.keyboardType(.numberPad)`, which keeps input, paste and a
/// hardware keyboard native; these cells only draw that field's text and stay hidden from VoiceOver.
struct AppShareCodeCells: View {
    enum Phase: Equatable, Sendable {
        case entry
        /// Every cell takes the error border; the words show below the cells.
        case error(String)
        /// Cells locked while the primary button shows its spinner.
        case verifying
    }

    let entry: AppShareCodeEntry
    var phase: Phase
    var focused: Bool
    /// Bump to shake the cells once (each new error). Reduce Motion skips the shake.
    var shakes: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ text: String, length: Int = AppShareCodeEntry.count,
         phase: Phase = .entry, focused: Bool = true, shakes: Int = 0) {
        entry = AppShareCodeEntry(text, length: length)
        self.phase = phase
        self.focused = focused
        self.shakes = shakes
    }

    var body: some View {
        VStack(spacing: D.Space.sm) {
            ViewThatFits(in: .horizontal) {
                rows.fixedSize(horizontal: true, vertical: false)
                ScrollView(.horizontal) { rows }
            }
            .modifier(AppShareShake(travel: reduceMotion ? 0 : D.Space.sm, shakes: CGFloat(shakes)))
            .animation(reduceMotion ? nil : .linear(duration: D.Motion.base), value: shakes)
            .accessibilityHidden(true)
            if case .error(let message) = phase {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.appShare(.footnote))
                    .foregroundStyle(Color(hex: ViewerTheme.palette.textError))
                    .fixedSize(horizontal: false, vertical: true)
                    .onAppear { AccessibilityNotification.Announcement(message).post() }
                    .onChange(of: message) { _, text in AccessibilityNotification.Announcement(text).post() }
            }
        }
    }

    private var rows: some View {
        VStack(spacing: D.Space.sm) {
            ForEach(Array(stride(from: 0, to: entry.length, by: AppShareCodeEntry.count)), id: \.self) { start in
                // The gap between the two groups of three is twice the gap inside one: 3 + 3 at a glance.
                HStack(spacing: D.Space.lg) {
                    ForEach(AppShareCodeEntry.groups, id: \.lowerBound) { group in
                        HStack(spacing: D.Space.sm) {
                            ForEach(group, id: \.self) { cell(start + $0) }
                        }
                    }
                }
            }
        }
    }

    private func cell(_ index: Int) -> some View {
        let active = phase == .entry && focused && entry.activeIndex == index
        let shape = RoundedRectangle(cornerRadius: D.Radius.sm, style: .continuous)
        let border: (color: UInt32, width: Double) = {
            if case .error = phase { return (D.Border.error, D.Layout.hairline) }
            return active ? (ViewerTheme.palette.borderFocus, D.Component.Focus.ring) : (ViewerTheme.palette.borderPrimary, D.Layout.hairline)
        }()
        return ZStack {
            if let digit = entry.digit(at: index) {
                Text(String(digit)).font(.appShare(.display)).foregroundStyle(Color(hex: ViewerTheme.palette.textPrimary))
            } else if active {
                Rectangle().fill(Color(hex: ViewerTheme.palette.fgBrand))
                    .frame(width: D.Component.Focus.ring, height: D.Component.Button.icon + D.Space.xs)
            }
        }
        .frame(width: D.Component.CodeCell.width, height: D.Component.CodeCell.height)
        .background(shape.fill(Color(hex: ViewerTheme.palette.bgControl)))
        .overlay(shape.strokeBorder(Color(hex: border.color), lineWidth: border.width))
    }
}

/// A horizontal shake: three swings per unit of `shakes`.
private struct AppShareShake: GeometryEffect {
    var travel: Double
    var shakes: CGFloat

    var animatableData: CGFloat {
        get { shakes }
        set { shakes = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: travel * sin(shakes * .pi * 6), y: 0))
    }
}
