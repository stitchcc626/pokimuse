#!/usr/bin/env python3
"""Stdlib-only asset catalog fallback: uses the bundled pokimuse icon when Pillow is unavailable."""
from pathlib import Path
import json, shutil
ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
ICON_SRC = HERE / 'pokimuse-icon-1024.png'
APP = ROOT / 'native' / 'ios-app' / 'Poki'
CAT = APP / 'Assets.xcassets'
if not ICON_SRC.exists(): raise SystemExit('missing bundled icon: ' + str(ICON_SRC))
def write(p, obj):
    p.parent.mkdir(parents=True, exist_ok=True); p.write_text(json.dumps(obj, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
def meta(): return {'info': {'version': 1, 'author': 'pokimuse'}}
write(CAT / 'Contents.json', meta())
APPICON = HERE / 'appicon'
if not (APPICON / 'Contents.json').exists(): raise SystemExit('missing committed icon set: ' + str(APPICON))
icon_dir = CAT / 'AppIcon.appiconset'
icon_dir.mkdir(parents=True, exist_ok=True)
for stale in icon_dir.glob('*.png'):
    stale.unlink()
for png in sorted(APPICON.glob('*.png')):
    shutil.copy2(png, icon_dir / png.name)
shutil.copy2(APPICON / 'Contents.json', icon_dir / 'Contents.json')
write(CAT / 'AccentColor.colorset' / 'Contents.json', {'colors': [{'idiom': 'universal', 'color': {'color-space': 'srgb', 'components': {'red': '0x25', 'green': '0x9A', 'blue': '0xF0', 'alpha': '1.000'}}}], **meta()})
for name in ('PokiIcon.imageset', 'Bear.imageset'):
    write(CAT / name / 'Contents.json', {'images': [{'filename': 'icon.png', 'idiom': 'universal', 'scale': '3x'}], **meta()})
    shutil.copy2(ICON_SRC, CAT / name / 'icon.png')
W = ROOT / 'native' / 'ios-app' / 'PokiWidgets' / 'Assets.xcassets'
write(W / 'Contents.json', meta()); write(W / 'AppIcon.appiconset' / 'Contents.json', {'images': [{'filename': 'icon-1024.png', 'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}], **meta()})
shutil.copy2(ICON_SRC, W / 'AppIcon.appiconset' / 'icon-1024.png')
LB = APP / 'Base.lproj'; LB.mkdir(exist_ok=True)
story = '<?xml version="1.0" encoding="UTF-8"?>\n<document type="com.apple.InterfaceBuilder3.CocoaTouch.Storyboard.XIB" version="3.0" toolsVersion="21701" targetRuntime="iOS.CocoaTouch" propertyAccessibilityCategory="Accessibility" useAutolayout="YES">\n<scenes><scene sceneID="launch"><objects><viewController id="vc" sceneMemberID="viewController"><view key="view" contentMode="scaleToFill" id="v"><color key="backgroundColor" red="0.03" green="0.06" blue="0.13" alpha="1" colorSpace="custom" customColorSpace="sRGB"/></view></viewController><placeholder placeholderIdentifier="IBFirstResponder" id="fr" sceneMemberID="firstResponder"/></objects></scene></scenes></document>\n'
(APP / 'LaunchScreen.storyboard').write_text(story, encoding='utf-8')
print('pokimuse assets (stdlib fallback) written:', CAT)
