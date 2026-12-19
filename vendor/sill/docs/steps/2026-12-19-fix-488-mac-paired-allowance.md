**Issue #488 follow-up: host check README and microphone-trust check copy (2026-12-19, branch `fix/488-mac-paired-allowance` from `origin/mac/0.7.0` at 4db13444).**

## What

Issue #488's Mac host behaviour landed in #514 (`DeviceAccess` makes pairing the only permission for every feature). This follow-up completes the host check's own repository obligations:

- Adds the missing `Tests/checks/device-access/README.md`, so `repo-rules` passes and `list.sh` describes the check.
- Updates `Tests/checks/mic-trust/README.md` and the check's header comment to describe the shipped rule: a paired device is granted with no stored microphone grant, and an unpaired key is refused.

## Verified

- `Tests/checks/repo-rules/run.sh` (11 of 11 rules).
- `Tests/checks/device-access/run.sh` and `--mutants` (3 of 3).
- `Tests/checks/mic-trust/run.sh` and `--mutants` (23 of 23).
- `Tests/checks/mic-wiring/run.sh` and `--mutants` (28 of 28).

## Owed

- Device proof stays with the verify lane: a fresh Duo pairing with the old Mac setting off, Send Files completes, with a screenshot from a build containing #514 and #565.
