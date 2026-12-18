# `iterm-input`

**Checks:** Pins the approved terminal session, prevents input broadcast, and rejects stale targets, secure input, and writes after revocation. A local socket fixture exercises the transport without typing into a live terminal.

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the sources (one folder per mutant under `.build/checks/iterm-input/mutants/`, never the file itself) and requires this check to fail on every one.

**Compiles:** The iTerm2 input adapter and its wire and socket helpers against the shared protocol.

Synthetic windows, sessions, ttys and socket peers only: nothing is typed into a live terminal.
