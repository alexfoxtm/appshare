import AppKit
import StreamProtocol

/// One live exact offer's installed-row open: the opaque id is resolved on the catalog that minted
/// it, then that app is opened without activating it. Nothing here chooses a window, starts a
/// stream, takes input or switches a desktop.
enum InstalledOfferOpen {
    /// The verified app an open ask may launch. Its id was spent on the catalog to make it.
    struct Launch: Equatable {
        let app: InstalledOfferCatalog.App
        let url: URL
    }

    /// Resolves `id` on `catalog` for the live offer, or nil: another offer, an unknown or already
    /// spent id, or a bundle that no longer verifies. The id is spent only when it resolves, so a
    /// nil launches nothing.
    static func launch(offer: String, id: String, liveOffer: String?,
                       catalog: inout InstalledOfferCatalog) -> Launch? {
        guard offer == liveOffer,
              let app = catalog.resolve(id),
              let url = InstalledApps.launchURL(for: app.path, bundleID: app.bundleID) else { return nil }
        return Launch(app: app, url: url)
    }

    /// Opens the resolved app without activating it and maps the outcome to the one reply.
    static func reply(for launch: Launch, offer: String, id: String,
                      using opener: InstalledAppOpen.Opener = .workspace) async -> InstalledChooserReply {
        switch await InstalledAppOpen.open(url: launch.url, bundleID: launch.app.bundleID, using: opener) {
        case .opened:
            return InstalledChooserReply(offer: offer, id: id, result: .opened)
        case .alreadyOpen:
            return InstalledChooserReply(offer: offer, id: id, result: .alreadyOpen)
        case .failed(let reason):
            return InstalledChooserReply(offer: offer, id: id, result: .couldNotOpen, note: reason)
        }
    }
}
