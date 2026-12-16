import SwiftUI
import StreamProtocol

// Overlays and feedback: a dialog, a bottom sheet, a toast, an inline banner, a progress bar and an
// empty state. Dialogs and sheets are the kit's own scrim-and-card views; no system alert, sheet or
// presentation chrome is used.

// MARK: - Progress

/// A determinate bar: a control track with a brand fill. Values clamp to 0...1.
public struct KitProgressBar: View {
    public enum Colors: KitTokenReading {
        public static var track: KitColorRole { KitTokens.control }
        public static var fill: KitColorRole { KitTokens.fgBrand }
        public static var label: KitColorRole { KitTokens.textSecondary }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { [track, fill, label] }
    }

    private let value: Double
    private let label: String?

    public init(value: Double, label: String? = nil) {
        self.value = value
        self.label = label
    }

    public var body: some View {
        let fraction = value.isFinite ? min(max(value, 0), 1) : 0
        VStack(alignment: .leading, spacing: AppShareDesign.Space.xs) {
            Capsule(style: .continuous)
                .fill(Colors.track.color)
                .overlay(alignment: .leading) {
                    GeometryReader { geometry in
                        Capsule(style: .continuous)
                            .fill(Colors.fill.color)
                            .frame(width: geometry.size.width * fraction)
                    }
                }
                .frame(height: AppShareDesign.Component.Progress.height)
            if let label {
                Text(label)
                    .font(KitType.font(.footnote))
                    .foregroundStyle(Colors.label.color)
            }
        }
        .accessibilityElement()
        .accessibilityHidden(label == nil)
        .accessibilityLabel(label ?? "")
        .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
    }
}

// MARK: - Empty state

/// The kit's empty state: a featured drawn icon, title, message and the caller's actions.
public struct KitEmptyState<Actions: View>: View {
    public enum Colors: KitTokenReading {
        public static var iconFill: KitColorRole { KitTokens.surface }
        public static var iconBorder: KitColorRole { KitTokens.borderPrimary }
        public static var icon: KitColorRole { KitTokens.fgSecondary }
        public static var title: KitColorRole { KitTokens.textPrimary }
        public static var message: KitColorRole { KitTokens.textSecondary }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { [iconFill, iconBorder, icon, title, message] }
    }

    private let icon: KitIconKind
    private let title: String
    private let message: String
    private let actions: Actions

    public init(icon: KitIconKind, title: String, message: String,
                @ViewBuilder actions: () -> Actions) {
        self.icon = icon
        self.title = title
        self.message = message
        self.actions = actions()
    }

    public var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle().fill(Colors.iconFill.color)
                Circle().strokeBorder(Colors.iconBorder.color, lineWidth: KitMetrics.hairline)
                KitIcon(icon, size: AppShareDesign.Component.FeaturedIcon.glyphLg, role: Colors.icon)
            }
            .frame(width: AppShareDesign.Component.FeaturedIcon.lg,
                   height: AppShareDesign.Component.FeaturedIcon.lg)
            .padding(.bottom, AppShareDesign.Space.xl)
            Text(title)
                .font(KitType.font(.title))
                .foregroundStyle(Colors.title.color)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, AppShareDesign.Space.sm)
            Text(message)
                .font(KitType.font(.body))
                .foregroundStyle(Colors.message.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: AppShareDesign.Space.sm) { actions }
                .padding(.top, AppShareDesign.Space.xl)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: AppShareDesign.Component.EmptyState.maxWidth)
        .frame(maxWidth: .infinity)
    }
}

extension KitEmptyState where Actions == EmptyView {
    public init(icon: KitIconKind, title: String, message: String) {
        self.init(icon: icon, title: title, message: message) { EmptyView() }
    }
}

// MARK: - Alert banner

/// An inline status banner. The words are required, so the hue never carries the status alone.
public struct KitAlertBanner<Actions: View>: View {
    public enum Status: String, CaseIterable, Sendable {
        case success, warning, error

