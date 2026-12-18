**The reconnect hold after a window miss (2026-12-18, branch `issue-146-reconnect-hold-reopen` from
`origin/mac/0.7.0`, issue #146).** The issue was reopened as Mac host work after its fix had already
landed on `mac/0.7.0` in #152 (`243fc92d`): `claimBackgroundHold` keeps the hold through a missing or
not-yet-listed window, tells the device with the one-shot switch-failed list, leaves a refused grant
claimable, and clears the hold only on a grant. The source at the branch point already satisfies
that, and `Tests/checks/background-hold/run.sh` passed (10 checks, 13 of 13 mutants).

- Added the half the check did not guard: after a miss the claim's generation is untouched, so the
  same device's next hello before the hold expires can claim it again (`check.py`, 11 checks).
- Added the matching mutant: a miss that sets `lastScopedGeneration` strands the hold and must fail
  the check (`mutants.py`, 14 of 14 caught).
- No host source changed. The hold fix itself is #152's.
