#!/usr/bin/env python3
"""Check public product identity and the presence of embedded networking in built artifacts."""
import argparse
import fcntl
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from zipfile import ZipFile

RELEASE_VERSION = (Path(__file__).resolve().parent.parent / 'VERSION').read_text().strip()
SIGN_IN_DIR = Path(__file__).resolve().parent.parent / 'network' / 'signin'
SIGN_IN_FILES = ('index.html', 'THIRD_PARTY_NOTICES.txt')
GALAXY_PACKAGE = 'dev.appshare.android.debug'
BUNDLED_GALAXY_APK = Path('Contents/Resources/Galaxy/AppShare.apk')
MAX_APK_BYTES = 100 * 1024 * 1024
IOS_TEAM = "5H4D7574Z4"
IOS_LEAF_SHA1 = "80F731EE19E02914C4634D57E8F7B1ADDDD63FD2"
IOS_CERT_ID = "86RNYWFF97"

def require(condition, message):
    if not condition:
        raise SystemExit(message)

def check_ios_profile(bundle_id, team, groups, entitlements, profile, leaf, device=None):
    app_id = team + "." + bundle_id
    allowed = profile.get("Entitlements", {})
    permitted = allowed.get("keychain-access-groups", [])
    require(entitlements == {"application-identifier": app_id, "com.apple.developer.team-identifier": team,
                             "get-task-allow": True, "keychain-access-groups": groups},
            f"Unexpected signed entitlements on {bundle_id}")
    require(allowed.get("application-identifier") == app_id and allowed.get("com.apple.developer.team-identifier") == team
            and allowed.get("get-task-allow") is True and profile.get("TeamIdentifier") == [team]
            and team in profile.get("ApplicationIdentifierPrefix", []) and "iOS" in profile.get("Platform", [])
            and leaf in profile.get("DeveloperCertificates", []) and profile.get("ProvisionedDevices")
            and all(g in permitted or team + ".*" in permitted for g in groups),
            f"Development profile does not authorize {bundle_id}")
    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    require(profile.get("CreationDate", now) <= now < profile.get("ExpirationDate", now),
            f"Development profile expired for {bundle_id}")
    if device:
        require(device.upper() in {d.upper() for d in profile["ProvisionedDevices"]},
                f"Device is missing from the profile for {bundle_id}")


def check_ios_extension(app, host):
    ext = app / "PlugIns/AppShareShareExtension.appex"
    require(list(app.rglob("*.appex")) == [ext] and ext.is_dir() and not ext.is_symlink()
            and set(app.joinpath("PlugIns").iterdir()) == {ext}, "Unexpected embedded extension inventory")
    info = plistlib.loads((ext / "Info.plist").read_bytes())
    require(info.get("CFBundleIdentifier") == "dev.appshare.ipad.share"
            and info.get("CFBundleDisplayName") == "AppShare"
            and info.get("CFBundleExecutable") == "AppShareShareExtension"
            and info.get("CFBundlePackageType") == "XPC!"
            and all(info.get(k) == host[k] for k in ("CFBundleVersion", "CFBundleShortVersionString"))
            and info.get("NSExtension", {}).get("NSExtensionPointIdentifier") == "com.apple.share-services"
            and (ext / "PrivacyInfo.xcprivacy").is_file(), "Unexpected Share extension identity or version")
    profiles = [(b / "embedded.mobileprovision").is_file() for b in (app, ext)]
    sealed = [(b / "_CodeSignature").exists() for b in (app, ext)]
    if not any(profiles) and not any(sealed):
        return
    require(all(profiles) and all(sealed), "Incomplete app or extension signature/profile")
    team = IOS_TEAM
    base = team + ".dev.appshare.ipad"
    device = os.environ.get("APPSHARE_IPAD_UDID")
    signer = None
    with tempfile.TemporaryDirectory() as tmp:
        for bundle, bundle_info, groups in [(app, host, [base, base + ".handoff"]), (ext, info, [base + ".handoff"])]:
            bundle_id = bundle_info["CFBundleIdentifier"]
            prefix = str(Path(tmp) / "leaf")
            display = subprocess.check_output(["codesign", "-d", "--verbose=4", f"--extract-certificates={prefix}", str(bundle.resolve())],
                                              stderr=subprocess.STDOUT, text=True)
            lines = display.splitlines()
            authority = next((line for line in lines if line.startswith("Authority=")), "")
            require(authority.startswith("Authority=Apple Development: ") and authority.endswith(f" ({IOS_CERT_ID})")
                    and f"TeamIdentifier={team}" in lines and f"Identifier={bundle_id}" in lines,
                    "Wrong Apple Development signer or identifier")
            leaf = Path(prefix + "0").read_bytes()
            require(hashlib.sha1(leaf).hexdigest().upper() == IOS_LEAF_SHA1, "Wrong Apple Development leaf")
            require(signer is None or leaf == signer, "App and extension signer differ")
            signer = leaf
            ent = plistlib.loads(subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", str(bundle)]))
            profile = plistlib.loads(subprocess.check_output(["security", "cms", "-D", "-i", str(bundle / "embedded.mobileprovision")]))
            check_ios_profile(bundle_id, team, groups, ent, profile, leaf, device)
            require(bundle_info.get("AppShareHandoffKeychainGroup") == base + ".handoff", "Wrong handoff group in Info.plist")
            if bundle == app:
                require(host.get("AppShareDefaultKeychainGroup") == base, "Wrong private pairing group in Info.plist")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)


