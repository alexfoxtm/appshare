import Foundation

// The pop-out window's rules (PopOutWindow.swift), on their own: which new window is the pop-out, and what
// it shows. Pure: Foundation only.
//
// A pop-out is a second system window that shows the picture a viewer window already has. It asks the
// Mac for nothing: no second stream, no display of its own. The picture it shows is the one the viewer's
// display layer is showing, read back each screen refresh. It takes no input.

/// Which new window is the pop-out. Each ask is kept under its own id, with the picture it was made for,
/// and the id travels to the new window inside the activation (PopOutWindow.swift). A new window claims
/// the ask its activation names, and only that one, within `claimWindow` seconds. So two asks made close
/// together never trade pictures, and a window the system makes for any other reason (New Window, a
/// restored scene) carries no id and claims nothing. A failed ask or the time running out ends that ask
/// alone.
struct PopOutRequests<Source> {
    /// How long after the ask its new window may still claim it.
    static var claimWindow: TimeInterval { 5 }

    private var pending: [UInt64: (source: Source, at: TimeInterval)] = [:]
    private var lastID: UInt64 = 0

    /// A new ask for `source`'s picture, kept beside any earlier ones. Returns its id.
    mutating func request(source: Source, now: TimeInterval) -> UInt64 {
        prune(now: now)
        lastID &+= 1
        pending[lastID] = (source, now)
        return lastID
    }

    /// The system refused the ask `id`. Only that ask ends.
    mutating func failed(_ id: UInt64) {
        pending[id] = nil
    }

    /// Whether any ask is still waiting for its window. A fresh window that sees none is an ordinary one
    /// at once; one that sees some waits for its activation to say which, if any, is its own.
    mutating func hasPending(now: TimeInterval) -> Bool {
        prune(now: now)
        return !pending.isEmpty
    }

    /// A fresh window's activation named the ask `id` (nil: it named none). The picture that ask was made
    /// for, once, while it is in time. A nil, unknown, answered or late id gives nil, and no other ask is
    /// touched.
    mutating func claim(id: UInt64?, now: TimeInterval) -> Source? {
        guard let id, let ask = pending.removeValue(forKey: id) else { return nil }
        let age = now - ask.at
        return age >= 0 && age <= Self.claimWindow ? ask.source : nil
    }

    private mutating func prune(now: TimeInterval) {
        pending = pending.filter { _, ask in
            let age = now - ask.at
            return age >= 0 && age <= Self.claimWindow
        }
    }
}

/// What a fresh window's root shows before its activation has said whether it is a pop-out.
enum PopOutRootStart: Equatable {
    /// No ask is waiting: an ordinary viewer window, as ever.
    case viewer
    /// An ask is waiting, so this window may be its own: nothing but black until the activation arrives
    /// or `PopOutWindow.activityWait` passes, whichever is first. Never a viewer that starts browsing.
    case undecided

    static func of(askWaiting: Bool) -> PopOutRootStart { askWaiting ? .undecided : .viewer }
}

/// What the pop-out shows.
enum PopOutShown: Equatable {
    /// The viewer has a session but no picture on screen yet (or the system gives none back).
    case waiting
    /// The viewer's picture.
    case picture
    /// The viewer that opened it has no session any more, or its window is gone.
    case ended

    /// `sourceLive`: the viewer that opened the pop-out still has a session. `hasPicture`: a picture of it
    /// has reached the pop-out since that session (re)started.
    static func of(sourceLive: Bool, hasPicture: Bool) -> PopOutShown {
        guard sourceLive else { return .ended }
        return hasPicture ? .picture : .waiting
    }
}

/// The pop-out takes a new picture from the viewer only when the viewer shows a different one, so a still
/// window costs one compare a refresh, never a copy. The two are compared by identity: the decoder never
/// hands out a buffer the pop-out still holds, so a new picture is always a new buffer.
enum PopOutFrames {
    static func isNew<T: AnyObject>(_ current: T?, after previous: T?) -> Bool {
        guard let current else { return false }
        return current !== previous
    }
}
