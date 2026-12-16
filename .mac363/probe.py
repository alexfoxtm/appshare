"""Run from the directory containing base, work, tmp and logs. Uses only Swift and synthetic stand-ins."""
from pathlib import Path
import subprocess,sys,os
root=Path(__file__).resolve().parent
check=sys.argv[1]
sill=root/('base' if check=='base' else 'work')/'vendor/sill/Sources'
s=(sill/'SillHost/StreamCoordinator.swift').read_text()
def method(name):
    start=s.index('    private func '+name+'(')
    return s[start:s.index('\n    }',start)+6]+'\n'
part=s[s.index('    private var gatheredDesktop:'):s.index('    private func mayMatchDisplay(')]
methods=part+''.join(method(n) for n in ('stopMirror','retireMirrorControl','clearMirrorMic'))
mutations={'earlyAX':('retireMirrorControl(capture: mirror, keepDesktop: true)','retireMirrorControl(capture: mirror)'),
           'earlyDestroy':('retiring: matched) }','retiring: matched); matched?.stop() }'),
           'noMicFence':('microphone?.fence()', '/* no fence */'),
           'noRevoke':('publication.revoke(mirror.generation)', '/* no revoke */')}
if check in mutations:
    a,b=mutations[check]
    assert methods.count(a)==1
    methods=methods.replace(a,b)
folder=root/'tmp'/check
folder.mkdir(parents=True,exist_ok=True)
(folder/'ScopedPublication.swift').write_text((sill/'SillHost/ScopedPublication.swift').read_text().replace('import StreamProtocol',''))
(folder/'Probe.swift').write_text((root/'Probe.swift.in').read_text().replace('// METHODS',methods))
exe=folder/'test'
subprocess.run(['swiftc','-parse-as-library','-package-name','sill',str(folder/'Probe.swift'),str(folder/'ScopedPublication.swift'),str(sill/'StreamProtocol/StreamMessage.swift'),'-o',str(exe)],check=True)
r=subprocess.run([str(exe)],timeout=10)
sys.exit(r.returncode)
