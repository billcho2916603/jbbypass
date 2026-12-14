#!/usr/bin/env python3
"""Generate the app icon, launch glyph and asset catalog JSON. Requires Pillow (and numpy)."""
from __future__ import annotations
import json
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
ASSETS = ROOT / "DSHMobile" / "Resources" / "Assets.xcassets"
ICONSET = ASSETS / "AppIcon.appiconset"
LAUNCHSET = ASSETS / "LaunchLogo.imageset"


def gradient(size: int, start: tuple[int, int, int], end: tuple[int, int, int]) -> Image.Image:
    y, x = np.mgrid[0:size, 0:size].astype(np.float32) / float(size - 1)
    t = np.clip(0.72 * x + 0.28 * y, 0.0, 1.0)[..., None]
    a = np.array(start, dtype=np.float32)
    b = np.array(end, dtype=np.float32)
    rgb = (a * (1.0 - t) + b * t).astype(np.uint8)
    alpha = np.full((size, size, 1), 255, dtype=np.uint8)
    return Image.fromarray(np.concatenate([rgb, alpha], axis=2), "RGBA")


def wave(draw: ImageDraw.ImageDraw, cx: float, cy: float, width: float, amplitude: float, color, line_width: int) -> None:
    points = []
    steps = 90
    for i in range(steps + 1):
        u = i / steps
        x = cx - width / 2 + width * u
        y = cy + amplitude * np.sin(u * np.pi * 2.0) * (0.55 + 0.45 * np.sin(u * np.pi))
        points.append((x, y))
    draw.line(points, fill=color, width=line_width)
    r = line_width / 2
    # Round caps and dense discs smooth the polyline joins without Pillow's curve-joint spikes.
    for px, py in points:
        draw.ellipse((px - r, py - r, px + r, py + r), fill=color)


