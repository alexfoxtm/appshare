"""Synthetic development profile/entitlement contracts. Uses no signing identity, account or Keychain."""
import datetime
from pathlib import Path
import plistlib
import runpy
import sys

root = Path(sys.argv[1]).resolve()
verify = runpy.run_path(str(root / 'scripts/check-product-artifacts.py'))['check_ios_profile']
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
