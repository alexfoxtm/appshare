**Revoked AppShare Network connection names this device (2026-12-18, branch `issue-197-revoked-word` from `origin/main` at 34bfd0bf).**

Issue #197. A revoked AppShare Network connection in `StreamClient.embeddedFailure` hard-coded "this iPad" on every device. The revoked sentence now comes from `RemoteCopy.embeddedRevoked(mac:device:)`, called with `StreamClient.deviceWord`, so an iPhone Duo says "this iPhone" and an iPad says "this iPad". The other `embeddedFailure` sentences and `handleOpenURL` are unchanged. Desktop switching stays off.

## Verified

- `Tests/checks/remote-rules/run.sh`: 312 passed, 0 failed, including both words and the `deviceWord` wiring.
- `Tests/checks/remote-rules/run.sh --mutants`: not run here.

## Untested

- On-device iPhone Duo and iPad revoked-connection display. No simulator was opened and no Xcode app build was started here.
