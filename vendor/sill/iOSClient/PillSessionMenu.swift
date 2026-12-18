import SwiftUI
import StreamProtocol
import UIKit

/// The pill's session menu. One native `UIMenu`, so the popover is only as tall as its rows,
/// every row shares the system's height and symbol column, and the three groups are separated
/// by the menu's own dividers. Keyboard, Switch Window, and Disconnect stay on the pill.
enum PillSessionMenu {
    struct Row {
        var title: String
        var symbol: String
        var destructive = false
        /// `nil` is an ordinary row. A value is the native on/off mark beside the same symbol.
        var on: Bool? = nil
        var submenu: [UIMenuElement]? = nil
        var perform: () -> Void = {}
    }

    static func make(_ groups: [[Row]]) -> UIMenu {
        let sections = groups.compactMap { rows -> UIMenu? in
            guard !rows.isEmpty else { return nil }
            return UIMenu(title: "", options: .displayInline, children: rows.map(element))
        }
        return UIMenu(children: sections)
    }

    /// Picker rows: Change view, then Settings and Update. Disconnect is the pill's icon.
    static func pickerPreview() -> UIMenu {
        make([
            [Row(title: "Change view", symbol: "rectangle.3.group")],
            [],
            [
                Row(title: "Settings", symbol: "gearshape"),
                Row(title: "Update from your Mac", symbol: "arrow.down.circle"),
            ],
        ])
    }

    /// Stream rows in the three groups. Close Window is the destructive session row.
    static func streamPreview() -> UIMenu {
        make([
            [
                Row(title: "Change view", symbol: "rectangle.3.group"),
                Row(title: "Fit Window", symbol: "arrow.up.left.and.arrow.down.right"),
                Row(title: "Zoom In", symbol: "plus.magnifyingglass"),
                Row(title: "Zoom Out", symbol: "minus.magnifyingglass"),
                Row(title: "Show Trackpad", symbol: "rectangle.dashed"),
                Row(title: "Full frame rate", symbol: "speedometer", on: false),
            ],
            [
                Row(title: "Choose App", symbol: "macwindow"),
                Row(title: "TwinDesk Fork menus", symbol: "filemenu.and.selection", submenu: [
                    UIAction(title: "File", attributes: .disabled) { _ in },
                ]),
                Row(title: "Microphone", symbol: "mic"),
            ],
            [
                Row(title: "Settings", symbol: "gearshape"),
                Row(title: "Update from your Mac", symbol: "arrow.down.circle"),
                Row(title: "Close Window", symbol: "xmark.app", destructive: true),
            ],
        ])
    }

    private static func element(_ row: Row) -> UIMenuElement {
        let image = (UIImage(systemName: row.symbol) ?? UIImage(systemName: "circle"))?
            .withRenderingMode(.alwaysTemplate)
        if let submenu = row.submenu {
            return UIMenu(title: row.title, image: image, children: submenu)
        }
        let action = UIAction(title: row.title, image: image) { _ in row.perform() }
        if let on = row.on { action.state = on ? .on : .off }
        if row.destructive { action.attributes = .destructive }
        return action
    }
}

#if !PILL_MENU_PREVIEW
/// The ellipsis on the pill. Its menu is `PillSessionMenu`, not the old fixed-height panel.
struct PillSessionMenuButton: View {
    @ObservedObject var client: StreamClient
    let window: WindowInfo?
    let side: CGFloat
    let showTrackpad: Bool
    let openViewerModeChooser: () -> Void
    let trackpad: () -> Void
    let fit: () -> Void
    let zoomBy: (CGFloat) -> Void
    let chooseWindow: () -> Void
    let updateFromMac: () -> Void
    let terminal: () -> Void
    let menusOpened: () -> Void
    let menusClosed: () -> Void
    let settings: () -> Void
    let onShow: () -> Void
    /// Open and closed, so the pill's tuck timer can wait for this menu.
    let onOpenChange: (Bool) -> Void

    private static let accent = Color(hex: 0x78A8FF)
    private static let ink = Color.white.opacity(0.95)
    @State private var open = false

