#!/usr/bin/env python3
"""A9 read-only Home preflight for iPad/iPhone.

Refuse unless every pinned input matches: source commit and tree, pnpm lock
hash, saved Podfile.lock hash and its CocoaPods version, bundle identities,
build-number bounds, Xcode version and the iPhoneOS SDK.

Read-only by construction: it only runs git plumbing, shasum/xcodebuild/pod
queries against the existing checkout and files. It never writes the repo,
downloads a toolchain, changes a pin, exports, installs or builds.
"""
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path

GIT_ENV = {
    "GIT_NO_LAZY_FETCH": "1",
    "GIT_NO_REPLACE_OBJECTS": "1",
    "GIT_TERMINAL_PROMPT": "0",
}
SHA256 = re.compile(r"^[a-f0-9]{64}$")
COMMIT = re.compile(r"^[a-f0-9]{40}$")
BUILD = re.compile(r"^[1-9][0-9]{0,8}$")


class Refused(Exception):
    pass


def run(argv, cwd=None):
    env = dict(os.environ, **GIT_ENV)
    result = subprocess.run(
        argv, cwd=cwd, env=env, capture_output=True, text=True, check=False
    )
    return result.returncode, result.stdout, result.stderr


def git(repo, *args):
    code, out, err = run(
        ["/usr/bin/git", "--no-optional-locks", "-C", str(repo)] + list(args)
    )
    if code != 0:
        raise Refused("git %s failed: %s" % (" ".join(args), err.strip() or code))
    return out


