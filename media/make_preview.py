"""Draws media/preview.png: an illustration of the Stormcaller HUD with callouts.

The layout (piece positions, icon sizes, pip colours, element colours) follows
Stormcaller.lua's defaults; the icons are drawn stand-ins, not game art.
Run:  python media/make_preview.py
"""
import math
import os
import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
W, H, SS = 1280, 720, 2          # output size, supersampling
S = 1.55                          # HUD scale (screen units -> px)
CX, CY = 610, 268                 # where the HUD's centre sits

FONTS = "C:/Windows/Fonts/"
def font(name, size):
    for n in (name, "arialbd.ttf", "arial.ttf"):
        try:
            return ImageFont.truetype(FONTS + n, int(size * SS))
        except OSError:
            pass
    return ImageFont.load_default()

def P(x, y):
    """screen units from the HUD centre (y up) -> supersampled pixels"""
    return ((CX + x * S) * SS, (CY - y * S) * SS)

def col(c, a=255):
    return tuple(int(v * 255) for v in c) + (a,)

# ---------------------------------------------------------------- background
yy, xx = np.mgrid[0:H * SS, 0:W * SS].astype(np.float32)
u, v = xx / (W * SS), yy / (H * SS)
bg = np.zeros((H * SS, W * SS, 3), np.float32)
bg[...] = np.array([0.045, 0.055, 0.075])
# warm torch light and cold storm light
for (lx, ly, r, c, k) in [(0.12, 0.85, 0.55, (0.45, 0.25, 0.10), 0.55),
                          (0.80, 0.15, 0.60, (0.10, 0.22, 0.42), 0.65),
                          (0.48, 0.45, 0.45, (0.10, 0.14, 0.22), 0.6)]:
    d = np.hypot((u - lx) * 1.78, v - ly)
    bg += np.array(c) * (np.exp(-(d / r) ** 2) * k)[..., None]
# flagstones
tile = 0.5 + 0.5 * np.sign(np.sin(u * 22) * np.sin((v + 0.03 * np.sin(u * 9)) * 13))
grout = np.clip(1 - np.minimum(np.abs(np.sin(u * 11 * math.pi)), np.abs(np.sin(v * 6.5 * math.pi))) * 18, 0, 1)
bg *= (0.93 + 0.07 * tile)[..., None]
bg *= (1 - 0.35 * grout)[..., None]
rng = np.random.default_rng(7)
bg += (rng.standard_normal(bg.shape[:2]) * 0.008)[..., None]
vig = np.clip(1 - (np.hypot(u - 0.5, (v - 0.5) * 0.9) ** 2) * 1.5, 0.25, 1)
bg *= vig[..., None]
img = Image.fromarray((np.clip(bg, 0, 1) * 255).astype(np.uint8)).convert("RGBA")

glow_layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
gd = ImageDraw.Draw(glow_layer)
d = ImageDraw.Draw(img)

def glow(cx, cy, r, c, a=170):
    gd.ellipse([cx - r, cy - r, cx + r, cy + r], fill=col(c, a))

# ---------------------------------------------------------------- icon art
def icon_base(size, c1, c2):
    n = int(size)
    t = np.linspace(0, 1, n)[:, None]
    g = np.array(c1) * (1 - t) + np.array(c2) * t
    a = np.repeat(g[:, None, :], n, axis=1)
    yy, xx = np.mgrid[0:n, 0:n] / n
    a *= (1.08 - 0.35 * np.hypot(xx - 0.4, yy - 0.35))[..., None]
    return Image.fromarray((np.clip(a, 0, 1) * 255).astype(np.uint8)).convert("RGBA")

def bolt_poly(cx, cy, s):
    pts = [(0.10, -0.46), (-0.20, 0.04), (-0.02, 0.04), (-0.12, 0.46), (0.22, -0.08), (0.04, -0.08), (0.16, -0.46)]
    return [(cx + x * s, cy + y * s) for x, y in pts]

