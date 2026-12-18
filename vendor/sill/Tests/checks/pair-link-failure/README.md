# `pair-link-failure`

**Checks:** an outside `appshare://pair` link that does not parse (2026-12-18, AppShare issue 193): `StreamClient.handleOpenURL` records a visible failure (`pairLinkProblem`) and never assigns `pairing`, so a running pairing keeps its progress line; the connect screen (`ConnectScreen` in `ContentView.swift`) and the stream screen (`StreamScreen.swift`) both read that failure and show its text; and a valid link still clears the failure and waits in `pendingLink` for `LinkConfirmation`.

**Compiles:** nothing: `rules.py` (Python) reads the viewer's source files and checks those rules.
