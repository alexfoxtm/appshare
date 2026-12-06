"""Mutants of iOSClient/MirrorDock.swift."""
import os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

F = "iOSClient/MirrorDock.swift"

MUTANTS = [
    ("display tiles with one display", F,
     "mirror.displays.count < 2 ? [] :", "mirror.displays.count < 1 ? [] :"),
    ("a display tile acts while current", F,
     "enabled: canPickDisplay && !current)", "enabled: canPickDisplay)"),
    ("the Spaces list wins over the catalog", F,
     "if let topology = mirror.workspaces, topology.valid,", "if let topology = mirror.workspaces, topology.valid, mirror.spaces == nil,"),
    ("the first display's desktops, not the shown one's", F,
     "topology.displays.first(where: { $0.display == mirror.display })", "topology.displays.first"),
    ("desktops numbered from 0", F,
     "label: \"\\(index + 1)\",", "label: \"\\(index)\","),
    ("desktops act without Control", F,
     "enabled: canSwitchDesktop && !current)", "enabled: !current)"),
    ("an invalid Spaces list is used", F,
     "if let spaces = mirror.spaces, spaces.valid {", "if let spaces = mirror.spaces {"),
    ("window tiles act on an older Mac", F,
     "enabled: canSwitch && !tab.selected)", "enabled: !tab.selected)"),
    ("no picker tile", F,
     "return DockItems(leading: leading, trailing: [picker])", "return DockItems(leading: leading, trailing: [])"),
    ("long titles kept whole", F,
     "title.count <= shortTitle ? title :", "true ? title :"),
    ("the Dock never hides by itself", F,
     "if shown, let hideAt, now >= hideAt { hide(at: now) }", "if shown, let hideAt, now >= hideAt + 60 { hide(at: now) }"),
    ("a touch on the Dock does not restart its time", F,
     "if shown { hideAt = now + Self.hideAfter }", "if shown { _ = now }"),
    ("a pick leaves the Dock up", F,
     "mutating func picked(at now: TimeInterval) { hide(at: now) }", "mutating func picked(at now: TimeInterval) {}"),
    ("a tap outside leaves the Dock up", F,
     "mutating func tappedOutside(at now: TimeInterval) { hide(at: now) }", "mutating func tappedOutside(at now: TimeInterval) {}"),
    ("the handle never fades", F,
     "!shown && (assistive || now < handleUntil)", "!shown"),
    ("the handle fades under VoiceOver", F,
     "!shown && (assistive || now < handleUntil)", "!shown && now < handleUntil"),
    ("the Dock needs tiles", F,
     "!isEmpty || shortcutsEnabled.contains(true)", "!isEmpty"),
    ("a shortcut that cannot act offers the Dock", F,
     "shortcutsEnabled.contains(true)", "!shortcutsEnabled.isEmpty"),
    ("Settings while busy, not Disconnect", F,
     "busy ? Offer(shortcut: .disconnect, enabled: true) : Offer(shortcut: .settings, enabled: true)",
     "Offer(shortcut: .settings, enabled: !busy)"),
    ("Fill/Fit acts while busy", F,
     "Offer(shortcut: .framing, enabled: !busy)", "Offer(shortcut: .framing, enabled: true)"),
    ("the keyboard acts without input", F,
     "Offer(shortcut: .keyboard, enabled: !busy && keyboard)", "Offer(shortcut: .keyboard, enabled: !busy)"),
    ("the covered handle's deadline wakes a shown Dock", F,
     "shown ? hideAt : (handleUntil > now ? handleUntil : nil)",
     "[hideAt, handleUntil > now ? handleUntil : nil].compactMap { $0 }.min()"),
    ("a shown Dock is never woken", F,
     "shown ? hideAt :", "shown ? nil :"),
    ("the handle's fade is never woken", F,
     "(handleUntil > now ? handleUntil : nil)", "(nil as TimeInterval?)"),
    ("a faded handle keeps waking", F,
     "(handleUntil > now ? handleUntil : nil)", "(handleUntil as TimeInterval?)"),
    ("a downward swipe shows the Dock", F,
     "let upward = -dy >= slop && -dy > abs(dx)", "let upward = abs(dy) >= slop && abs(dy) > abs(dx)"),
    ("a sideways swipe shows the Dock", F,
     "let upward = -dy >= slop && -dy > abs(dx)", "let upward = -dy >= slop || abs(dx) >= slop"),
]

sys.exit(0 if module.mutate("mirror-dock", MUTANTS, sys.argv[1]) else 1)
