#!/usr/bin/env python3
"""Generates the launcher's artwork: every image under src/NexusAscension.Launcher/Assets.

All of it is original: procedural nebulae, planets, rings, tech frames and geometric marks drawn with numpy and
Pillow, plus text set in Orbitron (SIL OFL 1.1, see OFL-Orbitron.txt). Nothing is traced from or imitates any game's
art. Deterministic: fixed seeds, so the same script gives the same pixels.

    python3 gen_art.py <Assets dir>        (needs numpy and Pillow with WebP support)
"""
import math
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
F = np.float32


# ---------------------------------------------------------------- helpers
def smooth(x, a, b):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def fbm(rng, W, H, base=3, octaves=6, gain=0.55):
    out = np.zeros((H, W), F)
    amp, tot = 1.0, 0.0
    for o in range(octaves):
        n = base * 2 ** o
        g = rng.random((max(2, int(n * H / W) + 2), n + 2))
        im = Image.fromarray((g * 255).astype(np.uint8)).resize((W, H), Image.BICUBIC)
        out += amp * np.asarray(im, F) / 255
        tot += amp
        amp *= gain
    out /= tot
    return (out - out.min()) / (np.ptp(out) + 1e-6)


def col(c):
    return np.array(c, F) / 255.0


def blur(arr, r):
    ch = [Image.fromarray(np.clip(arr[..., i] * 255, 0, 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(r))
          for i in range(arr.shape[2])]
    return np.stack([np.asarray(c, F) / 255 for c in ch], -1)


def background(W, H, top, bottom):
    t = np.linspace(0, 1, H, dtype=F)[:, None, None]
    return col(top)[None, None, :] * (1 - t) + col(bottom)[None, None, :] * t + np.zeros((H, W, 3), F)


def nebula(rgb, rng, a, b, strength=1.0, lo=0.42, hi=0.85, base=3):
    H, W, _ = rgb.shape
    m = smooth(fbm(rng, W, H, base), lo, hi) ** 1.4
    mix = fbm(rng, W, H, base + 1)[..., None]
    c = col(a)[None, None, :] * (1 - mix) + col(b)[None, None, :] * mix
    rgb += m[..., None] * c * strength
    return rgb


def stars(rgb, rng, n, bright=1.0):
    H, W, _ = rgb.shape
    layer = Image.new("L", (W * 2, H * 2), 0)
    d = ImageDraw.Draw(layer)
    for _ in range(n):
        x, y = rng.random() * W * 2, rng.random() * H * 2
        v = int(255 * min(1, rng.random() ** 3 * 1.2 + 0.12))
        r = 0.7 + rng.random() ** 6 * 2.2
        d.ellipse([x - r, y - r, x + r, y + r], fill=v)
    layer = layer.resize((W, H), Image.LANCZOS)
    a = np.asarray(layer, F) / 255
    glow = np.asarray(layer.filter(ImageFilter.GaussianBlur(2.2)), F) / 255
    tint = col((200, 225, 255))
    rgb += (a[..., None] * 0.9 + glow[..., None] * 0.9) * tint * bright
    return rgb


def planet(rgb, rng, cx, cy, r, dark, light, bands=0.0, light_dir=(-0.6, -0.5), atmo=(120, 200, 255), seed_scale=3):
    H, W, _ = rgb.shape
    yy, xx = np.mgrid[0:H, 0:W].astype(F)
    nx, ny = (xx - cx) / r, (yy - cy) / r
    d = np.sqrt(nx * nx + ny * ny)
    inside = 1 - smooth(d, 1 - 1.5 / r, 1 + 0.5 / r)
    nz = np.sqrt(np.clip(1 - d * d, 0, 1))
    lx, ly = light_dir
    lz = math.sqrt(max(0.05, 1 - lx * lx - ly * ly))
    lam = np.clip(nx * lx + ny * ly + nz * lz, 0, 1)
    tex = fbm(rng, W, H, seed_scale, 6)
    warp = (tex - 0.5) * 0.9
    stripe = 0.5 + 0.5 * np.sin((ny + warp) * (9 + 7 * rng.random()) * math.pi)
    t = (1 - bands) * tex + bands * (0.55 * stripe + 0.45 * tex)
    surf = col(dark)[None, None, :] * (1 - t[..., None]) + col(light)[None, None, :] * t[..., None]
    shade = (0.06 + 1.05 * lam ** 0.9)[..., None]
    lit = surf * shade
    rim = (np.clip(1 - nz, 0, 1) ** 2.6 * (0.25 + lam))[..., None] * col(atmo) * 1.2
    body = (lit + rim) * inside[..., None]
    halo = (np.exp(-np.clip(d - 1, 0, None) * 9) * (1 - inside) * (0.15 + 0.85 * np.clip(
        (nx * lx + ny * ly) * -1 * -1 + 0.4, 0, 1)))[..., None] * col(atmo) * 0.55
    return rgb * (1 - inside[..., None]) + body + halo


def ring(rgb, rng, cx, cy, rin, rout, tilt, rot, color, half, strength=1.0, planet_r=None):
    """half: 'back' (behind the planet) or 'front'."""
    H, W, _ = rgb.shape
    yy, xx = np.mgrid[0:H, 0:W].astype(F)
    c, s = math.cos(rot), math.sin(rot)
    u = (xx - cx) * c + (yy - cy) * s
    v = -(xx - cx) * s + (yy - cy) * c
    rho = np.sqrt(u * u + (v / tilt) ** 2)
    band = smooth(rho, rin, rin + 2) * (1 - smooth(rho, rout - 2, rout))
    n = np.asarray(Image.fromarray((rng.random((1, 64)) * 255).astype(np.uint8)).resize((W, H), Image.BICUBIC), F) / 255
    k = (rho - rin) / max(1, rout - rin)
    grain = 0.55 + 0.45 * np.sin(k * 38 + np.sin(k * 9) * 2.0) * (0.6 + 0.4 * np.sin(k * 91))
    a = band * np.clip(grain, 0, 1) * strength
    side = (v > 0) if half == "front" else (v <= 0)
    a = a * side
    return rgb * (1 - a[..., None] * 0.85) + a[..., None] * col(color) * 0.9


def glow_lines(rgb, draw_fn, color, width_blur=(1.2, 5, 16), gains=(1.0, 0.8, 0.6), scale=2):
    H, W, _ = rgb.shape
    layer = Image.new("L", (W * scale, H * scale), 0)
    draw_fn(ImageDraw.Draw(layer), scale)
    base = layer.resize((W, H), Image.LANCZOS)
    acc = np.zeros((H, W), F)
    for r, g in zip(width_blur, gains):
        acc += np.asarray(base.filter(ImageFilter.GaussianBlur(r)), F) / 255 * g
    acc += np.asarray(base, F) / 255
    rgb += np.clip(acc, 0, 2)[..., None] * col(color)
    return rgb


def crystal(rgb, cx, cy, size, color, rot=0.0):
    """A glowing faceted shard (an elongated octahedron)."""
    H, W, _ = rgb.shape
    S = 3
    layer = Image.new("RGB", (W * S, H * S), (0, 0, 0))
    d = ImageDraw.Draw(layer)
    top, bot = (cx, cy - size * 1.5), (cx, cy + size * 1.5)
    pts = [(cx - size * 0.62, cy - size * 0.1), (cx + size * 0.02, cy + size * 0.28),
           (cx + size * 0.62, cy + size * 0.1), (cx + size * 0.05, cy - size * 0.3)]
    c = col(color)
    facets = [((top, pts[0], pts[3]), 0.95), ((top, pts[3], pts[2]), 0.55), ((bot, pts[0], pts[1]), 0.35),
              ((bot, pts[1], pts[2]), 0.18), ((pts[0], pts[1], pts[2], pts[3]), 0.7)]
    for poly, k in facets:
        pp = [(x * S, y * S) for x, y in poly]
        d.polygon(pp, fill=tuple(int(v) for v in np.clip(c * k * 255 + 12, 0, 255)))
    d.line([(x * S, y * S) for x, y in (top, pts[0], bot, pts[2], top)], fill=(255, 255, 255), width=S)
    img = np.asarray(layer.resize((W, H), Image.LANCZOS), F) / 255
    gl = blur(img, 18) * 1.4 + blur(img, 6) * 0.6
    return rgb + img + gl


def tech_rings(rgb, cx, cy, r0, color, n=6, seed=0):
    rr = np.random.default_rng(seed)

    def draw(d, s):
        for i in range(n):
            r = (r0 * (0.35 + 0.65 * (i + 1) / n)) * s
            w = max(1, int(s * (1 + (i % 2))))
            a0 = rr.random() * 360
            for k in range(int(rr.integers(2, 5))):
                st = a0 + k * 360 / 4 + rr.random() * 30
                d.arc([cx * s - r, cy * s - r, cx * s + r, cy * s + r], st, st + 40 + rr.random() * 40, fill=255, width=w)
        for k in range(24):
            a = k * math.tau / 24
            r1, r2 = r0 * 1.02 * s, r0 * (1.06 + 0.05 * (k % 3 == 0)) * s
            d.line([cx * s + r1 * math.cos(a), cy * s + r1 * math.sin(a),
                    cx * s + r2 * math.cos(a), cy * s + r2 * math.sin(a)], fill=255, width=s)
    return glow_lines(rgb, draw, color)


def hex_gate(rgb, cx, cy, size, color, layers=7):
    def draw(d, s):
        for i in range(layers):
            r = size * (1 - i * 0.12) * s
            pts = [(cx * s + r * math.cos(math.pi / 6 + k * math.pi / 3),
                    cy * s + r * math.sin(math.pi / 6 + k * math.pi / 3)) for k in range(6)]
            d.line(pts + [pts[0]], fill=255 if i % 2 == 0 else 150, width=s * (2 if i % 2 == 0 else 1))
        for k in range(6):
            a = math.pi / 6 + k * math.pi / 3
            d.line([cx * s + size * s * math.cos(a), cy * s + size * s * math.sin(a),
                    cx * s + size * 0.45 * s * math.cos(a), cy * s + size * 0.45 * s * math.sin(a)], fill=200, width=s)
    return glow_lines(rgb, draw, color)


def alpha_vignette(H, W, cx=0.58, cy=0.55, rx=0.62, ry=0.62):
    yy, xx = np.mgrid[0:H, 0:W].astype(F)
    d = np.sqrt(((xx / W - cx) / rx) ** 2 + ((yy / H - cy) / ry) ** 2)
    edge = np.minimum(np.minimum(xx, W - 1 - xx), np.minimum(yy, H - 1 - yy)) / (0.16 * min(W, H))
    return (1 - smooth(d, 0.45, 0.95)) * smooth(edge, 0.0, 1.0)


def finish(rgb, alpha=None, gamma=0.95):
    rgb = np.clip(rgb, 0, 1) ** gamma
    out = (rgb * 255 + 0.5).astype(np.uint8)
    if alpha is None:
        return Image.fromarray(out, "RGB")
    return Image.fromarray(np.dstack([out, (np.clip(alpha, 0, 1) * 255 + 0.5).astype(np.uint8)]), "RGBA")


# ---------------------------------------------------------------- hero scenes
def hero(name, W, H, seed):
    rng = np.random.default_rng(seed)
    cx, cy = W * 0.55, H * 0.5
    if name == "worldstory":  # a ringed gas giant over a blue nebula
        rgb = background(W, H, (3, 8, 18), (4, 16, 30))
        rgb = nebula(rgb, rng, (20, 90, 170), (60, 200, 220), 0.9)
        rgb = stars(rgb, rng, 500)
        rgb = ring(rgb, rng, cx, cy, W * 0.30, W * 0.46, 0.22, -0.35, (150, 215, 235), "back", 0.8)
        rgb = planet(rgb, rng, cx, cy, W * 0.24, (10, 40, 80), (120, 205, 235), 0.7, (-0.7, -0.45), (110, 210, 255))
        rgb = ring(rgb, rng, cx, cy, W * 0.30, W * 0.46, 0.22, -0.35, (190, 235, 245), "front", 0.9)
    elif name == "expeditions":  # a broken orbital ring around a small world
        rgb = background(W, H, (3, 9, 16), (6, 22, 28))
        rgb = nebula(rgb, rng, (10, 110, 120), (40, 190, 170), 0.8, base=2)
        rgb = stars(rgb, rng, 450)
        rgb = tech_rings(rgb, cx, cy, W * 0.40, (90, 230, 210), 7, seed + 1)
        rgb = planet(rgb, rng, cx, cy, W * 0.17, (8, 50, 52), (110, 220, 190), 0.1, (-0.5, -0.7), (100, 255, 220))
    elif name == "adventures":  # a glowing shard floating in a green nebula
        rgb = background(W, H, (2, 12, 8), (6, 22, 14))
        rgb = nebula(rgb, rng, (30, 150, 60), (150, 220, 80), 0.9, base=3)
        rgb = stars(rgb, rng, 350)
        rgb = crystal(rgb, cx, cy, W * 0.16, (140, 255, 140))
    elif name == "dungeons":  # nested hexagonal gate in a dark red haze
        rgb = background(W, H, (14, 4, 4), (24, 8, 6))
        rgb = nebula(rgb, rng, (170, 50, 20), (230, 140, 40), 0.7, base=2)
        rgb = stars(rgb, rng, 250, 0.6)
        rgb = hex_gate(rgb, cx, cy, W * 0.36, (255, 150, 70))
    elif name == "warplots":  # a hot sun and a rocky world with a moon
        rgb = background(W, H, (14, 6, 3), (22, 10, 6))
        rgb = nebula(rgb, rng, (200, 90, 20), (250, 190, 60), 0.75, base=3)
        rgb = stars(rgb, rng, 350, 0.8)
        rgb = planet(rgb, rng, W * 0.68, H * 0.32, W * 0.10, (120, 60, 10), (255, 220, 110), 0.0, (0, 0), (255, 200, 90))
        rgb = planet(rgb, rng, W * 0.46, H * 0.58, W * 0.26, (40, 18, 10), (210, 120, 60), 0.2, (0.6, -0.5), (255, 150, 90))
        rgb = planet(rgb, rng, W * 0.20, H * 0.30, W * 0.06, (30, 30, 36), (170, 170, 190), 0.0, (0.6, -0.4), (200, 200, 220))
    elif name == "battlegrounds":  # two worlds in a violet nebula
        rgb = background(W, H, (8, 4, 18), (14, 6, 26))
        rgb = nebula(rgb, rng, (110, 40, 180), (200, 80, 200), 0.85, base=3)
        rgb = stars(rgb, rng, 400)
        rgb = planet(rgb, rng, W * 0.38, H * 0.40, W * 0.22, (30, 14, 70), (180, 130, 240), 0.5, (0.7, -0.4), (190, 130, 255))
        rgb = planet(rgb, rng, W * 0.70, H * 0.66, W * 0.15, (12, 40, 60), (100, 200, 230), 0.3, (-0.7, -0.5), (110, 220, 255))
    elif name == "arenas":  # a circular arena of tech rings
        rgb = background(W, H, (4, 4, 16), (8, 8, 28))
        rgb = nebula(rgb, rng, (30, 50, 170), (200, 60, 150), 0.75, base=2)
        rgb = stars(rgb, rng, 300, 0.8)
        rgb = tech_rings(rgb, cx, cy, W * 0.40, (120, 160, 255), 8, seed + 3)
        rgb = hex_gate(rgb, cx, cy, W * 0.14, (255, 110, 190), 4)
    else:
        raise ValueError(name)
    return finish(rgb, alpha_vignette(H, W) * 0.97)


HEROES = {  # name: (width, height), the sizes of the images they replace
    "worldstory": (940, 904), "expeditions": (788, 760), "adventures": (580, 560), "dungeons": (696, 668),
    "warplots": (840, 808), "battlegrounds": (768, 740), "arenas": (764, 736),
}


# ---------------------------------------------------------------- news thumbnails (256 x 238, opaque)
PALETTES = [
    ((20, 90, 170), (60, 200, 220), (110, 210, 255)), ((30, 150, 60), (150, 220, 80), (150, 255, 150)),
    ((170, 50, 20), (230, 140, 40), (255, 170, 90)), ((110, 40, 180), (200, 80, 200), (200, 140, 255)),
    ((10, 110, 120), (40, 190, 170), (100, 255, 220)), ((30, 50, 170), (200, 60, 150), (130, 170, 255)),
]


def news(i):
    W, H = 256, 238
    rng = np.random.default_rng(1000 + i)
    a, b, atmo = PALETTES[i % len(PALETTES)]
    rgb = background(W, H, tuple(int(v * 0.10) for v in a), tuple(int(v * 0.22) for v in b))
    rgb = nebula(rgb, rng, a, b, 0.9, base=2 + i % 3)
    rgb = stars(rgb, rng, 90)
    kind = i % 4
    px, py = W * (0.3 + 0.4 * rng.random()), H * (0.35 + 0.3 * rng.random())
    if kind == 0:
        pr = 34 + 26 * rng.random()
        rgb = ring(rgb, rng, px, py, pr * 1.3, pr * 1.9, 0.25, 0.5 * (rng.random() - .5), (200, 230, 240), "back", .7)
        rgb = planet(rgb, rng, px, py, pr, tuple(int(v * .3) for v in a), b, 0.5 * rng.random(), (-0.6, -0.5), atmo)
        rgb = ring(rgb, rng, px, py, pr * 1.3, pr * 1.9, 0.25, 0.5 * (rng.random() - .5), (200, 230, 240), "front", .8)
    elif kind == 1:
        rgb = planet(rgb, rng, px, py, 28 + 20 * rng.random(), tuple(int(v * .3) for v in a), b, 0.2, (0.6, -0.5), atmo)
        rgb = planet(rgb, rng, W - px, H - py, 12 + 8 * rng.random(), (30, 30, 40), (190, 190, 210), 0, (0.6, -0.5), (200, 200, 220))
    elif kind == 2:
        rgb = tech_rings(rgb, px, py, 70 + 20 * rng.random(), atmo, 5, 50 + i)
    else:
        rgb = crystal(rgb, px, py, 26 + 10 * rng.random(), atmo)
    yy, xx = np.mgrid[0:H, 0:W].astype(F)
    v = 1 - 0.55 * smooth(np.sqrt(((xx / W - .5) / .75) ** 2 + ((yy / H - .5) / .75) ** 2), 0.5, 1.1)
    return finish(rgb * v[..., None])


# ---------------------------------------------------------------- brand marks
CYAN = (84, 214, 232)


def emblem_rgba(W, H, color=CYAN, scale=4):
    """The Nexus Ascension mark: rings, a notched eight-point star and eight nodes. Transparent background."""
    S = scale
    R = min(W, H) * 0.46 * S
    cx, cy = W * S / 2, H * S / 2
    line = Image.new("L", (W * S, H * S), 0)
    d = ImageDraw.Draw(line)
    w = max(2, int(S * 1.4))

    def circ(r, width, fill=255):
        d.ellipse([cx - r, cy - r, cx + r, cy + r], outline=fill, width=width)

    circ(R, w * 2)
    circ(R * 0.88, w, 170)
    circ(R * 0.62, w, 200)
    circ(R * 0.20, w * 2)
    for k in range(48):  # ticks between the two outer rings
        a = k * math.tau / 48
        r1, r2 = R * 0.90, R * (0.97 if k % 4 else 0.995)
        d.line([cx + r1 * math.cos(a), cy + r1 * math.sin(a), cx + r2 * math.cos(a), cy + r2 * math.sin(a)], fill=190, width=w)
    star = []
    for k in range(16):
        a = -math.pi / 2 + k * math.tau / 16
        r = R * (0.80 if k % 2 == 0 else 0.26)
        star.append((cx + r * math.cos(a), cy + r * math.sin(a)))
    d.line(star + [star[0]], fill=255, width=w * 2, joint="curve")
    for k in range(4):  # long rays
        a = k * math.pi / 2 + math.pi / 4
        d.line([cx + R * 0.26 * math.cos(a), cy + R * 0.26 * math.sin(a), cx + R * 0.62 * math.cos(a), cy + R * 0.62 * math.sin(a)], fill=220, width=w)
    for k in range(8):  # nodes on the middle ring
        a = k * math.tau / 8 + math.pi / 8
        r = R * 0.62
        x, y = cx + r * math.cos(a), cy + r * math.sin(a)
        nr = R * 0.035
        d.ellipse([x - nr, y - nr, x + nr, y + nr], fill=255)
    d.polygon([(cx, cy - R * 0.12), (cx + R * 0.09, cy), (cx, cy + R * 0.12), (cx - R * 0.09, cy)], fill=255)
    base = line.resize((W, H), Image.LANCZOS)
    glow = base.filter(ImageFilter.GaussianBlur(max(2, W / 60)))
    a = np.clip(np.asarray(base, F) / 255 + np.asarray(glow, F) / 255 * 0.8, 0, 1)
    out = np.zeros((H, W, 4), np.uint8)
    c = np.array(color, F)
    hot = np.asarray(base, F)[..., None] / 255
    rgb = c * (1 - 0.35 * hot) + 255 * 0.35 * hot
    out[..., :3] = np.clip(rgb, 0, 255).astype(np.uint8)
    out[..., 3] = (a * 255).astype(np.uint8)
    return Image.fromarray(out, "RGBA")


def wordmark(W=1200, H=123, text="NEXUS ASCENSION"):
    font_path = os.path.join(HERE, "Orbitron-VF.ttf")
    size = 130
    while True:
        f = ImageFont.truetype(font_path, size)
        try:
            f.set_variation_by_axes([800])
        except Exception:
            pass
        l, t, r, b = f.getbbox(text, features=None)
        if (r - l <= W - 24 and b - t <= H - 14) or size < 20:
            break
        size -= 2
    S = 3
    f = ImageFont.truetype(font_path, size * S)
    try:
        f.set_variation_by_axes([800])
    except Exception:
        pass
    img = Image.new("L", (W * S, H * S), 0)
    d = ImageDraw.Draw(img)
    l, t, r, b = d.textbbox((0, 0), text, font=f)
    d.text((12 * S - l, (H * S - (b - t)) / 2 - t), text, font=f, fill=255)
    a = img.resize((W, H), Image.LANCZOS)
    out = np.zeros((H, W, 4), np.uint8)
    out[..., :3] = 255
    out[..., 3] = np.asarray(a)
    return Image.fromarray(out, "RGBA")


def app_icon(N=256):
    S = 4
    yy, xx = np.mgrid[0:N, 0:N].astype(F)
    d = np.sqrt((xx - N / 2) ** 2 + (yy - N / 2) ** 2) / (N / 2)
    inside = 1 - smooth(d, 0.985, 1.0)
    bg = col((4, 14, 24))[None, None, :] * (1 - d[..., None]) + col((10, 52, 70))[None, None, :] * d[..., None] * 0.9
    em = emblem_rgba(N, N, CYAN, S)
    e = np.asarray(em, F) / 255
    rgb = bg * (1 - e[..., 3:4]) + e[..., :3] * e[..., 3:4]
    rim = (smooth(d, 0.93, 0.97) * (1 - smooth(d, 0.97, 1.0)))[..., None] * col(CYAN) * 0.8
    return finish(rgb + rim, inside, 1.0)


def main(assets):
    for sub in ("Art", "Brand", "News"):
        os.makedirs(os.path.join(assets, sub), exist_ok=True)
    for i, (name, (w, h)) in enumerate(HEROES.items()):
        hero(name, w, h, 10 + i).save(os.path.join(assets, "Art", name + ".webp"), quality=88, method=6)
        print("Art", name, w, h)
    for i in range(1, 25):
        news(i).save(os.path.join(assets, "News", f"scene-{i:02d}.webp"), quality=82, method=6)
    emblem_rgba(640, 634).save(os.path.join(assets, "Brand", "sigil.webp"), quality=92, method=6)
    wordmark().save(os.path.join(assets, "Brand", "wildstar-logo.webp"), quality=95, method=6)
    app_icon().save(os.path.join(assets, "icon.png"), optimize=True)
    print("done")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "Assets")