def render_app_icon(size: int = 1024) -> Image.Image:
    scale = 2
    s = size * scale
    base = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    bg = gradient(s, (7, 23, 68), (16, 96, 200))
    # second glow toward the bottom-right in cyan/blue
    glow = gradient(s, (20, 120, 220), (32, 190, 235)).convert("RGBA")
    mask = Image.new("L", (s, s), 0)
    md = ImageDraw.Draw(mask)
    md.ellipse((int(s * 0.38), int(s * 0.42), int(s * 1.28), int(s * 1.20)), fill=130)
    mask = mask.filter(ImageFilter.GaussianBlur(s * 0.11))
    bg = Image.composite(glow, bg, mask)
    base.alpha_composite(bg)

    # subtle grid of dots and diagonal light bands
    deco = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    dd = ImageDraw.Draw(deco)
    for i in range(1, 9):
        x = int(s * i / 9)
        dd.line([(x, 0), (x - int(s * 0.22), s)], fill=(255, 255, 255, 12), width=max(2, s // 420))
    step = s // 18
    for gy in range(1, 18):
        for gx in range(1, 18):
            if (gx + gy) % 2 == 0:
                px, py = gx * step, gy * step
                r = max(2, s // 300)
                dd.ellipse((px - r, py - r, px + r, py + r), fill=(255, 255, 255, 34))
    # soft halo behind the phone
    halo = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    hd = ImageDraw.Draw(halo)
    hd.ellipse((int(s * 0.16), int(s * 0.10), int(s * 0.84), int(s * 0.92)), fill=(96, 190, 255, 95))
    halo = halo.filter(ImageFilter.GaussianBlur(s * 0.08))
    deco.alpha_composite(halo)
    base.alpha_composite(deco)

    # phone body with soft shadow
    shadow = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    sd = ImageDraw.Draw(shadow)
    px0, py0, px1, py1 = int(s * 0.305), int(s * 0.185), int(s * 0.695), int(s * 0.815)
    sd.rounded_rectangle((px0, py0 + int(s * 0.028), px1, py1 + int(s * 0.028)), radius=int(s * 0.095), fill=(0, 8, 28, 130))
    shadow = shadow.filter(ImageFilter.GaussianBlur(s * 0.035))
    base.alpha_composite(shadow)

    body = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    bd = ImageDraw.Draw(body)
    bd.rounded_rectangle((px0, py0, px1, py1), radius=int(s * 0.095), fill=(248, 251, 255, 255))
    inset = int(s * 0.021)
    screen = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    sg = gradient(s, (8, 24, 70), (18, 72, 158)).crop((px0 + inset, py0 + inset, px1 - inset, py1 - inset))
    screen_mask = Image.new("L", screen.size, 0)
    smd = ImageDraw.Draw(screen_mask)
    smd.rounded_rectangle((px0 + inset, py0 + inset, px1 - inset, py1 - inset), radius=int(s * 0.075), fill=255)
    body.paste(sg, (px0 + inset, py0 + inset), screen_mask.crop((px0 + inset, py0 + inset, px1 - inset, py1 - inset)))
    bd = ImageDraw.Draw(body)

    # notch pill
    notch_w = int(s * 0.110)
    notch_h = int(s * 0.022)
    nc_x = s // 2
    nc_y = py0 + inset + int(s * 0.036)
    bd.rounded_rectangle((nc_x - notch_w // 2, nc_y - notch_h // 2, nc_x + notch_w // 2, nc_y + notch_h // 2), radius=notch_h // 2, fill=(6, 18, 52, 255))

    # wave mark on screen (cyan/white)
    wave_cy = int(s * 0.455)
    wave(bd, s / 2, wave_cy - int(s * 0.062), s * 0.235, s * 0.026, (255, 255, 255, 255), max(6, int(s * 0.028)))
    wave(bd, s / 2, wave_cy + int(s * 0.008), s * 0.270, s * 0.032, (94, 224, 255, 255), max(6, int(s * 0.030)))
    wave(bd, s / 2, wave_cy + int(s * 0.080), s * 0.205, s * 0.024, (168, 228, 255, 230), max(5, int(s * 0.022)))

    # small prompt dot / spark
    dot_x, dot_y = int(s * 0.56), int(s * 0.635)
    bd.ellipse((dot_x - int(s * 0.026), dot_y - int(s * 0.026), dot_x + int(s * 0.026), dot_y + int(s * 0.026)), fill=(94, 224, 255, 255))
    bd.ellipse((dot_x - int(s * 0.011), dot_y - int(s * 0.011), dot_x + int(s * 0.011), dot_y + int(s * 0.011)), fill=(245, 251, 255, 255))

    # home indicator
    hi_w, hi_h = int(s * 0.120), max(4, int(s * 0.010))
    hi_y = py1 - inset - int(s * 0.040)
    bd.rounded_rectangle((s // 2 - hi_w // 2, hi_y, s // 2 + hi_w // 2, hi_y + hi_h), radius=hi_h // 2, fill=(255, 255, 255, 120))

    base.alpha_composite(body)
    return base.resize((size, size), Image.LANCZOS).convert("RGB")


def render_launch_logo(size: int = 384) -> Image.Image:
    """Transparent phone + wave glyph used by the launch screen."""
    s = size * 3
    canvas = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    draw = ImageDraw.Draw(canvas)
    px0, py0, px1, py1 = int(s * 0.26), int(s * 0.06), int(s * 0.74), int(s * 0.94)
    draw.rounded_rectangle((px0, py0, px1, py1), radius=int(s * 0.14), fill=(255, 255, 255, 255))
    inset = int(s * 0.038)
    draw.rounded_rectangle((px0 + inset, py0 + inset, px1 - inset, py1 - inset), radius=int(s * 0.11), fill=(20, 82, 190, 255))
    cx = s / 2
    wave(draw, cx, s * 0.42, s * 0.28, s * 0.036, (255, 255, 255, 255), max(6, int(s * 0.040)))
    wave(draw, cx, s * 0.51, s * 0.33, s * 0.045, (94, 224, 255, 255), max(6, int(s * 0.044)))
    wave(draw, cx, s * 0.61, s * 0.25, s * 0.034, (255, 255, 255, 210), max(5, int(s * 0.032)))
    draw.rounded_rectangle((cx - s * 0.07, py1 - inset - s * 0.065, cx + s * 0.07, py1 - inset - s * 0.050), radius=int(s * 0.01), fill=(255, 255, 255, 130))
    return canvas.resize((size, size), Image.LANCZOS)


def write_iconset(icon: Image.Image) -> None:
    ICONSET.mkdir(parents=True, exist_ok=True)
    entries = []
    specs = [
        ("iphone", "20x20", 2), ("iphone", "20x20", 3),
        ("iphone", "29x29", 2), ("iphone", "29x29", 3),
        ("iphone", "40x40", 2), ("iphone", "40x40", 3),
        ("iphone", "60x60", 2), ("iphone", "60x60", 3),
        ("ipad", "20x20", 1), ("ipad", "20x20", 2),
        ("ipad", "29x29", 1), ("ipad", "29x29", 2),
        ("ipad", "40x40", 1), ("ipad", "40x40", 2),
        ("ipad", "76x76", 1), ("ipad", "76x76", 2),
        ("ipad", "83.5x83.5", 2),
    ]
    written = set()
    for idiom, size_str, scale in specs:
        points = float(size_str.split("x")[0])
        pixels = int(round(points * scale))
        name = f"AppIcon-{size_str.replace('.', '_')}@{scale}x.png"
        if name not in written:
            icon.resize((pixels, pixels), Image.LANCZOS).save(ICONSET / name)
            written.add(name)
        entries.append({"idiom": idiom, "size": size_str, "scale": f"{scale}x", "filename": name})
    icon.resize((1024, 1024), Image.LANCZOS).save(ICONSET / "AppIcon-1024.png")
    entries.append({"idiom": "ios-marketing", "size": "1024x1024", "scale": "1x", "filename": "AppIcon-1024.png"})
    (ICONSET / "Contents.json").write_text(json.dumps({"images": entries, "info": {"author": "xcode", "version": 1}}, indent=2) + "\n", encoding="utf-8")


def write_launchset(logo: Image.Image) -> None:
    LAUNCHSET.mkdir(parents=True, exist_ok=True)
    for scale, suffix in ((1, ""), (2, "@2x"), (3, "@3x")):
        pixels = 128 * scale
        logo.resize((pixels, pixels), Image.LANCZOS).save(LAUNCHSET / f"LaunchLogo{suffix}.png")
    contents = {
        "images": [
            {"idiom": "universal", "scale": "1x", "filename": "LaunchLogo.png"},
            {"idiom": "universal", "scale": "2x", "filename": "LaunchLogo@2x.png"},
            {"idiom": "universal", "scale": "3x", "filename": "LaunchLogo@3x.png"},
        ],
        "info": {"author": "xcode", "version": 1},
    }
    (LAUNCHSET / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n", encoding="utf-8")


def write_color_assets() -> None:
    def colorset(name: str, light: str, dark: str) -> None:
        folder = ASSETS / f"{name}.colorset"
        folder.mkdir(parents=True, exist_ok=True)
        data = {
            "colors": [
                {"idiom": "universal", "color": {"color-space": "srgb", "components": {"alpha": "1.000", "red": light[0:2], "green": light[2:4], "blue": light[4:6]}}},
                {"idiom": "universal", "appearances": [{"appearance": "luminosity", "value": "dark"}], "color": {"color-space": "srgb", "components": {"alpha": "1.000", "red": dark[0:2], "green": dark[2:4], "blue": dark[4:6]}}},
            ],
            "info": {"author": "xcode", "version": 1},
        }
        (folder / "Contents.json").write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")

    colorset("AccentColor", "1C59EB", "61A1FF")
    colorset("LaunchBackground", "F1F6FF", "09101C")


def main() -> None:
    ASSETS.mkdir(parents=True, exist_ok=True)
    (ASSETS / "Contents.json").write_text(json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n", encoding="utf-8")
    icon = render_app_icon(1024)
    logo = render_launch_logo(384)
    write_iconset(icon)
    write_launchset(logo)
    write_color_assets()
    # Preview images for documentation
    docs = ROOT / "docs"
    docs.mkdir(parents=True, exist_ok=True)
    icon.save(docs / "app-icon-preview.png")
    print("generated icons and launch assets in", ASSETS)


if __name__ == "__main__":
    main()
