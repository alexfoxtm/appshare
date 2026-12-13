# `mirror-dock`

**Checks:** The Dock that replaced the desktop pictures (owner, 2026-12-05). In Full Screen Mirror: one tile
per desktop of the shown display in Mission Control order, numbered, for 1, 16 and 32 desktops; a full-screen
app's Space as a numbered desktop; display tiles first, then a divider, only with more than one display; the
per-display catalog over the single-display list; the current tile marked and unable to act; desktops that act
only with Control and displays only when a display pick is allowed; a Space changed on the Mac moving the
mark. In windows mode: one tile per window of the shared app in the header tabs' order, short titles, the
shown window marked, the picker tile last, an older Mac's windows listed but inert, and no Dock once the shown
window closes. The Dock offered with tiles or a shortcut that can act (one display with no Spaces still has
it), and the Mirror toolbar's actions after the tiles as the toolbar offers them, Settings kept beside
Disconnect while busy and disabled while the Mac is locked. The Mirror Dock and the toolbar's Display control
only over a live Mirror picture: not once
the Mac's capture ended, while the display opens, locked, under a sheet or in a scene that is not active; an
older Mac's picture with no display metadata is live. When the Dock shows and hides (3 s after the last touch
on it, a pick, a tap outside, nothing left to show) and when its handle fades and comes back; the next wake,
which is the deadline of what is visible (a Dock opened over a showing handle wakes at its own 3 s); only a
finger's scroll, not the Dock's own scroll to its current tile, restarts the 3 s; the handle's tap and upward
swipe. With a Mac that serves its Dock (kind 218, 2026-12-06): the Mac's apps first in its order with their own
ids, running dots and no current tile, inert while not allowed; Mirror's desktops and displays and windows mode's
separate windows on the second page (one window makes none; an emptied page falls back to the apps), Other Apps
on the apps page; the page button only on a shown Dock, a touch that restarts the 3 s, hiding back to the apps.
On iOS 17 (`DockScrollFinger`), a drag from 2.77 s to 2.88 s hides at 5.88 s and a lift at 1.5 s with coasting
at 2.4 s hides at 4.5 s: the last finger, not the scroll view's own motion, sets the 3 s.

**Compiles:** `iOSClient/MirrorDock.swift` with the wire types it reads, listed in `module.txt`.
