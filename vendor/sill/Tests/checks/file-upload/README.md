# `file-upload`

**Checks:** The host receiver and Apple sender transfer a file using disposable pairing data. The fixtures exercise handoff, ownership, deduplication, receipts, and rejection of invalid proofs, destinations, and interrupted transfers. Mac cancel reasons are shown as sentences on the Apple sender. The artifact fixture verifies that the app and Share extension carry the pinned signer and separate entitlements, including the native certificate extraction option.

**Compiles:** The Swift fixture builds the host receiver, stream protocol, Apple sender, inbox and terminal session store. The Python fixture exercises the product artifact checker.

Run `./Tests/checks/file-upload/run.sh` from `vendor/sill`.
