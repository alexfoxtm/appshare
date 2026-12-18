# `microphone-receiver`

**Checks:** A scoped grant admits microphone offers only to its own recipient, generation and microphone permission, and only once activated. A retired scoped grant refuses microphone offers and cannot revoke its replacement; a replacement grant admits offers on the same paired connection. Cutting the connection revokes pairing; an unpaired receiver refuses even a new publication's offer, and a later trust-list sync can pair it again. The fixture feeds messages directly to the receiver and uses its dry sink.

**Mutants:** `run.sh --mutants` changes one behavior at a time in its own copy of the sources (one
folder per mutant under `.build/checks/microphone-receiver/mutants/`, never the file itself) and
requires this check to fail on every one. They cover the admission gate, revocation, activation,
recipient, generation and microphone scope, connection cuts, revoked pairing, the unpaired policy
refusal and trusting the connection again.

**Compiles:** The host microphone receiver, output and routing code, the scoped publication and lock policies, and their audio and protocol dependencies in `module.txt`.
