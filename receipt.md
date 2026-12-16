# Mac 363 Mirror teardown review

The incremental patch applies to AppShare commit `51a66697cb29cdd366eba277600601f7043ed7e3`. Source files came from `git show` on the pinned commit in `~/orca/workspaces/appshare-mac-menufix`. All writes stayed in the assigned T3 checkout. The resulting tree is an offline reconstruction. No commit, push, install, service, device, live window, or shared checkout change.

| Artifact | Digest |
| --- | --- |
| Base Git tree | `f441c4f184c1c4b8eca3946f349360419432bc20` |
| Patched Git tree | `5e3674649af6d35737006e09a115af4196da4924` |
| mac363.patch SHA-256 | `b19ca0dddb2a87a54d146a3c304f82fce0b82f4c1da518e4164e78354f0e85f8` |
| mac363-proof.tar.gz SHA-256 | `698a4b3cd4c5edf6442d346cff8f32b53de2ceffa24d567638a7f9b34847410b` |

## Behavior to review

- Full Stop detaches the matching display from live ownership, revokes the exact publication (picture, input, sound subscription and microphone grant), releases held input, clears audio state and synchronously fences the microphone before prompt dismissal and deferred restoration. The fail-closed withdrawal path also uses full Stop. Stop Control alone retains picture and audio.
- The pending layout holds only the detached display. A matching retry token and layout identity are required to complete the attempt. A repeated Stop cannot refresh the deadline. The old attempt cannot update a replacement selection’s note or destroy its display. Same-connection replacement waits within the existing six-second cleanup allowance.
- I chose a 3.4-second normal retirement budget for up to two 1.5-second moves plus observation time. The coordinator rechecks at 100 ms intervals and releases on verified success or expiry. Quit uses the earlier applicable deadline under the existing 2.4-second exit budget. The deadline bounds retry admission. An in-progress AX call or main-actor scheduling can add latency. A failed or late OS move can still leave an unrestored window after expiry.
- A suspended gather now returns failure without doing its own second restore. The coordinator restores failures only while it owns the layout.

## Verification

All 269 extracted base files matched their Git blob IDs. The isolated Git index reproduced the original tree, accepted the patch with whitespace errors forbidden, passed the cached diff and reverse-apply checks, and produced byte-identical files to the tested sources. I also ran the extraction and patch replay in a second directory and compared the six source digests.

Swift 6.4.2, arm64, macOS 14 deployment target. All 188 SillHostCore Swift source files passed direct typechecking with the original Swift dependency modules and local C header module maps. The final log has 11 warnings on unchanged lines. The first run identified a missing main actor annotation and overlapping edits. The final run used stable inputs. No app linking, signing, packaging, hardware media, AX, or real Space movement was exercised.

The retained scoped-audio regression checks coordinator source ordering and uses real ScopedPublication methods for stale replies on the same recipient. The new check failed on the original coordinator and passed after application. The separate probe compiles the production stop, control retirement, microphone clearing, restore, retry and exit drain methods with the real publication fence. Display, monitor, AX, injection, capture, microphone and prompt behavior use synthetic stand-ins. A delayed layout reports completion on its third attempt. The probe inserts replacement ownership before the retry finishes to check isolation.

```text
Independent Mirror viewers: 68 passed, 0 failed
mirror-control-consent: 103 passed, 0 failed
virtual-desktop-mode: ok
Scoped app sound holds: capability, consent, listen per grant and arm, recipient isolation, Stop, switch and the wire.
Mirror sound and microphone grants stay independent and end without ending the picture.
Full Mirror Stop fences picture, input, audio and mic. Late answers leave the replacement alone.
PASS late attempts 3 elapsed 0.226493041 seconds
PASS immediate
PASS quit attempts 3 elapsed 0.0411155 seconds
PASS controlThenStop attempts 4 elapsed 0.217313083 seconds
PASS timeout attempts 33 elapsed 3.402580167 seconds
```

The base and each single-change mutation compiled and failed the synthetic probe as intended.

| Input | Observed failure |
| --- | --- |
| Original | FAIL AX entered with live media |
| Restore inside control retirement | FAIL mic not fenced |
| Immediate display destruction | FAIL outstanding move lost |
| Missing mic fence | FAIL mic not fenced |
| Missing generation revoke | FAIL AX entered with live media |

## Reproduction

In a fresh writable directory containing the patch and proof archive, run the following on a Mac with Swift and a local AppShare repository containing the pinned commit. The archive contains the scripts and original logs. Extract in a separate directory to keep the original evidence when rerunning.

```sh
set -eu
tar -xzf mac363-proof.tar.gz
python3 .mac363/reproduce.py "$HOME/orca/workspaces/appshare-mac-menufix" mac363.patch
source .mac363/env.sh
bash .mac363/typecheck.sh
bash .mac363/host.sh
bash .mac363/test.sh mirror-spectator mirror-control-consent virtual-desktop-mode scoped-audio
python3 .mac363/probe.py work
bash .mac363/red.sh
```

## Exact source identities

```text
base f441c4f184c1c4b8eca3946f349360419432bc20
git apply --cached --check --whitespace=error PASS
patched 5e3674649af6d35737006e09a115af4196da4924
 .../Sources/SillHost/MirrorDesktopLayout.swift     |  9 ++-
 .../sill/Sources/SillHost/StreamCoordinator.swift  | 87 ++++++++++++++--------
 vendor/sill/Tests/checks/scoped-audio/main.swift   | 36 +++++++++
 3 files changed, 99 insertions(+), 33 deletions(-)
base 8c6bf941d8d5aaf8f1a43eb78c98e08932b869bf patched a29e17229f7be1ffcf627b51b6a2f0373ff5cf53 vendor/sill/Sources/SillHost/MirrorDesktopLayout.swift
0519f7e0b51622a3fa5038cff2afc418bef1716d15efd26f6681632d8d478019  base/vendor/sill/Sources/SillHost/MirrorDesktopLayout.swift
0e8893cdbb11d6a10d41836644ea051c9ac155adcb5a38f7fdb31d83cfa3314b  work/vendor/sill/Sources/SillHost/MirrorDesktopLayout.swift
base 7dd21ec2c517dba4f9c23813c97bfe74e0bc411c patched bd5748a51085e71b39d16a9112ddcde2e85831ed vendor/sill/Sources/SillHost/StreamCoordinator.swift
9e66e674c5db38368af167a4cbee42f6e66b8e6b9cb316123336069a4836cfa0  base/vendor/sill/Sources/SillHost/StreamCoordinator.swift
05e6542a0b11328467c70fbb78746d0e2090cdf7eb7b3fb128c657f3608c7c32  work/vendor/sill/Sources/SillHost/StreamCoordinator.swift
base 3c7721a717c8145180dc8b18ee3ea2415a688620 patched b21aa287476dbfabe5da075356de913fd0bfaf45 vendor/sill/Tests/checks/scoped-audio/main.swift
72864d7f49499f761d35795e94c803ab0fc95fe4c893a97ffb8f48568d076a13  base/vendor/sill/Tests/checks/scoped-audio/main.swift
3f16cc3df01ee098df1cebb029597e8cbd2c22169a8bf709c63f02eecd4b7158  work/vendor/sill/Tests/checks/scoped-audio/main.swift
reverse --check PASS
b19ca0dddb2a87a54d146a3c304f82fce0b82f4c1da518e4164e78354f0e85f8  ../mac363.patch
```