        public var swatch: KitBadgeTone.Swatch {
            switch self {
            case .success:
                return .init(fill: KitTokens.successSubtle, border: KitTokens.successBorder,
                             label: KitTokens.successLabel, mark: KitTokens.successMark)
            case .warning:
                return .init(fill: KitTokens.warningSubtle, border: KitTokens.warningBorder,
                             label: KitTokens.warningLabel, mark: KitTokens.warningMark)
            case .error:
                return .init(fill: KitTokens.errorSubtle, border: KitTokens.errorBorder,
                             label: KitTokens.errorLabel, mark: KitTokens.errorMark)
            }
        }

        public var icon: KitIconKind {
            switch self {
            case .success: return .checkCircle
            case .warning: return .warning
            case .error: return .error
            }
        }
    }

    public enum Colors: KitTokenReading {
        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { Status.allCases.flatMap {
            [$0.swatch.fill, $0.swatch.border, $0.swatch.label, $0.swatch.mark]
        } }
    }

    private let status: Status
    private let message: String
    private let actions: Actions

    public init(_ status: Status, message: String, @ViewBuilder actions: () -> Actions) {
        self.status = status
        self.message = message
        self.actions = actions()
    }

    public var body: some View {
        let swatch = status.swatch
        let shape = RoundedRectangle(cornerRadius: KitMetrics.Corner.card, style: .continuous)
        HStack(alignment: .center, spacing: AppShareDesign.Space.sm) {
            KitIcon(status.icon, size: AppShareDesign.Component.Icon.md, role: swatch.mark)
            Text(message)
                .font(KitType.font(.callout))
                .foregroundStyle(swatch.label.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
        .padding(.horizontal, AppShareDesign.Space.md)
        .padding(.vertical, AppShareDesign.Space.sm)
        .frame(minHeight: KitMetrics.minTarget)
        .background(shape.fill(swatch.fill.color))
        .overlay(shape.strokeBorder(swatch.border.color, lineWidth: KitMetrics.hairline))
        .accessibilityElement(children: .contain)
    }
}

extension KitAlertBanner where Actions == EmptyView {
    public init(_ status: Status, message: String) {
        self.init(status, message: message) { EmptyView() }
    }
}

// MARK: - Toast

/// A floating message in a pill, drawn by the kit. Pair it with `.kitToast`.
public struct KitToast: View {
    public enum Tone: String, CaseIterable, Sendable {
        case info, success, warning, error

        public var swatch: KitBadgeTone.Swatch {
            switch self {
            case .info:
                return .init(fill: KitTokens.surface, border: KitTokens.borderPrimary,
                             label: KitTokens.textPrimary, mark: KitTokens.fgBrand)
            case .success:
                return .init(fill: KitTokens.successSubtle, border: KitTokens.successBorder,
                             label: KitTokens.successLabel, mark: KitTokens.successMark)
            case .warning:
                return .init(fill: KitTokens.warningSubtle, border: KitTokens.warningBorder,
                             label: KitTokens.warningLabel, mark: KitTokens.warningMark)
            case .error:
                return .init(fill: KitTokens.errorSubtle, border: KitTokens.errorBorder,
                             label: KitTokens.errorLabel, mark: KitTokens.errorMark)
            }
        }

        public var icon: KitIconKind {
            switch self {
            case .info: return .info
            case .success: return .checkCircle
            case .warning: return .warning
            case .error: return .error
            }
        }
    }

    public enum Colors: KitTokenReading {
        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { Tone.allCases.flatMap {
            [$0.swatch.fill, $0.swatch.border, $0.swatch.label, $0.swatch.mark]
        } }
    }

    private let message: String
    private let tone: Tone
    private let onDismiss: (() -> Void)?

    public init(_ message: String, tone: Tone = .info, onDismiss: (() -> Void)? = nil) {
        self.message = message
        self.tone = tone
        self.onDismiss = onDismiss
    }

    public var body: some View {
        let swatch = tone.swatch
        HStack(spacing: AppShareDesign.Space.sm) {
            KitIcon(tone.icon, size: AppShareDesign.Component.Icon.sm, role: swatch.mark)
            Text(message)
                .font(KitType.font(.callout))
                .foregroundStyle(swatch.label.color)
                .fixedSize(horizontal: false, vertical: true)
            if let onDismiss {
                Button(action: onDismiss) {
                    KitIcon(.xmark, size: AppShareDesign.Component.Icon.sm, role: swatch.label)
                        .frame(minWidth: KitMetrics.minTarget, minHeight: KitMetrics.minTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, AppShareDesign.Space.md)
        .padding(.vertical, AppShareDesign.Space.sm)
        .background(Capsule(style: .continuous).fill(swatch.fill.color))
        .overlay(Capsule(style: .continuous).strokeBorder(swatch.border.color, lineWidth: KitMetrics.hairline))
        .accessibilityElement(children: .contain)
    }
}

public extension View {
    /// Hosts a toast above the bottom edge and clears it after `seconds`.
    func kitToast(_ message: Binding<String?>, tone: KitToast.Tone = .info,
                  seconds: Double = 3) -> some View {
        overlay(alignment: .bottom) {
            if let text = message.wrappedValue {
                KitToast(text, tone: tone) {
                    withAnimation(.easeOut(duration: AppShareDesign.Motion.base)) {
                        message.wrappedValue = nil
                    }
                }
                .padding(.horizontal, KitMetrics.gutter)
                .padding(.bottom, AppShareDesign.Space.xl)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .task(id: text) {
                    // A newer toast cancels this task; a cancelled timer must never clear it.
                    guard await KitToastLifetime.mayClearAfter(seconds: seconds),
                          message.wrappedValue == text else { return }
                    withAnimation(.easeOut(duration: AppShareDesign.Motion.base)) {
                        message.wrappedValue = nil
                    }
                }
            }
        }
        .animation(.easeOut(duration: AppShareDesign.Motion.base), value: message.wrappedValue)
    }
}

/// The toast timer's lifetime. Kept apart from the view so a test can prove the cancellation
/// rule without a UI-test library: a cancelled timer reports that it may not clear the message.
enum KitToastLifetime {
    /// Waits out `seconds` and returns true only if the wait finished uncancelled.
    static func mayClearAfter(seconds: Double) async -> Bool {
        do {
            try await Task.sleep(for: .seconds(max(seconds, 0)))
        } catch {
            return false
        }
        return !Task.isCancelled
    }
}

// MARK: - Modal

/// A centred dialog over the kit's scrim. Put it in an overlay or a root ZStack.
public struct KitModal<Content: View>: View {
    public enum Colors: KitTokenReading {
        public static var scrim: KitColorRole { KitTokens.scrim }
        public static var fill: KitColorRole { KitTokens.surface }
        public static var border: KitColorRole { KitTokens.borderPrimary }
        public static var title: KitColorRole { KitTokens.textPrimary }
        public static var close: KitColorRole { KitTokens.textSecondary }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { [scrim, fill, border, title, close] }
    }

    @Binding private var isPresented: Bool
    private let title: String
    private let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(isPresented: Binding<Bool>, title: String, @ViewBuilder content: () -> Content) {
        self._isPresented = isPresented
        self.title = title
        self.content = content()
    }

    public var body: some View {
        ZStack {
            if isPresented {
                Colors.scrim.color
                    .ignoresSafeArea()
                    .onTapGesture { dismiss() }
                    .transition(.opacity)
                dialog
                    .transition(reduceMotion ? .opacity : .scale(scale: AppShareDesign.Motion.scaleIn).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: AppShareDesign.Motion.slow), value: isPresented)
        #if os(macOS)
        .onExitCommand { dismiss() }
        #endif
    }

    private var dialog: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Space.lg) {
            HStack(alignment: .firstTextBaseline, spacing: AppShareDesign.Space.sm) {
                Text(title)
                    .font(KitType.font(.title))
                    .foregroundStyle(Colors.title.color)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { dismiss() } label: {
                    KitIcon(.xmark, size: AppShareDesign.Component.Icon.md, role: Colors.close)
                        .frame(minWidth: KitMetrics.minTarget, minHeight: KitMetrics.minTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                #if os(macOS)
                // Escape closes the dialog even when focus is outside it: onExitCommand alone
                // only fires while the focused view is inside the card.
                .keyboardShortcut(.cancelAction)
                #endif
            }
            content
        }
        .padding(AppShareDesign.Space.lg)
        .frame(maxWidth: KitMetrics.dialogMaxWidth)
        .background(RoundedRectangle(cornerRadius: KitMetrics.Corner.card, style: .continuous)
            .fill(Colors.fill.color))
        .overlay(RoundedRectangle(cornerRadius: KitMetrics.Corner.card, style: .continuous)
            .strokeBorder(Colors.border.color, lineWidth: KitMetrics.hairline))
        .padding(KitMetrics.gutter)
        // A dialog is modal to VoiceOver: the controls behind the scrim are out of reach.
        .accessibilityAddTraits(.isModal)
    }

    private func dismiss() { isPresented = false }
}

// MARK: - Sheet

/// A bottom sheet with a grabber, title row and content, over the kit's scrim.
public struct KitSheet<Content: View>: View {
    public enum Colors: KitTokenReading {
        public static var scrim: KitColorRole { KitTokens.scrim }
        public static var fill: KitColorRole { KitTokens.surface }
        public static var border: KitColorRole { KitTokens.borderPrimary }
        public static var grabber: KitColorRole { KitTokens.borderPrimary }
        public static var title: KitColorRole { KitTokens.textPrimary }
        public static var close: KitColorRole { KitTokens.textSecondary }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { [scrim, fill, border, grabber, title, close] }
    }

    @Binding private var isPresented: Bool
    private let title: String
    private let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(isPresented: Binding<Bool>, title: String, @ViewBuilder content: () -> Content) {
        self._isPresented = isPresented
        self.title = title
        self.content = content()
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            if isPresented {
                Colors.scrim.color
                    .ignoresSafeArea()
                    .onTapGesture { dismiss() }
                    .transition(.opacity)
                sheet
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: AppShareDesign.Motion.slow), value: isPresented)
        #if os(macOS)
        .onExitCommand { dismiss() }
        #endif
    }

    private var sheet: some View {
        VStack(spacing: AppShareDesign.Space.md) {
            Capsule()
                .fill(Colors.grabber.color)
                .frame(width: AppShareDesign.Space.xxxl, height: AppShareDesign.Space.xs)
                .padding(.top, AppShareDesign.Space.sm)
            HStack(alignment: .firstTextBaseline, spacing: AppShareDesign.Space.sm) {
                Text(title)
                    .font(KitType.font(.title))
                    .foregroundStyle(Colors.title.color)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { dismiss() } label: {
                    KitIcon(.xmark, size: AppShareDesign.Component.Icon.md, role: Colors.close)
                        .frame(minWidth: KitMetrics.minTarget, minHeight: KitMetrics.minTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                #if os(macOS)
                // Escape closes the sheet even when focus is outside it: onExitCommand alone
                // only fires while the focused view is inside the card.
                .keyboardShortcut(.cancelAction)
                #endif
            }
            .padding(.horizontal, AppShareDesign.Space.lg)
            content
                .padding(.horizontal, AppShareDesign.Space.lg)
                .padding(.bottom, AppShareDesign.Space.xl)
        }
        .frame(maxWidth: KitMetrics.sheetMaxWidth)
        .background(RoundedRectangle(cornerRadius: KitMetrics.Corner.sheet, style: .continuous)
            .fill(Colors.fill.color))
        .overlay(RoundedRectangle(cornerRadius: KitMetrics.Corner.sheet, style: .continuous)
            .strokeBorder(Colors.border.color, lineWidth: KitMetrics.hairline))
        // A sheet is modal to VoiceOver: the controls behind the scrim are out of reach.
        .accessibilityAddTraits(.isModal)
    }

    private func dismiss() { isPresented = false }
}
