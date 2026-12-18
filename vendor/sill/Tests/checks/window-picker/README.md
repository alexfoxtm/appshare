# `window-picker`

**Checks:** AppShare's device-side window choice (kind 202, `WindowList.windowPicker`). Since
2026-11-21, pairing authorizes the choice (Alex). A paired session's request is a lookup that the
catalog fills at once, with no approval at the Mac. The gate (`WindowPickerGate`) offers no picker to an
unknown, unpaired, revoked or locked session, or to a session without Sill.app's policy. It also offers
none while another device's share is live, a manual grant is under way, or another key has a pick in
flight or a handoff. A device whose hello arrives while another holds that share or its pick is
refused with a reason (`refusesHello`), not left with an empty list; a Terminal consent link is
independent, and a Mirror owner still offers Mirror (and may hand it over), so it is not refused
as a window share. Lists are per session; another device may list at the same time. Request spacing
and the denial's cooldown follow the key, so a reconnect does not reset them. Both lapse on schedule,
and their tables stay bounded.

An offer goes to one session and pinned key only. It names choices by opaque per-offer lowercase UUIDs,
valid on every page. Pages hold at most 48 choices, and an offer holds at most 10 pages. A request that
names the live offer pages the same snapshot, clamped to the last page; any other request gets a fresh
offer. Labels are privacy-safe: at most 128/256 code points, no control characters, no separators and no
bidi overrides, with legitimate Unicode kept whole.

The catalog (`WindowPickerCatalog.arrange`) groups choices by app instance (`appID`). Apps with a window
on screen come first, then apps with only minimized windows, then hidden and windowless apps (rows with
`kind` "app" and a `detail`). A shared app name is numbered, and so is a title repeated within one
instance. The grant still checks the exact title.

An offer expires, and the first choose consumes it. A good choose grants exactly one source under a
ticket. Stop, lock, a manual grant and key revocation void every lookup, list, ticket and handoff. A grant
still awaiting then publishes nothing. A stale choose, a failed or unavailable grant (with its note) and a
voided pick or handoff end in `denied`, the device's terminal answer until it asks again. A pick that
never ends frees the slot.

A window switch's handoff of the exact window can be claimed once, by the same key over the same route,
within its lifetime. The wire parses only bounded requests: a page below the cap, a lowercase offer on a
request, and two lowercase UUIDs on a choose. Every new field is optional both ways.

The dedicated one-window link has its own list and may ask once for app icons (never a picture of a
window). `HostViewerModeSession.writeIcon` is the last check before kind 215: only the viewer that asked,
only an id in its pending list, at a bounded rate, size and total, and nothing after a pick or a revoke.
An app name that two different processes share gets no icon.

**Compiles:** `WindowPickerBroker.swift`, `ScopedPublication.swift`, `HostViewerModeSession.swift`, and the
window list and kind 202 types in `Switcher.swift`.

## Galaxy and iPad sibling fixture

With a disposable bundled Mac app, share its untitled main window. From each client,
tap a control that brings up a second listable window titled Settings. Keep an unrelated fixture
window open. The scoped WindowList should show both IDs from the bundled app, with active
following Settings after the pinned reconnect. The unrelated ID should never appear in that list.
Reopen Choose App, expand the fixture app, and select Untitled Window to return to its exact ID.
Repeat with two identical titles and verify the selected row's ID is the one captured.
Exercise a touch tap, secondary click and two-axis scroll after the switch on each client.
