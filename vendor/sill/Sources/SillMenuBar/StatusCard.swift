import AppKit
import SwiftUI

/// The block at the top of the status menu while there is more to say than the header: its
/// explanation, what streams, and one row per device. Hosted in an NSMenuItem's view
/// (StatusMenuTop), it draws in the menu's own appearance, light or dark, on the menu's material:
/// the system's label colours, the menu font, and its text on the menu items' text edge.
struct StatusCard: View {
    let presentation: StatusPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(presentation.header)
                    .font(StatusMenuMetrics.font.bold())
                    // The popover is narrow: a long state line wraps at most
                    // twice and never widens the menu.
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .help(presentation.header)
                if let subtitle = presentation.subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(subtitle)
                }
            }
            if let source = presentation.source {
                StatusRow(row: source)
            }
            ForEach(presentation.devices) { StatusRow(row: $0) }
        }
        .padding(.leading, StatusMenuMetrics.textInset)
        .padding(.trailing, StatusMenuMetrics.trailingInset)
        .padding(.vertical, StatusMenuMetrics.verticalInset)
        // Wraps at one width, so the open menu keeps its width as the rows change; the menu may be
        // wider, and the text stays on the items' edge.
        .frame(width: StatusMenuMetrics.cardWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The card's fixed native metrics (named, as design/README.md asks of a platform metric).
enum StatusMenuMetrics {
    /// The menu items' text edge from the leading edge of an item's view, past the state column
    /// (checkmarks) the status menu always has. Measured in AppKit's rendering on macOS 27.
    static let textInset: CGFloat = 30
    static let trailingInset: CGFloat = 16
    static let verticalInset: CGFloat = 4
    /// The status menu's own width from its items' titles and subtitles (360 pt measured on macOS 27),
    /// so the card's text wraps where theirs would and the card never widens the menu.
    static let cardWidth: CGFloat = 360
    /// The menu's font at its standard size, as the items around the card are drawn.
    static var font: Font { Font(NSFont.menuFont(ofSize: 0)) }
}

/// The first item of the status menu: the status line, one ordinary disabled item that AppKit
/// draws in the menu's own font, inset and colours, or, with more to say, the card. Each new
/// presentation reaches the card at once (`show`), so its size is measured on what it shows, not on
/// the one before. While the menu is open the item follows too (`refresh`): the line's words change,
/// the card's height does, and a change between the line and the card replaces the item.
@MainActor
final class StatusMenuTop {
    private(set) var presentation: StatusPresentation
    let card: NSHostingView<StatusCard>

    init(_ presentation: StatusPresentation) {
        self.presentation = presentation
        card = NSHostingView(rootView: StatusCard(presentation: presentation))
        card.autoresizingMask = [.width]
    }

    func show(_ p: StatusPresentation) {
        guard p != presentation else { return }
        presentation = p
        card.rootView = StatusCard(presentation: p)
    }

    /// `entry` is `MenuBuilder.statusEntry`'s.
    func makeItem(_ entry: MenuEntry) -> NSMenuItem {
        if entry.kind == .card {
            let item = NSMenuItem()
            card.frame = NSRect(origin: .zero, size: card.fittingSize)
            item.view = card
            return item
        }
        let item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.toolTip = entry.help
        return item
    }

    /// Whether `item` is the status line or the card.
    func holds(_ item: NSMenuItem) -> Bool {
        item.view === card || (item.view == nil && item.action == nil && !item.isEnabled && !item.isSeparatorItem)
    }

    /// The open menu's first item, after `show`.
    func refresh(in menu: NSMenu) {
        guard let first = menu.items.first, holds(first) else { return }
        let entry = MenuBuilder.statusEntry(presentation)
        switch (entry.kind, first.view === card) {
        case (.card, true):
            // A device joining makes the card taller; the menu keeps the width it gave the view.
            card.frame.size.height = card.fittingSize.height
        case (.status, false):
            first.title = entry.title
            first.toolTip = entry.help
        default:
            first.view = nil
            menu.removeItem(at: 0)
            menu.insertItem(makeItem(entry), at: 0)
        }
    }
}

private struct StatusRow: View {
    let row: StatusPresentation.Row

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: row.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                    .font(StatusMenuMetrics.font)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    // The full name stays available to the pointer and to VoiceOver.
                    .help(row.title)
                if let detail = row.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .help(detail)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
