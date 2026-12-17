import ApplicationServices
import Foundation

/// AppShare: the Accessibility half of RevealScroll, for one stroke and one vertical axis. Bound when the stroke
/// begins to the anchor's semantic region (the nearest landmark on its path to the shared window, else its web
/// area) and dropped with the stroke. It reads only children, position and size of the region's descendants, and of
/// the element it reveals its role and actions; it never reads text, never presses, selects or focuses, and posts no
/// event. Before each reveal the element's path to the shared window is proved again (same process, nothing
/// protected, the region on it) and the grant is asked again.
@MainActor
final class ScopedRevealScroller {
    nonisolated let region: AXUIElement
    private let window: AXUIElement
    private let pid: pid_t
    private let anchor: [AXUIElement]
    private let anchorX: Double
    private let anchorY: Double
    private let visible: CGRect
    private let regionName: String
    private var progress = RevealScroll.Progress()
    private var dead: Set<AXUIElement> = []
    private var target: (element: AXUIElement, frame: CGRect, upward: Bool)?
    private var reference: (element: AXUIElement, frame: CGRect, upward: Bool)?
    private var reported = Set<Bool>()

    /// `path` is the anchor's validated path, leaf first, ending at `window`; `windowFrame` the shared window's frame.
    init?(path: [AXUIElement], window: AXUIElement, pid: pid_t, anchorX: Double, anchorY: Double, windowFrame: CGRect,
          access: ScopedAXAccess) {
        let inside = path.dropLast()
        var found: (AXUIElement, String)?
        for node in inside {
            guard access.hasTime else { return nil }
            if let subrole = Self.string(node, kAXSubroleAttribute, access: access), subrole.hasPrefix("AXLandmark") {
                found = (node, subrole)
                break
            }
        }
        if found == nil, let web = inside.first(where: { Self.string($0, kAXRoleAttribute, access: access) == "AXWebArea" }) {
            found = (web, "AXWebArea")
        }
        guard let (region, name) = found, let frame = Self.frame(region, access: access) else { return nil }
        let visible = frame.intersection(windowFrame)
        guard !visible.isNull, visible.height > 8, anchorY >= visible.minY, anchorY <= visible.maxY else { return nil }
        self.region = region
        self.window = window
        self.pid = pid
        // The anchor's chain inside the region, leaf first: the first of them the snapshot holds is the anchor.
        anchor = Array(inside.prefix { !CFEqual($0, region) })
        self.anchorX = anchorX
        self.anchorY = anchorY
        self.visible = visible
        regionName = name
    }

    /// One vertical delta: `fraction` of `extent` points, content-down positive.
    func move(fraction: Double, extent: Double, allowsAction: () -> Bool) {
        progress.add(fraction * extent)
        let now = ProcessInfo.processInfo.systemUptime
        if progress.settled(now: now) {
            let access = ScopedAXAccess()
            var shift: Double?
            if let reference {
                shift = RevealScroll.shift(from: reference.frame, to: Self.frame(reference.element, access: access),
                                           upward: reference.upward)
            }
            if (shift ?? 0) * progress.direction < 1, let target {
                shift = RevealScroll.shift(from: target.frame, to: Self.frame(target.element, access: access),
                                          upward: target.upward)
            }
            if progress.measured(shift), let target { dead.insert(target.element) }
            target = nil
            reference = nil
            if progress.ended { report("its reveals moved nothing") }
        }
        guard progress.due(now: now, threshold: RevealScroll.threshold * visible.height), allowsAction() else { return }
        reveal(allowsAction: allowsAction)
    }

