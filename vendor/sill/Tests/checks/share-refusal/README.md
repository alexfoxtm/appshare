# `share-refusal`

**Checks:** The share handoff's receiver refuses a second batch while one is arriving. The sender gets `.rejected(.busy)`. The first batch keeps its staging, finishes and is acked `received`. A batch the target does not take is `.rejected(.notAccepted)`. The ack stays one byte.

**Compiles:** `iOSClient/SharedInbox.swift` with `Sources/StreamProtocol`.

Run `./Tests/checks/share-refusal/run.sh` from `vendor/sill`.