def apple(path, expected, expected_build):
    info = plistlib.loads((path / 'Contents/Info.plist' if (path / 'Contents').is_dir() else path / 'Info.plist').read_bytes())
    require(info.get('CFBundleIdentifier') == expected, f'Unexpected application ID in {path.name}')
    require(info.get('CFBundleDisplayName', info.get('CFBundleName')) == 'AppShare', 'Unexpected Apple display name')
    require(info.get('CFBundleShortVersionString') == RELEASE_VERSION, f'{expected} must report version {RELEASE_VERSION}')
    build = info.get('CFBundleVersion', '')
    require(isinstance(build, str) and re.fullmatch(r'[1-9][0-9]{0,8}', build), 'Invalid Apple build number')
    require(expected_build is None or build == expected_build, f'Apple build must be {expected_build}')
    public = [v for k, v in info.items() if k.endswith('UsageDescription') and isinstance(v, str)]
    require(all(not re.search(r'\bsill\b', v, re.I) for v in public), 'Legacy permission prompt')
    services = info.get('NSBonjourServices', [])
    require('_appshare._tcp' in services and not any('sill' in x.lower() for x in services), 'Unexpected Bonjour service')
    schemes = [x for group in info.get('CFBundleURLTypes', []) for x in group.get('CFBundleURLSchemes', [])]
    require('sill' not in schemes, 'Legacy pairing scheme registered')
    if expected.endswith('.ipad'):
        require('appshare' in schemes, 'AppShare pairing scheme missing')
        require(set(info.get('UIDeviceFamily', [])) >= {1, 2}, 'Apple viewer must support iPhone and iPad')
        sdk = re.fullmatch(r'iphone(?:os|simulator)(\d+)\.(\d+)(?:\.\d+)?', info.get('DTSDKName', ''))
        require(sdk and (int(sdk[1]), int(sdk[2])) >= (27, 1),
                'iPhone Duo layout requires an iOS 27.1 or newer SDK')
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
    if expected.endswith('.ipad'):
        check_ios_extension(path, info)
    else:
        require(not any(path.rglob('*.appex')), 'Unexpected Mac extension')
    print(f'{expected}: AppShare {RELEASE_VERSION} ({build}), discovery configuration and embedded notices verified')

def android(path, aapt, expected_build, expected_package=None):
    badging = subprocess.check_output([aapt, 'dump', 'badging', str(path)], text=True)
    package = re.search(r"^package: name='([^']*)' versionCode='([^']*)' versionName='([^']*)'", badging, re.M)
    require(package and package[1] in ('dev.appshare.android', GALAXY_PACKAGE), 'Unexpected APK ID')
    package_name, build, version = package.groups()
    require(expected_package is None or package_name == expected_package, f'APK ID must be {expected_package}')
    require("application-label:'AppShare'" in badging, 'Unexpected APK display name')
    require(version == RELEASE_VERSION, f'APK must report version {RELEASE_VERSION}')
    require(re.fullmatch(r'[1-9][0-9]{0,9}', build) and int(build) <= 2_100_000_000, 'Invalid Android build number')
    require(expected_build is None or build == expected_build, f'Android build must be {expected_build}')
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
    print(f'Galaxy: AppShare {RELEASE_VERSION}, build {build} and native network libraries verified')
    return {'packageName': package_name, 'versionName': version, 'build': int(build)}

def check_apk_size(apk):
    require(apk.is_file() and 0 < apk.stat().st_size <= MAX_APK_BYTES, 'APK must be a file up to 100 MiB')

def apk_signer(aapt):
    signer = Path(aapt).resolve().with_name('apksigner')
    require(signer.is_file(), 'apksigner is required next to aapt2')
    return signer

def check_apk_signature(apk, signer):
    try:
        subprocess.run([str(signer), 'verify', str(apk.resolve())], check=True)
    except subprocess.CalledProcessError as error:
        raise SystemExit('Android APK signature verification failed') from error

def apk_sha256(apk):
    digest = hashlib.sha256()
    size = 0
    with apk.open('rb') as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b''):
            size += len(chunk)
            require(size <= MAX_APK_BYTES, 'APK exceeds 100 MiB')
            digest.update(chunk)
    return digest.hexdigest()

def copy_apk_snapshot(apk, copy):
    digest = hashlib.sha256()
    size = 0
    with apk.open('rb') as source, copy.open('xb') as target:
        while True:
            chunk = source.read(1024 * 1024)
            if not chunk:
                break
            size += len(chunk)
            require(size <= MAX_APK_BYTES, 'APK exceeds 100 MiB')
            digest.update(chunk)
            target.write(chunk)
    require(size > 0, "APK snapshot is empty")
    copy.chmod(0o600)
    return size, digest.hexdigest()

