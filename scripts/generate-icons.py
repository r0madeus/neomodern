#!/usr/bin/env python3
"""Generate unified Monochrome + REC raster icons for Windows, Linux, and Android.

Uses 8x supersampling with analytical round-cap strokes matching NeoModernLogo
(`flutter_app/lib/ui/widgets/neomodern_logo.dart`) and the Android adaptive
vector drawables (`ic_launcher_foreground*.xml`).
"""

from __future__ import annotations

import argparse
import math
from pathlib import Path
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent

GRAPHITE = (0x09, 0x09, 0x0B, 255)
HAIRLINE = (0x27, 0x27, 0x2C, 255)
BONE = (0xFA, 0xFA, 0xFA, 255)
LIGHT_BORDER = (0xD4, 0xD4, 0xD8, 255)
REC_RED = (0xE5, 0x48, 0x4D, 255)


def draw_round_cap_stroke(
    draw: ImageDraw.ImageDraw,
    points: list[tuple[float, float]],
    width: float,
    color: tuple[int, int, int, int],
) -> None:
    r = width / 2.0
    for i in range(len(points) - 1):
        x0, y0 = points[i]
        x1, y1 = points[i + 1]
        dx, dy = x1 - x0, y1 - y0
        dist = math.hypot(dx, dy)
        steps = max(1, int(dist / max(1.0, r * 0.25)))
        for s in range(steps + 1):
            t = s / steps
            cx = x0 + dx * t
            cy = y0 + dy * t
            draw.ellipse((cx - r, cy - r, cx + r, cy + r), fill=color)


def render_icon(
    size: int,
    bg: tuple[int, int, int, int],
    arch_color: tuple[int, int, int, int],
    needle_color: tuple[int, int, int, int],
    border_color: tuple[int, int, int, int] | None = HAIRLINE,
    corner_ratio: float = 0.22,
    supersample: int = 8,
) -> Image.Image:
    s = size * supersample
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)

    margin = max(1, int(round(s * 0.02))) if border_color else 0
    radius = int(round((s - 2 * margin) * corner_ratio))
    draw.rounded_rectangle(
        (margin, margin, s - 1 - margin, s - 1 - margin),
        radius=radius,
        fill=bg,
        outline=border_color,
        width=max(1, int(round(s * 0.015))) if border_color else 0,
    )

    # Coordinate space 0..64 matching NeoModernLogo viewBox geometry (centered).
    def pt(x: float, y: float) -> tuple[float, float]:
        return (x / 64.0 * s, y / 64.0 * s)

    stroke_w = 7.5 / 64.0 * s

    # Arch: M18,49 L18,30 A14,14 0 0,1 46,30 L46,49
    arch_pts: list[tuple[float, float]] = [pt(18.0, 49.0), pt(18.0, 30.0)]
    arc_steps = 64
    for i in range(1, arc_steps):
        angle = math.pi + (math.pi * i / arc_steps)
        ax = 32.0 + 14.0 * math.cos(angle)
        ay = 30.0 + 14.0 * math.sin(angle)
        arch_pts.append(pt(ax, ay))
    arch_pts.extend([pt(46.0, 30.0), pt(46.0, 49.0)])
    draw_round_cap_stroke(draw, arch_pts, stroke_w, arch_color)

    # Inner needle: M32,33 L32,46
    draw_round_cap_stroke(draw, [pt(32.0, 33.0), pt(32.0, 46.0)], stroke_w, needle_color)

    return img.resize((size, size), Image.Resampling.LANCZOS)


