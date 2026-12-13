# `agent-app-reveal`

**Checks:** An explicit app pick attempts reopen, verifies the resulting window, then tries
a unique enabled, unmarked Open/Show window command from the selected app's status menus.
The fixtures cover refusal gates, ambiguous and ineligible commands, localized app names,
the final host notes and the separate Finder and TextEdit steps. All observations and
actions are injected; no app, framework permission or live menu is used.

**Compiles:** `Sources/SillHost/AgentAppReveal.swift` with the scripted observations in `main.swift`.

The injected clock covers a late reopen and a late status command with the original
capture reserve. The check also exercises same-launch identity, AX document versus
menu chrome, retryable catalog failures, and single-line failure reasons.
