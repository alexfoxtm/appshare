import SwiftUI
import StreamProtocol

// The shared SwiftUI kit's token layer. Every visible colour, gap, corner and type role in the kit
// comes from an AppShareDesign role (design/tokens.json). Nothing here names a raw colour, a point
// size or a system font: the kit wraps SwiftUI primitives but draws its own surfaces.
//
// The kit compiles into the iPhone/iPad app, where AppShareStyles.swift also lives, and into the
// Mac app through the AppShareKit Swift package target. Its names are prefixed `Kit` so the two
// style layers can coexist in the iOS target.

// MARK: - Colour roles

/// One token colour: the 0xRRGGBB value plus any alpha the role carries.
public struct KitColorRole: Equatable, Hashable, Sendable {
    public let hex: UInt32
    public let opacity: Double

    public init(hex: UInt32, opacity: Double = 1) {
        self.hex = hex
        self.opacity = opacity
    }

    public var color: Color { Color(kitToken: hex, opacity: opacity) }
}

extension Color {
    /// Decodes an AppShareDesign role. This is the kit's only colour construction: every visible
    /// colour is a token role, never a literal.
    init(kitToken hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// The roles the kit reads, each one an AppShareDesign token.
public enum KitTokens {
    // Backgrounds
    public static let canvas = KitColorRole(hex: AppShareDesign.Bg.canvas)
    public static let surface = KitColorRole(hex: AppShareDesign.Bg.surface)
    public static let control = KitColorRole(hex: AppShareDesign.Bg.control)
    public static let controlOpen = KitColorRole(hex: AppShareDesign.Bg.controlOpen)
    public static let scrim = KitColorRole(hex: AppShareDesign.Bg.scrim, opacity: AppShareDesign.Bg.scrimAlpha)
    public static let brandSubtle = KitColorRole(hex: AppShareDesign.Bg.brandSubtle)
    public static let successSubtle = KitColorRole(hex: AppShareDesign.Bg.successSubtle)
    public static let warningSubtle = KitColorRole(hex: AppShareDesign.Bg.warningSubtle)
    public static let errorSubtle = KitColorRole(hex: AppShareDesign.Bg.errorSubtle)

    // Text
    public static let textPrimary = KitColorRole(hex: AppShareDesign.Text.primary)
    public static let textSecondary = KitColorRole(hex: AppShareDesign.Text.secondary)
    public static let textTertiary = KitColorRole(hex: AppShareDesign.Text.tertiary)
    public static let textDisabled = KitColorRole(hex: AppShareDesign.Text.disabled)
    public static let textBrand = KitColorRole(hex: AppShareDesign.Text.brand)
    public static let textOnAction = KitColorRole(hex: AppShareDesign.Text.onAction)
    public static let textSuccess = KitColorRole(hex: AppShareDesign.Text.success)
    public static let textWarning = KitColorRole(hex: AppShareDesign.Text.warning)
    public static let textError = KitColorRole(hex: AppShareDesign.Text.error)

    // Borders
    public static let borderPrimary = KitColorRole(hex: AppShareDesign.Border.primary)
    public static let borderSecondary = KitColorRole(hex: AppShareDesign.Border.secondary)
    public static let borderFocus = KitColorRole(hex: AppShareDesign.Border.focus)
    public static let borderBrand = KitColorRole(hex: AppShareDesign.Border.brand)
    public static let borderError = KitColorRole(hex: AppShareDesign.Border.error)

    // Foregrounds
    public static let fgPrimary = KitColorRole(hex: AppShareDesign.Fg.primary)
    public static let fgSecondary = KitColorRole(hex: AppShareDesign.Fg.secondary)
    public static let fgDisabled = KitColorRole(hex: AppShareDesign.Fg.disabled)
    public static let fgBrand = KitColorRole(hex: AppShareDesign.Fg.brand)

    // Actions
    public static let actionPrimary = KitColorRole(hex: AppShareDesign.Action.primary)
    public static let actionPrimaryPressed = KitColorRole(hex: AppShareDesign.Action.primaryPressed)
    public static let actionDestructive = KitColorRole(hex: AppShareDesign.Action.destructive)
    public static let actionDestructivePressed = KitColorRole(hex: AppShareDesign.Action.destructivePressed)
    public static let actionLinkPressed = KitColorRole(hex: AppShareDesign.Action.linkPressed)

    // State washes
    public static let pressOverlay = KitColorRole(hex: AppShareDesign.State.pressOverlay, opacity: AppShareDesign.State.pressOverlayAlpha)

    // Status scale steps used where a role has no dedicated name (badge dots, banner glyphs).
    public static let brandMark = KitColorRole(hex: AppShareDesign.Brand.s400)
    public static let brandLabel = KitColorRole(hex: AppShareDesign.Brand.s200)
    public static let successMark = KitColorRole(hex: AppShareDesign.Success.s400)
    public static let successLabel = KitColorRole(hex: AppShareDesign.Success.s200)
    public static let successBorder = KitColorRole(hex: AppShareDesign.Success.s800)
    public static let warningMark = KitColorRole(hex: AppShareDesign.Warning.s400)
    public static let warningLabel = KitColorRole(hex: AppShareDesign.Warning.s200)
    public static let warningBorder = KitColorRole(hex: AppShareDesign.Warning.s800)
    public static let errorMark = KitColorRole(hex: AppShareDesign.Error.s400)
    public static let errorLabel = KitColorRole(hex: AppShareDesign.Error.s200)
    public static let errorBorder = KitColorRole(hex: AppShareDesign.Error.s800)
    public static let grayMark = KitColorRole(hex: AppShareDesign.Gray.s300)
}

/// Every role above. A control's colours are checked against this set, so a raw colour can never
/// quietly enter a control's palette.
public enum KitTokenPalette {
    public static let all: [KitColorRole] = [
        KitTokens.canvas, KitTokens.surface, KitTokens.control, KitTokens.controlOpen,
        KitTokens.scrim, KitTokens.brandSubtle, KitTokens.successSubtle,
        KitTokens.warningSubtle, KitTokens.errorSubtle,
        KitTokens.textPrimary, KitTokens.textSecondary, KitTokens.textTertiary,
        KitTokens.textDisabled, KitTokens.textBrand, KitTokens.textOnAction,
        KitTokens.textSuccess, KitTokens.textWarning, KitTokens.textError,
        KitTokens.borderPrimary, KitTokens.borderSecondary, KitTokens.borderFocus,
        KitTokens.borderBrand, KitTokens.borderError,
        KitTokens.fgPrimary, KitTokens.fgSecondary, KitTokens.fgDisabled, KitTokens.fgBrand,
        KitTokens.actionPrimary, KitTokens.actionPrimaryPressed, KitTokens.actionDestructive,
        KitTokens.actionDestructivePressed, KitTokens.actionLinkPressed, KitTokens.pressOverlay,
        KitTokens.brandMark, KitTokens.brandLabel, KitTokens.successMark, KitTokens.successLabel,
        KitTokens.successBorder, KitTokens.warningMark, KitTokens.warningLabel,
        KitTokens.warningBorder, KitTokens.errorMark, KitTokens.errorLabel, KitTokens.errorBorder,
        KitTokens.grayMark,
    ]
}

// MARK: - Type roles

public enum KitType {
    /// A token type role in the platform's scaled text style. The kit never names a point size.
    public static func font(_ role: AppShareDesign.TypeRole) -> Font {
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

// MARK: - Metrics

public enum KitMetrics {
    /// Minimum hit target for the platform the kit is compiled for.
    public static var minTarget: Double {
        #if os(iOS)
        return AppShareDesign.MinTarget.ios
        #else
        return AppShareDesign.MinTarget.mac
        #endif
    }

    /// The 8-point rhythm plus its half step, straight from the token scale.
    public enum Grid {
        public static let half = AppShareDesign.Space.xs
        public static let one = AppShareDesign.Space.sm
        public static let oneHalf = AppShareDesign.Space.md
        public static let two = AppShareDesign.Space.lg
        public static let three = AppShareDesign.Space.xl
        public static let four = AppShareDesign.Space.xxl
        public static let six = AppShareDesign.Space.xxxl
    }

    public enum Corner {
        /// Buttons, fields, code cells and segments.
        public static let control = AppShareDesign.Radius.sm
        /// Cards, menus and dialogs.
        public static let card = AppShareDesign.Radius.md
        /// Sheets.
        public static let sheet = AppShareDesign.Radius.lg
        /// Badges, toggles, progress and pills.
        public static let pill = AppShareDesign.Radius.full
    }

    public static let hairline = AppShareDesign.Layout.hairline
    public static let gutter = AppShareDesign.Layout.gutter
    public static let iconSlot = AppShareDesign.Layout.iconSlot
    public static let iconGap = AppShareDesign.Layout.iconGap
    public static let accessorySlot = AppShareDesign.Layout.accessorySlot
    public static let rowMinHeight = AppShareDesign.Layout.rowMinHeight
    public static let focusRing = AppShareDesign.Component.Focus.ring
    public static let focusOffset = AppShareDesign.Component.Focus.offset

    /// Stack caps for the kit's own dialogs and sheets, derived from the token scale.
    public static let dialogMaxWidth = AppShareDesign.Component.EmptyState.maxWidth
    public static let sheetMaxWidth = AppShareDesign.Component.EmptyState.maxWidth + AppShareDesign.Space.xxxl
}

// MARK: - Control map

/// A control that can report the token roles it draws with. Each kit control has one, and the
/// unit test checks every entry against `KitTokenPalette.all`.
public protocol KitTokenReading {
    var tokenRoles: [KitColorRole] { get }
}

/// The kit's component list. Screens can audit it and the test walks it.
public enum KitControl: String, CaseIterable, Sendable {
    case button, textField, codeInput, toggle, checkbox, select, menu, card, listRow, badge,
         avatar, tabs, navBar, modal, sheet, toast, alertBanner, progressBar, emptyState

    public var tokenRoles: [KitColorRole] {
        switch self {
        case .button: return KitButtonStyle.Colors.all
        case .textField: return KitTextField.Colors.all
        case .codeInput: return KitCodeInput.Colors.all
        case .toggle: return KitToggle.Colors.all
        case .checkbox: return KitCheckbox.Colors.all
        case .select: return KitSelect<String>.Colors.all
        case .menu: return KitMenu.Colors.all
        case .card: return KitCard<EmptyView>.Colors.all
        case .listRow: return KitListRow<EmptyView>.Colors.all
        case .badge: return KitBadge.Colors.all
        case .avatar: return KitAvatar.Colors.all
        case .tabs: return KitTabs<String>.Colors.all
        case .navBar: return KitNavBar<EmptyView>.Colors.all
        case .modal: return KitModal<EmptyView>.Colors.all
        case .sheet: return KitSheet<EmptyView>.Colors.all
        case .toast: return KitToast.Colors.all
        case .alertBanner: return KitAlertBanner<EmptyView>.Colors.all
        case .progressBar: return KitProgressBar.Colors.all
        case .emptyState: return KitEmptyState<EmptyView>.Colors.all
        }
    }
}