    var body: some View {
        ZStack {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: side < 42 ? 15 : 17, weight: .medium))
                .foregroundStyle(open ? Self.accent : Self.ink)
                .frame(width: side, height: side)
                .background(open ? Color.white.opacity(0.10) : Color.clear, in: Circle())
                .accessibilityHidden(true)
            PillSessionMenuControl(
                menu: menu,
                signature: signature,
                open: $open,
                onShow: onShow,
                menusOpened: menusOpened,
                menusClosed: menusClosed
            )
        }
        .frame(width: side, height: side)
        .contentShape(Circle())
        .onChange(of: open) { _, isOpen in onOpenChange(isOpen) }
    }

    private var signature: String {
        let offer = client.scopedFrameRateOffer
        let previews = client.scopedWindowTabs.tabs.count > 1 ? client.siblingWindowPreviews : nil
        return [
            client.hasNegotiatedViewerModes ? "view" : "",
            window == nil ? "" : "window",
            client.windowPicker != nil && !client.showsInlineAppPicker ? "choose" : "",
            client.menus.hasMenus ? "menus" : "",
            client.menus.app ?? "",
            "\(client.menus.version ?? -1)",
            client.menus.stale ? "stale" : "",
            "\(client.menus.menus.count)",
            showTrackpad ? "pad" : "",
            offer.map { $0.full ? "rate1" : "rate0" } ?? "",
            client.appleUpdateOffered ? "update" : "",
            client.showsSharedWindowActions ? "actions" : "",
            client.macTerminalOffered && !client.hasNegotiatedViewerModes ? (client.macTerminal == nil ? "term0" : "term1") : "",
            client.hostFileReceiveOffered ? "file" : "",
            client.hostMicrophone != nil || client.scopedMicrophoneGrant != nil ? "mic" : "",
            previews.map { $0 ? "prev1" : "prev0" } ?? "",
            client.virtualDesktopConnection === client.connection ? "desk" : "",
        ].joined(separator: "|")
    }

    private var menu: UIMenu {
        PillSessionMenu.make([viewRows, appRows, sessionRows])
    }

    private var viewRows: [PillSessionMenu.Row] {
        var rows: [PillSessionMenu.Row] = []
        if client.hasNegotiatedViewerModes {
            rows.append(PillSessionMenu.Row(title: "Change view", symbol: "rectangle.3.group", perform: openViewerModeChooser))
        }
        if window != nil {
            rows.append(PillSessionMenu.Row(title: "Fit Window", symbol: "arrow.up.left.and.arrow.down.right", perform: fit))
            rows.append(PillSessionMenu.Row(title: "Zoom In", symbol: "plus.magnifyingglass") { zoomBy(1.25) })
            rows.append(PillSessionMenu.Row(title: "Zoom Out", symbol: "minus.magnifyingglass") { zoomBy(0.8) })
            rows.append(PillSessionMenu.Row(
                title: showTrackpad ? "Hide Trackpad" : "Show Trackpad",
                symbol: "rectangle.dashed",
                perform: trackpad
            ))
        }
        if client.scopedFrameRateOffer != nil {
            rows.append(PillSessionMenu.Row(
                title: "Full frame rate",
                symbol: "speedometer",
                on: client.scopedFrameRateOffer?.full ?? false
            ) { [weak client] in
                guard let client, let offer = client.scopedFrameRateOffer else { return }
                client.setFullFrameRate(!offer.full, offered: offer, on: client.connection)
            })
        }
        if let enabled = client.scopedWindowTabs.tabs.count > 1 ? client.siblingWindowPreviews : nil {
            rows.append(PillSessionMenu.Row(
                title: enabled ? "Hide Other Window Previews" : "Show More Window Previews",
                symbol: "photo.on.rectangle"
            ) { [weak client] in
                client?.setSiblingWindowPreviews(!enabled)
            })
        }
        if client.virtualDesktopConnection === client.connection {
            rows.append(PillSessionMenu.Row(
                title: "Virtual Desktop Size",
                symbol: "rectangle.arrowtriangle.2.inward",
                submenu: desktopSizes
            ))
        }
        return rows
    }

    private var desktopSizes: [UIMenuElement] {
        [
            UIAction(title: "Fit the panel", image: UIImage(systemName: "rectangle.arrowtriangle.2.inward")) { [weak client] _ in
                client?.setVirtualDesktopCustom(width: nil, height: nil)
            },
            UIAction(title: "1280×800") { [weak client] _ in client?.setVirtualDesktopCustom(width: 1280, height: 800) },
            UIAction(title: "1600×900") { [weak client] _ in client?.setVirtualDesktopCustom(width: 1600, height: 900) },
            UIAction(title: "1920×1080") { [weak client] _ in client?.setVirtualDesktopCustom(width: 1920, height: 1080) },
        ]
    }

    private var appRows: [PillSessionMenu.Row] {
        var rows: [PillSessionMenu.Row] = []
        if client.windowPicker != nil && !client.showsInlineAppPicker {
            rows.append(PillSessionMenu.Row(title: "Choose App", symbol: "macwindow", perform: chooseWindow))
        }
        if client.menus.hasMenus {
            let title = "\(client.menus.app ?? window?.appName ?? "Mac") menus"
            rows.append(PillSessionMenu.Row(title: title, symbol: MacMenuButton.symbol, submenu: [appMenus]))
        }
        if client.hostMicrophone != nil || client.scopedMicrophoneGrant != nil {
            rows.append(PillSessionMenu.Row(title: "Microphone", symbol: "mic", perform: settings))
        }
        if client.macTerminalOffered && !client.hasNegotiatedViewerModes {
            let openTerminal = client.macTerminal == nil
            rows.append(PillSessionMenu.Row(
                title: openTerminal ? "Open Terminal" : "Close Terminal",
                symbol: "terminal",
                perform: terminal
            ))
        }
        if client.hostFileReceiveOffered {
            rows.append(PillSessionMenu.Row(title: "Send File to Mac…", symbol: "square.and.arrow.up") { [weak client] in
                client?.fileSender.pick()
            })
        }
        return rows
    }

    /// Fetched when the submenu opens, same deferred elements as the old Menus pull-down.
    private var appMenus: UIMenuElement {
        UIDeferredMenuElement.uncached { [weak client] completion in
            let elements = client.map { MacMenuElements.topMenus($0, barIdentifiers: false) } ?? []
            completion(elements.isEmpty ? [MacMenuElements.noteAction("No menus")] : elements)
            DispatchQueue.main.async {
                PillSessionMenuControl.markAppMenusShown()
            }
        }
    }

    private var sessionRows: [PillSessionMenu.Row] {
        var rows: [PillSessionMenu.Row] = [
            PillSessionMenu.Row(title: "Settings", symbol: "gearshape", perform: settings),
        ]
        if client.appleUpdateOffered {
            rows.append(PillSessionMenu.Row(title: "Update from your Mac", symbol: "arrow.down.circle", perform: updateFromMac))
        }
        if client.showsSharedWindowActions {
            let owner = client.connection
            let scope = client.scopedWindowSwitch
            let windowID = window?.id
            rows.append(PillSessionMenu.Row(title: "Close Window", symbol: "xmark.app", destructive: true) { [weak client] in
                client?.requestSharedWindowAction(quit: false, owner: owner, scope: scope, windowID: windowID)
            })
            rows.append(PillSessionMenu.Row(title: "Quit App…", symbol: "power", destructive: true) { [weak client] in
                client?.requestSharedWindowAction(quit: true, owner: owner, scope: scope, windowID: windowID)
            })
        }
        return rows
    }
}

