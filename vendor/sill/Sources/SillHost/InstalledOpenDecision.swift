import Foundation
import StreamProtocol

/// Whether a kind 202 open ask may run on a connection's live exact offer, and the sentence it gets
/// when it may not. The offer is dead when the foreground, the session's one selection, the console
/// lock, the retained exact choices or the connection's route no longer match the ask; a live offer
/// whose installed page is gone is refused differently, and so is a page whose row no longer names a
/// launchable app.
enum InstalledOpenDecision: Equatable {
    case admit
    case refuse(Refusal)

    enum Refusal: Equatable {
        case offerNotLive
        case catalogMissing

        /// One short sentence, at the reply's bound.
        var note: String { InstalledChooser.boundedNote(rawNote) }

        private var rawNote: String {
            switch self {
            case .offerNotLive: return "That offer is no longer live."
            case .catalogMissing: return "That offer has no installed apps page."
            }
        }
    }

    /// The live-offer facts an open is judged on, read before the launch and again after its await.
    /// `page` is the installed page stored for the connection, nil when the catalog ask never
    /// finished or its page was dropped.
    struct Facts: Equatable {
        var foreground: Bool
        var askedOffer: String
        var selection: Selection?
        var lockRevision: UInt64
        var retained: Retained?
        var recipientCurrent: Bool
        var windowsOffered: Bool
        var page: Page?

        struct Selection: Equatable {
            var id: UUID
            var offer: String?
            var lockRevision: UInt64
        }

        struct Retained: Equatable {
            var selection: UUID
            var offer: String
            var sameConnection: Bool
        }

        struct Page: Equatable {
            var selection: UUID
            var offer: String
        }
    }

    /// The sentence when the live page's row no longer resolves to a launchable app.
    static let appUnavailableNote = InstalledChooser.boundedNote("That app is no longer available.")

    /// Admit only the exact ask on the live offer and its stored page; otherwise say which refusal.
    static func decide(_ facts: Facts) -> InstalledOpenDecision {
        guard facts.foreground,
              let selection = facts.selection,
              let offer = selection.offer,
              offer == facts.askedOffer,
              selection.lockRevision == facts.lockRevision,
              let retained = facts.retained,
              retained.selection == selection.id,
              retained.offer == offer,
              retained.sameConnection,
              facts.recipientCurrent,
              facts.windowsOffered else { return .refuse(.offerNotLive) }
        guard let page = facts.page, page.selection == selection.id, page.offer == offer else {
            return .refuse(.catalogMissing)
        }
        return .admit
    }

    /// The reply an open sends after its launch: the launch's own while the same offer is still
    /// live, otherwise couldNotOpen with the refusal's sentence. Every note is bounded.
    static func answer(_ launched: InstalledChooserReply, facts: Facts) -> InstalledChooserReply {
        switch decide(facts) {
        case .admit:
            return launched.bounded
        case .refuse(let refusal):
            return InstalledChooserReply(offer: launched.offer, id: launched.id,
                                         result: .couldNotOpen, note: refusal.note).bounded
        }
    }
}