def draw_glyph(im, kind, s):
    g = ImageDraw.Draw(im)
    c = s / 2
    w = max(2, int(s * 0.07))
    if kind == "shield":
        g.ellipse([c - s * .27, c - s * .27, c + s * .27, c + s * .27], fill=(120, 200, 255, 255))
        g.ellipse([c - s * .17, c - s * .17, c + s * .17, c + s * .17], fill=(235, 250, 255, 255))
        for k in range(6):
            a = k * math.pi / 3 + .3
            g.line([c + math.cos(a) * s * .3, c + math.sin(a) * s * .3, c + math.cos(a + .5) * s * .42,
                    c + math.sin(a + .5) * s * .42], fill=(170, 225, 255, 255), width=w)
    elif kind == "wind":
        for k, r in enumerate((.36, .26, .16)):
            g.arc([c - s * r, c - s * r, c + s * r, c + s * r], 200 + k * 40, 520 + k * 40,
                  fill=(225, 245, 255, 255), width=w)
    elif kind in ("storm", "bolt"):
        g.polygon(bolt_poly(c - s * .1, c, s * .9), fill=(240, 250, 255, 255))
        if kind == "storm":
            g.polygon(bolt_poly(c + s * .16, c + s * .03, s * .62), fill=(130, 210, 255, 255))
    elif kind == "farseer":
        g.polygon([(c, s * .1), (s * .82, c), (c, s * .9), (s * .18, c)], fill=(255, 170, 60, 255))
        g.ellipse([c - s * .15, c - s * .1, c + s * .15, c + s * .1], fill=(255, 245, 200, 255))
        g.ellipse([c - s * .05, c - s * .07, c + s * .05, c + s * .07], fill=(120, 30, 10, 255))
    elif kind == "earthshock":
        g.ellipse([s * .2, s * .2, s * .8, s * .8], fill=(170, 120, 60, 255))
        g.line([s * .35, s * .25, s * .5, s * .5, s * .42, s * .62, s * .6, s * .8], fill=(255, 220, 140, 255), width=w)
    elif kind == "firenova":
        for r, a in ((.40, 140), (.30, 220), (.18, 255)):
            g.ellipse([c - s * r, c - s * r, c + s * r, c + s * r], outline=(255, 190, 80, a), width=w)
        g.ellipse([c - s * .1, c - s * .1, c + s * .1, c + s * .1], fill=(255, 240, 180, 255))
    elif kind == "earth":
        g.rectangle([c - s * .12, s * .2, c + s * .12, s * .82], fill=(215, 160, 90, 255))
        g.polygon([(c - s * .24, s * .3), (c + s * .24, s * .3), (c, s * .14)], fill=(240, 200, 120, 255))
    elif kind == "fire":
        g.polygon([(c, s * .12), (s * .75, s * .6), (c, s * .88), (s * .25, s * .6)], fill=(255, 140, 40, 255))
        g.polygon([(c, s * .4), (s * .62, s * .66), (c, s * .82), (s * .38, s * .66)], fill=(255, 230, 140, 255))
    elif kind == "water":
        g.polygon([(c, s * .12), (s * .74, s * .58), (c, s * .86), (s * .26, s * .58)], fill=(90, 175, 255, 255))
        g.ellipse([s * .26, s * .4, s * .74, s * .86], fill=(90, 175, 255, 255))
        g.ellipse([s * .38, s * .52, s * .5, s * .66], fill=(220, 240, 255, 255))
    elif kind == "air":
        for k, r in enumerate((.34, .22)):
            g.arc([c - s * r, c - s * r - s * .05, c + s * r, c + s * r - s * .05], 160, 470,
                  fill=(240, 250, 255, 255), width=w)
        g.line([s * .2, s * .78, s * .8, s * .78], fill=(240, 250, 255, 255), width=w)
    elif kind == "tremor":
        g.rectangle([c - s * .1, s * .2, c + s * .1, s * .8], fill=(200, 150, 90, 255))
        for k in range(3):
            y = s * (.3 + k * .18)
            g.arc([c - s * .4, y - s * .08, c + s * .4, y + s * .08], 0, 180, fill=(255, 230, 160, 255), width=w)

