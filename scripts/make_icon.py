#!/usr/bin/env python3
"""Draws the Bitwerk app icon (1024x1024, no alpha): an OBD-II connector on graphite."""
import sys
from PIL import Image, ImageChops, ImageDraw, ImageFilter

S = 4  # supersampling
W = 1024 * S

def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))

def main(out):
    img = Image.new("RGB", (W, W))
    top, bottom = (24, 29, 38), (9, 11, 15)
    draw = ImageDraw.Draw(img)
    for y in range(W):
        draw.line([(0, y), (W, y)], fill=lerp(top, bottom, y / (W - 1)))

    cyan = (46, 214, 237)
    glow = Image.new("RGB", (W, W), (0, 0, 0))
    g = ImageDraw.Draw(glow)

    # Connector outline: a "D" shaped trapezoid, wide at the top.
    cx, cy = W // 2, W // 2
    tw, bw, h = int(W * 0.62), int(W * 0.46), int(W * 0.36)
    poly = [(cx - tw // 2, cy - h // 2), (cx + tw // 2, cy - h // 2), (cx + bw // 2, cy + h // 2), (cx - bw // 2, cy + h // 2)]

    def rounded(draw, pts, width, fill):
        draw.line(pts + [pts[0]], fill=fill, width=width, joint="curve")
        for p in pts:
            draw.ellipse([p[0] - width // 2, p[1] - width // 2, p[0] + width // 2, p[1] + width // 2], fill=fill)

    stroke = int(W * 0.034)
    rounded(g, poly, stroke * 2, (20, 90, 100))
    glow = glow.filter(ImageFilter.GaussianBlur(W * 0.03))
    img = ImageChops.add(img, glow)  # additive glow
    d = ImageDraw.Draw(img)
    rounded(d, poly, stroke, cyan)

    # Two rows of eight pins; the top row is lit.
    pin_w, pin_h = int(W * 0.038), int(W * 0.075)
    for row, (yy, color) in enumerate([(cy - h * 0.17, cyan), (cy + h * 0.2, (88, 104, 122))]):
        span = (tw if row == 0 else bw) * 0.74
        for i in range(8):
            x = cx - span / 2 + span * i / 7
            d.rounded_rectangle([x - pin_w / 2, yy - pin_h / 2, x + pin_w / 2, yy + pin_h / 2], radius=pin_w // 2, fill=color)

    img = img.resize((1024, 1024), Image.LANCZOS)
    img.save(out, "PNG")

if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "AppIcon.png")
