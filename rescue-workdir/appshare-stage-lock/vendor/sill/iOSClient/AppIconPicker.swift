// Adapted from Saffsanity/sill's App Icon picker for AppShare.
// Licensed under Apache-2.0. See ../LICENSE and AppIcon-NOTICE.txt.

import SwiftUI
import UIKit
import StreamProtocol

struct AppIconPicker: View {
    @State private var name: String? = UIApplication.shared.alternateIconName
    @State private var changing = false
    @State private var failed = false
    @ScaledMetric(relativeTo: .body) private var scaledSide: CGFloat = 60
    private var side: CGFloat { min(scaledSide, 96) }
    @ScaledMetric(relativeTo: .footnote) private var scaledColumn: CGFloat = 92
    private var column: CGFloat { max(scaledColumn, side + 20) }

    static var offered: Bool {
        AppIconChoice.offered(supportsAlternateIcons: UIApplication.shared.supportsAlternateIcons)
    }

    static let unsupported = "This device doesn’t support alternate App Icons."

    var body: some View {
        let current = AppIconChoice.current(alternateIconName: name)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(AppIconChoice.Category.allCases.enumerated()), id: \.element) { i, category in
                if i > 0 {
                    // The rows' own divider (HostSettingsPanel's RowDivider): a hairline from the words' inset.
                    Rectangle().fill(Color(hex: AppShareDesign.Border.primary))
                        .frame(height: AppShareDesign.Layout.hairline).padding(.leading, 14)
                }
                shelf(category, current: current)
            }
            if failed {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                    Text(AppIconChoice.failed)
                }
                .font(.footnote)
                .foregroundStyle(Color(hex: AppShareDesign.Text.error))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            name = UIApplication.shared.alternateIconName
        }
    }

    private func shelf(_ category: AppIconChoice.Category, current: AppIconChoice) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(category.title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 14)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(category.choices) { choice in
                        tile(choice, selected: choice == current)
                            .frame(width: column)
                    }
                }
                .padding(.horizontal, max(0, 14 - (column - side - 10) / 2))
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .modifier(StartsAt(anchor: Self.startAnchor(category, current: current)))
        }
        .padding(.vertical, 12)
    }

    private static func startAnchor(_ category: AppIconChoice.Category, current: AppIconChoice) -> UnitPoint {
        let choices = category.choices
        guard let i = choices.firstIndex(of: current), choices.count > 1 else { return .leading }
        return UnitPoint(x: CGFloat(i) / CGFloat(choices.count - 1), y: 0.5)
    }

    private func tile(_ choice: AppIconChoice, selected: Bool) -> some View {
        Button { choose(choice) } label: {
            VStack(spacing: 7) {
                Image(choice.previewImageName)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: side * 0.25, style: .continuous))
                    .padding(5)
                    .overlay {
                        // The icon's own shape, a little larger: its corners are about a quarter of its side.
                        RoundedRectangle(cornerRadius: side * 0.25 + 5, style: .continuous)
                            .strokeBorder(Color(hex: AppShareDesign.Border.brand), lineWidth: 2.5)
                            .opacity(selected ? 1 : 0)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(Palette.control, Palette.fgBrand)
                                .font(.appShare(.headline))
                                .background(Circle().fill(Palette.control).padding(-2.5))
                                .offset(x: 3, y: 3)
                        }
                    }
                VStack(spacing: 1) {
                    Text(choice.title)
                        .font(.footnote.weight(selected ? .semibold : .regular))
                        .foregroundStyle(Palette.text)
                    if let credit = choice.credit {
                        Text(credit)
                            .font(.caption2)
                            .foregroundStyle(Palette.muted)
                    }
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(changing)
        // The button is one element already; its words replace what its picture and lines would say (the
        // picture's asset name among them).
        .accessibilityLabel(choice.spoken)
        .accessibilityHint(selected ? "Current Home Screen icon" : "Sets this as the Home Screen icon")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func choose(_ choice: AppIconChoice) {
        guard !changing else { return }
        failed = false
        name = UIApplication.shared.alternateIconName
        guard case .set(let target) = AppIconChoice.request(choice, from: name) else { return }
        changing = true
        Task { @MainActor in
            do {
                try await UIApplication.shared.setAlternateIconName(target)
            } catch {
                failed = true
            }
            changing = false
            name = UIApplication.shared.alternateIconName
        }
    }

    private struct StartsAt: ViewModifier {
        let anchor: UnitPoint
        func body(content: Content) -> some View {
            if #available(iOS 18.0, *) {
                content.defaultScrollAnchor(anchor, for: .initialOffset)
            } else {
                content
            }
        }
    }
}
