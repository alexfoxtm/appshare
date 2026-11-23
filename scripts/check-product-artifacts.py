#!/usr/bin/env python3
"""Check public product identity and the presence of embedded networking in built artifacts."""
import argparse
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
from zipfile import ZipFile

RELEASE_VERSION = (Path(__file__).resolve().parent.parent / 'VERSION').read_text().strip()
SIGN_IN_DIR = Path(__file__).resolve().parent.parent / 'network' / 'signin'
SIGN_IN_FILES = ('index.html', 'THIRD_PARTY_NOTICES.txt')

def require(condition, message):
    if not condition:
        raise SystemExit(message)

def apple(path, expected):
    info = plistlib.loads((path / 'Contents/Info.plist' if (path / 'Contents').is_dir() else path / 'Info.plist').read_bytes())
    require(info.get('CFBundleIdentifier') == expected, f'Unexpected application ID in {path.name}')
    require(info.get('CFBundleDisplayName', info.get('CFBundleName')) == 'AppShare', 'Unexpected Apple display name')
    require(info.get('CFBundleShortVersionString') == RELEASE_VERSION, f'{expected} must report version {RELEASE_VERSION}')
    require(info.get('CFBundleVersion') == ('23' if expected == 'dev.appshare.mac' else '14'), 'Unexpected Apple build number')
    public = [v for k, v in info.items() if k.endswith('UsageDescription') and isinstance(v, str)]
    require(all(not re.search(r'\bsill\b', v, re.I) for v in public), 'Legacy permission prompt')
    services = info.get('NSBonjourServices', [])
    require('_appshare._tcp' in services and not any('sill' in x.lower() for x in services), 'Unexpected Bonjour service')
    schemes = [x for group in info.get('CFBundleURLTypes', []) for x in group.get('CFBundleURLSchemes', [])]
    require('sill' not in schemes, 'Legacy pairing scheme registered')
    if expected.endswith('.ipad'):
        require('appshare' in schemes, 'AppShare pairing scheme missing')
    else:
        glyph = path / 'Contents/Resources/AppShareNetwork.svg'
        original = Path(__file__).resolve().parent.parent / 'assets/icons/network.svg'
        require(glyph.is_file() and glyph.read_bytes() == original.read_bytes(), 'Mac AppShare Network glyph differs')
        verifier = 'dev.appshare.mac.signin-verifier'
        daemon = path / 'Contents/Library/LaunchDaemons' / (verifier + '.plist')
        program = 'Contents/Library/HelperTools/' + verifier
        signature = subprocess.check_output(['codesign', '-dv', '--verbose=4', str(path)],
                                            stderr=subprocess.STDOUT, text=True)
        if 'Signature=adhoc' not in signature or daemon.exists():
            require(daemon.is_file() and (path / program).is_file(), 'Missing sign-in verifier or launch configuration')
            config = plistlib.loads(daemon.read_bytes())
            require(config.get('Label') == verifier and config.get('BundleProgram') == program
                    and config.get('MachServices') == {verifier: True}
                    and not config.get('RunAtLoad') and not config.get('KeepAlive'),
                    'Unexpected sign-in verifier configuration')
            if 'Signature=adhoc' not in signature:
                team = re.search(r'^TeamIdentifier=([A-Z0-9]{10})$', signature, re.M)
                require(team and config.get('SpawnConstraint') ==
                        {'team-identifier': team[1], 'signing-identifier': verifier},
                        'Sign-in verifier launch constraint differs from the app signature')
            subprocess.run(['codesign', '--verify', '--strict', '-R=identifier "' + verifier + '"',
                            str(path / program)], check=True)
    require(any(path.rglob('NetworkNotices.txt')), 'Embedded network notices missing')
    if expected == 'dev.appshare.ipad':
        for name in SIGN_IN_FILES:
            resource = path / name
            require(resource.is_file() and resource.read_bytes() == (SIGN_IN_DIR / name).read_bytes(),
                    f'Incorrect or missing bundled sign-in resource: {name}')
    require(not any(path.rglob('*.appex')), 'Unexpected extension; review for system VPN dependence')
    print(f'{expected}: AppShare {RELEASE_VERSION}, discovery configuration and embedded notices verified')

def android(path, aapt):
    badging = subprocess.check_output([aapt, 'dump', 'badging', str(path)], text=True)
    require(re.search(r"package: name='dev\.appshare\.android(?:\.debug)?'", badging), 'Unexpected APK ID')
    require("application-label:'AppShare'" in badging, 'Unexpected APK display name')
    require(f"versionName='{RELEASE_VERSION}'" in badging, f'APK must report version {RELEASE_VERSION}')
    build = re.search(r"versionCode='([0-9]+)'", badging)
    require(build and build[1] == '125', 'APK must report build 125')
    xml = subprocess.check_output([aapt, 'dump', 'xmltree', '--file', 'AndroidManifest.xml', str(path)], text=True)
    require('android.permission.BIND_VPN_SERVICE' not in xml and 'android.net.VpnService' not in xml, 'Unexpected device VPN service')
    require('android:scheme' in xml and '"appshare"' in xml and '"sill"' not in xml, 'Unexpected APK link scheme')
    with ZipFile(path) as apk:
        for name in SIGN_IN_FILES:
            entry = f'assets/signin/{name}'
            require(entry in apk.namelist() and apk.read(entry) == (SIGN_IN_DIR / name).read_bytes(),
                    f'Incorrect or missing bundled sign-in resource: {name}')
        for abi in ('arm64-v8a', 'x86_64'):
            require(f'lib/{abi}/libappshare_net.so' in apk.namelist(), f'Embedded network missing for {abi}')
    print(f'Galaxy: AppShare {RELEASE_VERSION}, build {build[1]} and native network libraries verified')

p = argparse.ArgumentParser(description=__doc__)
p.add_argument('--mac', type=Path); p.add_argument('--ipad', type=Path); p.add_argument('--apk', type=Path)
p.add_argument('--aapt2', default=shutil.which('aapt2'))
a = p.parse_args()
if not any([a.mac, a.ipad, a.apk]): p.error('supply at least one built artifact')
if a.mac: apple(a.mac, 'dev.appshare.mac')
if a.ipad: apple(a.ipad, 'dev.appshare.ipad')
if a.apk:
    if not a.aapt2: p.error('set --aapt2 to the installed Android build-tools binary')
    android(a.apk, a.aapt2)
