#!/usr/bin/env python3
"""Number generated Home release inputs locally; never sign, compile or deploy."""
import argparse
import os
import plistlib
import re
import stat
import tempfile
from pathlib import Path

ANDROID_ID = "dev.appshare.android.debug"
IOS_ID = "dev.appshare.ipad"
DEBUG_SIGNING = """    signingConfigs {
        debug {
            storeFile file('debug.keystore')
            storePassword 'android'
            keyAlias 'androiddebugkey'
            keyPassword 'android'
        }
    }
"""
DEBUG_ASSIGNMENT = "            signingConfig signingConfigs.debug"
NULL_ASSIGNMENT = "            signingConfig null"

def positive(value, limit):
    if not isinstance(value, str) or not re.fullmatch(r"[1-9][0-9]{0,9}", value) or int(value) > limit:
        raise ValueError(f"build number must be a canonical positive decimal <= {limit}")
    return int(value)

def android(data, number):
    positive(number, 2_100_000_000)
    s = data.decode()
    for key in ("applicationId", "namespace"):
        if re.findall(rf"(?m)^\s*{key}\s+'([^']+)'\s*$", s) != [ANDROID_ID]:
            raise ValueError(f"expected exactly one Home Android {key}")
    if s.count("AppShare Home requires appshareNetworkLibs=required") != 1 or s.count("verifyAppShareProviders") != 1:
        raise ValueError("expected generated Home configuration guards")
    if re.findall(r"(?m)^\s*versionCode\s+(.*?)\s*$", s) != ["1"]:
        raise ValueError("expected one new Expo versionCode 1")
    if s.count(DEBUG_SIGNING) != 1 or s.count(DEBUG_ASSIGNMENT) != 2 or NULL_ASSIGNMENT in s:
        raise ValueError("unexpected Expo signing template")
    s = s.replace("        versionCode 1\n", f"        versionCode {number}\n", 1)
    s = s.replace(DEBUG_SIGNING, "").replace(DEBUG_ASSIGNMENT, NULL_ASSIGNMENT)
    if re.findall(r"(?m)^\s*versionCode\s+(.*?)\s*$", s) != [number]:
        raise ValueError("unable to replace versionCode")
    if (re.findall(r"\bsigningConfig\b([^\n]*)", s) != [" null", " null"]
            or re.search(r"\b(signingConfigs|storeFile|storePassword|keyAlias|keyPassword)\b", s)):
        raise ValueError("another signing configuration remains")
    return s.encode()

def ios(data, number):
    positive(number, 999_999_999)
    obj = plistlib.loads(data)
    if obj.get('CFBundleIdentifier') not in (IOS_ID, '$(PRODUCT_BUNDLE_IDENTIFIER)'):
        raise ValueError("unexpected iPhone/iPad bundle identity")
    if obj.get('CFBundleVersion') != '1':
        raise ValueError("expected a fresh generated iOS build number")
    for flag in ('AppShareHomePairingEnabled','AppSharePairingEnabled','AppShareMirrorLiveEnabled'):
        if obj.get(flag) is not True:
            raise ValueError(f"expected enabled iOS Home flag {flag}")
    obj['CFBundleVersion'] = number
    return plistlib.dumps(obj, sort_keys=False)

def update(path, transform, number):
    if path.resolve(strict=True) != path:
        raise ValueError("generated build input may not be a symlink")
    st=path.lstat()
    if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid():
        raise ValueError("expected an owned generated regular file")
    with open(path, 'rb', opener=lambda name, flags: os.open(name,flags|os.O_NOFOLLOW)) as stream:
        data=stream.read()
    output=transform(data,number)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as stream:
        pending=Path(stream.name)
        try:
            stream.write(output)
            stream.flush()
            os.fchmod(stream.fileno(),stat.S_IMODE(st.st_mode))
            os.fsync(stream.fileno())
            now = path.lstat()
            if (now.st_dev,now.st_ino,now.st_size,now.st_mtime_ns,now.st_mode) != (st.st_dev,st.st_ino,st.st_size,st.st_mtime_ns,st.st_mode):
                raise ValueError("generated build input changed during preflight")
            os.replace(pending,path)
        finally:
            pending.unlink(missing_ok=True)

def require_export(root):
    export=root.parent
    if root.name!='source' or not re.fullmatch(r'appshare-home\.[a-zA-Z0-9]{8}',export.name):
        raise ValueError("not an appshare-home export")
    if export.lstat().st_uid!=os.getuid() or export.lstat().st_mode & 0o077:
        raise ValueError("export must be privately owned")
    for marker in ('source.commit','source.tree','source.lock'):
        p=export/marker
        if p.is_symlink() or not p.is_file() or p.lstat().st_uid!=os.getuid():
            raise ValueError("export manifest not found")
        if marker!='source.lock' and not re.fullmatch('[a-f0-9]{40}\n',p.read_text()):
            raise ValueError("invalid export provenance")
    lock=root/'pnpm-lock.yaml'
    if lock.is_symlink() or lock.read_bytes() != (export/'source.lock').read_bytes():
        raise ValueError("the export dependency lock changed")

def main():
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument('platform',choices=('ios','android'))
    cli.add_argument('number')
    cli.add_argument('--generated-checkout',required=True,type=Path,
                     help='isolated, disposable AppShare Home checkout; only its generated build file is written')
    args=cli.parse_args()
    root=args.generated_checkout.resolve(strict=True)
    if root != args.generated_checkout or root == Path(__file__).resolve().parents[1]:
        cli.error('use a separate absolute disposable checkout')
    rel,transform = ('android/app/build.gradle',android) if args.platform=='android' else ('ios/AppShare/Info.plist',ios)
    path=root/'apps/mobile'/rel
    try:
        require_export(root)
        update(path,transform,args.number)
    except (OSError, ValueError) as exc:
        cli.exit(1, f"AppShare Home inputs rejected: {exc}\n")
    print(f"Prepared generated {args.platform} input with build {args.number}; no signing or build.")
if __name__=='__main__':
    main()
