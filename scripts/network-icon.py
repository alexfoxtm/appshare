#!/usr/bin/env python3
"""Export the single AppShare Network mark used by the iOS and Android device pickers."""
import argparse
from pathlib import Path
from xml.etree import ElementTree as ET

root = Path(__file__).resolve().parents[1]
source = root / 'assets/icons/network.svg'
glyph = ET.parse(source).getroot()
path = glyph.find('{http://www.w3.org/2000/svg}path').attrib
android = f'''<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="{glyph.get('width')}dp" android:height="{glyph.get('height')}dp"
    android:viewportWidth="{glyph.get('viewBox').split()[2]}" android:viewportHeight="{glyph.get('viewBox').split()[3]}">
    <path android:fillColor="@android:color/transparent" android:strokeColor="{path['stroke']}"
        android:strokeWidth="{path['stroke-width']}" android:strokeLineCap="{path['stroke-linecap']}" android:strokeLineJoin="{path['stroke-linejoin']}"
        android:pathData="{path['d']}" />
</vector>
'''
outputs = {
    root / 'vendor/sill/iOSClient/Assets.xcassets/AppShareNetworkGlyph.imageset/network.svg': source.read_bytes(),
    root / 'vendor/sill-android/app/src/main/res/drawable/ic_appshare_network.xml': android.encode(),
}
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--check', action='store_true')
check = parser.parse_args().check
for target, data in outputs.items():
    if target.exists() and target.read_bytes() == data:
        continue
    if check:
        raise SystemExit(f'Network icon differs: {target.relative_to(root)}')
    target.write_bytes(data)
print('AppShare Network glyph: native paths agree')
