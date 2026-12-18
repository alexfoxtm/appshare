# `match-display`

**Checks:** The display list a Mirror viewer is offered: Match comes after the physical displays in
order for Android 358 and iOS 360 Home Hello payloads through the raw and typed guards, and for the
exact marked `singleWindow` 1. An unmarked viewer keeps only its physical displays, the dedicated
Terminal Hello does not qualify, and a marked Hello with an extra `matchDisplay` key is refused. Host
admission still applies; the current display is never offered again; a list already containing Match
stays unchanged; losing eligibility leaves the live display and the physical exits listed; and at
the 32-display limit Match never displaces a physical display. The coordinator checks read source:
the picker uses the negotiated session flag, only a fresh Match needs the marked session, size and
admission before switching, and creation rechecks the current session after capture qualification.
The test opens no connection and creates no display.

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the sources (one
folder per mutant under `.build/checks/match-display/mutants/`, never the file itself) and requires
this check to fail on every one.

**Compiles:** `Sources/StreamProtocol/Switcher.swift`, `ScopedDivider.swift`, `StreamMessage.swift`
and `Compatibility.swift` as one module with `main.swift` (`module.txt`, `module.py`).
