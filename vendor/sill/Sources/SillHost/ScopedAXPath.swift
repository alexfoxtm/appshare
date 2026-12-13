/// A bounded leaf-to-root path. Every element, including the root, must pass the same owner
/// and protection check before the caller can act on anything in the path.
enum ScopedAXPath {
    static func resolve<Element: Equatable>(
        from leaf: Element, through root: Element,
        withinBudget: () -> Bool, allowed: (Element) -> Bool, parent: (Element) -> Element?
    ) -> [Element]? {
        var path: [Element] = []
        var node = leaf
        for _ in 0..<64 {
            guard withinBudget(), !path.contains(node), allowed(node) else { return nil }
            path.append(node)
            if node == root { return withinBudget() ? path : nil }
            guard let next = parent(node) else { return nil }
            node = next
        }
        return nil
    }
}