/// Clear button over the ellipsis. `showsMenuAsPrimaryAction` is what sizes the popover to the menu.
private struct PillSessionMenuControl: UIViewRepresentable {
    let menu: UIMenu
    let signature: String
    @Binding var open: Bool
    let onShow: () -> Void
    let menusOpened: () -> Void
    let menusClosed: () -> Void

    final class Coordinator {
        var signature: String?
        var appMenusOpened = false
        var menusOpened: () -> Void = {}
        var menusClosed: () -> Void = {}
        /// The control on screen, so a deferred Mac menu can report that it opened.
        static weak var current: Coordinator?
    }

    static func markAppMenusShown() {
        guard let current = Coordinator.current, !current.appMenusOpened else { return }
        current.appMenusOpened = true
        current.menusOpened()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PillSessionMenuHost {
        let button = PillSessionMenuHost(type: .custom)
        button.showsMenuAsPrimaryAction = true
        button.preferredMenuElementOrder = .fixed
        button.backgroundColor = .clear
        button.isAccessibilityElement = true
        button.accessibilityTraits = .button
        button.accessibilityLabel = "Session controls"
        update(button, context: context)
        return button
    }

    func updateUIView(_ button: PillSessionMenuHost, context: Context) {
        update(button, context: context)
    }

    static func dismantleUIView(_ button: PillSessionMenuHost, coordinator: Coordinator) {
        if Coordinator.current === coordinator { Coordinator.current = nil }
        button.contextMenuInteraction?.dismissMenu()
    }

    private func update(_ button: PillSessionMenuHost, context: Context) {
        Coordinator.current = context.coordinator
        context.coordinator.menusOpened = menusOpened
        context.coordinator.menusClosed = menusClosed
        let binding = $open
        let onShow = self.onShow
        button.onOpenChange = { isOpen in
            DispatchQueue.main.async {
                binding.wrappedValue = isOpen
                if isOpen {
                    onShow()
                } else if context.coordinator.appMenusOpened {
                    context.coordinator.appMenusOpened = false
                    context.coordinator.menusClosed()
                }
            }
        }
        guard context.coordinator.signature != signature else { return }
        context.coordinator.signature = signature
        button.menu = menu
    }
}

private final class PillSessionMenuHost: UIButton {
    var onOpenChange: ((Bool) -> Void)?

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                         animator: UIContextMenuInteractionAnimating?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        onOpenChange?(true)
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         willEndFor configuration: UIContextMenuConfiguration,
                                         animator: UIContextMenuInteractionAnimating?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        onOpenChange?(false)
    }
}
#endif
