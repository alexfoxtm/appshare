import Foundation
import StreamProtocol

/// The installed section of a window list: the `windowPicker` value a phone already reads when it
/// names the installed catalog.
///
/// It lists one `InstalledOfferCatalog` offer's apps by the offer's own opaque ids, with a display
/// name and nothing else about each app. It never opens an app, starts a stream, takes input or asks
/// about a Space or a desktop: it only builds the value.
enum InstalledPickerSection {
    /// The window-picker section for `offer`, or nil when `offer` is not an opaque id.
    ///
    /// Every row is `{id, app, title}`, with the app's display name in both `app` and `title`; a row
    /// whose id is not opaque, or that repeats one, is left out. `icons` holds optional PNG bytes by
    /// bundle id: one is attached as `iconPNG` only when `WindowPickerIcon.encode` accepts it, and
    /// the section advertises the icon format only when a row carries one. No bundle id, path, pid
    /// or window number is written.
    static func state(offer: String, catalog: InstalledOfferCatalog,
                      icons: [String: Data] = [:]) -> WindowPickerState? {
        guard InstalledOfferCatalog.isOpaqueID(offer) else { return nil }
        var seen: Set<String> = []
        var rows: [WindowPickerState.Choice] = []
        for app in catalog.apps {
            guard rows.count < WindowPickerState.maxChoices * WindowPickerState.maxPages else { break }
            guard InstalledOfferCatalog.isOpaqueID(app.id), seen.insert(app.id).inserted else { continue }
            rows.append(WindowPickerState.Choice(id: app.id, app: app.name, title: app.name,
                                                iconPNG: icons[app.bundleID].flatMap(WindowPickerIcon.encode)))
        }
        return WindowPickerState(state: .ready, offer: offer, choices: rows,
                                 icons: rows.contains { $0.iconPNG != nil } ? WindowPickerIcon.version : nil,
                                 catalog: WindowPickerState.installedCatalog)
    }
}
