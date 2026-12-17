# `virtual-desktop-mode`

**Checks:** Host-approved opt-in beside AppShare's one-window share, dedicated display and recipient ownership, capture and input fencing, and the Mac-only display hold. A window-picker or viewport message is routed by `VirtualDesktopMode.scopedPickerRoute`: a selected Windows pick, a legacy window pick, a Windows viewport, and a permitted Mirror pick, each with the selection and foreground witness that callback gets. The check calls that function. It also reads `StreamCoordinator.swift` and requires every catalog producer to send the committed window only, with catalog materialization and the live reads before the final ticket check and the binding open. The menu's Virtual Desktop viewer and control come only from the verified live publication that matches the grant, never from the host's session while a start is still placing its window.

**Compiles:** `VirtualDesktopMode.swift`, `StreamRate.swift`, `DisplayTopology.swift`, and `DesktopDisplays.swift` with the policy fixture.

The default route is the existing scoped share. A dedicated display starts only for the one paired recipient that advertised `Hello.virtualDesktop`, and only for a bundle the Mac named. A physical id, the main display, or a display that already existed does not start it.

Viewing and control are separate. The grant ends on stop, disconnect, revoke, lock, off-console, an approval change, or a display whose object, id or topology no longer matches. Stop and disconnect may keep the display object for the Mac's 5 or 30 seconds (`4a601439`, 5 by default) after the grant, wake and input are already gone. Lock and revoke do not use that wait.

Headless display support owns creation and topology when no physical screen works. This mode does not.

```
Tests/checks/virtual-desktop-mode/run.sh
Tests/checks/virtual-desktop-mode/run.sh --mutants
```
