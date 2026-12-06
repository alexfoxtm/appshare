**Full Screen Mirror fills the screen, and a Dock replaces the desktop pictures (2026-12-05, branch `t3/fullscreen-dock-1206` from main at e88e6aa).**

What the owner asked: Full Screen Mirror should use the whole screen of the iPad Pro 13", the Galaxy Z Fold
and the iPhone Duo, with no black bars, with Fit one tap away. The desktop pictures were slow to respond, so
they go. In their place comes a Dock like the macOS one: in Full Screen Mirror it switches desktops, and in a
window share it switches the shared app's windows.

## Fill and Fit (d918606)

- Apple: `StreamZoom.Framing` (`iOSClient/StreamZoom.swift`). Fill starts where the picture covers the pane,
  and a pinch zooms up to five times that. The offset is kept against the fitted picture rather than the pane,
  so a zoomed letterboxed picture no longer pulls a bar in. The choice is stored in UserDefaults under its name.
- Galaxy: `PictureFill` (`app/.../PictureFill.kt`) gives StreamView the base frame, the pan clamp and the zoom
  clamp. The choice is kept in the viewer's preferences.
- Checks: `Tests/checks/stream-zoom` and `PictureFillTest` run on the qualified panes (iPad 13" both ways,
  Fold cover and inner, Duo closed, open and half folded).

## The Dock in Full Screen Mirror (b7b11d6)

- The model has no drawing and is the same on both viewers: `iOSClient/MirrorDock.swift` and
  `app/.../MirrorDock.kt`. With more than one display, the Dock shows one tile per display, then a divider,
  then one tile per desktop of the shown display, numbered in Mission Control order. The host's per-display
  catalog wins over its single-display list, and a Mac that sends only the list still gets tiles. A
  full-screen app's Space is a numbered tile, because the host sends no icon or name for it.
- `DockPresence` decides when the Dock shows. It is hidden at first. The handle (a tap, or an upward swipe)
  or the toolbar's desktop control shows it. It hides 3 s after the last touch on it, right after a pick, or
  on a tap outside it, and that tap goes no further. The handle fades after 4 s without a touch and comes back
  on one. With VoiceOver or TalkBack on, the handle never fades.
- The Mirror toolbar's actions are also in the Dock, after the tiles: Fill/Fit, Keyboard and Settings.
- Drawing: Apple `DockView.swift` (an overlay above the input view, so a touch on it never reaches the Mac).
  Galaxy `DockBar.kt` (a child of StreamView placed at the bottom of the picture slot, so on a folded screen
  it stays on the picture's page). The Galaxy rail (`MirrorSpacesRail.kt`) and the Apple desktop tiles are
  gone. The Galaxy controls panel keeps its own display picker.
- Checks: `Tests/checks/mirror-dock` (98 checks, 18 mutants) and `MirrorDockTest` run the same cases.

## The Dock in windows mode (8e6854f)

- One tile per window of the shared app, in the header tabs' order, with the shown window current. The last
  tile, Other Apps, opens the window picker. A Mac too old to switch windows in place still lists them, but a
  tap on them does nothing. When the shown window closes, the Dock and its handle go away.
- Apple: `StreamScreen.windowDockLayer`, also in the portrait layout (`PortraitStreamScreen.dock`). Galaxy:
  the same StreamView Dock. `WindowDockTest` (Robolectric) runs it in a real StreamView.

## The desktop pictures removed (7edb9cf)

- Host: the scheduled Space captures are removed (`MirrorSpacePreviewEngine`, `MirrorSpacePreviewLive`,
  `MirrorSpacePreviews`), along with their hello registration, the viewer's return ask, the kind-217 rule in
  `ScopedPublication.allows` and `WindowCatalog.boundedPreviewJPEG`. Mirror input admission has its own rule
  again.
- Wire: kind 217 is retired. A note in `StreamMessageKind` and `Wire.Kind` says not to reuse it. Hello no
  longer has `mirrorWorkspacePreviews`. An older viewer's hello that asks for pictures still decodes with its
  desktops. A 217 from an older Mac parses as `unknown` and is skipped, on both viewers.
- Viewers: no local desktop snapshots, no host pictures and no return ask. The Apple viewer also no longer
  asks for a keyframe on a Space change, because that keyframe only fed the snapshot; the host already
  recovers a keyframe when the desktops change.
- Kept: the picker's window and app previews (213, 215), Space switching and the per-display catalog.
- Checks: `mirror-space-previews` is deleted. `protocol`, `pointer-control` and `display-wake` cover the
  retired kind. `DesktopPicturesRetiredTest` covers the Galaxy hello and kind 217.

## Review 1 fixes

- The Galaxy toolbar's Fit/Fill button switches again (d95a069): the header's gate runs only offered actions,
  and the scale button is now offered whenever the picture is there. `MirrorDockViewTest` runs the real
  StreamView in Full Screen Mirror under Robolectric, with `NamedStrings` for the app's strings.
- The Dock hides 3 s after the last touch even when it opened over a showing handle (0f06162).
  `DockPresence.nextChange` is the deadline of what is visible, so a covered handle's old deadline no longer
  stands in for the Dock's. Both viewers apply each wake and schedule the next even when the model is unchanged,
  so the Galaxy's idle handle fades on time.
- Every Full Screen Mirror session has a Dock (81baf0c): `DockItems.offered` is true with tiles or a shortcut
  that can act, so one display with no Spaces still has its handle, the toolbar's control and the shortcuts.
  On Apple, `MirrorDockShortcut.offers` gives the shortcuts as the toolbar offers them, with Disconnect in
  Settings' place while a change is pending.
- A tap on the Mirror toolbar hides the Dock, and the toolbar's action runs in the same tap (444122a). The
  desktop control still opens and closes the Dock itself.
- The Galaxy Dock opens scrolled to the current tile, even when its tiles came while it was hidden (ffd5fc3).
- Kept as it was: on a Mac older than build 176, which cannot switch windows in place, the window tiles stay
  dimmed and inert, as the header tabs are there, and Other Apps still opens the picker.

## Review 2 fixes

- An older Mac's view-only Full Screen Mirror session has a Dock on the Galaxy too (b8a1cb9). The Dock now
  follows the admitted Mirror picture rather than its control metadata, which an older Mac does not send. The
  tiles, the keyboard and every remote action still follow the control grants. Apple already worked this way.
- On Apple, the Dock and the toolbar's Display control need a live Mirror picture (c4c9bd0,
  `MirrorDockSurface`). Once the Mac's capture stops, or while the display opens, the lock screen shows, a
  sheet covers the picture or the scene is not active, there is no Dock to show and Display is dimmed. A live
  session whose Dock has only the toolbar's actions still has it.
