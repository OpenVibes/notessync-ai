#!/usr/bin/env python3
"""Draws the NotesSync AI app icon (a page with a spark) and writes AppIcon.iconset/ (+ icon-preview.png).

Needs Pillow. build.sh runs this once and caches the resulting AppIcon.icns.
"""
import math
import os

from PIL import Image, ImageDraw, ImageFilter

S = 2048  # supersampled canvas; downscaled at the end
inset = int(S * 100 / 1024)  # macOS icon grid: the tile fills 824/1024 of the canvas
side = S - 2 * inset
u = side / 100.0  # one unit = 1% of the tile


def lerp(a, b, k):
    return tuple(int(a[i] + (b[i] - a[i]) * k) for i in range(3))


# --- tile: diagonal blue-violet gradient with a soft light from the top left ---
tile = Image.new("RGB", (side, side))
px = tile.load()
top, bottom = (104, 132, 255), (44, 52, 168)
for y in range(side):
    for x in range(side):
        k = (x * 0.35 + y * 0.65) / side
        px[x, y] = lerp(top, bottom, min(1.0, k))
glow = Image.new("L", (side, side), 0)
ImageDraw.Draw(glow).ellipse((-side * 0.35, -side * 0.55, side * 0.85, side * 0.45), fill=120)
glow = glow.filter(ImageFilter.GaussianBlur(side * 0.12))
tile = Image.composite(Image.new("RGB", (side, side), (170, 190, 255)), tile, glow).convert("RGBA")

# --- the page: white sheet with a folded corner and soft shadow ---
page = (25 * u, 17 * u, 71 * u, 83 * u)
fold = 14 * u
shadow = Image.new("RGBA", (side, side), (0, 0, 0, 0))
ImageDraw.Draw(shadow).rounded_rectangle((page[0], page[1] + 2.2 * u, page[2], page[3] + 2.2 * u), radius=5 * u, fill=(10, 20, 90, 120))
shadow = shadow.filter(ImageFilter.GaussianBlur(2.4 * u))
tile.alpha_composite(shadow)

sheet = Image.new("RGBA", (side, side), (0, 0, 0, 0))
sd = ImageDraw.Draw(sheet)
sd.rounded_rectangle(page, radius=5 * u, fill=(255, 255, 255, 255))
# cut the top-right corner and paint the fold
cut = Image.new("L", (side, side), 255)
ImageDraw.Draw(cut).polygon([(page[2] - fold, page[1] - 1), (page[2] + 1, page[1] - 1), (page[2] + 1, page[1] + fold)], fill=0)
sheet.putalpha(Image.composite(sheet.getchannel("A"), Image.new("L", (side, side), 0), cut))
tile.alpha_composite(sheet)
fd = ImageDraw.Draw(tile)
fd.polygon([(page[2] - fold, page[1]), (page[2], page[1] + fold), (page[2] - fold, page[1] + fold)], fill=(214, 222, 250, 255))

# text lines: a heading line in the accent colour, then body lines
accent = (84, 108, 240, 255)
grey = (196, 205, 232, 255)
lx, lh = page[0] + 6 * u, 3.4 * u
fd.rounded_rectangle((lx, 34 * u, lx + 22 * u, 34 * u + lh * 1.25), radius=lh, fill=accent)
for i, w in enumerate((32, 30, 33, 20)):
    y = 45 * u + i * 8.2 * u
    fd.rounded_rectangle((lx, y, lx + w * u, y + lh), radius=lh / 2, fill=grey)


# --- the spark: a four-point star with a glow, plus a small companion ---
def star(cx, cy, r, inner=0.28):
    pts = []
    for i in range(8):
        ang = math.pi / 2 + i * math.pi / 4
        rad = r if i % 2 == 0 else r * inner
        pts.append((cx + math.cos(ang) * rad, cy - math.sin(ang) * rad))
    return pts


# Glow: a solid colour layer whose alpha is a blurred disc (blurring RGBA directly would grey the edges).
halo_mask = Image.new("L", (side, side), 0)
ImageDraw.Draw(halo_mask).ellipse((70 * u - 13 * u, 27 * u - 13 * u, 70 * u + 13 * u, 27 * u + 13 * u), fill=140)
halo_mask = halo_mask.filter(ImageFilter.GaussianBlur(4.5 * u))
halo = Image.new("RGBA", (side, side), (255, 226, 120, 255))
halo.putalpha(halo_mask)
tile.alpha_composite(halo)
d2 = ImageDraw.Draw(tile)
d2.polygon(star(70 * u, 27 * u, 16 * u), fill=(255, 214, 79, 255))
d2.polygon(star(70 * u, 27 * u, 8 * u, 0.4), fill=(255, 243, 190, 255))
d2.polygon(star(81 * u, 52 * u, 6 * u), fill=(255, 255, 255, 235))
d2.polygon(star(56 * u, 14 * u, 4 * u), fill=(255, 255, 255, 215))

# --- round the tile and place it on the transparent canvas ---
mask = Image.new("L", (side, side), 0)
ImageDraw.Draw(mask).rounded_rectangle((0, 0, side - 1, side - 1), radius=int(side * 0.225), fill=255)
tile.putalpha(mask)
canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0))
canvas.alpha_composite(tile, (inset, inset))
base = canvas.resize((1024, 1024), Image.LANCZOS)

os.makedirs("AppIcon.iconset", exist_ok=True)
for size in (16, 32, 128, 256, 512):
    base.resize((size, size), Image.LANCZOS).save(f"AppIcon.iconset/icon_{size}x{size}.png")
    base.resize((size * 2, size * 2), Image.LANCZOS).save(f"AppIcon.iconset/icon_{size}x{size}@2x.png")
base.save("icon-preview.png")
