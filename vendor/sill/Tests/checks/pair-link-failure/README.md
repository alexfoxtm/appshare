# `pair-link-failure`

**Checks:** an outside `appshare://pair` link that does not parse (2026-12-18, AppShare issue 193): `StreamClient.handleOpenURL` records a visible failure (`pairLinkProblem`) and never assigns `pairing`, so a running pairing keeps its progress line; the connect screen (`ConnectScreen` in `ContentView.swift`) and the stream screen (`StreamScreen.swift`) both read that failure and show its text; every other live session (Full Screen Mirror, a locked Mac, an unavailable terminal, the connected landing) gets it from the connected root's overlay in `ContentView.swift`, spoken, while StreamScreen keeps its own; and a valid link still clears the failure and waits in `pendingLink` for `LinkConfirmation`.

**Compiles:** nothing: `rules.py` (Python) reads the viewer's source files and checks those rules.
