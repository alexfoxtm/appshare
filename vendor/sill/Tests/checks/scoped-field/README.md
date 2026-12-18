# `scoped-field`

**Checks:** A click on a nested text element binds one exact editor. A kind 201 message inserts
printable Unicode into that field, only once, and confirms it only after verification. Replayed
or revoked tokens, a different window or process, secure ancestors, conflicting focus, and drafts
containing control keys cannot write. An uncertain write never retries. The shared AX ancestry walk
reaches a deep approved root and rejects cycles, protected ancestors, and expired work. The wire
guards refuse another message kind, a malformed or oversized payload, an invalid token, and a
scope-only or wrong-action tap; tagged Mirror releases encode only left-up pointers with valid
tokens and scopes. Selecting replaces the prior binding, a failed focus or lost focus/action gate,
and a changed focus epoch clear it; verification retries before reporting unknown; a continuation
is returned only when offered; an already resolved editor is not adopted again.

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the sources (one
folder per mutant under `.build/checks/scoped-field/mutants/`, never the file itself) and requires
this check to fail on every one. The mutants cover the AX path's cycle, budget and allowed-node
checks; foreign/protected/leaf/unavailable targets; select clear/proposal/focus failure; token and
binding epoch, action-gate and focus-loss guards; write consumption and verification retry;
continuation rules; wire kind/size/token/text controls; tap decision and tagged-release encoding;
and the coordinator's advertised tap scope and Home Mirror press ordering. Fresh cases in
`main.swift` add short-cycle, root-budget, foreign-owned target, leaf-select, focus-failure,
refresh, malformed/oversized wire, retry, continuation, invalid text/tap, wrong-action tagged
release and already-resolved adoption checks that the original fixture did not reach. The
wrong-action release check was added for a surviving mutant; the expensive receive-gate and
epoch checks are both cleared through the duplicated guards in `ScopedFieldEditor.receive`.

**Compiles:** The production field editor, wire request and receipt, frame types, and window catalog
with an isolated Accessibility tree. This fixture does not request OS permissions or send a prompt.
