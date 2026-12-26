#!/usr/bin/env python3
"""Draws the app icon (normal, dark, tinted). Needs Pillow. Run it by hand after a design change; the PNGs are checked in."""
import pathlib
from PIL import Image, ImageChops, ImageDraw, ImageFilter

S = 2048  # drawn at twice the size
out = pathlib.Path(__file__).resolve().parent.parent / "App/Resources/Assets.xcassets/AppIcon.appiconset"


def gradient(top, bottom, angle=0.35):
    small = Image.new("RGB", (64, 64))
    small.putdata([tuple(round(a + (b - a) * min(1, max(0, (y + (x - 32) * angle) / 63))) for a, b in zip(top, bottom)) for y in range(64) for x in range(64)])
    return small.resize((S, S), Image.BICUBIC)


def stroke(points, width):
    m = Image.new("L", (S, S))
    d = ImageDraw.Draw(m)
    d.line(points, fill=255, width=width, joint="curve")
    for x, y in points: d.ellipse([x - width / 2, y - width / 2, x + width / 2, y + width / 2], fill=255)
    return m


def bar(box, r):
    m = Image.new("L", (S, S))
    ImageDraw.Draw(m).rounded_rectangle(box, r, fill=255)
    return m


# A prompt, with its cursor in the green of an added line.
chevron = stroke([(585, 560), (1055, 1024), (585, 1488)], 220)
line = bar([1105, 1378, 1590, 1598], 110)


def draw(background, mark, accent, glow):
    image = background.convert("RGB")
    if glow:
        halo = ImageChops.lighter(chevron, line).filter(ImageFilter.GaussianBlur(120)).point(lambda v: int(v * 0.42))
        image.paste(glow, (0, 0), halo)
        shadow = ImageChops.offset(ImageChops.lighter(chevron, line), 0, 26).filter(ImageFilter.GaussianBlur(30)).point(lambda v: int(v * 0.45))
        image.paste((3, 6, 18), (0, 0), shadow)
    image.paste(mark, (0, 0), chevron)
    image.paste(accent, (0, 0), line)
    return image.resize((1024, 1024), Image.LANCZOS)


ice = gradient((236, 243, 255), (140, 176, 255))
lime = gradient((206, 255, 122), (120, 226, 92))
draw(gradient((44, 66, 158), (13, 18, 48)), ice, lime, (74, 112, 255)).save(out / "icon.png")
draw(gradient((24, 29, 48), (6, 8, 16)), ice, lime, (40, 64, 170)).save(out / "icon-dark.png")
draw(Image.new("RGB", (S, S), (0, 0, 0)), Image.new("RGB", (S, S), (245, 245, 245)), Image.new("RGB", (S, S), (190, 190, 190)), None).convert("L").save(out / "icon-tinted.png")
