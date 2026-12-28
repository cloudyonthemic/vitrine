"""Draws the background of the installer window: python3 disk.py MARK.png OUT.png (needs Pillow)

Writes OUT.png and OUT@2x.png. The two plates are a mid grey, because Finder writes the names under
the icons in black or white depending on the Mac, and both have to be readable."""
import sys
from PIL import Image, ImageChops, ImageDraw, ImageFilter

W, H, K = 640, 400, 2                      # points, and pixels for each
PLATES = [(80, 62, 260, 270), (380, 62, 560, 270)]

def soft(size, box, blur, alpha):
    m = Image.new("L", size, 0); ImageDraw.Draw(m).ellipse(box, fill=alpha)
    return m.filter(ImageFilter.GaussianBlur(blur))

mark, out = sys.argv[1:3]
w, h = W * K, H * K
im = Image.new("RGB", (w, h), (15, 15, 17))
im.paste((74, 74, 80), (0, 0), soft((w, h), (w * .1, -h * .75, w * .9, h * .42), 150, 190))
im.paste((52, 52, 58), (0, 0), soft((w, h), (w * .18, h * .62, w * .82, h * 1.3), 120, 150))

for p in PLATES:
    x0, y0, x1, y1 = (v * K for v in p)
    size = (x1 - x0, y1 - y0)
    shadow = Image.new("L", (w, h), 0)
    ImageDraw.Draw(shadow).rounded_rectangle((x0, y0 + 16, x1, y1 + 20), 52, fill=170)
    im.paste((0, 0, 0), (0, 0), shadow.filter(ImageFilter.GaussianBlur(30)))
    big = Image.new("L", (size[0] * 4, size[1] * 4), 0)
    ImageDraw.Draw(big).rounded_rectangle((0, 0, *big.size), 48 * 4, fill=255)
    shape = big.resize(size, Image.LANCZOS)
    face = Image.new("RGB", (1, size[1]))
    for y in range(size[1]):
        t = y / size[1]; face.putpixel((0, y), (int(96 + 22 * t), int(96 + 22 * t), int(101 + 22 * t)))
    im.paste(face.resize(size), (x0, y0), shape)
    # A lit rim, brightest at the top.
    inner = Image.new("L", big.size, 0)
    ImageDraw.Draw(inner).rounded_rectangle((8, 8, big.size[0] - 8, big.size[1] - 8), 46 * 4, fill=255)
    rim = ImageChops.subtract(shape, inner.resize(size, Image.LANCZOS))
    fade = Image.new("L", (1, size[1]))
    for y in range(size[1]): fade.putpixel((0, y), int(200 - 140 * y / size[1]))
    im.paste((255, 255, 255), (x0, y0), ImageChops.multiply(rim, fade.resize(size)))

# The mark is a pointer. On its side it points the way.
m = Image.open(mark).convert("RGBA").rotate(90, expand=True, resample=Image.BICUBIC)
m.thumbnail((60 * K, 60 * K), Image.LANCZOS)
im.paste(m, ((w - m.width) // 2, 160 * K - m.height // 2), m)
im.save(out.replace(".png", "@2x.png"), dpi=(144, 144)); im.resize((W, H), Image.LANCZOS).save(out)