- A tap anywhere outside the Dock hides it, on both viewers (3b0e991): the windows header (a blank part or the
  title), the trackpad, and the whole Mirror toolbar with its padding and notice. A button still acts in the
  same tap. A tap on the picture or the trackpad only hides the Dock and sends nothing to the Mac.
- Only a finger on the Dock restarts its 3 s (4aafbe8). The Dock's own scroll to its current tile, when it
  opens or the Mac changes the desktop, no longer does. On Apple, iOS 18 reports the finger
  (`onScrollPhaseChange`). On iOS 17, `DockScrollTouch` ignores scrolls in the 0.5 s after the Dock's own.
- The Galaxy's Display control opens and closes the Dock while a mode change is pending, as its enabled state
  says (addea00). The display and desktop tiles keep their pending-mode guards.

## Follow-up 294: the Mac's own Dock apps (owner, 2026-12-06)

- Both viewer modes open the Dock on the Mac's own Dock apps, in the Mac's order, pinned closed apps and
  running ones, each with its own icon and a running dot (kind 218, `MacDock.swift`). The Mac advertises
  `WindowList.macDock` 1 only to a paired, encrypted, local session with a viewer mode, while unlocked.
- The Mac reads its Dock read-only (`MacDockReader`): the Dock's accessibility list with AppShare's existing
  Accessibility trust, sorted along the Dock's axis; without it, the saved pinned apps, marked `saved` with a
  note. Each app is verified as the installed-app picker verifies a bundle; apps on other volumes are left out.
- Ids are opaque UUIDs per catalog, bound to the session, the paired key and the viewer-mode selection, valid
  120 s, opens spaced 0.5 s (`MacDockOffers`). A device names no path, bundle, URL or command.
- Full Screen Mirror: under the Mirror control grant only, the Mac opens the app as its Dock tile does (no new
  instance, no prompt), stays in Mirror, and follows the app's front window to another shared display. A Mirror
  picture limited to certain apps refuses an app that is closed.
- App Windows: the app's first window in the picker's order, else a minimized one, else the app; a closed app
  launches through the installed-app pick. It takes the picker's slot like a choose (`grantDock`), so a Dock
  tap never grants more than a pick would.
- The desktops and displays (Mirror) and the shared app's separate windows (App Windows) are the Dock's second
  page, behind Display or Windows. An older Mac keeps the build 293 tiles.
- Full Screen Mirror only: a tap on the live picture with the Dock open hides the Dock and goes on to the Mac
  once, through the picture's own grant and gestures (Alex, 07:05). App Windows, the trackpad and every other
  surface still only hide the Dock.
