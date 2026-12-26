#!/usr/bin/env python3
"""Draw every olbel Desk icon from the olbel.com logo geometry (512 x 512 viewBox).

Run from the repository root: python3 res/brand/gen_icons.py   (macOS, needs Pillow)
"""
import math, os, subprocess, tempfile
from PIL import Image, ImageDraw, ImageFont

GOLD, INK = (0xE8, 0xB6, 0x5A, 255), (0x0B, 0x0D, 0x12, 255)


def mark(size, width, color, scale=1.0):
    """The smile mark, centred, supersampled 4x."""
    n = size * 4
    k = n / 512 * scale
    img = Image.new('RGBA', (n, n), color[:3] + (0,))
    d = ImageDraw.Draw(img)
    pt = lambda x, y: (n / 2 + (x - 256) * k, n / 2 + (y - 245) * k)
    r = width * k / 2

    def stroke(points):
        for x, y in points:
            cx, cy = pt(x, y)
            d.ellipse((cx - r, cy - r, cx + r, cy + r), fill=color)

    def arc(cx, cy, rad, a0, a1):
        steps = 1500
        stroke((cx + rad * math.cos(math.radians(a0 + (a1 - a0) * i / steps)),
                cy + rad * math.sin(math.radians(a0 + (a1 - a0) * i / steps))) for i in range(steps + 1))

    line = lambda x, y0, y1: stroke((x, y0 + (y1 - y0) * i / 300) for i in range(301))
    arc(146, 181, 58, 0, 360)
    arc(366, 181, 58, 0, 360)
    line(88, 181, 251)
    line(424, 181, 221)
    # M424 221 A168 168 0 0 1 110.5 305 : centre (256, 221)
    arc(256, 221, 168, 0, 150)
    return img.resize((size, size), Image.LANCZOS)


def tile(size, inset, radius, scale=0.62, width=34):
    n = size * 4
    img = Image.new('RGBA', (n, n), (0, 0, 0, 0))
    m = n * inset
    ImageDraw.Draw(img).rounded_rectangle((m, m, n - m, n - m), radius=(n - 2 * m) * radius, fill=INK)
    img = img.resize((size, size), Image.LANCZOS)
    img.alpha_composite(mark(size, width, GOLD, scale * (1 - 2 * inset) / 0.8))
    return img


mac = tile(1024, 100 / 1024, 0.2237)          # macOS icon grid: 824 px tile in 1024
full = tile(1024, 0, 0.2237, 0.5)
mac.save('res/mac-icon.png')
full.save('res/icon.png')
for name, s in (('32x32', 32), ('64x64', 64), ('128x128', 128), ('128x128@2x', 256)):
    if os.path.exists(f'res/{name}.png'):
        full.resize((s, s), Image.LANCZOS).save(f'res/{name}.png')
full.save('res/icon.ico', sizes=[(s, s) for s in (16, 32, 48, 128, 256)])
full.save('res/tray-icon.ico', sizes=[(s, s) for s in (16, 32, 48)])
mark(60, 52, (0, 0, 0, 255), 1.15).save('res/mac-tray-dark-x2.png')   # template image: only alpha matters
full.resize((256, 256), Image.LANCZOS).save('flutter/assets/icon.png')

for name, ink in (('light', INK), ('dark', (0xED, 0xEF, 0xF5, 255))):   # sidebar logo, at most 300 x 60
    img = Image.new('RGBA', (760, 180), ink[:3] + (0,))
    img.alpha_composite(mark(180, 34, GOLD, 1.0), (0, 0))
    font = ImageFont.truetype('/System/Library/Fonts/Avenir Next.ttc', 104, index=2)
    ImageDraw.Draw(img).text((190, 84), 'olbel Desk', font=font, fill=ink, anchor='lm')
    img.crop(img.getbbox()).save(f'flutter/assets/logo_{name}.png')

with tempfile.TemporaryDirectory(suffix='.iconset') as t:
    for s in (16, 32, 128, 256, 512):
        mac.resize((s, s), Image.LANCZOS).save(f'{t}/icon_{s}x{s}.png')
        mac.resize((s * 2, s * 2), Image.LANCZOS).save(f'{t}/icon_{s}x{s}@2x.png')
    subprocess.run(['iconutil', '-c', 'icns', t, '-o', 'flutter/macos/Runner/AppIcon.icns'], check=True)
