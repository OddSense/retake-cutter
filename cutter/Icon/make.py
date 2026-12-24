"""Makes the Mac app's icon out of icon.png: make.py out.iconset"""
import sys, os
from PIL import Image, ImageDraw
here = os.path.dirname(os.path.abspath(__file__))
picture = Image.open(os.path.join(here, 'icon.png')).convert('RGB')
S, big = 1024, 4
def plate(inset, r):
    shape = Image.new('L', (S * big, S * big))
    ImageDraw.Draw(shape).rounded_rectangle([inset * big, inset * big, (S - inset) * big - 1, (S - inset) * big - 1], r * big, fill=255)
    return shape.resize((S, S), Image.LANCZOS)
# Older Macs show an icon the way it is, so the round corners and the room around them are in it. Newer ones cut it to
# shape themselves, but also take a plain picture apart to draw it again in their own style. The dark edge, too thin to
# see, keeps them from doing that.
inset, r, edge = 100, 186, 5
icon = Image.new('RGBA', (S, S), (5, 5, 6, 255))
icon.paste(picture.resize((S - 2 * inset, S - 2 * inset), Image.BICUBIC), (inset, inset), plate(inset + edge, r - edge).crop((inset, inset, S - inset, S - inset)))
icon.putalpha(plate(inset, r))
out = sys.argv[1]
os.makedirs(out, exist_ok=True)
# Only the big ones. macOS makes the small ones out of them, and puts a gray plate behind any small one it gets.
for name, size in (('256x256@2x', 512), ('512x512', 512), ('512x512@2x', 1024)):
    icon.resize((size, size), Image.LANCZOS).save(f'{out}/icon_{name}.png')
