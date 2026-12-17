# `terminal-persistence`

**Checks:** Reopens the Apple session store from disk with the saved-Mac serializer. The restart check also runs a
real PTY in a synthetic keeper process, on a private test socket, across normal broker exit and
SIGKILL. It checks the kernel peer proof and rejection of unsigned code using the production gate.
A test-only injection admits the unsigned fixture brokers to exercise the keeper lifecycle.
It also suspends the disposable keeper to check lost cleanup replies, generation invalidation
and authoritative counts. The fixture checks final PTY output at process exit, overdue leases,
and the keeper's unassisted exit when its last shell is gone.
The restart fixture kills an entire broker after it records End or clear and before the keeper receives
the command. It also checks delayed startup counts without a viewer and actual PTY input overflow.
A separate filesystem fixture forces a same-key pairing save to fail before live trust can change.
The broker fixtures inject storage in place of the entitled data-protection keychain. They check
blocked handoff, rejected clear and re-enable after process death, and refusal of missing or damaged
protected state. The profile-free path ignores the former filesystem journal.
It also starts a fresh profile-free keeper for first use, removes the expected endpoint
of a separate live keeper, and checks that End, clear, and re-enable fail while that PTY
is still running. The rollback fixture distinguishes unauthorized access to the protected
store from a valid older snapshot supplied by the trusted storage seam.
Explicit disable and End Terminal Sessions also obtain a clear reply after the empty keeper exits.

**Compiles:** The Terminal manager, wire codec, native PTY bridge, and Apple session store with the disposable broker and keeper fixtures.

Run `bash Tests/checks/terminal-persistence/run.sh` from `vendor/sill`.
