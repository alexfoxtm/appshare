# A9 Home preflight - pinned report

Date: 2026-12-13. Read-only audit of the iPad/iPhone Home inputs. No build, download, pin change,
install or signing was performed.

Base: `73b64a23470c6ae7877afd64061e5a4d73501b83` (`73b64a23`), tree
`0c8c8e660105e2de831f35d7638de4a6e3d6fddd` (`0c8c8e66`).
Worktree: `appshare-a9-home-preflight`, branch `t3/a9-home-preflight`.

## Pinned inputs

| Input | Expected | Measured | Verdict |
| --- | --- | --- | --- |
| Source commit | `73b64a23` | `73b64a23` | pass |
| Source tree | `0c8c8e66` | `0c8c8e66` | pass |
| Dependency lock (`pnpm-lock.yaml`) | `c7a78506d81df32ee532be83ae79bab3686e5b62e83cf2795985975bcdb004f8` | same | pass |
| Saved `Podfile.lock` | `d3571b566277de92d57d08745396121478293d2ff2b219d6ec6a23bd07ca81c2` | same | pass |
| CocoaPods (declared in lock) | 1.17.0 | 1.17.0 | pass |
| Xcode | 27.1 declared (`eas.json`, CI) | 27.2 (27B52), SDK `iPhoneOS27.2.sdk` | **mismatch** |
| Node | 26.14.0 required (`package.json` engines) | v26.15.0 | mismatch |
| pnpm | 12.26.0 required (`packageManager`) | 12.29.0 | mismatch |
| iPhone/iPad bundle id | `dev.appshare.ipad` | same | pass |
| Home Android bundle id | `dev.appshare.android.debug` | same | pass |
| Build number | canonical positive int; iOS max 999,999,999 | `334` used only as a format placeholder | n/a |

The saved lock is the provisional `iphone-podlock` receipt: it was resolved on Xcode 27.2 while the
declared Xcode is 27.1. Only Xcode 27.2 is installed on this Mac. Node/pnpm are checked by
`scripts/appshare-home-release.sh --preflight`; this fixture records them but does not gate on them.

## Verdict

`REFUSED` (exit 1) on exactly one pinned input: Xcode. Everything else matches.
The production patch is not applied and the fast lane stayed at `73b64a23`.

## Run

```sh
cd /Users/AleksandrSlobodanyuk/orca/workspaces/appshare-a9-home-preflight
python3 scripts/a9-home-preflight/a9-home-preflight.py --repo . --commit 73b64a23470c6ae7877afd64061e5a4d73501b83 --platform ios --build 334
```

`--pod-lock` or `APPSHARE_POD_LOCK` overrides the saved lock path in `expected-inputs.json`.

## Exact output

```
PASS source.commit        expected=73b64a23470c6ae7877afd64061e5a4d73501b83 actual=73b64a23470c6ae7877afd64061e5a4d73501b83
PASS source.tree          expected=0c8c8e660105e2de831f35d7638de4a6e3d6fddd actual=0c8c8e660105e2de831f35d7638de4a6e3d6fddd
PASS pnpm.lock.sha256     expected=c7a78506d81df32ee532be83ae79bab3686e5b62e83cf2795985975bcdb004f8 actual=c7a78506d81df32ee532be83ae79bab3686e5b62e83cf2795985975bcdb004f8
PASS pod.lock.file        expected=absolute regular non-symlink file actual=/Users/AleksandrSlobodanyuk/orca/tmp/appshare-mobile-070/iphone-podlock/Podfile.lock
PASS pod.lock.sha256      expected=d3571b566277de92d57d08745396121478293d2ff2b219d6ec6a23bd07ca81c2 actual=d3571b566277de92d57d08745396121478293d2ff2b219d6ec6a23bd07ca81c2
PASS pod.cocoapods        expected=1.17.0 actual=1.17.0
PASS bundle.ios.config    expected=1 actual=1
PASS bundle.android.config expected=1 actual=1
PASS bundle.ios.input     expected=1 actual=1
PASS bundle.android.input expected=1 actual=1
PASS bundle.ios.receipt   expected=>=1 actual=2
PASS bundle.android.receipt expected=>=1 actual=2
PASS build.number         expected=canonical decimal <= 999999999 actual=334
FAIL xcode.version        expected=Xcode 27.1 actual=Xcode 27.2
PASS xcode.iphoneos.sdk   expected=existing SDK path actual=/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS27.2.sdk
REFUSED: 1 input mismatch(es); no export, build, download or pin change performed.
exit=1
```
