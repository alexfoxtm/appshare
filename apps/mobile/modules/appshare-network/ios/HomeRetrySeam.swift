/// The one retry after a transport loss, as a pure decision: only the exact
/// saved owner, with its durable Home row, while the embedded engine is
/// running and no Stop/Logout reset is in flight. The engine read is lazy, so
/// a stale owner or row never touches the engine queue. A stale true costs at
/// most one bounded attempt; a false ends the retry window.
enum HomeRetrySeam {
    static func admits(
        ownerCurrent: Bool, durableRow: Bool,
        engine: () -> (running: Bool, resetting: Bool)
    ) -> Bool {
        guard ownerCurrent, durableRow else { return false }
        let state = engine()
        return state.running && !state.resetting
    }
}