def verify_signed_galaxy(apk, aapt, expected_build, verified_output=None):
    check_apk_size(apk)
    parent = verified_output.parent if verified_output is not None else None
    with tempfile.TemporaryDirectory(prefix='appshare-apk-verify.', dir=parent) as work:
        copy = Path(work) / 'AppShare.apk'
        copy_apk_snapshot(apk, copy)
        check_apk_signature(copy, apk_signer(aapt))
        android(copy, aapt, expected_build, expected_package=GALAXY_PACKAGE)
        if verified_output is not None:
            os.link(copy, verified_output)

def stage_galaxy(apk, aapt, expected_build):
    """Validate a private copy and publish its metadata after the matching APK is in place."""
    signer = apk_signer(aapt)
    check_apk_size(apk)
    default = Path.home() / 'Library/Application Support/AppShare/android-update'
    base = Path(os.environ.get('APPSHARE_GALAXY_UPDATE_DIR', default)).expanduser()
    base.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.stage-', dir=base) as stage:
        work = Path(stage)
        copy = work / 'AppShare.apk'
        size, digest = copy_apk_snapshot(apk, copy)
        check_apk_signature(copy, signer)
        artifact = android(copy, aapt, expected_build)
        artifact.update(size=size, sha256=digest)
        metadata = work / 'update.json'
        metadata.write_text(json.dumps(artifact, sort_keys=True) + '\n')
        metadata.chmod(0o600)
        with (base / '.stage-lock').open('a') as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            manifest = base / metadata.name
            try:
                previous = json.loads(manifest.read_text()).get('sha256')
            except (OSError, ValueError, AttributeError):
                previous = None
            os.replace(copy, base / (artifact['sha256'] + '.apk'))
            os.replace(metadata, manifest)
            if isinstance(previous, str) and re.fullmatch('[0-9a-f]{64}', previous) and previous != artifact['sha256']:
                (base / (previous + '.apk')).unlink(missing_ok=True)
    print(f"Staged AppShare {artifact['versionName']} ({artifact['build']}) for Galaxy updates")

if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--mac', type=Path); p.add_argument('--ipad', type=Path); p.add_argument('--apk', type=Path)
    p.add_argument('--mac-build')
    p.add_argument('--ipad-build')
    p.add_argument('--android-build')
    p.add_argument('--aapt2', default=shutil.which('aapt2'))
    p.add_argument('--write-verified-galaxy-apk', type=Path, help='save the verified Galaxy snapshot at a new path')
    galaxy = p.add_mutually_exclusive_group()
    galaxy.add_argument('--stage-galaxy-update', action='store_true', help='publish this verified APK for paired Galaxy viewers')
    galaxy.add_argument('--verify-signed-galaxy-apk', action='store_true', help='verify a signed Galaxy release input')
    galaxy.add_argument('--verify-bundled-galaxy-apk', action='store_true', help='verify the signed APK in --mac against --apk')
    a = p.parse_args()
    if a.write_verified_galaxy_apk is not None and not a.verify_signed_galaxy_apk:
        p.error('--write-verified-galaxy-apk requires --verify-signed-galaxy-apk')
    if a.stage_galaxy_update and not a.apk: p.error('--stage-galaxy-update requires --apk')
    if (a.verify_signed_galaxy_apk or a.verify_bundled_galaxy_apk) and not (a.apk and a.android_build):
        p.error('signed Galaxy verification requires --apk and --android-build')
    if a.verify_bundled_galaxy_apk and not a.mac: p.error('--verify-bundled-galaxy-apk requires --mac')
    if not any([a.mac, a.ipad, a.apk]): p.error('supply at least one built artifact')
    if a.mac: apple(a.mac, 'dev.appshare.mac', a.mac_build)
    if a.ipad: apple(a.ipad, 'dev.appshare.ipad', a.ipad_build)
    if a.apk:
        if not a.aapt2: p.error('set --aapt2 to the installed Android build-tools binary')
        if a.stage_galaxy_update:
            stage_galaxy(a.apk, a.aapt2, a.android_build)
        elif a.verify_signed_galaxy_apk:
            verify_signed_galaxy(a.apk, a.aapt2, a.android_build, a.write_verified_galaxy_apk)
        elif a.verify_bundled_galaxy_apk:
            apk = a.mac / BUNDLED_GALAXY_APK
            check_apk_size(apk)
            require(apk.resolve() == a.mac.resolve() / BUNDLED_GALAXY_APK, 'Bundled Galaxy APK must be a regular resource')
            check_apk_size(a.apk)
            with tempfile.TemporaryDirectory(prefix='appshare-bundled-apk-verify.') as work:
                copy = Path(work) / 'AppShare.apk'
                _, digest = copy_apk_snapshot(apk, copy)
                require(digest == apk_sha256(a.apk), 'Bundled Galaxy APK SHA-256 differs from the supplied APK')
                check_apk_signature(copy, apk_signer(a.aapt2))
                android(copy, a.aapt2, a.android_build, expected_package=GALAXY_PACKAGE)
            print(f'Bundled Galaxy APK SHA-256: {digest}')
        else:
            android(a.apk, a.aapt2, a.android_build)
