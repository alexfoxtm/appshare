import SwiftUI
import StreamProtocol

// Inputs and small controls: a labelled text field with hint and error, the 3 + 3 code input, a
// custom toggle and checkbox, a select and a menu. None of them shows system chrome.

// MARK: - Text field

/// A labelled field: label above, the field, then one hint or error line. The focus ring is drawn
/// outside the field, and the error border replaces the focus border while an error is shown.
public struct KitTextField: View {
    public enum Colors: KitTokenReading {
        public static var fill: KitColorRole { KitTokens.control }
        public static var fillFocused: KitColorRole { KitTokens.controlOpen }
        public static var border: KitColorRole { KitTokens.borderPrimary }
        public static var focus: KitColorRole { KitTokens.borderFocus }
        public static var error: KitColorRole { KitTokens.borderError }
        public static var label: KitColorRole { KitTokens.textSecondary }
        public static var text: KitColorRole { KitTokens.textPrimary }
        public static var placeholder: KitColorRole { KitTokens.textTertiary }
        public static var hint: KitColorRole { KitTokens.textTertiary }
        public static var errorText: KitColorRole { KitTokens.textError }
        public static var disabledText: KitColorRole { KitTokens.textDisabled }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { [
            fill, fillFocused, border, focus, error, label, text, placeholder, hint, errorText,
            disabledText,
        ] }
    }

    private let label: String
    @Binding private var text: String
    private let placeholder: String
    private let hint: String?
    private let error: String?
    private let isSecure: Bool
    @FocusState private var isFocused: Bool

