#!/usr/bin/env python3
"""Generate the port's own launcher icons (Android mipmaps + iOS app icon set).

The artwork is original geometry: a waving checkered flag on a blue gradient.
No Sega art, logos or fonts are used, and the same master is regenerated into
every size the two shells need.

Requires Pillow (pip install pillow). Run from anywhere:

    python3 tools/make_icons.py
"""
from __future__ import annotations

import math
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
S = 1024

IOS_SET = ROOT / "platform/ios/Assets.xcassets/AppIcon.appiconset"
ANDROID_RES = ROOT / "platform/android/app/src/main/res"

IOS_NAMES = {
    "AppIcon-iphone-20_20@2x.png": 40,
    "AppIcon-iphone-20_20@3x.png": 60,
    "AppIcon-iphone-29_29@2x.png": 58,
    "AppIcon-iphone-29_29@3x.png": 87,
    "AppIcon-iphone-40_40@2x.png": 80,
    "AppIcon-iphone-40_40@3x.png": 120,
    "AppIcon-iphone-60_60@2x.png": 120,
    "AppIcon-iphone-60_60@3x.png": 180,
    "AppIcon-ipad-20_20@1x.png": 20,
    "AppIcon-ipad-20_20@2x.png": 40,
    "AppIcon-ipad-29_29@1x.png": 29,
    "AppIcon-ipad-29_29@2x.png": 58,
    "AppIcon-ipad-40_40@1x.png": 40,
    "AppIcon-ipad-40_40@2x.png": 80,
    "AppIcon-ipad-76_76@1x.png": 76,
    "AppIcon-ipad-76_76@2x.png": 152,
    "AppIcon-ipad-83.5_83.5@2x.png": 167,
    "AppIcon-ios-marketing-1024_1024@1x.png": 1024,
}

ANDROID_NAMES = {
    "mdpi": (48, 108),
    "hdpi": (72, 162),
    "xhdpi": (96, 216),
    "xxhdpi": (144, 324),
    "xxxhdpi": (192, 432),
}


def gradient(top, bottom):
    strip = Image.new("RGB", (1, S))
    for y in range(S):
        t = y / (S - 1)
        strip.putpixel((0, y), tuple(round(a * (1 - t) + b * t) for a, b in zip(top, bottom)))
    return strip.resize((S, S), Image.Resampling.BILINEAR)


def background():
    bg = gradient((10, 31, 86), (29, 105, 190))
    # Soft light behind the flag so the centre lifts off the blue.
    glow = Image.new("RGB", (S, S), (58, 140, 235))
    mask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(mask).ellipse((90, -140, S + 60, S - 220), fill=120)
    mask = mask.filter(ImageFilter.GaussianBlur(150))
    return Image.composite(glow, bg, mask)


def flag_motif():
    """The flag + pole at 1024x1024, transparent outside the shapes."""
    im = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)

    pole_x0, pole_x1, pole_y0, pole_y1 = 204, 258, 150, 892
    # Pole: light front, cooler shaded right edge, rounded ends.
    d.rounded_rectangle((pole_x0, pole_y0, pole_x1, pole_y1), radius=20,
                        fill=(232, 238, 247, 255))
    d.rounded_rectangle((pole_x1 - 16, pole_y0 + 12, pole_x1 - 2, pole_y1 - 12), radius=8,
                        fill=(168, 181, 202, 255))
    # Finial ball with a highlight.
    bx, by, br = 231, 132, 46
    d.ellipse((bx - br, by - br, bx + br, by + br), fill=(236, 158, 34, 255))
    d.ellipse((bx - 26, by - 28, bx + 4, by + 2), fill=(255, 214, 112, 255))

    # Waving checkerboard: 6 columns x 5 rows, y displaced by a sine wave.
    x0, width = 260, 636
    y0, height = 178, 470
    cols, rows = 6, 5
    cw, ch = width / cols, height / rows
    amp, wave_len = 36.0, 470.0

    def wave(x):
        return amp * math.sin((x - x0) / wave_len * 2.0 * math.pi)

    for r in range(rows):
        for c in range(cols):
            xa = x0 + c * cw
            xb = xa + cw
            ya = y0 + r * ch
            yb = y0 + (r + 1) * ch
            poly = [
                (xa, ya + wave(xa)), (xb, ya + wave(xb)),
                (xb, yb + wave(xb)), (xa, yb + wave(xa)),
            ]
            black = (r + c) % 2 == 0
            fill = (14, 15, 20, 255) if black else (250, 250, 246, 255)
            d.polygon(poly, fill=fill)

    # Folds: a translucent dark strip on the falling slope of the wave.
    folds = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    fd = ImageDraw.Draw(folds)
    for i in range(cols * 6):
        xa = x0 + i * (width / (cols * 6))
        xb = xa + width / (cols * 6)
        slope = math.cos((xa - x0) / wave_len * 2.0 * math.pi)
        if slope < 0:
            fold = Image.new("RGBA", (S, S), (0, 0, 0, 0))
            ImageDraw.Draw(fold).polygon([
                (xa, y0 + wave(xa)), (xb, y0 + wave(xb)),
                (xb, y0 + height + wave(xb)), (xa, y0 + height + wave(xa)),
            ], fill=(0, 0, 0, int(20 * -slope)))
            folds = Image.alpha_composite(folds, fold)
    im = Image.alpha_composite(im, folds)
    return im


def with_shadow(motif):
    alpha = motif.split()[3]
    sh = Image.new("RGBA", motif.size, (0, 0, 0, 0))
    sh.putalpha(alpha.point(lambda a: int(a * 0.38)))
    sh = sh.filter(ImageFilter.GaussianBlur(18))
    out = Image.new("RGBA", motif.size, (0, 0, 0, 0))
    out.alpha_composite(sh, dest=(10, 16))
    out.alpha_composite(motif)
    return out


MOTIF = flag_motif()


def full_icon():
    img = background().convert("RGBA")
    img.alpha_composite(with_shadow(MOTIF))
    return img


def foreground_icon():
    scale = 0.72
    small = MOTIF.resize((int(S * scale), int(S * scale)), Image.Resampling.LANCZOS)
    out = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    off = ((S - small.width) // 2, (S - small.height) // 2)
    out.alpha_composite(small, dest=off)
    return out


def legacy_icon():
    full = full_icon()
    mask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, S - 1, S - 1), radius=190, fill=255)
    full.putalpha(mask)
    return full


def main():
    full, fg, legacy = full_icon(), foreground_icon(), legacy_icon()

    IOS_SET.mkdir(parents=True, exist_ok=True)
    for name, size in IOS_NAMES.items():
        # iOS icons are opaque RGB; UIKit applies the rounded mask.
        icon = full.convert("RGB").resize((size, size), Image.Resampling.LANCZOS)
        icon.save(IOS_SET / name, "PNG")
    print("wrote %d iOS icons -> %s" % (len(IOS_NAMES), IOS_SET.relative_to(ROOT)))

    for dpi, (launcher, foreground) in ANDROID_NAMES.items():
        out = ANDROID_RES / ("mipmap-%s" % dpi)
        out.mkdir(parents=True, exist_ok=True)
        legacy.resize((launcher, launcher), Image.Resampling.LANCZOS).save(out / "ic_launcher.png", "PNG")
        fg.resize((foreground, foreground), Image.Resampling.LANCZOS).save(
            out / "ic_launcher_foreground.png", "PNG")
    print("wrote Android mipmaps -> %s" % ANDROID_RES.relative_to(ROOT))


if __name__ == "__main__":
    main()
