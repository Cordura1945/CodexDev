#!/usr/bin/env python3
"""Draws the app icon (normal, dark, tinted). Needs Pillow and numpy. Run it by hand after a design change; the PNGs are checked in."""
import math, pathlib
import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter

S = 2048  # drawn at twice the size
out = pathlib.Path(__file__).resolve().parent.parent / "App/Resources/Assets.xcassets/AppIcon.appiconset"
WAVES = 8  # as in WaveRing, App/Sources/Shared/Theme.swift


def ring_points(cx, cy, size, turn=11.0):
    """The outline of WAVES overlapping circles around a centre."""
    d, r, part = 0.64, 0.36, 2 * math.pi / WAVES
    points = []
    for i in range(1440):
        angle = i * math.pi / 720
        a = (angle + part / 2) % part - part / 2
        radius = d * math.cos(a) + math.sqrt(max(0, r * r - (d * math.sin(a)) ** 2))
        t = angle + math.radians(turn)
        points.append((cx + size * radius * math.cos(t), cy + size * radius * math.sin(t)))
    return points


def stroke(points, width, closed=False):
    m = Image.new("L", (S, S))
    d = ImageDraw.Draw(m)
    if closed: points = points + points[:1]
    d.line(points, fill=255, width=round(width), joint="curve")
    for x, y in points: d.ellipse([x - width / 2, y - width / 2, x + width / 2, y + width / 2], fill=255)
    return m


def gradient(top, bottom, angle=0.35):
    y, x = np.mgrid[0:S, 0:S].astype(np.float32) / S
    t = np.clip(y + (x - 0.5) * angle, 0, 1)[..., None]
    return Image.fromarray((np.array(top, np.float32) * (1 - t) + np.array(bottom, np.float32) * t).astype(np.uint8), "RGB")


def letters(cx, top, height, gap, width):
    """D E V as plain strokes, so that no font is needed."""
    w = height * 0.78
    x = cx - (3 * w + 2 * gap) / 2
    m = Image.new("L", (S, S))
    def add(points): m.paste(255, (0, 0), stroke(points, width))
    r = height / 2
    arc = [(x + w - r + r * math.sin(a), top + r - r * math.cos(a)) for a in np.linspace(0, math.pi, 60)]
    add([(x, top), *arc, (x, top + height), (x, top)])
    x += w + gap
    add([(x + w * 0.86, top), (x, top), (x, top + height), (x + w * 0.86, top + height)]); add([(x, top + r), (x + w * 0.74, top + r)])
    x += w + gap
    add([(x - w * 0.05, top), (x + w * 0.47, top + height), (x + w, top)])
    return m


CY = 930
ring = stroke(ring_points(S / 2, CY, 655), 112, closed=True)
prompt = ImageChops.lighter(stroke([(792, 715), (985, 930), (792, 1145)], 118), stroke([(1115, 1120), (1345, 1120)], 104))
name = letters(S / 2, 1735, 112, 58, 21)


def raised(image, mask, colour, depth):
    """Lays a shape on the image like a flat piece of metal: shadow below, light on its upper edge."""
    shadow = ImageChops.offset(mask, 0, depth * 2).filter(ImageFilter.GaussianBlur(depth * 1.6)).point(lambda v: int(v * 0.75))
    image.paste((6, 3, 2), (0, 0), shadow)
    image.paste(ImageChops.multiply(colour, Image.new("RGB", (S, S), (150, 132, 118))), (0, 0), ImageChops.offset(mask, 0, depth // 2))
    image.paste(colour, (0, 0), mask)
    edge = ImageChops.subtract(mask, ImageChops.offset(mask, 0, max(3, depth // 4))).filter(ImageFilter.GaussianBlur(2))
    image.paste((255, 244, 228), (0, 0), edge.point(lambda v: int(v * 0.8)))


def draw(top, bottom):
    image = gradient(top, bottom)
    beige, copper = gradient((250, 224, 196), (190, 156, 122)), gradient((240, 172, 116), (164, 92, 48))
    raised(image, ring, beige, 26)
    raised(image, prompt, copper, 22)
    raised(image, name, beige, 6)
    return image.resize((1024, 1024), Image.LANCZOS)


if __name__ == "__main__":
    draw((52, 35, 27), (22, 13, 10)).save(out / "icon.png")
    draw((30, 23, 19), (10, 7, 6)).save(out / "icon-dark.png")
    flat = Image.new("L", (S, S))
    flat.paste(200, (0, 0), ring); flat.paste(255, (0, 0), prompt); flat.paste(200, (0, 0), name)
    flat.resize((1024, 1024), Image.LANCZOS).save(out / "icon-tinted.png")
