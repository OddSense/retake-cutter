"""Draws the app's icon from the mod's own rewind symbol, in the colors of its key caps."""
import sys, os
from PIL import Image, ImageDraw
here = os.path.dirname(os.path.abspath(__file__))
symbol = Image.open(os.path.join(here, '../../src/main/resources/assets/retake/textures/gui/sprites/rewind.png')).convert('RGBA')
S, big = 1024, 4
icon = Image.new('RGBA', (S * big, S * big))
draw = ImageDraw.Draw(icon)
def plate(inset_top, inset, bottom, color, r):
    draw.rounded_rectangle([inset * big, inset_top * big, (S - inset) * big - 1, bottom * big - 1], r * big, fill=color)
plate(100, 100, 924, (5, 5, 6, 255), 186)
plate(116, 116, 908, (22, 22, 25, 255), 172)
plate(116, 116, 872, (81, 81, 88, 255), 172)
plate(130, 116, 872, (41, 41, 45, 255), 172)
icon = icon.resize((S, S), Image.LANCZOS)
cell = 62
w, h = symbol.width * cell, symbol.height * cell
x0, y0 = (S - w) // 2 - cell // 4, (130 + 872 - h) // 2
draw = ImageDraw.Draw(icon)
def pixels(dx, dy, color):
    for y in range(symbol.height):
        for x in range(symbol.width):
            if symbol.getpixel((x, y))[3] > 200:
                draw.rectangle([x0 + x * cell + dx, y0 + y * cell + dy, x0 + (x + 1) * cell + dx - 1, y0 + (y + 1) * cell + dy - 1], fill=color)
pixels(cell // 4, cell // 4, (12, 12, 14, 255))
pixels(0, 0, (255, 255, 255, 255))
out = sys.argv[1]
os.makedirs(out, exist_ok=True)
for size in (16, 32, 128, 256, 512):
    icon.resize((size, size), Image.LANCZOS).save(f'{out}/icon_{size}x{size}.png')
    icon.resize((size * 2, size * 2), Image.LANCZOS).save(f'{out}/icon_{size}x{size}@2x.png')