    private func reveal(allowsAction: () -> Bool) {
        let upward = progress.upward
        let access = ScopedAXAccess()
        defer { progress.attempted(now: ProcessInfo.processInfo.systemUptime) }
        let (elements, nodes, complete) = snapshot()
        let anchorIndex = anchor.lazy.compactMap { leaf in elements.firstIndex { CFEqual($0, leaf) } }.first
        // A few candidates at most per reveal: each costs a path proof.
        for _ in 0..<4 {
            guard access.hasTime else { return }
            guard dead.count < RevealScroll.maxNodes else { progress.end(); return }
            guard let pick = RevealScroll.nearest(nodes, anchor: anchorIndex, anchorY: anchorY, visible: visible,
                                                  upward: upward, excluded: { index in
                                                      let frame = nodes[index].frame
                                                      return self.dead.contains(elements[index]) || (self.regionName == "AXWebArea"
                                                          && (self.anchorX < frame.minX || self.anchorX > frame.maxX))
                                                  }) else {
                // An unfinished snapshot proves nothing about the edge: try again on a later delta.
                if complete {
                    progress.end()
                    report("no content out of view \(upward ? "above" : "below") it may reveal")
                }
                return
            }
            let element = elements[pick]
            guard let path = access.path(from: element, through: window, pid: pid),
                  path.contains(where: { CFEqual($0, region) }) else {
                if access.hasTime { dead.insert(element) }
                continue
            }
            guard let role = Self.string(element, kAXRoleAttribute, access: access),
                  role != (kAXTextFieldRole as String), role != (kAXTextAreaRole as String),
                  access.supports("AXScrollToVisible", on: element) else {
                guard access.hasTime else { return }
                dead.insert(element)
                continue
            }
            let ref = RevealScroll.reference(nodes, target: pick, anchor: anchorIndex, visible: visible, upward: upward)
            guard allowsAction(), access.prepare(element) else { return }
            guard AXUIElementPerformAction(element, "AXScrollToVisible" as CFString) == .success else {
                dead.insert(element)
                continue
            }
            target = (element, nodes[pick].frame, upward)
            reference = ref.map { (elements[$0], nodes[$0].frame, upward) }
            progress.sent(now: ProcessInfo.processInfo.systemUptime)
            return
        }
    }

    /// The region's descendants in document order with their frames, bounded in count and time. `complete` is false
    /// when a bound stopped it.
    private func snapshot() -> (elements: [AXUIElement], nodes: [RevealScroll.Node], complete: Bool) {
        let deadline = ProcessInfo.processInfo.systemUptime + RevealScroll.snapshotBudget
        let names = [kAXChildrenAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXSubroleAttribute, kAXRoleAttribute] as CFArray
        var elements: [AXUIElement] = []
        var nodes: [RevealScroll.Node] = []
        var stack: [AXUIElement] = [region]
        while let node = stack.popLast() {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0, elements.count < RevealScroll.maxNodes else { return (elements, nodes, false) }
            AXUIElementSetMessagingTimeout(node, Float(min(0.025, remaining)))
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(node, names, AXCopyMultipleAttributeOptions(rawValue: 0),
                                                         &values) == .success,
                  let list = values as? [AnyObject], list.count == 5 else { continue }
            if !CFEqual(node, region), (list[3] as? String)?.hasPrefix("AXLandmark") == true || list[4] as? String == "AXWebArea" {
                continue
            }
            let children = (list[0] as? [AnyObject])?.compactMap { item -> AXUIElement? in
                CFGetTypeID(item) == AXUIElementGetTypeID() ? unsafeBitCast(item, to: AXUIElement.self) : nil
            } ?? []
            var origin = CGPoint.zero, size = CGSize.zero
            if CFGetTypeID(list[1]) == AXValueGetTypeID(), CFGetTypeID(list[2]) == AXValueGetTypeID(),
               AXValueGetValue(unsafeBitCast(list[1], to: AXValue.self), .cgPoint, &origin),
               AXValueGetValue(unsafeBitCast(list[2], to: AXValue.self), .cgSize, &size) {
                elements.append(node)
                nodes.append(.init(frame: CGRect(origin: origin, size: size), leaf: children.isEmpty))
            }
            stack.append(contentsOf: children.reversed())
        }
        return (elements, nodes, true)
    }

    /// Says once per direction and stroke why this region did not scroll that way.
    private func report(_ why: String) {
        guard reported.insert(progress.upward).inserted else { return }
        print("scoped scroll: \(regionName) \(progress.upward ? "up" : "down") stops, \(why) (AXScrollToVisible fallback)")
    }

    private static func string(_ node: AXUIElement, _ attribute: String, access: ScopedAXAccess) -> String? {
        var value: CFTypeRef?
        guard access.prepare(node), AXUIElementCopyAttributeValue(node, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func frame(_ node: AXUIElement, access: ScopedAXAccess) -> CGRect? {
        var position: CFTypeRef?
        var origin = CGPoint.zero
        guard access.prepare(node),
              AXUIElementCopyAttributeValue(node, kAXPositionAttribute as CFString, &position) == .success,
              let position, CFGetTypeID(position) == AXValueGetTypeID(),
              AXValueGetValue(unsafeBitCast(position, to: AXValue.self), .cgPoint, &origin),
              let size = access.size(of: node) else { return nil }
        return CGRect(origin: origin, size: size)
    }
}
