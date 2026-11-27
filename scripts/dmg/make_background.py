#!/usr/bin/env python3
"""Draws the DMG window background at 1x and 2x.

A soft pastel mesh with satin folds, and an arrow between the two icons that
reuses the app icon's motif: light lanes merging into one dark lane pointing
at the Applications folder.

Usage: make_background.py <output-dir>
Writes background.png (660x400) and background@2x.png (1320x800).
Icon positions here must match icon_locations in settings.py.
"""
import random
import sys
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter

WIDTH, HEIGHT = 660, 400
SUPERSAMPLE = 4

BASE = (246, 238, 246)
# (x, y, radius, color) in 1x points; blurred together into the mesh.
BLOBS = [
    (40, 30, 230, (255, 196, 176)),    # peach
    (300, -40, 220, (255, 182, 214)),  # pink
    (640, 40, 260, (196, 182, 255)),   # lavender
    (620, 400, 270, (156, 206, 255)),  # sky
    (330, 430, 220, (186, 232, 238)),  # aqua
    (20, 400, 240, (232, 196, 255)),   # lilac
]
MESH_BLUR = 95
# Satin folds, each a shaded trough beside a highlight crest:
# (start y, end y, control 1 y, control 2 y, width, strength).
FOLDS = [
    (40, 290, -60, 360, 70, 1.0),
    (-30, 170, 170, -80, 54, 0.8),
    (330, 250, 450, 140, 80, 0.9),
]
FOLD_BLUR = 13
GRAIN = 5

LANE_LIGHT = (255, 255, 255)
LANE_DARK_START = (150, 146, 178)
LANE_DARK_END = (30, 30, 44)

ICON_Y = 180
LANE_START_X, LANE_END_X = 248, 412
LANE_GAP = 20
LANE_WIDTH = 9


def bezier(p0, p1, p2, p3, steps=160):
    points = []
    for i in range(steps + 1):
        t = i / steps
        u = 1 - t
        points.append((
            u**3 * p0[0] + 3 * u * u * t * p1[0] + 3 * u * t * t * p2[0] + t**3 * p3[0],
            u**3 * p0[1] + 3 * u * u * t * p1[1] + 3 * u * t * t * p2[1] + t**3 * p3[1],
        ))
    return points


def stroke(mask, points, width, fill=255):
    """Round-capped stroke made of overlapping discs (PIL's wide-line joins are jagged on curves)."""
    draw = ImageDraw.Draw(mask)
    r = width / 2
    step = max(width / 10, 1)
    for (x0, y0), (x1, y1) in zip(points, points[1:]):
        n = max(int(((x1 - x0) ** 2 + (y1 - y0) ** 2) ** 0.5 / step), 1)
        for i in range(n + 1):
            x = x0 + (x1 - x0) * i / n
            y = y0 + (y1 - y0) * i / n
            draw.ellipse((x - r, y - r, x + r, y + r), fill=fill)


def horizontal_gradient(size, start, end, x0, x1):
    w, h = size
    row = Image.new("RGB", (w, 1))
    for x in range(w):
        t = min(max((x - x0) / (x1 - x0), 0), 1)
        row.putpixel((x, 0), tuple(round(a + (b - a) * t) for a, b in zip(start, end)))
    return row.resize((w, h))


def silk(scale):
    size = (WIDTH * scale, HEIGHT * scale)
    image = Image.new("RGB", size, BASE)
    draw = ImageDraw.Draw(image)
    for x, y, r, color in BLOBS:
        draw.ellipse(((x - r) * scale, (y - r) * scale, (x + r) * scale, (y + r) * scale), fill=color)
    image = image.filter(ImageFilter.GaussianBlur(MESH_BLUR * scale))

    white = Image.new("RGB", size, (255, 255, 255))
    shade = Image.new("RGB", size, (206, 190, 228))
    for y0, y1, c1, c2, width, strength in FOLDS:
        def band(offset, alpha, w):
            mask = Image.new("L", size, 0)
            pts = bezier(((-80) * scale, (y0 + offset) * scale), (220 * scale, (c1 + offset) * scale),
                         (440 * scale, (c2 + offset) * scale), (740 * scale, (y1 + offset) * scale), steps=80)
            stroke(mask, pts, w * scale, fill=round(alpha * strength))
            return mask.filter(ImageFilter.GaussianBlur(FOLD_BLUR * scale))
        image = Image.composite(ImageChops.multiply(image, shade), image, band(width * 0.55, 150, width))
        image = Image.composite(white, image, band(0, 190, width * 0.45))
        image = Image.composite(white, image, band(-width * 0.05, 90, width * 0.12))

    rng = random.Random(7)
    noise = Image.frombytes("L", size, bytes(rng.randrange(128 - GRAIN, 128 + GRAIN + 1) for _ in range(size[0] * size[1])))
    grain = Image.merge("RGB", (noise, noise, noise))
    return ImageChops.add(image, grain, offset=-128)


def arrow(scale):
    """The lanes as an RGBA layer, supersampled for clean edges, with a soft shadow."""
    s = scale * SUPERSAMPLE
    size = (WIDTH * s, HEIGHT * s)

    def p(x, y):
        return (x * s, y * s)

    merge_x = LANE_START_X + (LANE_END_X - LANE_START_X) * 0.55
    top, mid, bottom = ICON_Y - LANE_GAP, ICON_Y, ICON_Y + LANE_GAP
    width = LANE_WIDTH * s
    head_len = 15

    light = Image.new("L", size, 0)
    stroke(light, bezier(p(LANE_START_X, top), p(merge_x - 30, top), p(merge_x - 40, mid), p(merge_x, mid)), width)
    stroke(light, [p(LANE_START_X, mid), p(merge_x, mid)], width)

    dark = Image.new("L", size, 0)
    stroke(dark, bezier(p(LANE_START_X, bottom), p(merge_x - 30, bottom), p(merge_x - 40, mid), p(merge_x, mid)), width)
    stroke(dark, [p(merge_x, mid), p(LANE_END_X - head_len, mid)], width)
    ImageDraw.Draw(dark).polygon(
        [p(LANE_END_X - head_len - 1, mid - 11), p(LANE_END_X, mid), p(LANE_END_X - head_len - 1, mid + 11)],
        fill=255,
    )

    out = (WIDTH * scale, HEIGHT * scale)
    light = light.resize(out, Image.LANCZOS)
    dark = dark.resize(out, Image.LANCZOS)
    both = ImageChops.lighter(light, dark)

    layer = Image.new("RGBA", out, (0, 0, 0, 0))
    shadow_alpha = both.filter(ImageFilter.GaussianBlur(4 * scale)).point(lambda v: v * 0.22)
    shadow = Image.new("RGBA", out, (60, 40, 90, 0))
    shadow.putalpha(shadow_alpha)
    layer.alpha_composite(shadow, (0, 2 * scale))

    light_layer = Image.new("RGBA", out, LANE_LIGHT + (0,))
    light_layer.putalpha(light.point(lambda v: v * 0.92))
    layer.alpha_composite(light_layer)

    gradient = horizontal_gradient(out, LANE_DARK_START, LANE_DARK_END, LANE_START_X * scale, LANE_END_X * scale).convert("RGBA")
    gradient.putalpha(dark)
    layer.alpha_composite(gradient)
    return layer


def render(scale):
    image = silk(scale).convert("RGBA")
    image.alpha_composite(arrow(scale))
    return image.convert("RGB")


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: make_background.py <output-dir>")
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    render(1).save(out / "background.png", dpi=(72, 72))
    render(2).save(out / "background@2x.png", dpi=(144, 144))


if __name__ == "__main__":
    main()
