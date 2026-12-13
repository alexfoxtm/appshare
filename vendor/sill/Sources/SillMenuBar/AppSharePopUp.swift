import AppKit
import SwiftUI

/// A native pop-up button that fills the width SwiftUI offers. A SwiftUI menu `Picker` sizes itself
/// to its current title in a packaged build, whatever frame it's given, so two "equal" columns end up
/// with buttons of different widths. This adapter's width always matches its column, its title is
/// truncated in the middle (an app's name and a window's end both stay visible), and its height is the
/// native one for the environment's control size. An optional placeholder is the `nil` choice.
/// When it's the only item, the button stays enabled, so its title keeps full contrast.
struct AppSharePopUp<Value: Hashable>: NSViewRepresentable {
    struct Choice {
        let value: Value
        let title: String
        var iconURL: URL? = nil
    }

    let placeholder: String?
    let choices: [Choice]
    @Binding var selection: Value?

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> AppShareNativePopUpButton {
        let button = AppShareNativePopUpButton(frame: .zero, pullsDown: false)
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.target = context.coordinator
        button.action = #selector(Coordinator.picked(_:))
        (button.cell as? NSPopUpButtonCell)?.usesItemFromMenu = false
        return button
    }

    func updateNSView(_ button: AppShareNativePopUpButton, context: Context) {
        context.coordinator.selection = $selection
        let titles = (placeholder.map { [$0] } ?? []) + choices.map(\.title)
        let iconURLs: [URL?] = (placeholder == nil ? [] : [nil]) + choices.map(\.iconURL)
        if context.coordinator.titles != titles || context.coordinator.iconURLs != iconURLs {
            // Built item by item: addItem(withTitle:) would drop two windows that share a title.
            let menu = NSMenu()
            for (title, url) in zip(titles, iconURLs) {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                if let url, let image = NSWorkspace.shared.icon(forFile: url.path).copy() as? NSImage {
                    image.size = NSSize(width: 16, height: 16)
                    item.image = image
                }
                menu.addItem(item)
            }
            button.menu = menu
            context.coordinator.titles = titles
            context.coordinator.iconURLs = iconURLs
        }
        let values = (placeholder == nil ? [] : [nil]) + choices.map { Optional($0.value) }
        context.coordinator.values = values
        let index = values.firstIndex(of: selection) ?? 0
        if button.indexOfSelectedItem != index { button.selectItem(at: index) }
        let size = NSControl.ControlSize(context.environment.controlSize)
        button.controlSize = size
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: size))
        button.isEnabled = context.environment.isEnabled
        button.refreshCaption()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AppShareNativePopUpButton, context: Context) -> CGSize? {
        let natural = nsView.intrinsicContentSize
        return CGSize(width: proposal.width ?? natural.width, height: natural.height)
    }

    @MainActor
    final class Coordinator: NSObject {
        var selection: Binding<Value?>
        var titles: [String] = []
        var iconURLs: [URL?] = []
        var values: [Value?] = []

        init(selection: Binding<Value?>) { self.selection = selection }

        @objc func picked(_ sender: AppShareNativePopUpButton) {
            let index = sender.indexOfSelectedItem
            sender.refreshCaption()
            selection.wrappedValue = values.indices.contains(index) ? values[index] : nil
        }
    }
}

final class AppShareNativePopUpButton: NSPopUpButton {
    private let caption = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var lastTitle: String?
    private var lastWidth: CGFloat = 0
    private var lastFont: NSFont?

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        refreshCaption()
    }

    func refreshCaption() {
        guard let cell = cell as? NSPopUpButtonCell,
              let fullTitle = titleOfSelectedItem, let font,
              fullTitle != lastTitle || bounds.width != lastWidth || font != lastFont || caption.image !== selectedItem?.image else { return }
        lastTitle = fullTitle
        lastWidth = bounds.width
        lastFont = font
        toolTip = fullTitle
        setAccessibilityValue(fullTitle)

        // AppKit tail-truncates the selected item's text in some appearances regardless of its
        // lineBreakMode. Give just the closed button a separate caption, leaving the menu intact.
        caption.title = fullTitle
        caption.image = selectedItem?.image
        cell.menuItem = caption
        let width = cell.titleRect(forBounds: bounds).width
        if width > 0 {
            caption.title = Self.displayTitle(fullTitle, font: font, width: width)
            cell.menuItem = caption
        }
        needsDisplay = true
    }

    static func displayTitle(_ title: String, font: NSFont, width: CGFloat) -> String {
        func fits(_ text: String) -> Bool {
            (text as NSString).size(withAttributes: [.font: font]).width <= width
        }
        guard !fits(title), title.count > 1 else { return title }
        let characters = Array(title)
        func shortened(_ count: Int) -> String {
            let endingCount = (count + 1) / 2
            return String(characters.prefix(count - endingCount)) + "…" + String(characters.suffix(endingCount))
        }
        var low = 0
        var high = characters.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if fits(shortened(middle)) { low = middle } else { high = middle - 1 }
        }
        return shortened(low)
    }
}

private extension NSControl.ControlSize {
    init(_ size: SwiftUI.ControlSize) {
        switch size {
        case .mini: self = .mini
        case .small: self = .small
        case .large: self = .large
        case .extraLarge: self = .large
        default: self = .regular
        }
    }
}
