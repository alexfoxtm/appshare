/// How the open status menu's command items go from what they show to what they should, touching
/// only what changed: AppKit keeps the highlighted item and VoiceOver keeps its place when an
/// unrelated command's words change. `StatusItemController.refreshCommandsWhileOpen` applies the
/// steps; the menu's first item (the status line or card) is StatusMenuTop's, not here.
enum MenuLiveRefresh {
    /// One step, in the order it is applied, at an index among the command items (the menu's
    /// items after its first). After `.insert` the menu has one more item there, after `.remove`
    /// one fewer.
    enum Step: Equatable {
        /// The command and its words are the same: the item is left alone.
        case keep(Int)
        /// The same command with new words or state: the item at this index is updated in place.
        case update(Int)
        /// A new item at this index (one whose command changed is removed and inserted here).
        case insert(Int)
        /// The item at this index is gone.
        case remove(Int)
    }

    /// Whether two entries are the same command: its kind and action, and for a submenu its whole
    /// content (a submenu's items are new items, not retitled ones).
    static func sameCommand(_ a: MenuEntry, _ b: MenuEntry) -> Bool {
        guard a.kind == b.kind, a.action == b.action else { return false }
        if !a.children.isEmpty || !b.children.isEmpty { return a == b }
        return true
    }

    /// The steps from `old` to `new`. Commands that stay are matched first (their longest common
    /// order), so a row that survives a change around it is never removed.
    static func steps(old: [MenuEntry], new: [MenuEntry]) -> [Step] {
        var steps: [Step] = []
        var i = 0, j = 0
        for (newIndex, oldIndex) in matches(old: old, new: new) {
            while j < oldIndex { steps.append(.remove(i)); j += 1 }
            while i < newIndex { steps.append(.insert(i)); i += 1 }
            steps.append(old[j] == new[i] ? .keep(i) : .update(i))
            i += 1
            j += 1
        }
        while j < old.count { steps.append(.remove(i)); j += 1 }
        while i < new.count { steps.append(.insert(i)); i += 1 }
        return steps
    }

    /// The longest common subsequence of commands, as (new index, old index) pairs in order.
    private static func matches(old: [MenuEntry], new: [MenuEntry]) -> [(Int, Int)] {
        guard !old.isEmpty, !new.isEmpty else { return [] }
        var lengths = Array(repeating: Array(repeating: 0, count: new.count + 1), count: old.count + 1)
        for i in stride(from: old.count - 1, through: 0, by: -1) {
            for j in stride(from: new.count - 1, through: 0, by: -1) {
                lengths[i][j] = sameCommand(old[i], new[j])
                    ? lengths[i + 1][j + 1] + 1
                    : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }
        var result: [(Int, Int)] = []
        var i = 0, j = 0
        while i < old.count, j < new.count {
            if sameCommand(old[i], new[j]) {
                result.append((j, i))
                i += 1
                j += 1
            } else if lengths[i + 1][j] >= lengths[i][j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        return result
    }
}
