# iPad Choose App and window switching parity

Branch `t3/ipad-parity-gaps` started at `75ee5bf8`.

A sibling can become active on the current socket while an explicit Choose App
selection is in flight. Only a selection made from the waiting screen can finish
from a same-socket window list. From a live share, the client keeps the selection
for `windowSwitch` and still handles denial or loss of picker access.

Reopening the chooser during a denial waits for the three-second cooldown on
that connection. The app-list timeout starts after the request. Closing the
sheet or replacing the session cancels the deferred request.

On a transport failure during `windowSwitch` or `siblingFollow`, the iPad retries
the same pinned Mac and route at Galaxy's one-second interval. The original
20-second deadline still applies. Cancel, an explicit goodbye, and an invalid
pin or returned session end the handoff. The client sends no second app pick.

Switch Window uses the tab model's bounded, sanitized title and untitled label.
The tab strip reveals the selected tab again when its measured width changes.
These changes use the existing wire format.

## Verification

- `swift build -c release` passed.
- `Tests/checks/run-all.sh` passed all 101 checks in 717 seconds. The picker
  check exercises the sibling-list race and a changed host launch. The scoped
  window switch and tab checks passed 49 and 10 assertions respectively.
- `xcodebuild` passed for the generic iOS Simulator destination with task-local
  DerivedData and `CODE_SIGNING_ALLOWED=NO`. The app contains arm64 and x86_64.
- A headless probe ran the iPad request and retry methods with stub transports.
  Four cases passed, covering the deferred request and same-endpoint retry,
  plus cancellation of each.

Rendered resize and live handoffs on an iPad and Mac remain unverified.
