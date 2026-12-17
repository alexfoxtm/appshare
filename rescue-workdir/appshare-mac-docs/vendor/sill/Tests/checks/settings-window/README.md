# `settings-window`

**Checks:** the Settings window's fixed size and its screen cap: every tab shows in the same 720×560 content (a 200 pt sidebar beside a 520 pt pane) on any screen that can show it, and on a short screen the cap still wins and the pane scrolls (issue #59, docs/settings-window-plan.md): a 14-inch at its default, larger-text and More Space scalings with and without the Dock, an external 4K display at two scalings, screens above and beside with their own origins, a window partly off the screen above and below, never moved sideways or resized, Sill's virtual display never the screen, the TEST ONLY height; then 20,000 seeded random screens, chromes and frames against the rules' properties

**Compiles:** `Sources/SillMenuBar/SettingsWindowFit.swift`

`run.sh --toolbar` builds the production `SettingsWindowController` (sidebar, tab controller, window) with synthetic panes in a hidden native AppKit window. It asserts the window's style mask is the fixed, non-resizable one, selects every destination, checks that each one mounts its own pane and that every tab reports exactly the same fixed 720×560 content (720×592 frame in this harness), and repeats selection under a 400-point height cap. `SETTINGS_TOOLBAR_SHOT` optionally saves the AppShare sidebar and synthetic General pane. The fixture uses no host, stored settings, permissions or accounts.
