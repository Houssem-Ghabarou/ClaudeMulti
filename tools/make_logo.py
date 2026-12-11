"""Generates the ClaudeMulti logo (assets/logo.png, assets/logo-512.png, assets/app.ico).

Original mark: three cascading app tiles in warm terracotta tones, the front one
carrying a simple rounded six-ray spark. Inspired by the warm palette of Claude,
not a copy of Anthropic's logo.

Usage:  python tools/make_logo.py
"""
import math
import os
from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "assets")
os.makedirs(OUT, exist_ok=True)

S = 2048  # supersampled canvas
BACK = (245, 205, 182)   # light peach
MID = (234, 150, 110)    # soft coral
FRONT = (204, 98, 64)    # terracotta
SPARK = (255, 248, 240)  # warm white


def tile(img, box, color, radius, shadow=True):
    x0, y0, x1, y1 = box
    if shadow:
        sh = Image.new("RGBA", img.size, (0, 0, 0, 0))
        d = ImageDraw.Draw(sh)
        off = int(S * 0.012)
        d.rounded_rectangle((x0 + off, y0 + off * 2, x1 + off, y1 + off * 2), radius, fill=(60, 25, 10, 90))
        sh = sh.filter(ImageFilter.GaussianBlur(S * 0.018))
        img.alpha_composite(sh)
    d = ImageDraw.Draw(img)
    d.rounded_rectangle(box, radius, fill=color + (255,))


def spark(img, cx, cy, r, rays=6, width=0.30, color=SPARK):
    """Rounded rays (capsules) radiating from the centre."""
    d = ImageDraw.Draw(img)
    w = r * width
    for i in range(rays):
        a = math.pi / 2 + i * 2 * math.pi / rays
        ex, ey = cx + math.cos(a) * r, cy - math.sin(a) * r
        d.line((cx, cy, ex, ey), fill=color + (255,), width=int(w))
        d.ellipse((ex - w / 2, ey - w / 2, ex + w / 2, ey + w / 2), fill=color + (255,))
    d.ellipse((cx - w * 0.9, cy - w * 0.9, cx + w * 0.9, cy + w * 0.9), fill=color + (255,))


img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
size = int(S * 0.62)
rad = int(size * 0.24)
step = int(S * 0.115)
x = int(S * 0.08)
y = int(S * 0.08)
for i, col in enumerate((BACK, MID, FRONT)):
    ox, oy = x + step * i, y + step * i
    tile(img, (ox, oy, ox + size, oy + size), col, rad)

fx = x + step * 2 + size / 2
fy = y + step * 2 + size / 2
spark(img, fx, fy, size * 0.30)

img.resize((1024, 1024), Image.LANCZOS).save(os.path.join(OUT, "logo.png"))
img.resize((512, 512), Image.LANCZOS).save(os.path.join(OUT, "logo-512.png"))
ico = img.resize((256, 256), Image.LANCZOS)
ico.save(os.path.join(OUT, "app.ico"), sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
print("written to", OUT)
