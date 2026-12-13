import hashlib
import importlib.util
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path
spec=importlib.util.spec_from_file_location('config',Path(__file__).with_name('appshare-home-package-input.py'))
mod=importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

BASE = ("""    namespace 'dev.appshare.android.debug'
        applicationId 'dev.appshare.android.debug'
        versionCode 1
AppShare Home requires appshareNetworkLibs=required
verifyAppShareProviders
""" + mod.DEBUG_SIGNING + (mod.DEBUG_ASSIGNMENT + '\n') * 2).encode()

class Inputs(unittest.TestCase):
    def test_android(self):
        correct=mod.android(BASE,'334')
        self.assertIn(b'versionCode 334',correct)
        self.assertEqual(correct.count(b'signingConfig null'),2)
        self.assertNotIn(b'debug.keystore',correct)
        for corrupt in (BASE+BASE, BASE.replace(b'debug.keystore',b'x'), correct,
                        BASE+b'    signingConfig broken\n', BASE.replace(b'Android',b'x').replace(b'verifyAppShareProviders',b'x')):
            with self.assertRaises(ValueError):
                mod.android(corrupt,'334')
    def test_ios(self):
        flags = {k:True for k in ('AppShareHomePairingEnabled','AppSharePairingEnabled','AppShareMirrorLiveEnabled')}
        obj = dict(CFBundleIdentifier=mod.IOS_ID,CFBundleVersion='1',**flags)
        self.assertEqual(plistlib.loads(mod.ios(plistlib.dumps(obj),'334'))['CFBundleVersion'],'334')
        for candidate in (dict(obj,CFBundleIdentifier='other'),dict(obj,AppSharePairingEnabled=False),dict(obj,CFBundleVersion='333')):
            with self.assertRaises(ValueError):
                mod.ios(plistlib.dumps(candidate),'334')
    def test_file_and_negative(self):
        with tempfile.TemporaryDirectory() as base:
            folder=Path(base).resolve()
            good=folder/'expected'
            good.write_bytes(BASE)
            link=folder/'linked'
            link.symlink_to(good)
            for bad,path in [('334',link),('0',good),('009',good),('2100000001',good)]:
                with self.assertRaises(ValueError):
                    mod.update(path,mod.android,bad)
                self.assertEqual(good.read_bytes(),BASE)
            mod.update(good,mod.android,'334')
            self.assertIn(b'versionCode 334',good.read_bytes())
    def test_only_valid_export(self):
        with tempfile.TemporaryDirectory() as base:
            export=Path(base).resolve()/'appshare-home.01234567'
            export.mkdir(mode=0o700)
            root=export/'source'
            root.mkdir()
            with self.assertRaises(ValueError):
                mod.require_export(root)
            for marker in ('source.commit','source.tree'):
                (export/marker).write_text('a'*40+'\n')
            (export/'source.lock').write_text('sealed\n')
            (root/'pnpm-lock.yaml').write_text('sealed\n')
            mod.require_export(root)
            (root/'pnpm-lock.yaml').write_text('drift\n')
            with self.assertRaises(ValueError):
                mod.require_export(root)
class DebugKeystore(unittest.TestCase):
    def test_stock_template_is_quarantined_and_unknown_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            app=Path(tmp,'app'); app.mkdir()
            keystore=app/'debug.keystore'; keystore.write_bytes(b'stock')
            known=mod.STOCK_DEBUG_KEYSTORE
            mod.STOCK_DEBUG_KEYSTORE=hashlib.sha256(b'stock').hexdigest()
            try:
                moved=mod.quarantine_debug_keystore(app,Path(tmp,'private','debug.keystore'))
                self.assertEqual(moved.read_bytes(),b'stock')
                self.assertFalse(keystore.exists())
                keystore.write_bytes(b'unknown')
                with self.assertRaises(ValueError):
                    mod.quarantine_debug_keystore(app,Path(tmp,'private2','debug.keystore'))
                self.assertTrue(keystore.exists())
                self.assertFalse(Path(tmp,'private2').exists())
            finally:
                mod.STOCK_DEBUG_KEYSTORE=known
if __name__=='__main__':
    unittest.main()
