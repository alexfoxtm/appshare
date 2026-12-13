#!/usr/bin/env python3
"""Check the local unsigned Home product before publishing build output."""
import hashlib
import json
import os
import plistlib
import re
import stat
import sys
import zipfile
from pathlib import Path

def need(condition, info):
    if not condition:
        raise ValueError(info)

def digest(data):
    return hashlib.sha256(data).hexdigest()

def sealed_tree(bundle):
    entries = []
    for parent, dirs, files in os.walk(bundle, followlinks=False):
        for name in sorted(dirs + files):
            path=Path(parent,name)
            meta=path.lstat()
            relative=path.relative_to(bundle).as_posix()
            kind='directory'
            content=None
            if path.is_symlink():
                need(path.resolve(strict=True).is_relative_to(bundle), 'bundle symlink escapes')
                kind='link'
                content=os.readlink(path)
            elif stat.S_ISREG(meta.st_mode):
                kind='file'
                content=digest(path.read_bytes())
            else:
                need(stat.S_ISDIR(meta.st_mode),'invalid bundle object')
            entries.append((relative, stat.S_IMODE(meta.st_mode), kind, content))
    return digest(json.dumps(sorted(entries),separators=(',',':')).encode())

def android(root, engine, build):
    apk=root/'AppShare.apk'
    raw=apk.read_bytes()
    need(b'APK Sig Block 42' not in raw, 'expected unsigned Android APK')
    manifest=(root/'badging.txt').read_text()
    need(re.search(rf"^package: name='dev\.appshare\.android\.debug' versionCode='{re.escape(build)}' ", manifest, re.M),
         'unexpected Android identity or version')
    with zipfile.ZipFile(apk) as z:
        names=z.namelist()
        need(len(names)==len(set(names)) and z.testzip() is None, 'APK has duplicate names or damaged files')
        need(not any(re.fullmatch(r"META-INF/[^/]+\.(SF|RSA|DSA|EC)",item,re.I) for item in names),
             'APK signature metadata')
        libraries=[name for name in names if name.startswith('lib/') and not name.endswith('/')]
        need({p.split('/')[1] for p in libraries}=={'arm64-v8a'}, 'unexpected APK ABI set')
        net='lib/arm64-v8a/libappshare_net.so'
        need(z.read(net)==(engine/'android/jniLibs/arm64-v8a/libappshare_net.so').read_bytes(), 'embedded Android Network bytes differ')
        need(any('ghostty' in lib for lib in libraries),'no embedded terminal dependency')
        need(z.read('assets/NetworkNotices.txt')==(engine/'android/assets/NetworkNotices.txt').read_bytes(),
             'Android Network notice differs')
        cfg=json.loads(z.read('assets/app.config'))
        need(cfg['android']['package']=='dev.appshare.android.debug' and cfg['extra']['appVariant']=='production',
             'not the production Home Expo config')
        need(z.read('assets/index.android.bundle').startswith(bytes.fromhex('c61fbc03c103191f')), 'expected Hermes binary')
        need((root/'mapping.txt').stat().st_size>0,'missing R8 symbols')
    return {'application':'dev.appshare.android.debug','sha256':digest(raw),'format':'apk-unsigned'}

def ios(root, engine, build):
    app=root/'AppShare.app'
    p=plistlib.loads((app/'Info.plist').read_bytes())
    need(p['CFBundleIdentifier']=='dev.appshare.ipad' and p['CFBundleVersion']==build,'unexpected Apple bundle or build')
    for flag in ('AppShareHomePairingEnabled','AppSharePairingEnabled','AppShareMirrorLiveEnabled'):
        need(p.get(flag) is True, 'missing Apple Home flag '+flag)
    need(not (app/'_CodeSignature').exists() and not (app/'embedded.mobileprovision').exists(),
         'expected unsigned Apple bundle without a provisioning profile')
    need((app/'NetworkNotices.txt').read_bytes()==(engine/'apple/NetworkNotices.txt').read_bytes(),
         'Apple Network notice differs')
    need((app/'main.jsbundle').read_bytes().startswith(bytes.fromhex('c61fbc03c103191f')), 'expected Hermes binary')
    return {'application':'dev.appshare.ipad','sha256':sealed_tree(app),'format':'ios-app-unsigned-tree'}

def main():
    platform,commit,tree,build,lock,root,engine=sys.argv[1:]
    if platform not in ('android','ios'): raise ValueError(platform)
    result=(android if platform=='android' else ios)(Path(root).resolve(strict=True),Path(engine),build)
    print(json.dumps({
        'schema':1, 'stage':'unsigned-local-build-output-not-device-accepted', 'platform':platform,
        'sourceCommit':commit,'sourceTree':tree,'build':build,'pnpmLockSha256':lock,**result,
    },indent=2))
if __name__=='__main__':
    main()
