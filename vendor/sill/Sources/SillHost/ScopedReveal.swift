import Foundation

/// Title counts for a running app's standard windows. The running list uses them to tell a
/// minimized window from another Space when several windows share a title. Showing, reopening
/// and unminimizing a window lives in ScopedRevealHost.swift.
@MainActor
enum ScopedReveal {
    /// Minimized and not-minimized standard-window counts stored beside `title` for the running list.
    /// Absent when `states` only has the Boolean the checks inject.
    nonisolated static func standardWindowCounts(_ states: [String: Bool], title: String) -> (minimized: Int, open: Int)? {
        let suffix = "\u{0}\(title)"
        for key in states.keys where states[key] == true && key.hasPrefix(countKeyPrefix) && key.hasSuffix(suffix) {
            let body = key.dropFirst(countKeyPrefix.count).dropLast(suffix.count)
            let parts = body.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[2].isEmpty,
                  let minimized = Int(parts[0]), let open = Int(parts[1]),
                  minimized >= 0, open >= 0, minimized + open > 0 else { continue }
            return (minimized, open)
        }
        return nil
    }

    private nonisolated static let countKeyPrefix = "\u{0}sill-ax:"

    nonisolated static func standardWindowCountKey(_ title: String, minimized: Int, open: Int) -> String {
        "\(countKeyPrefix)\(minimized):\(open):\u{0}\(title)"
    }

}