def render_icon_svg() -> str:
    """Scalable desktop/app icon matching the raster logo geometry."""
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<svg xmlns="http://www.w3.org/2000/svg" width="512" height="512" '
        'viewBox="0 0 64 64">\n'
        '  <rect x="1.28" y="1.28" width="61.44" height="61.44" rx="13.5168" '
        'fill="#09090B" stroke="#27272C" stroke-width="0.96"/>\n'
        '  <path d="M18 49 L18 30 A14 14 0 0 1 46 30 L46 49" fill="none" '
        'stroke="#FAFAFA" stroke-width="7.5" stroke-linecap="round" '
        'stroke-linejoin="round"/>\n'
        '  <path d="M32 33 L32 46" fill="none" stroke="#E5484D" '
        'stroke-width="7.5" stroke-linecap="round"/>\n'
        '</svg>\n'
    )


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate NeoModern Monochrome + REC icons.")
    parser.add_argument("--preview", type=Path, default=None, help="Optional preview sheet PNG path.")
    args = parser.parse_args()

    # 1. Desktop PNGs (Linux AppImage / Flatpak / reference) + scalable SVG
    icon_256 = render_icon(256, GRAPHITE, BONE, REC_RED, border_color=HAIRLINE)
    icon_256_path = ROOT / "assets" / "icons" / "icon-256.png"
    icon_256.save(icon_256_path, format="PNG", optimize=True)

    icon_512 = render_icon(512, GRAPHITE, BONE, REC_RED, border_color=HAIRLINE)
    icon_512.save(ROOT / "assets" / "icons" / "icon-512.png", format="PNG", optimize=True)
    (ROOT / "assets" / "icons" / "icon.svg").write_text(render_icon_svg(), encoding="utf-8")

    # 2. Windows multi-resolution ICO (assets + Windows runner)
    ico_sizes = [16, 24, 32, 48, 64, 128, 256]
    ico_frames = [
        render_icon(sz, GRAPHITE, BONE, REC_RED, border_color=HAIRLINE, supersample=8 if sz <= 64 else 4)
        for sz in ico_sizes
    ]
    for ico_path in [
        ROOT / "assets" / "icons" / "icon.ico",
        ROOT / "flutter_app" / "windows" / "runner" / "resources" / "app_icon.ico",
    ]:
        ico_frames[-1].save(
            ico_path,
            format="ICO",
            sizes=[(sz, sz) for sz in ico_sizes],
            append_images=ico_frames[:-1],
        )

    # 3. Android legacy mipmaps for default (REC) + xxxhdpi for Light & Mono
    android_res = ROOT / "flutter_app" / "android" / "app" / "src" / "main" / "res"
    for folder, sz in [
        ("mipmap-mdpi", 48),
        ("mipmap-hdpi", 72),
        ("mipmap-xhdpi", 96),
        ("mipmap-xxhdpi", 144),
        ("mipmap-xxxhdpi", 192),
    ]:
        out = render_icon(sz, GRAPHITE, BONE, REC_RED, border_color=HAIRLINE, supersample=6)
        out.save(android_res / folder / "ic_launcher.png", format="PNG", optimize=True)

    render_icon(192, BONE, GRAPHITE, REC_RED, border_color=LIGHT_BORDER, supersample=6).save(
        android_res / "mipmap-xxxhdpi" / "ic_launcher_paper.png", format="PNG", optimize=True
    )
    render_icon(192, GRAPHITE, BONE, BONE, border_color=HAIRLINE, supersample=6).save(
        android_res / "mipmap-xxxhdpi" / "ic_launcher_mono.png", format="PNG", optimize=True
    )

    # 4. Optional preview sheet for visual review
    if args.preview is not None:
        sheet = Image.new("RGBA", (960, 420), (0x12, 0x12, 0x16, 255))
        sdraw = ImageDraw.Draw(sheet)

        variants = [
            ("REC (Default)", GRAPHITE, BONE, REC_RED, HAIRLINE),
            ("Light", BONE, GRAPHITE, REC_RED, LIGHT_BORDER),
            ("Mono", GRAPHITE, BONE, BONE, HAIRLINE),
        ]
        for idx, (label, bg, arch, needle, border) in enumerate(variants):
            cx = 160 + idx * 320
            big = render_icon(200, bg, arch, needle, border_color=border, supersample=4)
            sheet.paste(big, (cx - 100, 48), big)
            for j, sm_sz in enumerate([48, 32, 16]):
                sm = render_icon(sm_sz, bg, arch, needle, border_color=border, supersample=8)
                sx = cx - 64 + j * 56
                sy = 290 + (48 - sm_sz) // 2
                sheet.paste(sm, (sx, sy), sm)
            sdraw.text((cx - 46, 362), label, fill=BONE)

        args.preview.parent.mkdir(parents=True, exist_ok=True)
        sheet.save(args.preview, format="PNG")
        print("Generated preview:", args.preview)

    print("Generated all Monochrome + REC icons.")


if __name__ == "__main__":
    main()
