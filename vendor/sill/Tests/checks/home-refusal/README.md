# `home-refusal`

**Checks:** the home card's refusal path (2026-12-18, AppShare issue 195). A wrong code stays on the
card under the code field. Expired, closed, stopped, proof-failed and unanswered refusals fold the
card back to the rows, with the refusal text left as `client.status` above the Mac's row, which the
connect screen already shows and announces for VoiceOver. Over a stream the overlay keeps its own
words and there is no home card to fold. `StreamClient.proved`, `StreamClient.homeProof`,
`ConnectScreen`, `AddMacCard` and `PairingProblem` are read together.

**Compiles:** nothing: `rules.py` (Python) reads the viewer's source files and checks those rules.
