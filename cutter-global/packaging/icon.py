"""Draws the app's icons with the Mac app's own drawing: icon.py out-folder resources-folder"""
import os, subprocess, sys
from PIL import Image
here = os.path.dirname(os.path.abspath(__file__))
out, resources = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)
iconset = os.path.join(out, 'icon.iconset')
subprocess.run([sys.executable, os.path.join(here, '../../cutter/Icon/make.py'), iconset], check=True)
# Mac icons have empty room around them. Everywhere else they fill their square.
whole = Image.open(os.path.join(iconset, 'icon_512x512@2x.png')).convert('RGBA').crop((92, 92, 932, 932))
for size in (16, 32, 48, 64, 128, 256):
    whole.resize((size, size), Image.LANCZOS).save(os.path.join(resources, f'icon_{size}.png'))
whole.resize((512, 512), Image.LANCZOS).save(os.path.join(out, 'icon.png'))
whole.resize((256, 256), Image.LANCZOS).save(os.path.join(out, 'icon.ico'), sizes=[(s, s) for s in (16, 24, 32, 48, 64, 128, 256)])
if sys.platform == 'darwin':
    subprocess.run(['iconutil', '-c', 'icns', iconset, '-o', os.path.join(out, 'icon.icns')], check=True)