PALETTE = {
    "shield": ((0.10, 0.25, 0.55), (0.05, 0.10, 0.25)), "wind": ((0.25, 0.45, 0.60), (0.08, 0.15, 0.25)),
    "storm": ((0.12, 0.30, 0.70), (0.04, 0.08, 0.22)), "farseer": ((0.55, 0.18, 0.08), (0.20, 0.05, 0.03)),
    "earthshock": ((0.40, 0.25, 0.12), (0.15, 0.08, 0.04)), "firenova": ((0.60, 0.22, 0.05), (0.22, 0.06, 0.02)),
    "earth": ((0.45, 0.30, 0.15), (0.16, 0.10, 0.05)), "fire": ((0.55, 0.15, 0.05), (0.20, 0.04, 0.02)),
    "water": ((0.08, 0.30, 0.55), (0.03, 0.10, 0.22)), "air": ((0.35, 0.50, 0.65), (0.10, 0.16, 0.24)),
    "tremor": ((0.45, 0.28, 0.12), (0.18, 0.09, 0.04)), "bolt": ((0.15, 0.35, 0.80), (0.04, 0.08, 0.25)),
}

NUM = font("arialbd.ttf", 16)

# The game's own spell icons, fetched from Wowhead's icon server into a local
# cache (media/.icons, not committed). Without them the drawn stand-ins are used.
ICON_NAMES = {
    "shield": "spell_nature_lightningshield", "wind": "spell_nature_cyclone",
    "storm": "ability_shaman_stormstrike", "farseer": "spell_nature_bloodlust",
    "earthshock": "spell_nature_earthshock", "firenova": "spell_fire_sealoffire",
    "bolt": "spell_nature_lightning", "tremor": "spell_nature_tremortotem",
    "earth": "spell_nature_earthbindtotem", "fire": "spell_fire_searingtotem",
    "water": "inv_spear_04", "air": "spell_nature_windfury",
}
CACHE = os.path.join(HERE, ".icons")

def real_icon(kind, s):
    name = ICON_NAMES.get(kind)
    if not name:
        return None
    path = os.path.join(CACHE, name + ".jpg")
    if not os.path.exists(path):
        try:
            import urllib.request
            os.makedirs(CACHE, exist_ok=True)
            urllib.request.urlretrieve("https://wow.zamimg.com/images/wow/icons/large/%s.jpg" % name, path)
        except Exception:
            return None
    im = Image.open(path).convert("RGBA")
    w, h = im.size
    # same crop as the addon (SetTexCoord 0.08 - 0.92): no baked-in border
    im = im.crop((round(w * .08), round(h * .08), round(w * .92), round(h * .92)))
    return im.resize((s, s), Image.LANCZOS)

def text_out(x, y, s, f, fill, anchor="mm", ow=2):
    d.text((x, y), s, font=f, fill=fill, anchor=anchor, stroke_width=int(ow * SS), stroke_fill=(0, 0, 0, 255))

