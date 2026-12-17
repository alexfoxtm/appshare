import SwiftUI
import StreamProtocol

// Buttons: one solid primary, a bordered secondary, a quiet tertiary and destructive variants.
// Corners are the control radius, heights are the button size tokens, and every state reads a role.

/// The kit's button hierarchy. At most one primary per view, trailing in its action row.
public struct KitButtonStyle: ButtonStyle {
    public enum Hierarchy: String, CaseIterable, Sendable {
        case primary, secondary, tertiary, destructive
    }

    public enum Size: String, CaseIterable, Sendable {
        /// Rows and bars. Draws the sm height and pads the hit area to the platform target.
        case sm
        case md
        /// Full-width primary in sheets, empty states and dialogs.
        case lg

        public var visualHeight: Double {
            switch self {
            case .sm: return AppShareDesign.Component.Button.sm
            case .md: return AppShareDesign.Component.Button.md
            case .lg: return AppShareDesign.Component.Button.lg
            }
        }
    }

    /// Every colour a button can draw, as token roles.
    public enum Colors: KitTokenReading {
        public static let primary = KitTokens.actionPrimary
        public static let primaryPressed = KitTokens.actionPrimaryPressed
        public static let destructive = KitTokens.actionDestructive
        public static let destructivePressed = KitTokens.actionDestructivePressed
        public static let fill = KitTokens.control
        public static let fillOpen = KitTokens.controlOpen
        public static let border = KitTokens.borderPrimary
        public static let focus = KitTokens.borderFocus
        public static let label = KitTokens.textPrimary
        public static let labelOnAction = KitTokens.textOnAction
        public static let labelBrand = KitTokens.textBrand
        public static let labelPressed = KitTokens.actionLinkPressed
        public static let labelDisabled = KitTokens.textDisabled
        public static let press = KitTokens.pressOverlay

        public var tokenRoles: [KitColorRole] { Self.all }

        public static let all: [KitColorRole] = [
            primary, primaryPressed, destructive, destructivePressed, fill, fillOpen, border,
            focus, label, labelOnAction, labelBrand, labelPressed, labelDisabled, press,
        ]
    }

    public var hierarchy: Hierarchy
    public var size: Size
    public var fullWidth: Bool
    public var leadingIcon: KitIconKind?

    public init(_ hierarchy: Hierarchy, size: Size = .md, fullWidth: Bool = false, leadingIcon: KitIconKind? = nil) {
        self.hierarchy = hierarchy
        self.size = size
        self.fullWidth = fullWidth
        self.leadingIcon = leadingIcon
    }

    public func makeBody(configuration: Configuration) -> some View {
        KitButtonBody(configuration: configuration, hierarchy: hierarchy, size: size,
                      fullWidth: fullWidth, leadingIcon: leadingIcon)
    }
}

/// What a button draws for a hierarchy and state. Fill, border and label are token roles.
public struct KitButtonLook: Equatable, Sendable {
    public var fill: KitColorRole?
    public var border: KitColorRole?
    public var label: KitColorRole

    public init(_ hierarchy: KitButtonStyle.Hierarchy, pressed: Bool, enabled: Bool) {
        let down = pressed && enabled
        switch hierarchy {
        case .primary:
            fill = down ? KitButtonStyle.Colors.primaryPressed : KitButtonStyle.Colors.primary
            border = nil
            label = KitButtonStyle.Colors.labelOnAction
        case .secondary:
            fill = down ? KitButtonStyle.Colors.fillOpen : KitButtonStyle.Colors.fill
            border = KitButtonStyle.Colors.border
            label = KitButtonStyle.Colors.label
        case .tertiary:
            fill = down ? KitButtonStyle.Colors.press : nil
            border = nil
            label = KitButtonStyle.Colors.label
        case .destructive:
            fill = down ? KitButtonStyle.Colors.destructivePressed : KitButtonStyle.Colors.destructive
            border = nil
            label = KitButtonStyle.Colors.labelOnAction
        }
        if !enabled { label = KitButtonStyle.Colors.labelDisabled }
    }
}

private struct KitButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let hierarchy: KitButtonStyle.Hierarchy
    let size: KitButtonStyle.Size
    let fullWidth: Bool
    let leadingIcon: KitIconKind?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let look = KitButtonLook(hierarchy, pressed: configuration.isPressed, enabled: isEnabled)
        let shape = RoundedRectangle(cornerRadius: KitMetrics.Corner.control, style: .continuous)
        let pad = size == .sm ? AppShareDesign.Component.Button.padSm : AppShareDesign.Component.Button.pad
        HStack(spacing: AppShareDesign.Component.Button.iconGap) {
            if let leadingIcon {
                KitIcon(leadingIcon,
                        size: AppShareDesign.Component.Button.icon,
                        role: look.label)
            }
            configuration.label
        }
        .font(size == .sm ? KitType.font(.callout).weight(.semibold) : KitType.font(.headline))
        .foregroundStyle(look.label.color)
        .multilineTextAlignment(.center)
        .padding(.horizontal, pad)
        .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: size.visualHeight)
        .background {
            if let fill = look.fill { shape.fill(fill.color) }
        }
        .overlay {
            if let border = look.border {
                shape.strokeBorder(border.color, lineWidth: KitMetrics.hairline)
            }
        }
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: KitMetrics.Corner.control + KitMetrics.focusOffset + KitMetrics.focusRing,
                                 style: .continuous)
                    .strokeBorder(KitButtonStyle.Colors.focus.color, lineWidth: KitMetrics.focusRing)
                    .padding(-(KitMetrics.focusOffset + KitMetrics.focusRing))
            }
        }
        .frame(minHeight: KitMetrics.minTarget)
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : .easeOut(duration: AppShareDesign.Motion.fast),
                   value: configuration.isPressed)
    }
}

/// A button label with an optional drawn glyph. While `isLoading`, a custom spinner takes its place
/// and the words stay.
public struct KitButtonLabel: View {
    public let title: String
    public var icon: KitIconKind?
    public var isLoading: Bool
    public var role: KitColorRole

    public init(_ title: String, icon: KitIconKind? = nil, isLoading: Bool = false,
                role: KitColorRole = KitTokens.textPrimary) {
        self.title = title
        self.icon = icon
        self.isLoading = isLoading
        self.role = role
    }

    public var body: some View {
        HStack(spacing: AppShareDesign.Component.Button.iconGap) {
            if isLoading {
                KitSpinner(size: AppShareDesign.Component.Button.icon, role: role)
            } else if let icon {
                KitIcon(icon, size: AppShareDesign.Component.Button.icon, role: role)
            }
            Text(title)
        }
    }
}

/// A small ring spinner drawn by the kit, so no button shows a system indicator.
public struct KitSpinner: View {
    public var size: Double
    public var role: KitColorRole
    @State private var turning = false

    public init(size: Double = AppShareDesign.Component.Icon.md, role: KitColorRole = KitTokens.fgBrand) {
        self.size = size
        self.role = role
    }

    public var body: some View {
        Circle()
            .trim(from: 0.15, to: 0.85)
            .stroke(role.color, style: StrokeStyle(lineWidth: max(KitMetrics.hairline, size / 8), lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: 0.8).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
            .accessibilityHidden(true)
    }
}