def need(mapping, key, source):
    value = mapping.get(key)
    if value is None or value == "":
        raise Refused("%s has no %s" % (source, key))
    return value


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--repo", default=os.environ.get("APPSHARE_HOME_REPO", "."))
    cli.add_argument("--commit", default="HEAD", help="commit under preflight")
    cli.add_argument("--platform", choices=("ios", "android"), default="ios")
    cli.add_argument("--build", required=True, help="reserved build number")
    cli.add_argument("--pod-lock", default=None)
    cli.add_argument("--candidate", default=None,
                     help="candidate worktree; defaults to expected-inputs candidate.repo")
    cli.add_argument("--expected", default=str(Path(__file__).with_name("expected-inputs.json")))
    cli.add_argument("--json", action="store_true", help="print only the receipt")
    args = cli.parse_args()

    checks = []

    def check(name, expected, actual, ok=None, detail=None):
        passed = (expected == actual) if ok is None else ok
        checks.append(
            {
                "name": name,
                "ok": bool(passed),
                "expected": expected,
                "actual": actual,
                "detail": detail,
            }
        )

    try:
        repo = Path(args.repo).resolve(strict=True)
        if not (repo / ".git").exists():
            raise Refused("%s is not a git checkout" % repo)
        expected = json.loads(Path(args.expected).read_text())
        if expected.get("schema") != 1:
            raise Refused("unsupported expected-inputs schema")
        platform = args.platform

        commit = git(repo, "rev-parse", "--verify", args.commit + "^{commit}").strip()
        tree = git(repo, "rev-parse", commit + "^{tree}").strip()
        check("source.commit", need(expected, "sourceCommit", args.expected), commit,
              detail=COMMIT.match(commit) is not None)
        check("source.tree", need(expected, "sourceTree", args.expected), tree,
              detail=COMMIT.match(tree) is not None)

        lock_bytes = subprocess.run(
            ["/usr/bin/git", "--no-optional-locks", "-C", str(repo), "show",
             commit + ":pnpm-lock.yaml"],
            env=dict(os.environ, **GIT_ENV), capture_output=True, check=True,
        ).stdout
        check("pnpm.lock.sha256", need(expected, "pnpmLockSha256", args.expected),
              hashlib.sha256(lock_bytes).hexdigest())

        pod_lock = Path(args.pod_lock or os.environ.get("APPSHARE_POD_LOCK")
                        or need(expected, "podLockPath", args.expected))
        saved_pod_sha = None
        if not pod_lock.is_absolute() or pod_lock.is_symlink() or not pod_lock.is_file():
            check("pod.lock.file", "absolute regular non-symlink file",
                  str(pod_lock), ok=False)
        else:
            check("pod.lock.file", "absolute regular non-symlink file", str(pod_lock), ok=True)
            pod_bytes = pod_lock.read_bytes()
            saved_pod_sha = hashlib.sha256(pod_bytes).hexdigest()
            check("pod.lock.sha256", need(expected, "podLockSha256", args.expected), saved_pod_sha)
            sidecar = Path(str(pod_lock) + ".sha256")
            sidecar_text = sidecar.read_text().strip() if sidecar.is_file() else "absent"
            check("podlock.sidecar", saved_pod_sha, sidecar_text)
            declared = re.search(rb"^COCOAPODS: (\S+)$", pod_bytes, re.M)
            code, pod_out, _ = run(["pod", "--version"])
            installed = pod_out.strip().splitlines()[-1] if code == 0 and pod_out.strip() else "none"
            check("pod.cocoapods", declared.group(1).decode() if declared else "declared",
                  installed)

        config = git(repo, "show", commit + ":apps/mobile/app.config.ts")
        package_input = git(repo, "show", commit + ":scripts/appshare-home-package-input.py")
        receipt = git(repo, "show", commit + ":scripts/appshare-home-receipt.py")
        ios_id = need(expected, "iosBundleId", args.expected)
        android_id = need(expected, "androidBundleId", args.expected)
        check("bundle.ios.config", 1,
              config.count('iosBundleIdentifier: "%s"' % ios_id))
        check("bundle.android.config", 1,
              config.count('package: homePairing ? "%s"' % android_id))
        check("bundle.ios.input", 1, package_input.count('IOS_ID = "%s"' % ios_id))
        check("bundle.android.input", 1,
              package_input.count('ANDROID_ID = "%s"' % android_id))
        check("bundle.ios.receipt", ">=1", receipt.count("'%s'" % ios_id),
              ok=receipt.count("'%s'" % ios_id) >= 1)
        check("bundle.android.receipt", ">=1", receipt.count("'%s'" % android_id),
              ok=receipt.count("'%s'" % android_id) >= 1)

        limit = int(need(expected, "buildNumberMax", args.expected)[platform])
        check("build.number", "canonical decimal <= %d" % limit, args.build,
              ok=BUILD.match(args.build) is not None and int(args.build) <= limit)

        if platform == "ios":
            code, xcode_out, _ = run(["/usr/bin/xcodebuild", "-version"])
            first = xcode_out.splitlines()[0].strip() if code == 0 and xcode_out.strip() else "none"
            check("xcode.version", "Xcode " + need(expected, "xcodeVersion", args.expected),
                  first)
            code, sdk_out, _ = run(
                ["/usr/bin/xcrun", "--sdk", "iphoneos", "--show-sdk-path"])
            sdk = sdk_out.strip()
            check("xcode.iphoneos.sdk", "existing SDK path", sdk,
                  ok=code == 0 and bool(sdk) and Path(sdk).is_dir())

        candidate = expected.get("candidate")
        if candidate:
            candidate_repo = Path(args.candidate or need(candidate, "repo", args.expected)).resolve(strict=True)
            candidate_commit = git(candidate_repo, "rev-parse", "HEAD").strip()
            check("candidate.commit", need(candidate, "commit", args.expected), candidate_commit)
            status = git(candidate_repo, "status", "--porcelain", "--untracked-files=normal")
            dirty = [line for line in status.splitlines() if line.strip()]
            check("candidate.clean", "clean" if candidate.get("clean", True) else "dirty",
                  "clean" if not dirty else "dirty (%d paths)" % len(dirty))
            candidate_pnpm = (candidate_repo / "pnpm-lock.yaml").read_bytes()
            check("candidate.pnpm", need(candidate, "pnpmLockSha256", args.expected),
                  hashlib.sha256(candidate_pnpm).hexdigest())
            candidate_head_pnpm = subprocess.run(
                ["/usr/bin/git", "--no-optional-locks", "-C", str(candidate_repo), "show",
                 candidate_commit + ":pnpm-lock.yaml"],
                env=dict(os.environ, **GIT_ENV), capture_output=True, check=True,
            ).stdout
            check("candidate.pnpm.head", need(candidate, "pnpmLockSha256", args.expected),
                  hashlib.sha256(candidate_head_pnpm).hexdigest())
            candidate_pod = candidate_repo / need(candidate, "podLockPath", args.expected)
            if candidate_pod.is_symlink() or not candidate_pod.is_file():
                check("candidate.podlock", "regular generated lock", str(candidate_pod), ok=False)
            else:
                candidate_sha = hashlib.sha256(candidate_pod.read_bytes()).hexdigest()
                check("candidate.podlock", need(expected, "podLockSha256", args.expected),
                      candidate_sha)
                if saved_pod_sha is not None:
                    check("podlock.candidate", saved_pod_sha, candidate_sha)
    except (Refused, OSError, ValueError) as exc:
        checks.append({"name": "preflight.input", "ok": False,
                       "expected": "readable pinned inputs", "actual": str(exc),
                       "detail": None})

    failed = [item for item in checks if not item["ok"]]
    receipt = {
        "schema": 1,
        "stage": "read-only-preflight-refuses-on-mismatch",
        "repo": args.repo,
        "commit": args.commit,
        "platform": args.platform,
        "build": args.build,
        "verdict": "REFUSED" if failed else "PASS",
        "checks": checks,
    }
    if args.json:
        print(json.dumps(receipt, indent=2))
    else:
        for item in checks:
            print("%s %-20s expected=%s actual=%s" % (
                "PASS" if item["ok"] else "FAIL",
                item["name"], item["expected"], item["actual"]))
        if failed:
            print("REFUSED: %d input mismatch(es); no export, build, download or pin change performed."
                  % len(failed))
        else:
            print("PASS: every pinned iPad/iPhone Home input matches; "
                  "no export, build, download or pin change performed.")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