def icon(kind, x, y, size, state="ready", timer=None, count=None, glowc=None, alpha=1.0, numsize=None):
    """x, y: centre in screen units; size in screen units (as in the addon)"""
    px, py = P(x, y)
    s = int(size * S * SS)
    im = real_icon(kind, s)
    if im is None:
        im = icon_base(s, *PALETTE[kind])
        draw_glyph(im, kind, s)
    if state == "cd":
        g = im.convert("LA").convert("RGBA")
        im = Image.blend(im, g, 0.85)
        # cooldown swipe: dark wedge over the part still to come
        sw = Image.new("RGBA", (s, s), (0, 0, 0, 0))
        ImageDraw.Draw(sw).pieslice([-s * .3, -s * .3, s * 1.3, s * 1.3], -90, 200, fill=(0, 0, 0, 150))
        im = Image.alpha_composite(im, sw)
    if alpha < 1:
        a = im.split()[3].point(lambda v: int(v * alpha))
        im.putalpha(a)
    if glowc:
        glow(px, py, s * 0.78, glowc, 150)
    img.alpha_composite(im, (int(px - s / 2), int(py - s / 2)))
    if timer:
        f = font("arialbd.ttf", (numsize or max(13, size * 0.5)) * S * 0.62)
        text_out(px, py, timer, f, (255, 255, 255, 255))
    if count:
        f = font("arialbd.ttf", 11 * S)
        text_out(px + s * .36, py + s * .34, count, f, (255, 255, 255, 255), anchor="rm")
    return px, py, s

# ---------------------------------------------------------------- the HUD (default layout)
# Lightning Bolt proc icon (bolt piece, 64 px, at 0, 100)
bx, by = P(0, 100)
glow(bx, by, 64 * S * SS * 0.95, (0.35, 0.75, 1.0), 200)
icon("bolt", 0, 100, 64)

# alerts (0, -60): Tremor needed
ax, ay, asz = icon("tremor", 0, -60, 40, glowc=(1.0, 0.25, 0.25), count="2")
text_out(ax, ay + asz / 2 + 10 * SS, "TREMOR", font("arialbd.ttf", 11 * S * 0.8), (255, 80, 80, 255), ow=1.5)

# Maelstrom Weapon (0, -121): five full pips + label
PIP_W, PIP_H, GAP = 26, 9, 3
MW = [(0.12, 0.38, 0.85), (0.12, 0.38, 0.85), (0.22, 0.58, 1.00), (0.22, 0.58, 1.00), (0.70, 0.95, 1.00)]
total = 5 * PIP_W + 4 * GAP
for i in range(5):
    x0 = -total / 2 + i * (PIP_W + GAP)
    p0, p1 = P(x0, -121 + PIP_H / 2), P(x0 + PIP_W, -121 - PIP_H / 2)
    glow((p0[0] + p1[0]) / 2, (p0[1] + p1[1]) / 2, PIP_W * S * SS * 0.6, MW[i], 70)
    d.rectangle([p0, p1], fill=col(MW[i]))
    d.rectangle([p0, (p1[0], p0[1] + 2 * SS)], fill=(255, 255, 255, 120))
lx, ly = P(total / 2 + 6, -121)
text_out(lx, ly, "MAELSTROM", font("arialbd.ttf", 11 * S * 0.8), (120, 200, 255, 255), anchor="lm", ow=1.5)
# duration line under the pips
t0, t1 = P(-total / 2, -121 - PIP_H / 2 - 3), P(-total / 2 + total * 0.7, -121 - PIP_H / 2 - 5)
d.rectangle([t0, t1], fill=(90, 190, 255, 230))

# icon row (0, -160): LS 34, WF 34, SS 48, then cooldowns 34
# Shield & Windfury bar (0, 20): only what's missing; here Windfury ran out
bwx, bwy, bws = icon("wind", 0, 20, 40, glowc=(1.0, 0.82, 0.3))
text_out(bwx, bwy, "!", font("arialbd.ttf", 20 * S * 0.7), (255, 210, 80, 255))

row = [("storm", 48, dict(glowc=(0.35, 0.75, 1.0))), ("farseer", 34, dict(state="cd", timer="1:24")),
       ("earthshock", 34, {}), ("firenova", 34, dict(state="cd", timer="4")),]
width = sum(r[1] for r in row)
x = -width / 2
for kind, size, kw in row:
    icon(kind, x + size / 2, -160, size, **kw)
    x += size

# totem bar (0, -235): 4 x 40 with timer lines
ELEM = [("earth", (0.85, 0.60, 0.28), 0.72, "1:26"), ("fire", (1.00, 0.40, 0.14), 0.35, "21"),
        ("water", (0.20, 0.62, 1.00), 0.9, "1:48"), ("air", (0.72, 0.90, 1.00), 0.55, "1:06")]
