import Foundation

/// The exact live share a note describes. A window share, a Virtual Desktop grant and a
/// device's picker are different owners, so one's note is never read for another.
package enum LiveShareNoteOwner: Equatable {
    case window(UUID)
    case virtualDesktop(UUID)
    case picker(ObjectIdentifier)
}

/// One note and the exact owner that set it. The menu and panel read it only for that owner,
/// and retirement drops it, so a later share never inherits an earlier one's warning.
package struct LiveShareNote: Equatable {
    package let text: String
    package let owner: LiveShareNoteOwner

    package init(text: String, owner: LiveShareNoteOwner) {
        self.text = text
        self.owner = owner
    }

    /// The note for the owner that is live now, never an empty one.
    package static func matching(_ note: LiveShareNote?, owner live: LiveShareNoteOwner?) -> String? {
        guard let note, note.owner == live, !note.text.isEmpty else { return nil }
        return note.text
    }

    /// The note the menu may show beside Stop: only for the exact live owner, while this Mac
    /// shares a window or Virtual Desktop, and never in Mirror.
    package static func shown(_ note: LiveShareNote?, owner live: LiveShareNoteOwner?,
                              sharing: Bool, mirror: Bool) -> String? {
        guard sharing, !mirror else { return nil }
        return matching(note, owner: live)
    }

    /// After its owner retires: nothing, unless the same device keeps its session for a picker,
    /// which becomes the note's owner.
    package static func retired(_ note: LiveShareNote?, keepingPicker id: ObjectIdentifier?) -> LiveShareNote? {
        guard let note, let id else { return nil }
        return LiveShareNote(text: note.text, owner: .picker(id))
    }
}
