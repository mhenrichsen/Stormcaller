"""Draws the Stormcaller logo: a glowing lightning bolt on a storm-blue badge.

Run:  python media/make_logo.py   (writes media/logo.png, 400x400, and media/logo_64.png)
"""
import os
import numpy as np
from PIL import Image

N = 400 * 4  # supersampled, scaled down at the end
HERE = os.path.dirname(os.path.abspath(__file__))

y, x = np.mgrid[0:N, 0:N].astype(np.float32) / N  # 0..1, y down


def seg_dist(px, py, a, b):
    ax, ay = a; bx, by = b
    dx, dy = bx - ax, by - ay
    t = np.clip(((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy), 0, 1)
    return np.hypot(px - (ax + t * dx), py - (ay + t * dy))


def poly_sdf(px, py, pts):
    """signed distance to a closed polygon (negative inside)"""
    d = np.full(px.shape, 1e9, np.float32)
    inside = np.zeros(px.shape, bool)
    n = len(pts)
    for i in range(n):
        a, b = pts[i], pts[(i + 1) % n]
        d = np.minimum(d, seg_dist(px, py, a, b))
        (ax, ay), (bx, by) = a, b
        cond = ((ay > py) != (by > py)) & (px < (bx - ax) * (py - ay) / (by - ay + 1e-12) + ax)
        inside ^= cond
    return np.where(inside, -d, d)


def smooth(edge, d, w):
    return np.clip(0.5 - d / w, 0, 1) if edge else np.clip(0.5 + d / w, 0, 1)


px = 2.0 / N  # one output pixel at 400 px is 4 supersampled px; anti-alias width

# --- badge: rounded square, deep storm gradient --------------------------------
cx, cy = 0.5, 0.5
half, rad = 0.46, 0.13
qx = np.abs(x - cx) - (half - rad)
qy = np.abs(y - cy) - (half - rad)
badge_d = np.hypot(np.maximum(qx, 0), np.maximum(qy, 0)) + np.minimum(np.maximum(qx, qy), 0) - rad
badge_a = np.clip(0.5 - badge_d / px, 0, 1)

r = np.hypot(x - 0.5, y - 0.42)
top = np.array([0.10, 0.18, 0.36]); bottom = np.array([0.03, 0.05, 0.12])
t = np.clip(y, 0, 1)[..., None]
col = top * (1 - t) + bottom * t
# a soft storm glow behind the bolt
glow_c = np.array([0.25, 0.62, 1.0])
col = col + glow_c * (np.exp(-(r / 0.30) ** 2) * 0.55)[..., None]

# faint swirling cloud rings
ang = np.arctan2(y - 0.5, x - 0.5)
rings = 0.5 + 0.5 * np.sin(r * 38 - ang * 2.0)
col = col + np.array([0.35, 0.55, 0.9]) * (rings ** 6 * np.clip(1 - r / 0.55, 0, 1) * 0.10)[..., None]

# --- bolt ------------------------------------------------------------------------
bolt = [(0.585, 0.10), (0.30, 0.54), (0.475, 0.54), (0.405, 0.90),
        (0.715, 0.42), (0.535, 0.42), (0.640, 0.10)]
bd = poly_sdf(x, y, bolt)

# outer glow
halo = np.exp(-np.maximum(bd, 0) / 0.028) * (bd > 0)
col = col + np.array([0.35, 0.75, 1.0]) * (halo * 0.85)[..., None]

# bolt fill: white core to electric blue edge
inner = np.clip(-bd / 0.045, 0, 1)[..., None]
bolt_col = np.array([0.45, 0.80, 1.0]) * (1 - inner) + np.array([1.0, 1.0, 1.0]) * inner
# warm-gold highlight down the left face
hl = np.clip(1 - np.abs(bd + 0.012) / 0.010, 0, 1)[..., None] * (x < 0.5)[..., None]
bolt_col = bolt_col * (1 - hl * 0.3) + np.array([1.0, 0.92, 0.6]) * hl * 0.3
ba = np.clip(0.5 - bd / px, 0, 1)[..., None]
col = col * (1 - ba) + bolt_col * ba

# dark edge on the badge rim
rim = np.clip(1 - np.abs(badge_d + 0.006) / 0.006, 0, 1)[..., None]
col = col * (1 - rim) + np.array([0.45, 0.70, 1.0]) * rim * 0.9 + col * rim * 0.1

col = np.clip(col, 0, 1)
rgba = np.dstack([col, badge_a[..., None]])
img = Image.fromarray((rgba * 255 + 0.5).astype(np.uint8), "RGBA")
img.resize((400, 400), Image.LANCZOS).save(os.path.join(HERE, "logo.png"))
img.resize((64, 64), Image.LANCZOS).save(os.path.join(HERE, "logo_64.png"))
print("wrote media/logo.png and media/logo_64.png")