for i, (kind, c, frac, t) in enumerate(ELEM):
    x = -80 + 20 + i * 40
    icon(kind, x, -235, 40, timer=t, numsize=15)
    a0, a1 = P(x - 20, -235 - 20 - 3), P(x - 20 + 40 * frac, -235 - 20 - 6)
    d.rectangle([a0, a1], fill=col(c))

# ---------------------------------------------------------------- callouts
LBL = font("segoeuib.ttf", 15)
SUB = font("segoeui.ttf", 12.5)
def callout(fx, fy, tx, ty, title, sub, side):
    """from a HUD point (screen units) to a label at pixel tx, ty"""
    p = P(fx, fy)
    q = (tx * SS, ty * SS)
    d.line([p, (q[0] + (-14 if side == "r" else 14) * SS, q[1]), q], fill=(120, 190, 255, 150), width=int(1.3 * SS))
    d.ellipse([p[0] - 3 * SS, p[1] - 3 * SS, p[0] + 3 * SS, p[1] + 3 * SS], fill=(140, 205, 255, 230))
    anc = "l" if side == "r" else "r"
    off = 8 * SS if side == "r" else -8 * SS
    d.text((q[0] + off, q[1] - 9 * SS), title, font=LBL, fill=(235, 245, 255, 255), anchor=anc + "m")
    d.text((q[0] + off, q[1] + 10 * SS), sub, font=SUB, fill=(160, 185, 210, 255), anchor=anc + "m")

callout(34, 100, 880, 110, "Lightning Bolt at 5 stacks", "big icon when Maelstrom Weapon is full", "r")
callout(20, -60, 880, 335, "Cleanse alerts", "poison, disease, fear: which totem to drop", "r")
callout(-74, -121, 300, 455, "Maelstrom Weapon", "five pips + time left, works in combat", "l")
callout(-20, 20, 300, 230, "Shield & Windfury", "appears only when one is missing", "l")
callout(60, -160, 880, 510, "Stormstrike and cooldowns", "Rage of the Farseer, Earth Shock, Fire Nova...", "r")
callout(-80, -235, 300, 625, "Totem bar", "click to cast, right-click to pick, timers", "l")

# title + caption
d.text((40 * SS, 40 * SS), "Stormcaller", font=font("segoeuib.ttf", 30), fill=(240, 248, 255, 255), anchor="lm")
d.text((40 * SS, 70 * SS), "Minimal Enhancement Shaman HUD for WoW: Forever", font=font("segoeui.ttf", 15),
       fill=(150, 180, 210, 255), anchor="lm")
d.text((W * SS - 24 * SS, H * SS - 20 * SS), "Illustration of the default layout. Every piece can be moved and resized: /storm unlock",
       font=font("segoeui.ttf", 12), fill=(130, 150, 175, 255), anchor="rm")

glow_layer = glow_layer.filter(ImageFilter.GaussianBlur(18 * SS))
out = Image.alpha_composite(Image.alpha_composite(img.copy(), glow_layer), Image.new("RGBA", img.size, (0, 0, 0, 0)))
# glow sits under the HUD: composite background+glow, then redraw HUD on top by masking
hud_only = Image.new("RGBA", img.size, (0, 0, 0, 0))
base = Image.fromarray((np.clip(bg, 0, 1) * 255).astype(np.uint8)).convert("RGBA")
diff = np.any(np.asarray(img) != np.asarray(base), axis=2)
hud_only = np.asarray(img).copy()
hud_only[..., 3] = np.where(diff, 255, 0)
final = Image.alpha_composite(Image.alpha_composite(base, glow_layer), Image.fromarray(hud_only))
final.convert("RGB").resize((W, H), Image.LANCZOS).save(os.path.join(HERE, "preview.png"))
print("wrote media/preview.png")
