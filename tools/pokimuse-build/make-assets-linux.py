#!/usr/bin/env python3
"""Generate the pokimuse asset catalog on Linux (replaces Poki's macOS-only make-assets.sh)."""
from pathlib import Path
import json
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

# App icon: original pokimuse gradient and PM mark, not derived from Poki brand art.
S = 1024
top = (8, 15, 32); bottom = (21, 94, 190)
img = Image.new('RGB', (S, S), top)
px = img.load()
for y in range(S):
    t = y / (S - 1)
    for x in range(S):
        u = x / (S - 1)
        k = min(1.0, max(0.0, t * 0.85 + (1-u) * 0.15))
        px[x, y] = tuple(int(top[i] * (1-k) + bottom[i] * k) for i in range(3))
# Soft glow
glow = Image.new('RGB', (S, S), (0, 0, 0)); gd = ImageDraw.Draw(glow)
gd.ellipse((520, -180, 1280, 560), fill=(52, 132, 255))
glow = glow.filter(ImageFilter.GaussianBlur(150))
img = Image.blend(img, glow, 0.22)
d = ImageDraw.Draw(img)
# Card outline
m = 92
d.rounded_rectangle((m, m, S-m, S-m), radius=180, outline=(255, 255, 255, 80), width=10)
# Monogram PM
font = None
for fp in ('/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf', '/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf', 'C:/Windows/Fonts/segoeuib.ttf', 'C:/Windows/Fonts/arialbd.ttf'):
    if Path(fp).exists():
        font = ImageFont.truetype(fp, 400); break
if font is None:
    font = ImageFont.load_default()
text = 'PM'
bbox = d.textbbox((0, 0), text, font=font)
tw, th = bbox[2]-bbox[0], bbox[3]-bbox[1]
tx, ty = (S-tw)//2 - bbox[0], (S-th)//2 - bbox[1] - 18
shadow = Image.new('RGBA', (S, S), (0, 0, 0, 0)); sd = ImageDraw.Draw(shadow)
sd.text((tx, ty+22), text, font=font, fill=(0, 0, 0, 130))
shadow = shadow.filter(ImageFilter.GaussianBlur(26)); img = Image.alpha_composite(img.convert('RGBA'), shadow)
d = ImageDraw.Draw(img); d.text((tx, ty), text, font=font, fill=(255, 255, 255, 255))
# Accent dot
d.ellipse((S-250, S-250, S-150, S-150), fill=(94, 234, 212, 255))
img = img.convert('RGB')
ICON = CAT / 'AppIcon.appiconset'; ICON.mkdir(exist_ok=True)
img.save(ICON / 'icon-1024.png', optimize=True)
write_json(ICON / 'Contents.json', {'images': [{'filename': 'icon-1024.png', 'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}, {'appearances': [{'appearance': 'luminosity', 'value': 'dark'}], 'filename': 'icon-1024.png', 'idiom': 'universal', 'platform': 'ios', 'size': '1024x1024'}], **meta()})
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