    public init(_ label: String, text: Binding<String>, placeholder: String = "",
                hint: String? = nil, error: String? = nil, isSecure: Bool = false) {
        self.label = label
        self._text = text
        self.placeholder = placeholder
        self.hint = hint
        self.error = error
        self.isSecure = isSecure
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
            Text(label)
                .font(KitType.font(.footnote))
                .foregroundStyle(Colors.label.color)
            field
            if let error {
                message(error, role: Colors.errorText, icon: .error)
            } else if let hint {
                message(hint, role: Colors.hint, icon: nil)
            }
        }
    }

    private var field: some View {
        let shape = RoundedRectangle(cornerRadius: KitMetrics.Corner.control, style: .continuous)
        let borderRole = error != nil ? Colors.error : (isFocused ? Colors.focus : Colors.border)
        let borderWidth = isFocused || error != nil ? KitMetrics.focusRing : KitMetrics.hairline
        return HStack(spacing: AppShareDesign.Space.sm) {
            ZStack(alignment: .leading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(KitType.font(.body))
                        .foregroundStyle(Colors.placeholder.color)
                        .allowsHitTesting(false)
                }
                Group {
                    if isSecure {
                        SecureField("", text: $text)
                    } else {
                        TextField("", text: $text)
                    }
                }
                .textFieldStyle(.plain)
                .font(KitType.font(.body))
                .foregroundStyle(Colors.text.color)
                .focused($isFocused)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.default)
                #endif
            }
        }
        .padding(.horizontal, AppShareDesign.Space.md)
        .frame(minHeight: max(AppShareDesign.Component.Button.md, KitMetrics.minTarget))
        .background(shape.fill((isFocused ? Colors.fillFocused : Colors.fill).color))
        .overlay(shape.strokeBorder(borderRole.color, lineWidth: borderWidth))
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: KitMetrics.Corner.control + KitMetrics.focusOffset + KitMetrics.focusRing,
                                 style: .continuous)
                    .strokeBorder(Colors.focus.color, lineWidth: KitMetrics.focusRing)
                    .padding(-(KitMetrics.focusOffset + KitMetrics.focusRing))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { isFocused = true }
    }

    private func message(_ words: String, role: KitColorRole, icon: KitIconKind?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppShareDesign.Space.xs) {
            if let icon {
                KitIcon(icon, size: AppShareDesign.Component.Icon.sm, role: role)
            }
            Text(words)
                .font(KitType.font(.footnote))
                .foregroundStyle(role.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Code input

/// What the code cells show: the ASCII digits in input order.
public struct KitCodeEntry: Equatable, Sendable {
    public static let count = AppShareDesign.Component.CodeCell.count
    public static let groupSize = 3
    /// Two groups of three: [[0, 1, 2], [3, 4, 5]].
    public static let groups: [[Int]] = stride(from: 0, to: count, by: groupSize).map {
        Array($0..<min($0 + groupSize, count))
    }

    public let digits: [Character]
    public let length: Int

    public init(_ text: String, length: Int = Self.count) {
        self.length = length
        self.digits = Array(text.filter { $0.isASCII && $0.isNumber }.prefix(length))
    }

    public var code: String { String(digits) }
    public var isComplete: Bool { digits.count == length }
    public var activeIndex: Int? { isComplete ? nil : digits.count }

    public func digit(at index: Int) -> Character? {
        digits.indices.contains(index) ? digits[index] : nil
    }
}

/// Six cells in two groups of three, driven by one hidden real text field so input, paste and a
/// hardware keyboard stay native. The cells are drawn by the kit.
public struct KitCodeInput: View {
    public enum Colors: KitTokenReading {
        public static var cellFill: KitColorRole { KitTokens.control }
        public static var cellBorder: KitColorRole { KitTokens.borderPrimary }
        public static var focus: KitColorRole { KitTokens.borderFocus }
        public static var error: KitColorRole { KitTokens.borderError }
        public static var digit: KitColorRole { KitTokens.textPrimary }
        public static var caret: KitColorRole { KitTokens.fgBrand }
        public static var label: KitColorRole { KitTokens.textSecondary }
        public static var hint: KitColorRole { KitTokens.textTertiary }
        public static var errorText: KitColorRole { KitTokens.textError }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { [
            cellFill, cellBorder, focus, error, digit, caret, label, hint, errorText,
        ] }
    }

    private let label: String?
    @Binding private var text: String
    private let hint: String?
    private let error: String?
    private let length: Int
    @FocusState private var isFocused: Bool

    public init(_ label: String? = nil, text: Binding<String>,
                hint: String? = nil, error: String? = nil,
                length: Int = KitCodeEntry.count) {
        self.label = label
        self._text = text
        self.hint = hint
        self.error = error
        self.length = length
    }

    private var entry: KitCodeEntry { KitCodeEntry(text, length: length) }

    private var digits: Binding<String> {
        Binding(get: { entry.code },
                set: { text = KitCodeEntry($0, length: length).code })
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
            if let label {
                Text(label)
                    .font(KitType.font(.footnote))
                    .foregroundStyle(Colors.label.color)
            }
            ZStack {
                TextField("", text: digits)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .frame(width: 1, height: 1)
                    .opacity(0.001)
                    .accessibilityLabel(label ?? "Code")
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .textInputAutocapitalization(.never)
                    #endif
                cells
                    .contentShape(Rectangle())
                    .onTapGesture { isFocused = true }
                    .accessibilityHidden(true)
            }
            if let error {
                message(error, role: Colors.errorText, icon: .error)
            } else if let hint {
                message(hint, role: Colors.hint, icon: nil)
            }
        }
    }

    private var cells: some View {
        ViewThatFits(in: .horizontal) {
            rows.fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal, showsIndicators: false) { rows }
        }
    }

    private var rows: some View {
        // The gap between the two groups is twice the gap inside one: 3 + 3 at a glance.
        HStack(spacing: AppShareDesign.Space.lg) {
            ForEach(KitCodeEntry.groups, id: \.first) { group in
                HStack(spacing: AppShareDesign.Space.sm) {
                    ForEach(group, id: \.self) { index in
                        cell(index)
                    }
                }
            }
        }
    }

    private func cell(_ index: Int) -> some View {
        let active = isFocused && entry.activeIndex == index
        let shape = RoundedRectangle(cornerRadius: KitMetrics.Corner.control, style: .continuous)
        let border: (role: KitColorRole, width: Double) = {
            if error != nil { return (Colors.error, KitMetrics.hairline) }
            return active ? (Colors.focus, KitMetrics.focusRing) : (Colors.cellBorder, KitMetrics.hairline)
        }()
        return ZStack {
            if let digit = entry.digit(at: index) {
                Text(String(digit))
                    .font(KitType.font(.display))
                    .foregroundStyle(Colors.digit.color)
            } else if active {
                Rectangle()
                    .fill(Colors.caret.color)
                    .frame(width: KitMetrics.focusRing,
                           height: AppShareDesign.Component.Button.icon + AppShareDesign.Space.xs)
            }
        }
        .frame(width: AppShareDesign.Component.CodeCell.width,
               height: AppShareDesign.Component.CodeCell.height)
        .background(shape.fill(Colors.cellFill.color))
        .overlay(shape.strokeBorder(border.role.color, lineWidth: border.width))
    }

    private func message(_ words: String, role: KitColorRole, icon: KitIconKind?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppShareDesign.Space.xs) {
            if let icon { KitIcon(icon, size: AppShareDesign.Component.Icon.sm, role: role) }
            Text(words)
                .font(KitType.font(.footnote))
                .foregroundStyle(role.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Toggle

/// A switch drawn by the kit: a pill track and a round knob, with its label and optional hint.
public struct KitToggle: View {
    public enum Colors: KitTokenReading {
        public static var trackOn: KitColorRole { KitTokens.fgBrand }
        public static var trackOff: KitColorRole { KitTokens.control }
        public static var trackBorder: KitColorRole { KitTokens.borderPrimary }
        public static var focus: KitColorRole { KitTokens.borderFocus }
        public static var knob: KitColorRole { KitTokens.textPrimary }
        public static var knobDisabled: KitColorRole { KitTokens.textDisabled }
        public static var label: KitColorRole { KitTokens.textPrimary }
        public static var hint: KitColorRole { KitTokens.textSecondary }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { [
            trackOn, trackOff, trackBorder, focus, knob, knobDisabled, label, hint,
        ] }
    }

    private let label: String
    private let hint: String?
    @Binding private var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool

    public init(_ label: String, isOn: Binding<Bool>, hint: String? = nil) {
        self.label = label
        self.hint = hint
        self._isOn = isOn
    }

    public var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: AppShareDesign.Motion.fast)) {
                isOn.toggle()
            }
        } label: {
            HStack(spacing: AppShareDesign.Space.md) {
                VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                    Text(label)
                        .font(KitType.font(.body))
                        .foregroundStyle(Colors.label.color)
                    if let hint {
                        Text(hint)
                            .font(KitType.font(.footnote))
                            .foregroundStyle(Colors.hint.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Capsule(style: .continuous)
                    .fill((isOn ? Colors.trackOn : Colors.trackOff).color)
                    .overlay(Capsule(style: .continuous)
                        .strokeBorder((isFocused ? Colors.focus : Colors.trackBorder).color,
                                      lineWidth: isFocused ? KitMetrics.focusRing : KitMetrics.hairline))
                    .overlay(alignment: isOn ? .trailing : .leading) {
                        Circle()
                            .fill((isEnabled ? Colors.knob : Colors.knobDisabled).color)
                            .padding(AppShareDesign.Space.xs / 2)
                    }
                    .frame(width: 48, height: 28)
            }
            // The drawn switch stays 48 by 28; the whole row is the hit target.
            .frame(minHeight: KitMetrics.minTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
        .accessibilityAction { isOn.toggle() }
    }
}

// MARK: - Checkbox

/// A square checkbox with a drawn check, its label and optional hint.
public struct KitCheckbox: View {
    public enum Colors: KitTokenReading {
        public static var boxOn: KitColorRole { KitTokens.actionPrimary }
        public static var boxOff: KitColorRole { KitTokens.control }
        public static var border: KitColorRole { KitTokens.borderPrimary }
        public static var focus: KitColorRole { KitTokens.borderFocus }
        public static var check: KitColorRole { KitTokens.textOnAction }
        public static var label: KitColorRole { KitTokens.textPrimary }
        public static var hint: KitColorRole { KitTokens.textSecondary }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { [boxOn, boxOff, border, focus, check, label, hint] }
    }

    private let label: String
    private let hint: String?
    @Binding private var isOn: Bool
    @FocusState private var isFocused: Bool

    public init(_ label: String, isOn: Binding<Bool>, hint: String? = nil) {
        self.label = label
        self.hint = hint
        self._isOn = isOn
    }

    public var body: some View {
        Button { isOn.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: AppShareDesign.Space.md) {
                let shape = RoundedRectangle(cornerRadius: AppShareDesign.Radius.xs, style: .continuous)
                shape
                    .fill((isOn ? Colors.boxOn : Colors.boxOff).color)
                    .overlay(shape.strokeBorder((isFocused ? Colors.focus : Colors.border).color,
                                               lineWidth: isFocused ? KitMetrics.focusRing : KitMetrics.hairline))
                    .overlay {
                        if isOn {
                            KitIcon(.check, size: AppShareDesign.Component.Icon.sm, role: Colors.check)
                        }
                    }
                    .frame(width: AppShareDesign.Component.Icon.md, height: AppShareDesign.Component.Icon.md)
                VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
                    Text(label)
                        .font(KitType.font(.body))
                        .foregroundStyle(Colors.label.color)
                    if let hint {
                        Text(hint)
                            .font(KitType.font(.footnote))
                            .foregroundStyle(Colors.hint.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(minHeight: KitMetrics.minTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "Checked" : "Unchecked")
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }
}

// MARK: - Select

/// A labelled select that opens its own option list below the field. No system menu is shown.
public struct KitSelect<Option: Hashable>: View {
    public enum Colors: KitTokenReading {
        public static var fill: KitColorRole { KitTokens.control }
        public static var fillOpen: KitColorRole { KitTokens.controlOpen }
        public static var border: KitColorRole { KitTokens.borderPrimary }
        public static var focus: KitColorRole { KitTokens.borderFocus }
        public static var error: KitColorRole { KitTokens.borderError }
        public static var listFill: KitColorRole { KitTokens.surface }
        public static var selected: KitColorRole { KitTokens.brandSubtle }
        public static var label: KitColorRole { KitTokens.textSecondary }
        public static var text: KitColorRole { KitTokens.textPrimary }
        public static var hint: KitColorRole { KitTokens.textTertiary }
        public static var errorText: KitColorRole { KitTokens.textError }
        public static var check: KitColorRole { KitTokens.fgBrand }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { [
            fill, fillOpen, border, focus, error, listFill, selected, label, text, hint,
            errorText, check,
        ] }
    }

    private let label: String
    @Binding private var selection: Option
    private let options: [Option]
    private let title: (Option) -> String
    private let hint: String?
    private let error: String?
    @State private var isOpen = false

    public init(_ label: String, selection: Binding<Option>, options: [Option],
                hint: String? = nil, error: String? = nil,
                title: @escaping (Option) -> String) {
        self.label = label
        self._selection = selection
        self.options = options
        self.hint = hint
        self.error = error
        self.title = title
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: AppShareDesign.Layout.lineGap) {
            Text(label)
                .font(KitType.font(.footnote))
                .foregroundStyle(Colors.label.color)
            Button { isOpen.toggle() } label: {
                HStack(spacing: AppShareDesign.Space.sm) {
                    Text(title(selection))
                        .font(KitType.font(.body))
                        .foregroundStyle(Colors.text.color)
                    Spacer(minLength: 0)
                    KitIcon(isOpen ? .chevronUp : .chevronDown,
                            size: AppShareDesign.Component.Icon.sm,
                            role: Colors.label)
                }
                .padding(.horizontal, AppShareDesign.Space.md)
                .frame(minHeight: max(AppShareDesign.Component.Button.md, KitMetrics.minTarget))
                .background(RoundedRectangle(cornerRadius: KitMetrics.Corner.control, style: .continuous)
                    .fill((isOpen ? Colors.fillOpen : Colors.fill).color))
                .overlay(RoundedRectangle(cornerRadius: KitMetrics.Corner.control, style: .continuous)
                    .strokeBorder((error != nil ? Colors.error : (isOpen ? Colors.focus : Colors.border)).color,
                                  lineWidth: isOpen || error != nil ? KitMetrics.focusRing : KitMetrics.hairline))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityValue(title(selection))
            .accessibilityHint(isOpen ? "Options shown" : "Opens options")

            if isOpen {
                VStack(spacing: 0) {
                    ForEach(Array(options.enumerated()), id: \.element) { index, option in
                        Button {
                            selection = option
                            isOpen = false
                        } label: {
                            HStack(spacing: AppShareDesign.Space.sm) {
                                Text(title(option))
                                    .font(KitType.font(.body))
                                    .foregroundStyle(Colors.text.color)
                                Spacer(minLength: 0)
                                if option == selection {
                                    KitIcon(.check, size: AppShareDesign.Component.Icon.sm, role: Colors.check)
                                }
                            }
                            .padding(.horizontal, AppShareDesign.Space.md)
                            .frame(minHeight: KitMetrics.minTarget)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(option == selection ? Colors.selected.color : KitTokens.surface.color.opacity(0))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if index < options.count - 1 {
                            Rectangle()
                                .fill(Colors.border.color)
                                .frame(height: KitMetrics.hairline)
                                .padding(.leading, AppShareDesign.Space.md)
                        }
                    }
                }
                .background(RoundedRectangle(cornerRadius: KitMetrics.Corner.card, style: .continuous)
                    .fill(Colors.listFill.color))
                .overlay(RoundedRectangle(cornerRadius: KitMetrics.Corner.card, style: .continuous)
                    .strokeBorder(Colors.border.color, lineWidth: KitMetrics.hairline))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let error {
                Text(error)
                    .font(KitType.font(.footnote))
                    .foregroundStyle(Colors.errorText.color)
            } else if let hint {
                Text(hint)
                    .font(KitType.font(.footnote))
                    .foregroundStyle(Colors.hint.color)
            }
        }
        .animation(.easeOut(duration: AppShareDesign.Motion.base), value: isOpen)
    }
}

// MARK: - Menu

/// One row in a `KitMenu`.
public struct KitMenuItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let icon: KitIconKind?
    public let isDestructive: Bool

    public init(id: String, title: String, icon: KitIconKind? = nil, isDestructive: Bool = false) {
        self.id = id
        self.title = title
        self.icon = icon
        self.isDestructive = isDestructive
    }
}

/// A trigger button that opens the kit's own menu list. No `Menu`, no system popover.
public struct KitMenu: View {
    public enum Colors: KitTokenReading {
        public static var triggerFill: KitColorRole { KitTokens.control }
        public static var triggerOpen: KitColorRole { KitTokens.controlOpen }
        public static var border: KitColorRole { KitTokens.borderPrimary }
        public static var focus: KitColorRole { KitTokens.borderFocus }
        public static var listFill: KitColorRole { KitTokens.surface }
        public static var label: KitColorRole { KitTokens.textPrimary }
        public static var detail: KitColorRole { KitTokens.textSecondary }
        public static var destructive: KitColorRole { KitTokens.textError }
        public static var press: KitColorRole { KitTokens.pressOverlay }

        public var tokenRoles: [KitColorRole] { Self.all }
        public static var all: [KitColorRole] { [
            triggerFill, triggerOpen, border, focus, listFill, label, detail, destructive, press,
        ] }
    }

    private let title: String
    private let icon: KitIconKind?
    private let items: [KitMenuItem]
    private let onSelect: (KitMenuItem) -> Void
    @State private var isOpen = false

    public init(_ title: String, icon: KitIconKind? = nil, items: [KitMenuItem],
                onSelect: @escaping (KitMenuItem) -> Void) {
        self.title = title
        self.icon = icon
        self.items = items
        self.onSelect = onSelect
    }

    public var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: AppShareDesign.Component.Button.iconGap) {
                if let icon { KitIcon(icon, size: AppShareDesign.Component.Button.icon, role: Colors.label) }
                Text(title).font(KitType.font(.headline))
                KitIcon(.chevronDown, size: AppShareDesign.Component.Icon.sm, role: Colors.detail)
            }
            .foregroundStyle(Colors.label.color)
            .padding(.horizontal, AppShareDesign.Component.Button.pad)
            .frame(minHeight: max(AppShareDesign.Component.Button.md, KitMetrics.minTarget))
            .background(RoundedRectangle(cornerRadius: KitMetrics.Corner.control, style: .continuous)
                .fill((isOpen ? Colors.triggerOpen : Colors.triggerFill).color))
            .overlay(RoundedRectangle(cornerRadius: KitMetrics.Corner.control, style: .continuous)
                .strokeBorder((isOpen ? Colors.focus : Colors.border).color,
                              lineWidth: isOpen ? KitMetrics.focusRing : KitMetrics.hairline))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(isOpen ? "Menu open" : "Opens menu")
        .overlay(alignment: .topLeading) {
            if isOpen {
                menuList
                    .offset(y: max(AppShareDesign.Component.Button.md, KitMetrics.minTarget) + AppShareDesign.Space.xs)
                    .zIndex(1)
            }
        }
        .zIndex(isOpen ? 1 : 0)
    }

    private var menuList: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                Button {
                    isOpen = false
                    onSelect(item)
                } label: {
                    HStack(spacing: AppShareDesign.Space.sm) {
                        if let icon = item.icon {
                            KitIcon(icon, size: AppShareDesign.Component.Icon.sm,
                                    role: item.isDestructive ? Colors.destructive : Colors.detail)
                        }
                        Text(item.title)
                            .font(KitType.font(.callout))
                            .foregroundStyle((item.isDestructive ? Colors.destructive : Colors.label).color)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, AppShareDesign.Space.md)
                    .frame(minHeight: KitMetrics.minTarget)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if index < items.count - 1 {
                    Rectangle()
                        .fill(Colors.border.color)
                        .frame(height: KitMetrics.hairline)
                        .padding(.leading, AppShareDesign.Space.md)
                }
            }
        }
        .frame(minWidth: 200)
        .background(RoundedRectangle(cornerRadius: KitMetrics.Corner.card, style: .continuous)
            .fill(Colors.listFill.color))
        .overlay(RoundedRectangle(cornerRadius: KitMetrics.Corner.card, style: .continuous)
            .strokeBorder(Colors.border.color, lineWidth: KitMetrics.hairline))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}
