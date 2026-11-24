**Open a windowless menu bar app from Choose App (2026-11-24, branch `t3/fix-agent-app-reopen` from main at 04c630b).**

A regular, running Tailscale instance could appear in Choose App with no window, then fall
back to the manual instruction after one app-specific attempt. The host now uses the same
sequence for any eligible app-only pick. The existing catalog and owner rules still govern
which apps can be picked. Finder and TextEdit keep their dedicated commands and 2.5 s waits.

For a generic pick, the host inspects the catalog for up to 1.5 s, unhides and activates the
selected process, then watches for 1.5 s. An existing window or a failed inventory prevents
reopen. For a windowless app, the host submits a LaunchServices reopen for the only running
copy of that bundle, with prompts and running-app substitution disabled, and starts a 2.5 s
poll without waiting for the LaunchServices callback. A window qualifies after reopen only
when it is on screen, listable under the existing rules, absent from the pre-reopen window ID
inventory, and belongs to the selected PID, launch and bundle.

If the catalog still shows no open window, the host spends up to 1 s reading the target's
closed Accessibility extras menus. It requires a current explicit pick on the unlocked
host, capture access, existing Accessibility trust, secure input off, the same launch and
bundle, and a successful empty AX window inventory with no known WindowServer window.
It repeats the gates and inventory before pressing, and checks the command's PID. Refreshes,
catalog construction and sibling follow do not send these actions.

Only top-level `AXMenuItem` entries from the app-owned status menus are candidates.
After folding case and collapsing whitespace, the whole title must be English
`Open` or `Show` followed by the app's localized name, that name plus `Window`, or
`Main Window`. Accents and punctuation remain significant. Menu bar, Dock and login
toggle phrases are excluded. The entry must be enabled, unmarked, and childless.
Unknown or incomplete reads, or any count other than one eligible entry, decline the press.
The host reads menus in place, so there is no opened menu to close.

After the press, the host polls for 2 s and verifies a new window against both pre-action
inventories. If neither path produces a window, the host sends the manual-open note. Finder
and Tailscale retain their existing notes. Both viewers already display the host note after
their existing text safety and length checks.

The generic reveal budgets total 8.5 s. The existing capture requalification can add 3 s
and first-grant serialization up to 2 s. Catalog processing and existing per-read 150 ms AX
timeouts add overhead, while the pick ticket remains the hard publication fence.
`WindowPickerBroker` gives catalog lookup 15 s and a pick or handoff 20 s. iPad waits 20 s
from the pick. Galaxy allows 20 s from the pick including reconnect, a 20 s handoff limit,
and 60 s for the pending catalog.

## Verification

- `Tests/checks/run-all.sh` passed 98 of 98 checks, including `agent-app-reveal` with
  35 of 35 cases. It reported `Pure checks, 669 s in all:` and `All passed.`
  The iTerm fixture used a worktree-local socket.
- `swift build -c release` reported `Build complete! (32.06 sec)`.
- The change is host-only. Client builds were skipped. Verification used pure fixtures and
  compilation. Physical-device behavior and the Tailscale AX menu still need live acceptance.

An app can ignore reopen, publish its commands only while its menu is open, or use a title
outside the safe grammar. macOS can also change the app or menu between the final synchronous
check and delivery.