- Apple's three review findings: in App Windows the Dock's catcher no longer covers the trackpad panel's
  buttons, which act on the first tap; a tap on the mode bar or the keyboard's key bar hides the Dock and still
  acts; on iOS 17 the Dock's scroll view's own pan tells a finger from programmatic motion
  (`DockScrollFinger`), so the Dock hides 3 s after the last finger.

## Dock taps: the grant, the display and the app checked again (review of 22ddbcfa)

- A Full Screen Mirror tap names the control grant the device showed (`MacDockRequest.control`, the scope its
  Mirror input carries). The Mac opens nothing under another grant, so a tap from before Stop Control never acts
  under the next Start Control: “Control changed on the Mac. Try again.”
- Every tap reads the Dock and the tile's app again, off the main thread, before either mode acts. The Dock must
  still list that tile, and the tile must still lead to the same bundle, bundle id and installation
  (`MacDockInstallation`: the bundle folder's identity, and the identity, size and time of its Info.plist and
  executable). An app unpinned, removed or replaced at the same path, even under the same bundle id, opens
  nothing. Icons are cached by installation, so a replaced or updated app shows its own.
- Full Screen Mirror, immediately before the Mac acts and after every wait: the grant, the display (connected,
  awake, the same one, where it was) and the installation (`MacDockMirrorGate`). In a picture that lists its
  processes, a running app is brought forward through Accessibility as that exact process, which never
  launches anything; if it quit meanwhile, the tap is refused. A picture of the whole display still opens the
  app as its Dock tile does.
- App Windows: after the picker's window lookup the running copy must still be the one looked up; right before
  the grant, the installation; a closed app's launch inside the grant keeps checking it.
- At the act itself (independent recheck of 4d4f6024): `MacDockActCheck` reads the installation and the Dock
  again, synchronously, immediately before each thing the Mac does for a tap: Mirror's AX bring-forward and its
  whole-display open; App Windows' launch, reopen (by process or URL), activation, unhide, unminimize, Finder or
  TextEdit window, Activity Monitor window and the focus of the shared window, for running apps as for closed
  ones. `openApplicationBounded` evaluates its caller's predicate, the lock and that check right before its
  workspace request, so a refusal opens nothing. A running app's grant now also keeps checking the installation
  after every wait. An app unpinned with its bundle still installed, or replaced, during a launch, a
  capture-readiness wait or a window lookup gets nothing more done for it.
- Order at the act (independent recheck of afd855de): the check reads the Dock first, its one blocking read, and
  everything after it reads the state after it: the tile as listed now, the app that listed path leads to now
  (a pinned link redirected to another app refuses), and the installation there (a bundle replaced while the Dock
  was read refuses). Its callers then read their own state: the workspace helper the grant, the display, the lock
  and the deadline, immediately before its request; Mirror the grant and the display before its bring-forward.
  The running-app reopen helpers (`ScopedReveal.reopen`) take the check and read it after their
  running-application enumeration, right before the request; the Finder, TextEdit, status menu and Activity
  Monitor helpers read it inside their own checks right before their press; the shared window's focus reads it
  before its AX activation and again before the fallback activation. Replayed with the reviewer's inert
  recording fixture (`~/orca/tmp/as-fullscreen-dock-1206/act-order/record`): every raced case made no request,
  ordinary closed, running, reopen and focus cases one each.
- Checked by `Tests/checks/mac-dock` (the wire, the gate, membership, and real bundles in a scratch folder
  replaced, rewritten and removed) with its mutants, and by `MacDockTest` on the Galaxy.

## Mac status menu

The black block at the top of the Mac's status menu (“Waiting for a Device” and its discovery paragraph,
forced dark, 300 pt) is gone (Alex). Idle reads “No Device Connected” as one ordinary disabled menu item, and
starting reads “Starting…”, both drawn by AppKit in the menu's font, inset and colours. The name devices find
the Mac by is on that line's help tag and in the Pair Device window. A connected device, a stream, an error or
a missing permission keep the card with its details, now in the menu's own appearance: system label colours on
the menu's material, the menu font, its text on the items' 30 pt edge, wrapping at the menu's 360 pt width.
While the menu is open the first item follows each change, the line and the card replacing each other.
Checked by `Tests/checks/status-text` and by a scratch fixture rendering the real menu in light and dark.

## Not done here

- The closed Duo's outer screen keeps the Dock over the picture. A column in the system's side strip is left
  for later.
- AppShare's own virtual display for Full Screen Mirror is the next lane.
- Untested on devices: everything above was checked by unit code and builds only. The owner's pass on each
  device and pose is in the lane's receipt.
