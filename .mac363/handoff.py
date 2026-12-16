from pathlib import Path
import hashlib,tarfile
root=Path('.mac363')
logs=root/'logs'
def hashfile(p): return hashlib.sha256(Path(p).read_bytes()).hexdigest()
def log(f):return (logs/f).read_text().strip()
assert log('host-final.log').endswith('SillHostCore-typecheck-passed') and 'error:' not in log('host-final.log')
assert log('green.log').count('PASS')==5
names='blobs.log apply.log green.log host-final.log modules.log mirror-control-consent.log mirror-spectator.log probe-base.log probe-earlyAX.log probe-earlyDestroy.log probe-noMicFence.log probe-noRevoke.log red-scoped-audio.log scoped-audio.log virtual-desktop-mode.log reproduce.log'.split()
files=[root/p for p in 'reproduce.py env.sh host.sh typecheck.sh test.sh red.sh probe.py Probe.swift.in'.split()]+[logs/f for f in names]
archive=Path('mac363-proof.tar.gz')
with tarfile.open(archive,'w:gz') as tar:
    for p in files: tar.add(p,arcname=str(p))
with tarfile.open(archive) as tar:
    assert len(tar.getmembers())==len(files)
    for p in files: assert tar.extractfile(str(p)).read()==p.read_bytes()
warnings=sum(l.startswith('Sources/') and 'warning:' in l for l in log('host-final.log').splitlines())
receipt=f'''# Mac 363 Mirror teardown review

The incremental patch applies to AppShare commit `51a66697cb29cdd366eba277600601f7043ed7e3`. Source files came from `git show` on the pinned commit in `~/orca/workspaces/appshare-mac-menufix`. All writes stayed in the assigned T3 checkout. The resulting tree is an offline reconstruction. No commit, push, install, service, device, live window, or shared checkout change.

| Artifact | Digest |
| --- | --- |
| Base Git tree | `f441c4f184c1c4b8eca3946f349360419432bc20` |
| Patched Git tree | `5e3674649af6d35737006e09a115af4196da4924` |
| mac363.patch SHA-256 | `{hashfile('mac363.patch')}` |
| mac363-proof.tar.gz SHA-256 | `{hashfile(archive)}` |

## Behavior to review

- Full Stop detaches the matching display from live ownership, revokes the exact publication (picture, input, sound subscription and microphone grant), releases held input, clears audio state and synchronously fences the microphone before prompt dismissal and deferred restoration. The fail-closed withdrawal path also uses full Stop. Stop Control alone retains picture and audio.
- The pending layout holds only the detached display. A matching retry token and layout identity are required to complete the attempt. A repeated Stop cannot refresh the deadline. The old attempt cannot update a replacement selection’s note or destroy its display. Same-connection replacement waits within the existing six-second cleanup allowance.
- I chose a 3.4-second normal retirement budget for up to two 1.5-second moves plus observation time. The coordinator rechecks at 100 ms intervals and releases on verified success or expiry. Quit uses the earlier applicable deadline under the existing 2.4-second exit budget. The deadline bounds retry admission. An in-progress AX call or main-actor scheduling can add latency. A failed or late OS move can still leave an unrestored window after expiry.
- A suspended gather now returns failure without doing its own second restore. The coordinator restores failures only while it owns the layout.

## Verification

All 269 extracted base files matched their Git blob IDs. The isolated Git index reproduced the original tree, accepted the patch with whitespace errors forbidden, passed the cached diff and reverse-apply checks, and produced byte-identical files to the tested sources. I also ran the extraction and patch replay in a second directory and compared the six source digests.

Swift 6.4.2, arm64, macOS 14 deployment target. All 188 SillHostCore Swift source files passed direct typechecking with the original Swift dependency modules and local C header module maps. The final log has {warnings} warnings on unchanged lines. The first run identified a missing main actor annotation and overlapping edits. The final run used stable inputs. No app linking, signing, packaging, hardware media, AX, or real Space movement was exercised.

The retained scoped-audio regression checks coordinator source ordering and uses real ScopedPublication methods for stale replies on the same recipient. The new check failed on the original coordinator and passed after application. The separate probe compiles the production stop, control retirement, microphone clearing, restore, retry and exit drain methods with the real publication fence. Display, monitor, AX, injection, capture, microphone and prompt behavior use synthetic stand-ins. A delayed layout reports completion on its third attempt. The probe inserts replacement ownership before the retry finishes to check isolation.

```text
{log('mirror-spectator.log')}
{log('mirror-control-consent.log')}
{log('virtual-desktop-mode.log')}
{log('scoped-audio.log')}
{log('green.log')}
```

The base and each single-change mutation compiled and failed the synthetic probe as intended.

| Input | Observed failure |
| --- | --- |
| Original | {log('probe-base.log')} |
| Restore inside control retirement | {log('probe-earlyAX.log')} |
| Immediate display destruction | {log('probe-earlyDestroy.log')} |
| Missing mic fence | {log('probe-noMicFence.log')} |
| Missing generation revoke | {log('probe-noRevoke.log')} |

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
{log('apply.log')}
```
'''
Path('receipt.md').write_text(receipt)
