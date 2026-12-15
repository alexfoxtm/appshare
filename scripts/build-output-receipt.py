"""Inventory a packaged bundle without following symlinked components."""
import hashlib
import json
import os
import plistlib
import stat
import subprocess
import sys
from pathlib import Path

def tree_manifest(bundle):
    rows=[]
    for directory, dirs, files in os.walk(bundle, followlinks=False):
        for name in dirs+files:
            p=Path(directory,name)
            rel=p.relative_to(bundle).as_posix()
            st=p.lstat()
            mode=stat.S_IMODE(st.st_mode)
            if stat.S_ISLNK(st.st_mode):
                link=os.readlink(p)
                resolved=p.resolve(strict=True)
                if not resolved.is_relative_to(bundle):
                    raise ValueError(f"bundle symlink escapes: {rel}")
                rows.append((rel,mode,'link',link))
            elif stat.S_ISREG(st.st_mode):
                digest=hashlib.sha256()
                with p.open('rb') as stream:
                    for block in iter(lambda:stream.read(1024*1024), b''):
                        digest.update(block)
                rows.append((rel,mode,'file',digest.hexdigest()))
            elif stat.S_ISDIR(st.st_mode):
                rows.append((rel,mode,'dir'))
            else:
                raise ValueError(f"unsupported bundle object: {rel}")
    return sorted(rows)

def use_git(root, *args):
    return subprocess.check_output(
        ['/usr/bin/git','--no-optional-locks','-C',str(root),*args], text=True, stderr=subprocess.DEVNULL,
        env={**os.environ,'GIT_NO_LAZY_FETCH':'1','GIT_NO_REPLACE_OBJECTS':'1'},
    ).strip()

def main():
    bundle,root,kind,number=sys.argv[1:]
    bundle=Path(bundle).resolve(strict=True)
    root=Path(root).resolve(strict=True)
    info=bundle/'Contents/Info.plist'
    if not info.is_file(): info=bundle/'Info.plist'
    pin=plistlib.loads(info.read_bytes())
    if pin['CFBundleVersion'] != number:
        raise ValueError("packaged build number mismatch")
    try:
        if kind=="rollback-candidate":
            raise subprocess.CalledProcessError(1, "unknown historical source")
        source={'head':use_git(root,'rev-parse','HEAD'), 'tree':use_git(root,'rev-parse','HEAD^{tree}'),
                'dirty':bool(use_git(root,'status','--porcelain=1','--untracked-files=normal'))}
    except subprocess.CalledProcessError:
        source={'head':None,'tree':None,'dirty':None}
    inventory=tree_manifest(bundle)
    seal=hashlib.sha256(json.dumps(inventory,separators=(',',':')).encode()).hexdigest()
    print(json.dumps({'schema':1,'kind':kind,'source':source,'bundleIdentifier':pin['CFBundleIdentifier'],
                     'version':pin['CFBundleShortVersionString'],'build':number,'tree_sha256':seal,
                     'files':inventory},indent=2))
if __name__=='__main__':
    main()
