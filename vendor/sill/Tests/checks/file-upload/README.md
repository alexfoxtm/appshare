# `file-upload`

**Checks:** The host receiver and Apple sender transfer a file using disposable pairing data. The fixtures exercise handoff, ownership, deduplication, receipts, and rejection of invalid proofs, destinations, and interrupted transfers. Received files are checked against a disposable home: a deleted default folder keeps its upload grant, is made again by the next file, and calls Settings unusable only when it cannot be made; a missing chosen folder stays unusable and is never created. The artifact fixture verifies that the app and Share extension carry the pinned signer and separate entitlements, including the native certificate extraction option.

**Compiles:** The Swift fixture builds the host receiver, the lock policy, stream protocol, Apple sender, inbox and terminal session store. The Python fixture exercises the product artifact checker.

Run `./Tests/checks/file-upload/run.sh` from `vendor/sill`.
