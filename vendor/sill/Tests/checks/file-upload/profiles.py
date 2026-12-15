"""Synthetic development profile/entitlement contracts. Uses no signing identity, account or Keychain."""
import datetime
import hashlib
import os
from pathlib import Path
import plistlib
import runpy
import sys
import tempfile
from unittest.mock import patch

root = Path(sys.argv[1]).resolve()
checker = runpy.run_path(str(root / 'scripts/check-product-artifacts.py'))
verify = checker['check_ios_profile']
ios = root / 'vendor/sill/iOSClient'
team = 'CHECKTEAM1'
host = 'dev.appshare.ipad'
base = team + '.' + host
now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
leaf = b'synthetic-public-cert'
for bundle, source, groups in [
    (host, 'AppShare.entitlements', [base, base + '.handoff']),
    (host + '.share', 'ShareExtension/AppShareShareExtension.entitlements', [base + '.handoff'])
]:
    requested = plistlib.loads((ios / source).read_bytes().replace(b'$(AppIdentifierPrefix)', (team + '.').encode()))
    assert requested == {'keychain-access-groups': groups}
    ent = dict(requested, **{'application-identifier': team + '.' + bundle, 'get-task-allow': True,
                              'com.apple.developer.team-identifier': team})
    profile = {'Entitlements': dict(ent, **{'keychain-access-groups': [team + '.*']}),
               'CreationDate': now - datetime.timedelta(days=1), 'ExpirationDate': now + datetime.timedelta(days=5),
               'TeamIdentifier': [team], 'ApplicationIdentifierPrefix': [team], 'Platform': ['iOS'],
               'DeveloperCertificates': [leaf], 'ProvisionedDevices': ['AAAA', 'BBBB']}
    verify(bundle, team, groups, ent, profile, leaf, 'BBBB')
    for signed, prov in [(dict(ent, **{'com.apple.security.application-groups': ['unexpected']}), profile),
                         (dict(ent, **{'keychain-access-groups': groups + ['other']}), profile),
                         (ent, dict(profile, ProvisionedDevices=['AAAA'])),
                         (ent, dict(profile, Entitlements=dict(profile['Entitlements'], **{'application-identifier': team + '.*'}))),
                         (ent, dict(profile, DeveloperCertificates=[b'another-public-cert']))]:
        try:
            verify(bundle, team, groups, signed, prov, leaf, 'BBBB')
        except SystemExit:
            continue
        raise AssertionError('accepted incompatible profile or signing authority')
print('PASS app and share extension profile fixtures: exact groups, identities, certificates, device coverage and entitlement isolation')

# Simulate native codesign's optional argument parser. A separate prefix is handled as another
# input path and would fail with ENOENT before the leaf can be read.
verify_pair = checker['check_ios_extension']
team = checker['IOS_TEAM']
base = team + '.' + host
with tempfile.TemporaryDirectory() as temp:
    app = Path(temp).resolve() / 'AppShare.app'
    ext = app / 'PlugIns/AppShareShareExtension.appex'
    ext.mkdir(parents=True)
    version = {'CFBundleVersion': '118', 'CFBundleShortVersionString': '0.6.2'}
    app_info = dict(version, CFBundleIdentifier=host, AppShareDefaultKeychainGroup=base,
                    AppShareHandoffKeychainGroup=base + '.handoff')
    ext_info = dict(version, CFBundleIdentifier=host + '.share', CFBundleDisplayName='AppShare',
                    CFBundleExecutable='AppShareShareExtension', CFBundlePackageType='XPC!',
                    AppShareHandoffKeychainGroup=base + '.handoff',
                    NSExtension={'NSExtensionPointIdentifier': 'com.apple.share-services'})
    (ext / 'Info.plist').write_bytes(plistlib.dumps(ext_info))
    (ext / 'PrivacyInfo.xcprivacy').touch()
    for bundle in (app, ext):
        (bundle / '_CodeSignature').mkdir()
        (bundle / 'embedded.mobileprovision').touch()
    verified = []

    def sample(args, **kwargs):
        bundle = Path(args[-1])
        share = bundle == ext or bundle.parent == ext
        identifier = host + '.share' if share else host
        groups = [base + '.handoff'] if share else [base, base + '.handoff']
        component_leaf = b'wrong-leaf' if share and scenario == 'leaf' else leaf
        ent = {'application-identifier': team + '.' + identifier, 'get-task-allow': True,
               'com.apple.developer.team-identifier': team, 'keychain-access-groups': groups}
        if args[0] == 'security':
            return plistlib.dumps({'Entitlements': dict(ent, **{'keychain-access-groups': [team + '.*']}),
                                   'CreationDate': now - datetime.timedelta(days=1), 'ExpirationDate': now + datetime.timedelta(days=5),
                                   'TeamIdentifier': [team], 'ApplicationIdentifierPrefix': [team], 'Platform': ['iOS'],
                                   'DeveloperCertificates': [component_leaf], 'ProvisionedDevices': ['BBBB']})
        if '--entitlements' in args:
            if share and scenario == 'entitlement':
                ent['keychain-access-groups'] = [base, base + '.handoff']
            return plistlib.dumps(ent)
        if '--extract-certificates' in args:
            raise FileNotFoundError(args[args.index('--extract-certificates') + 1])
        prefix, = (arg.split('=', 1)[1] for arg in args if arg.startswith('--extract-certificates='))
        Path(prefix + '0').write_bytes(component_leaf)
        if share and scenario == 'identifier':
            identifier = host
        return f'Identifier={identifier}\nAuthority=Apple Development: Fixture ({checker["IOS_CERT_ID"]})\nTeamIdentifier={team}\n'

    def verify_signature(args, *, check):
        assert args == ['codesign', '--verify', '--deep', '--strict', str(app)] and check
        verified.append(True)

    with patch.dict(verify_pair.__globals__, {'IOS_LEAF_SHA1': hashlib.sha1(leaf).hexdigest().upper()}), \
         patch('subprocess.check_output', sample), patch('subprocess.run', verify_signature), \
         patch.dict(os.environ, {'APPSHARE_IPAD_UDID': 'BBBB'}):
        scenario = 'valid'
        verify_pair(app, app_info)
        assert verified == [True]
        for scenario, reason in [('leaf', 'Wrong Apple Development leaf'), ('identifier', 'signer or identifier'),
                                 ('entitlement', 'Unexpected signed entitlements')]:
            try:
                verify_pair(app, app_info)
            except SystemExit as error:
                assert reason in str(error), error
            else:
                raise AssertionError(f'accepted mismatched {scenario}')
        assert verified == [True]
print('PASS nested artifact checker: native certificate-prefix syntax, pinned leaf, component identifier and exact entitlements')
