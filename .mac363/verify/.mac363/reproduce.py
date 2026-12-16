"""From a fresh proof extraction, run python3 .mac363/reproduce.py /path/to/AppShare mac363.patch."""
import hashlib, pathlib, subprocess, sys
root=pathlib.Path(__file__).resolve().parent
repo=pathlib.Path(sys.argv[1]).resolve()
patch=pathlib.Path(sys.argv[2]).resolve()
assert hashlib.sha256(patch.read_bytes()).hexdigest()=='b19ca0dddb2a87a54d146a3c304f82fce0b82f4c1da518e4164e78354f0e85f8'
sha='51a66697cb29cdd366eba277600601f7043ed7e3'
for sub in ('base','work','cache','tmp'):
    (root/sub).mkdir()
def git(*args): return subprocess.check_output(['git','-C',str(repo),*args])
paths=['vendor/sill/Sources/'+p for p in 'SillHost SillAudio StreamProtocol SignInVerifierCore ScopedKeyboardBridge MacTerminalBridge ApprovalCore ApprovalXPC pam_appshare'.split()]
paths+=['vendor/sill/Tests/checks/'+p for p in 'module.py common.sh scoped-audio mirror-control-consent mirror-spectator virtual-desktop-mode/main.swift virtual-desktop-mode/run.sh'.split()]
for entry in git('ls-tree','-r',sha,*paths).decode().splitlines():
    meta,p=entry.split('\t')
    mode,kind,oid=meta.split()
    assert kind=='blob' and mode in ('100644','100755')
    data=git('show',sha+':'+p)
    assert hashlib.sha1(b'blob %d\0'%len(data)+data).hexdigest()==oid
    for d in ['base','work']:
        f=root/d/p
        f.parent.mkdir(parents=True,exist_ok=True)
        f.write_bytes(data)
        f.chmod(int(mode,8))
subprocess.run(['git','init','--quiet'],cwd=root/'work',check=True)
subprocess.run(['git','apply','--whitespace=error',str(patch)],cwd=root/'work',check=True)
for entry in (root/'logs/apply.log').read_text().splitlines():
    if '  work/' in entry or '  base/' in entry:
        digest,name=entry.split('  ')
        assert hashlib.sha256((root/name).read_bytes()).hexdigest()==digest
print('Verified exact inputs and applied sources.')
