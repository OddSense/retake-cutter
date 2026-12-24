"""Makes the app's icons out of the picture the Mac app has: icon.py out-folder resources-folder"""
import os, subprocess, sys
from PIL import Image
here = os.path.dirname(os.path.abspath(__file__))
out, resources = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)
mac = os.path.join(here, '../../cutter/Icon')
picture = Image.open(os.path.join(mac, 'icon.png')).convert('RGB')

# Where the arrows are in it: 8 by 7 squares of 60 pixels.
LEFT, TOP, CELL, ACROSS, DOWN = 130, 190, 60, 8, 7
arrows = [(x, y) for x in range(ACROSS) for y in range(DOWN) if min(picture.getpixel((LEFT + CELL * x + 28, TOP + CELL * y + 30))) > 200]
# What's behind them, from left of them to right of them.
sides = Image.new('RGB', (2, picture.height))
for i, x in enumerate((LEFT - 10, LEFT + CELL * ACROSS + 10)): sides.paste(picture.crop((x, 0, x + 1, picture.height)), (i, 0))
behind = picture.copy()
behind.paste(sides.resize((CELL * ACROSS + 20, picture.height), Image.BILINEAR, (0.5, 0, 1.5, picture.height)), (LEFT - 10, 0))

def sized(size):
    if size > 48: return picture.resize((size, size), Image.BICUBIC)
    # This small, the edges of the arrows would fall in between two pixels and get blurry.
    icon = behind.resize((size, size), Image.BOX)
    scale = size / picture.width
    cell = max(1, round(CELL * scale))
    left, top = round((LEFT + CELL * ACROSS / 2) * scale - cell * ACROSS / 2), round((size - cell * DOWN) / 2)
    for x, y in arrows: icon.paste((255, 255, 255), (left + x * cell, top + y * cell, left + (x + 1) * cell, top + (y + 1) * cell))
    return icon

for size in (16, 32, 48, 64, 128, 256): sized(size).save(os.path.join(resources, f'icon_{size}.png'))
sized(512).save(os.path.join(out, 'icon.png'))
sizes = (16, 24, 32, 48, 64, 128, 256)
sized(256).save(os.path.join(out, 'icon.ico'), sizes=[(s, s) for s in sizes], append_images=[sized(s) for s in sizes[:-1]])
if sys.platform == 'darwin':
    iconset = os.path.join(out, 'icon.iconset')
    subprocess.run([sys.executable, os.path.join(mac, 'make.py'), iconset], check=True)
    subprocess.run(['iconutil', '-c', 'icns', iconset, '-o', os.path.join(out, 'icon.icns')], check=True)
