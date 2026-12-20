#!/usr/bin/env python3
"""Generate the pokimuse asset catalog on Linux (replaces Poki's macOS-only make-assets.sh)."""
from pathlib import Path
import json
import shutil
from PIL import Image, ImageDraw, ImageFont, ImageFilter

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / 'native' / 'ios-app' / 'Poki'
CAT = APP / 'Assets.xcassets'
CAT.mkdir(parents=True, exist_ok=True)
def meta(author='pokimuse'):
    return {'info': {'version': 1, 'author': author}}
def write_json(path, obj):
    path.write_text(json.dumps(obj, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
write_json(CAT / 'Contents.json', meta())

# App icon: the owner-supplied artwork (tools/pokimuse-build/pokimuse-icon-1024.png),
# center-cropped to a square 1024 RGB PNG. Not derived from Poki brand art.
S = 1024
ICON_SRC = Path(__file__).resolve().parent / 'pokimuse-icon-1024.png'
img = Image.open(ICON_SRC).convert('RGB')
w, h = img.size
side = min(w, h)
left, top = (w - side) // 2, (h - side) // 2
img = img.crop((left, top, left + side, top + side)).resize((S, S), Image.LANCZOS)
# Classic multi-size app icon set. x86sim's actool does not render a single 1024
# "universal/platform ios" icon into the loose AppIcon PNGs (they come out blank white), so
# generate the classic iPhone/iPad/marketing sizes that it does compile into real icons.
ICON = CAT / 'AppIcon.appiconset'; ICON.mkdir(exist_ok=True)
ICON_SIZES = [
    ('20', '2x', 'iphone'), ('20', '3x', 'iphone'), ('29', '2x', 'iphone'), ('29', '3x', 'iphone'),
    ('40', '2x', 'iphone'), ('40', '3x', 'iphone'), ('60', '2x', 'iphone'), ('60', '3x', 'iphone'),
    ('20', '1x', 'ipad'), ('20', '2x', 'ipad'), ('29', '1x', 'ipad'), ('29', '2x', 'ipad'),
    ('40', '1x', 'ipad'), ('40', '2x', 'ipad'), ('76', '1x', 'ipad'), ('76', '2x', 'ipad'),
    ('83.5', '2x', 'ipad'), ('1024', '1x', 'ios-marketing'),
]
def icon_filename(size, scale):
    return 'Icon-1024.png' if size == '1024' else f'Icon-{size}@{scale}.png'
icon_entries = []
for size, scale, idiom in ICON_SIZES:
    px = int(round(float(size) * float(scale.rstrip('x'))))
    icon_filename_value = icon_filename(size, scale)
    img.resize((px, px), Image.LANCZOS).save(ICON / icon_filename_value, optimize=True)
    icon_entries.append({'size': f'{size}x{size}', 'idiom': idiom, 'filename': icon_filename_value, 'scale': scale})
write_json(ICON / 'Contents.json', {'images': icon_entries, **meta()})
# Committed fallback copy: a host without Pillow copies these pre-rendered sizes instead.
FB = Path(__file__).resolve().parent / 'appicon'; FB.mkdir(exist_ok=True)
for size, scale, idiom in ICON_SIZES:
    shutil.copy2(ICON / icon_filename(size, scale), FB / icon_filename(size, scale))
shutil.copy2(ICON / 'Contents.json', FB / 'Contents.json')
ACC = CAT / 'AccentColor.colorset'; ACC.mkdir(exist_ok=True)
write_json(ACC / 'Contents.json', {'colors': [{'idiom': 'universal', 'color': {'color-space': 'srgb', 'components': {'red': '0x25', 'green': '0x9A', 'blue': '0xF0', 'alpha': '1.000'}}}], **meta()})
# The app's own small icon image.
PI = CAT / 'PokiIcon.imageset'; PI.mkdir(exist_ok=True)
img.resize((192, 192), Image.LANCZOS).save(PI / 'icon@3x.png', optimize=True)
write_json(PI / 'Contents.json', {'images': [{'filename': 'icon@3x.png', 'idiom': 'universal', 'scale': '3x'}], **meta()})
# Generic bear-like fallback imageset used by Live Activity previews: a simple rounded glyph tile.
B = CAT / 'Bear.imageset'; B.mkdir(exist_ok=True)
tile = Image.new('RGBA', (360, 360), (0, 0, 0, 0)); td = ImageDraw.Draw(tile)
td.rounded_rectangle((8, 8, 352, 352), radius=92, fill=(37, 154, 240, 255))
f2 = None
for fp in ('/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf', '/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf', 'C:/Windows/Fonts/segoeuib.ttf', 'C:/Windows/Fonts/arialbd.ttf'):
    if Path(fp).exists():
        f2 = ImageFont.truetype(fp, 190); break
if f2 is None: f2 = ImageFont.load_default()
bb = td.textbbox((0, 0), 'P', font=f2); td.text(((360-(bb[2]-bb[0]))//2-bb[0], (360-(bb[3]-bb[1]))//2-bb[1]-8), 'P', font=f2, fill='white')
tile.save(B / 'bear@3x.png', optimize=True)
write_json(B / 'Contents.json', {'images': [{'filename': 'bear@3x.png', 'idiom': 'universal', 'scale': '3x'}], **meta()})
# Widget catalog points at the same icon.
W = ROOT / 'native' / 'ios-app' / 'PokiWidgets' / 'Assets.xcassets'
(W / 'AppIcon.appiconset').mkdir(parents=True, exist_ok=True)
write_json(W / 'Contents.json', meta())
img.save(W / 'AppIcon.appiconset' / 'icon-1024.png', optimize=True)
write_json(W / 'AppIcon.appiconset' / 'Contents.json', {'images': [{'filename': 'icon-1024.png', 'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}], **meta()})
# Minimal launch storyboard (the original launch artwork is macOS-generated).
LB = APP / 'Base.lproj'; LB.mkdir(exist_ok=True)
story = '<?xml version="1.0" encoding="UTF-8"?>\n<document type="com.apple.InterfaceBuilder3.CocoaTouch.Storyboard.XIB" version="3.0" toolsVersion="21701" targetRuntime="iOS.CocoaTouch" propertyAccessibilityCategory="Accessibility" useAutolayout="YES">\n<scenes><scene sceneID="launch"><objects><viewController id="vc" sceneMemberID="viewController"><view key="view" contentMode="scaleToFill" id="v"><color key="backgroundColor" red="0.03" green="0.06" blue="0.13" alpha="1" colorSpace="custom" customColorSpace="sRGB"/></view></viewController><placeholder placeholderIdentifier="IBFirstResponder" id="fr" sceneMemberID="firstResponder"/></objects></scene></scenes></document>\n'
(APP / 'LaunchScreen.storyboard').write_text(story, encoding='utf-8')
print('pokimuse assets written:', CAT)
