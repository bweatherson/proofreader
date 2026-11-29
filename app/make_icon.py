"""Draws the app icon (a page with a tick) as AppIcon.icns. Needs Pillow.

    python3 -I make_icon.py      # from app/; writes AppIcon.icns
"""
import os
import shutil
import subprocess
import tempfile

from PIL import Image, ImageDraw

S = 1024


def draw():
    im = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    # rounded square background (macOS icon grid: 824px body, 100px margin)
    d.rounded_rectangle((100, 100, 924, 924), radius=185, fill=(47, 93, 138, 255))
    # the page, with a folded corner
    x0, y0, x1, y1, f = 300, 190, 724, 800, 110
    d.polygon([(x0, y0), (x1 - f, y0), (x1, y0 + f), (x1, y1), (x0, y1)], fill=(250, 248, 240, 255))
    d.polygon([(x1 - f, y0), (x1 - f, y0 + f), (x1, y0 + f)], fill=(214, 208, 192, 255))
    # lines of text
    for i, y in enumerate(range(330, 700, 52)):
        right = x1 - 60 if i % 3 != 2 else x1 - 150
        d.rounded_rectangle((x0 + 55, y, right, y + 16), radius=8, fill=(150, 150, 150, 255))
    # the tick
    d.line([(470, 640), (560, 735), (790, 470)], fill=(26, 127, 55, 255), width=78, joint="curve")
    for (cx, cy) in [(470, 640), (790, 470)]:
        d.ellipse((cx - 39, cy - 39, cx + 39, cy + 39), fill=(26, 127, 55, 255))
    return im


def main():
    im = draw()
    with tempfile.TemporaryDirectory() as tmp:
        iconset = os.path.join(tmp, "AppIcon.iconset")
        os.mkdir(iconset)
        for size in (16, 32, 128, 256, 512):
            for scale in (1, 2):
                px = size * scale
                name = f"icon_{size}x{size}{'@2x' if scale == 2 else ''}.png"
                im.resize((px, px), Image.LANCZOS).save(os.path.join(iconset, name))
        subprocess.run(["iconutil", "-c", "icns", iconset, "-o", os.path.join(tmp, "AppIcon.icns")], check=True)
        shutil.copyfile(os.path.join(tmp, "AppIcon.icns"), "AppIcon.icns")
    print("wrote AppIcon.icns")


if __name__ == "__main__":
    main()
