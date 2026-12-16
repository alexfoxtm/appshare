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
            if let note = presentation.captureStartNote {
                // Plain and short: what failed, and what to do about it, in the host's own words.
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(note)
            }
            if let session = presentation.session {
                StatusRow(row: StatusPresentation.Row(id: "session", symbol: session.symbol, title: session.title,
                                                      detail: session.detail))
            }
            if let source = presentation.source {
                StatusRow(row: source)
            }
            ForEach(presentation.devices) { StatusRow(row: $0) }
            if presentation.moreDevices > 0 {
                StatusRow(row: StatusPresentation.Row(id: "more-devices", symbol: "ellipsis.circle",
                                                      title: "\(presentation.moreDevices) More Device\(presentation.moreDevices == 1 ? "" : "s")",
                                                      detail: "Devices… has them all"))
            }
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
