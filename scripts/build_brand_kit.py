#!/usr/bin/env python3
"""Build the complete First Sentence (第一句) logo kit.

The wordmark is outlined from Noto Sans SC (SIL OFL 1.1); no font text is
left in the final logo SVG files. SVG rasterisation is delegated to the
bundled logo-design render_png.py helper (headless Chrome).
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
from functools import lru_cache
from pathlib import Path

from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
KIT = ROOT / "assets" / "brand" / "first-sentence"
SVG = KIT / "logo"
MONO = KIT / "mono"
PRINT = KIT / "print"
APP = KIT / "app"
PNG = KIT / "png"
WEB = KIT / "web"
GUIDES = KIT / "guidelines"
LICENSES = KIT / "licenses"
PRESENTATION = KIT / "presentation"

RENDER = Path(os.environ.get(
    "LOGO_RENDER_PNG",
    r"C:\Users\Administrator\.agents\skills\logo-design\scripts\render_png.py",
))
FONT_PATH = Path(os.environ.get(
    "NOTO_SANS_SC_PATH",
    r"C:\Windows\Fonts\NotoSansSC-VF.ttf",
))

# ---------- palette / geometry ----------

INK = "#0C2842"
INK_SOFT = "#5A6B78"
PAPER = "#F5E7D1"
CANVAS = "#F8F2E8"
TEAL = "#2FC8C3"
TANGERINE = "#F29B4C"
TEAL_DARK = "#59D2CE"
TANGERINE_DARK = "#F2A15A"
WHITE = "#FFFFFF"
BLACK = "#000000"

ALPHAS = [0.20, 0.32, 0.46, 0.64, 0.96]
RING_R = 44
RING_r = 20
RING_CENTERS = [(72 + i * 28, 170 - i * 24) for i in range(5)]

SMALL_RING_R = 50
SMALL_RING_r = 22
SMALL_RING_CENTERS = [(88, 156), (128, 122), (168, 88)]
SMALL_ALPHAS = [0.52, 0.72, 0.98]

ZH_SIZE = 92
ZH_TRACKING = 0.04
EN_SIZE = 14
EN_TRACKING = 0.22

for folder in (SVG, MONO, PRINT, APP, PNG, WEB, GUIDES, LICENSES, PRESENTATION):
    folder.mkdir(parents=True, exist_ok=True)


# ---------- SVG helpers ----------

def svg_doc(viewbox: str, body: str, title: str, desc: str = "") -> str:
    desc_node = f'  <desc>{desc}</desc>\n' if desc else ""
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" '
        f'viewBox="{viewbox}" role="img" aria-labelledby="title desc">\n'
        f'  <title id="title">{title}</title>\n'
        f'{desc_node}'
        f'{body}\n'
        '</svg>\n'
    )


def write_svg(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")


def donut_path(cx: float, cy: float, outer: float, inner: float) -> str:
    o = outer
    i = inner
    return (
        f"M{cx-o:.2f} {cy:.2f}"
        f"a{o:.2f} {o:.2f} 0 1 0 {2*o:.2f} 0"
        f"a{o:.2f} {o:.2f} 0 1 0 {-2*o:.2f} 0Z"
        f"M{cx-i:.2f} {cy:.2f}"
        f"a{i:.2f} {i:.2f} 0 1 1 {2*i:.2f} 0"
        f"a{i:.2f} {i:.2f} 0 1 1 {-2*i:.2f} 0Z"
    )


def ring_group(scheme: str, indent: str = "  ") -> str:
    if scheme == "dark":
        colors = [TEAL_DARK, TANGERINE_DARK, TEAL_DARK, TANGERINE_DARK, PAPER]
        alphas = ALPHAS
    elif scheme == "light":
        colors = [TEAL, TANGERINE, TEAL, TANGERINE, INK]
        alphas = ALPHAS
    elif scheme == "ink":
        colors = [INK] * 5
        alphas = ALPHAS
    elif scheme == "black":
        colors = [BLACK] * 5
        alphas = ALPHAS
    elif scheme == "white":
        colors = [WHITE] * 5
        alphas = ALPHAS
    else:
        raise ValueError(scheme)

    parts = []
    for color, alpha, (cx, cy) in zip(colors, alphas, RING_CENTERS):
        parts.append(
            f'{indent}<path d="{donut_path(cx, cy, RING_R, RING_r)}" '
            f'fill="{color}" fill-opacity="{alpha:.2f}" fill-rule="evenodd"/>'
        )
    return "\n".join(parts)


def small_ring_group(scheme: str, indent: str = "  ") -> str:
    if scheme == "dark":
        colors = [TEAL_DARK, TANGERINE_DARK, PAPER]
    elif scheme == "light":
        colors = [TEAL, TANGERINE, INK]
    elif scheme == "ink":
        colors = [INK, INK, INK]
    elif scheme == "black":
        colors = [BLACK, BLACK, BLACK]
    elif scheme == "white":
        colors = [WHITE, WHITE, WHITE]
    else:
        raise ValueError(scheme)

    parts = []
    for color, alpha, (cx, cy) in zip(colors, SMALL_ALPHAS, SMALL_RING_CENTERS):
        parts.append(
            f'{indent}<path d="{donut_path(cx, cy, SMALL_RING_R, SMALL_RING_r)}" '
            f'fill="{color}" fill-opacity="{alpha:.2f}" fill-rule="evenodd"/>'
        )
    return "\n".join(parts)


@lru_cache(maxsize=None)
def font_instance(weight: int) -> TTFont:
    if not FONT_PATH.exists():
        raise FileNotFoundError(
            f"Noto Sans SC variable font not found at {FONT_PATH}. "
            "Set NOTO_SANS_SC_PATH to the installed variable TTF."
        )
    f = TTFont(str(FONT_PATH))
    return instantiateVariableFont(f, {"wght": weight}, inplace=False)


def outline_text(
    text: str,
    weight: int,
    font_size: float,
    x: float = 0,
    baseline: float = 0,
    tracking_em: float = 0,
    fill: str = INK,
) -> tuple[str, float]:
    font = font_instance(weight)
    cmap = font.getBestCmap()
    glyphset = font.getGlyphSet()
    hmtx = font["hmtx"].metrics
    upem = font["head"].unitsPerEm
    scale = font_size / upem
    tracking = tracking_em * font_size
    cursor = x
    commands: list[str] = []
    for ch in text:
        if ch == " ":
            cursor += hmtx[cmap[ord(" ")]][0] * scale + tracking
            continue
        gn = cmap[ord(ch)]
        pen = SVGPathPen(glyphset, ntos=lambda value: f"{value:.2f}")
        tpen = TransformPen(pen, (scale, 0, 0, -scale, cursor, baseline))
        glyphset[gn].draw(tpen)
        commands.append(pen.getCommands())
        cursor += hmtx[gn][0] * scale + tracking
    width = cursor - x - (tracking if text else 0)
    path = " ".join(commands)
    return f'<path d="{path}" fill="{fill}"/>', width


# Wordmark source paths, shared by all lockups.
ZH_PATHS, ZH_WIDTH = outline_text("第一句", 800, ZH_SIZE, tracking_em=ZH_TRACKING)
EN_PATHS, EN_WIDTH = outline_text("FIRST SENTENCE", 600, EN_SIZE, tracking_em=EN_TRACKING)


def wordmark_layers(
    x: float,
    baseline: float,
    color: str,
    secondary: str,
    include_en: bool = True,
    zh_size: float = ZH_SIZE,
    en_size: float = EN_SIZE,
) -> str:
    if zh_size == ZH_SIZE and color == INK:
        zh = f'<g transform="translate({x:.2f} {baseline:.2f})">{ZH_PATHS}</g>'
        width = ZH_WIDTH
    else:
        zh_paths, width = outline_text(
            "第一句", 800, zh_size, tracking_em=ZH_TRACKING, fill=color
        )
        zh = f'<g transform="translate({x:.2f} {baseline:.2f})">{zh_paths}</g>'
    out = [zh]
    if include_en:
        if en_size == EN_SIZE and secondary == INK_SOFT:
            en = f'<g transform="translate({x+3:.2f} {baseline+30:.2f})">{EN_PATHS}</g>'
        else:
            en_paths, _ = outline_text(
                "FIRST SENTENCE",
                600,
                en_size,
                tracking_em=EN_TRACKING,
                fill=secondary,
            )
            en = f'<g transform="translate({x+3:.2f} {baseline+30:.2f})">{en_paths}</g>'
        out.append(en)
    return "\n".join(out)


def horizontal_lockup(
    scheme: str,
    title: str,
    background: str | None = None,
    color: str | None = None,
    secondary: str | None = None,
) -> str:
    if color is None:
        color = INK if scheme == "light" else PAPER if scheme == "dark" else INK
    if secondary is None:
        secondary = INK_SOFT if color != PAPER else "#B7C7D2"
    bg = f'<rect width="540" height="220" fill="{background}"/>\n' if background else ""
    mark = ring_group(scheme, "    ")
    body = (
        bg
        + '  <g transform="translate(22 28) scale(0.64)">\n'
        + mark
        + "\n  </g>\n"
        + wordmark_layers(216, 144, color, secondary)
    )
    return svg_doc("0 0 540 220", body, title)


def stacked_lockup(scheme: str, title: str) -> str:
    mark = ring_group(scheme, "    ")
    color = INK if scheme == "light" else PAPER
    secondary = INK_SOFT if scheme == "light" else "#B7C7D2"
    zx = (400 - ZH_WIDTH) / 2
    ex = (400 - EN_WIDTH) / 2
    zh, _ = outline_text("第一句", 800, ZH_SIZE, tracking_em=ZH_TRACKING, fill=color)
    en, _ = outline_text(
        "FIRST SENTENCE", 600, EN_SIZE, tracking_em=EN_TRACKING, fill=secondary
    )
    body = (
        '  <g transform="translate(110.4 14) scale(0.70)">\n'
        + mark
        + "\n  </g>\n"
        + f'  <g transform="translate({zx:.2f} 268)">{zh}</g>\n'
        + f'  <g transform="translate({ex:.2f} 305)">{en}</g>'
    )
    return svg_doc("0 0 400 350", body, title)


def wordmark_file(
    title: str,
    color: str,
    secondary: str,
    include_en: bool = True,
) -> str:
    zh, _ = outline_text("第一句", 800, ZH_SIZE, tracking_em=ZH_TRACKING, fill=color)
    body = f'  <g transform="translate(18 94)">{zh}</g>\n'
    if include_en:
        en, _ = outline_text(
            "FIRST SENTENCE", 600, EN_SIZE, tracking_em=EN_TRACKING, fill=secondary
        )
        body += f'  <g transform="translate(21 123)">{en}</g>'
    return svg_doc("0 0 320 135" if include_en else "0 0 320 112", body, title)


def compact_lockup(scheme: str, title: str) -> str:
    color = INK if scheme == "light" else PAPER if scheme == "dark" else INK
    if scheme == "white":
        color = WHITE
    zh, _ = outline_text("第一句", 800, 82, tracking_em=ZH_TRACKING, fill=color)
    mark = ring_group(scheme, "    ")
    body = (
        '  <g transform="translate(20 0) scale(0.58)">\n'
        + mark
        + "\n  </g>\n"
        + f'  <g transform="translate(178 102)">{zh}</g>'
    )
    return svg_doc("0 0 460 160", body, title)


def print_ring_group(background: str, ink: str, gap: float = 7.0) -> str:
    parts = []
    for cx, cy in RING_CENTERS:
        parts.append(
            f'  <path d="{donut_path(cx, cy, RING_R + gap, RING_r - gap)}" '
            f'fill="{background}" fill-rule="evenodd"/>'
        )
        parts.append(
            f'  <path d="{donut_path(cx, cy, RING_R, RING_r)}" '
            f'fill="{ink}" fill-rule="evenodd"/>'
        )
    return "\n".join(parts)


def small_print_ring_group(background: str, ink: str, gap: float = 7.0) -> str:
    parts = []
    for cx, cy in SMALL_RING_CENTERS:
        parts.append(
            f'  <path d="{donut_path(cx, cy, SMALL_RING_R + gap, SMALL_RING_r - gap)}" '
            f'fill="{background}" fill-rule="evenodd"/>'
        )
        parts.append(
            f'  <path d="{donut_path(cx, cy, SMALL_RING_R, SMALL_RING_r)}" '
            f'fill="{ink}" fill-rule="evenodd"/>'
        )
    return "\n".join(parts)


# ---------- core logo files ----------

write_svg(
    SVG / "symbol-dark.svg",
    svg_doc(
        "0 0 256 256",
        ring_group("dark"),
        "第一句 symbol — dark-field colourway",
        "Five overlapping rings with an opacity stack. Use on the deep ink field.",
    ),
)
write_svg(
    SVG / "symbol-light.svg",
    svg_doc(
        "0 0 256 256",
        ring_group("light"),
        "第一句 symbol — light-field colourway",
        "Five overlapping rings with an opacity stack. Use on paper or white.",
    ),
)
write_svg(
    APP / "app-icon-rounded.svg",
    svg_doc(
        "0 0 256 256",
        f'<rect width="256" height="256" rx="56" fill="{INK}"/>\n' + ring_group("dark"),
        "第一句 app icon",
        "Rounded deep-ink app icon with five transparent rings.",
    ),
)
write_svg(
    APP / "app-icon-fullbleed.svg",
    svg_doc(
        "0 0 256 256",
        f'<rect width="256" height="256" fill="{INK}"/>\n' + ring_group("dark"),
        "第一句 app icon full bleed",
        "Full-bleed deep-ink app icon for maskable and legacy icon use.",
    ),
)
write_svg(
    APP / "app-icon-maskable-safe.svg",
    svg_doc(
        "0 0 256 256",
        f'<rect width="256" height="256" fill="{INK}"/>\n'
        '<g transform="translate(25.34 23.92) scale(0.86)">\n'
        + ring_group("dark", "  ")
        + "\n</g>",
        "第一句 maskable app icon",
        "Full-bleed app icon with the ring stack inside the maskable safe zone.",
    ),
)
write_svg(
    APP / "adaptive-foreground.svg",
    svg_doc(
        "0 0 108 108",
        '<g transform="translate(13.04 14.96) scale(0.32)">\n'
        + ring_group("dark", "  ")
        + "\n</g>",
        "第一句 adaptive icon foreground",
        "Transparent Android adaptive foreground; content is inside the 66dp safe zone.",
    ),
)
write_svg(
    APP / "adaptive-monochrome.svg",
    svg_doc(
        "0 0 108 108",
        '<g transform="translate(7.07 9.27) scale(0.36667)">\n'
        + small_ring_group("white", "  ")
        + "\n</g>",
        "第一句 adaptive icon monochrome layer",
        "Three-ring small cut for Android themed icons.",
    ),
)
write_svg(
    APP / "favicon.svg",
    svg_doc(
        "0 0 256 256",
        f'<rect width="256" height="256" rx="56" fill="{INK}"/>\n' + small_ring_group("dark"),
        "第一句 favicon",
        "Small-size three-ring cut on a deep-ink tile.",
    ),
)
write_svg(
    SVG / "symbol-small-cut.svg",
    svg_doc(
        "0 0 256 256",
        small_ring_group("light"),
        "第一句 small-size symbol",
        "Three-ring simplified cut for 16–24 px and embroidered marks.",
    ),
)
write_svg(
    SVG / "symbol-small-cut-dark.svg",
    svg_doc(
        "0 0 256 256",
        small_ring_group("dark"),
        "第一句 small-size symbol — dark",
        "Three-ring simplified cut for 16–24 px on deep ink.",
    ),
)

write_svg(SVG / "lockup-horizontal-light.svg", horizontal_lockup("light", "第一句 horizontal lockup — light"))
write_svg(SVG / "lockup-horizontal-dark.svg", horizontal_lockup("dark", "第一句 horizontal lockup — dark"))
write_svg(SVG / "lockup-stacked-light.svg", stacked_lockup("light", "第一句 stacked lockup — light"))
write_svg(SVG / "lockup-stacked-dark.svg", stacked_lockup("dark", "第一句 stacked lockup — dark"))
write_svg(SVG / "lockup-compact-light.svg", compact_lockup("light", "第一句 compact horizontal lockup — light"))
write_svg(SVG / "lockup-compact-dark.svg", compact_lockup("dark", "第一句 compact horizontal lockup — dark"))
write_svg(SVG / "wordmark-light.svg", wordmark_file("第一句 wordmark — light", INK, INK_SOFT))
write_svg(SVG / "wordmark-dark.svg", wordmark_file("第一句 wordmark — dark", PAPER, "#B7C7D2"))
write_svg(SVG / "wordmark-compact-light.svg", wordmark_file("第一句 compact wordmark — light", INK, INK_SOFT, False))
write_svg(SVG / "wordmark-compact-dark.svg", wordmark_file("第一句 compact wordmark — dark", PAPER, "#B7C7D2", False))

write_svg(
    MONO / "symbol-ink.svg",
    svg_doc("0 0 256 256", ring_group("ink"), "第一句 symbol — ink mono", "Digital single-colour version using an opacity stack."),
)
write_svg(
    MONO / "symbol-black.svg",
    svg_doc("0 0 256 256", ring_group("black"), "第一句 symbol — black mono", "Pure black digital single-colour version."),
)
write_svg(
    MONO / "symbol-white.svg",
    svg_doc("0 0 256 256", ring_group("white"), "第一句 symbol — white reversed", "Pure white reversed digital version."),
)
write_svg(
    MONO / "symbol-small-ink.svg",
    svg_doc("0 0 256 256", small_ring_group("ink"), "第一句 small symbol — ink mono", "Three-ring small cut in ink with an opacity stack."),
)
write_svg(
    MONO / "symbol-small-white.svg",
    svg_doc("0 0 256 256", small_ring_group("white"), "第一句 small symbol — white reversed", "Three-ring small cut in white with an opacity stack."),
)
write_svg(
    MONO / "lockup-ink.svg",
    horizontal_lockup("ink", "第一句 horizontal lockup — ink mono", color=INK, secondary=INK_SOFT),
)
write_svg(
    MONO / "lockup-white.svg",
    horizontal_lockup("white", "第一句 horizontal lockup — white reversed", color=WHITE, secondary="#D8E2E9"),
)
write_svg(MONO / "lockup-compact-ink.svg", compact_lockup("ink", "第一句 compact horizontal lockup — ink mono"))
write_svg(MONO / "lockup-compact-white.svg", compact_lockup("white", "第一句 compact horizontal lockup — white reversed"))

print_bg = svg_doc(
    "0 0 256 256",
    f'<rect width="256" height="256" fill="{CANVAS}"/>\n' + print_ring_group(CANVAS, INK),
    "第一句 one-ink symbol — paper",
    "One-ink print and embroidery fallback. The paper-coloured halos are substrate knockouts, not a second ink.",
)
write_svg(PRINT / "symbol-one-ink-on-paper.svg", print_bg)
print_rev = svg_doc(
    "0 0 256 256",
    f'<rect width="256" height="256" fill="{INK}"/>\n' + print_ring_group(INK, PAPER),
    "第一句 one-ink symbol — reversed",
    "Reversed one-ink print fallback for solid deep-ink stock.",
)
write_svg(PRINT / "symbol-one-ink-reversed.svg", print_rev)
write_svg(
    PRINT / "symbol-small-one-ink-on-paper.svg",
    svg_doc(
        "0 0 256 256",
        f'<rect width="256" height="256" fill="{CANVAS}"/>\n' + small_print_ring_group(CANVAS, INK, 6),
        "第一句 small one-ink symbol — paper",
        "Three-ring one-ink fallback for small print and embroidery.",
    ),
)
write_svg(
    PRINT / "symbol-small-one-ink-reversed.svg",
    svg_doc(
        "0 0 256 256",
        f'<rect width="256" height="256" fill="{INK}"/>\n' + small_print_ring_group(INK, PAPER, 6),
        "第一句 small one-ink symbol — reversed",
        "Three-ring reversed one-ink fallback.",
    ),
)

# Print lockups use the same paper knockout logic for the symbol.
def print_lockup(reversed_mode: bool) -> str:
    bg = INK if reversed_mode else CANVAS
    fg = PAPER if reversed_mode else INK
    sec = "#B7C7D2" if reversed_mode else INK_SOFT
    mark = print_ring_group(bg, fg)
    zh, _ = outline_text("第一句", 800, ZH_SIZE, tracking_em=ZH_TRACKING, fill=fg)
    en, _ = outline_text("FIRST SENTENCE", 600, EN_SIZE, tracking_em=EN_TRACKING, fill=sec)
    body = (
        f'<rect width="540" height="220" fill="{bg}"/>\n'
        '  <g transform="translate(22 28) scale(0.64)">\n'
        + mark
        + "\n  </g>\n"
        + f'  <g transform="translate(216 144)">{zh}</g>\n'
        + f'  <g transform="translate(219 174)">{en}</g>'
    )
    return svg_doc("0 0 540 220", body, "第一句 print lockup", "One-ink knockout artwork for print and embroidery.")

write_svg(PRINT / "lockup-one-ink-on-paper.svg", print_lockup(False))
write_svg(PRINT / "lockup-one-ink-reversed.svg", print_lockup(True))

# ---------- raster rendering helpers ----------

def run_render(src: Path, dst: Path, width: int, height: int, bg: str | None = None) -> None:
    if not RENDER.exists():
        raise FileNotFoundError(f"render_png.py not found: {RENDER}")
    cmd = [
        sys.executable,
        str(RENDER),
        str(src),
        "--out",
        str(dst),
        "--width",
        str(width),
        "--height",
        str(height),
    ]
    if bg:
        cmd += ["--bg", bg]
    subprocess.run(cmd, check=True, cwd=ROOT)
    dst.parent.mkdir(parents=True, exist_ok=True)


def resize_square(src: Path, dst: Path, size: int, mode: str | None = None) -> None:
    with Image.open(src) as im:
        out = im.resize((size, size), Image.Resampling.LANCZOS)
        if mode:
            out = out.convert(mode)
        out.save(dst, optimize=True)
    dst.parent.mkdir(parents=True, exist_ok=True)


# ---------- master renders ----------

run_render(APP / "app-icon-rounded.svg", PNG / "app-icon-1024.png", 1024, 1024)
run_render(APP / "app-icon-fullbleed.svg", PNG / "app-icon-fullbleed-1024.png", 1024, 1024)
run_render(APP / "app-icon-maskable-safe.svg", PNG / "app-icon-maskable-512.png", 512, 512)
run_render(APP / "favicon.svg", PNG / "favicon-source-256.png", 256, 256)
run_render(APP / "adaptive-foreground.svg", PNG / "adaptive-foreground-864.png", 864, 864)
run_render(APP / "adaptive-monochrome.svg", PNG / "adaptive-monochrome-864.png", 864, 864)

run_render(SVG / "lockup-horizontal-light.svg", PNG / "lockup-horizontal-light-1600.png", 1600, 652, "#FFFFFF")
run_render(SVG / "lockup-horizontal-dark.svg", PNG / "lockup-horizontal-dark-1600.png", 1600, 652, INK)
run_render(SVG / "lockup-horizontal-light.svg", PNG / "lockup-horizontal-light-transparent-1200.png", 1200, 489)
run_render(SVG / "lockup-horizontal-dark.svg", PNG / "lockup-horizontal-dark-transparent-1200.png", 1200, 489)
run_render(SVG / "lockup-stacked-light.svg", PNG / "lockup-stacked-light-1200.png", 1200, 1050, "#FFFFFF")
run_render(SVG / "lockup-stacked-dark.svg", PNG / "lockup-stacked-dark-1200.png", 1200, 1050, INK)
run_render(SVG / "lockup-compact-light.svg", PNG / "lockup-compact-light-1200.png", 1200, 417, "#FFFFFF")
run_render(SVG / "lockup-compact-dark.svg", PNG / "lockup-compact-dark-1200.png", 1200, 417, INK)
run_render(MONO / "symbol-ink.svg", PNG / "symbol-mono-1024.png", 1024, 1024)
run_render(PRINT / "symbol-one-ink-on-paper.svg", PNG / "symbol-print-light-1024.png", 1024, 1024)
run_render(PRINT / "symbol-one-ink-reversed.svg", PNG / "symbol-print-dark-1024.png", 1024, 1024)
run_render(PRINT / "symbol-small-one-ink-on-paper.svg", PNG / "symbol-small-print-light-1024.png", 1024, 1024)
run_render(PRINT / "symbol-small-one-ink-reversed.svg", PNG / "symbol-small-print-dark-1024.png", 1024, 1024)
run_render(SVG / "symbol-light.svg", PNG / "symbol-light-1024.png", 1024, 1024, "#FFFFFF")
run_render(SVG / "symbol-dark.svg", PNG / "symbol-dark-1024.png", 1024, 1024, INK)
run_render(SVG / "symbol-small-cut-dark.svg", PNG / "symbol-small-cut-dark-512.png", 512, 512, INK)
run_render(SVG / "symbol-small-cut.svg", PNG / "symbol-small-cut-light-512.png", 512, 512, "#FFFFFF")
run_render(SVG / "wordmark-light.svg", PNG / "wordmark-light-1200.png", 1200, 506, "#FFFFFF")
run_render(SVG / "wordmark-dark.svg", PNG / "wordmark-dark-1200.png", 1200, 506, INK)

# ---------- web icons ----------

with Image.open(PNG / "favicon-source-256.png") as fav:
    fav = fav.convert("RGBA")
    for size in (16, 32, 48):
        fav.resize((size, size), Image.Resampling.LANCZOS).save(WEB / f"favicon-{size}.png", optimize=True)
    fav.save(WEB / "favicon.ico", format="ICO", sizes=[(16, 16), (32, 32), (48, 48)])

for size, name in ((180, "apple-touch-icon.png"), (192, "icon-192.png"), (512, "icon-512.png")):
    resize_square(PNG / "app-icon-fullbleed-1024.png", WEB / name, size, "RGB")

shutil.copy2(PNG / "app-icon-maskable-512.png", WEB / "maskable-512.png")

(WEB / "site.webmanifest").write_text(json.dumps({
    "name": "第一句",
    "short_name": "第一句",
    "description": "本地优先的语言学习客户端",
    "lang": "zh-CN",
    "start_url": "/",
    "display": "standalone",
    "background_color": CANVAS,
    "theme_color": INK,
    "icons": [
        {"src": "icon-192.png", "sizes": "192x192", "type": "image/png"},
        {"src": "icon-512.png", "sizes": "512x512", "type": "image/png"},
        {"src": "maskable-512.png", "sizes": "512x512", "type": "image/png", "purpose": "maskable"},
    ],
}, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

(WEB / "head-snippet.html").write_text(
    '<link rel="icon" href="/favicon.ico" sizes="any">\n'
    '<link rel="icon" href="/favicon-32.png" type="image/png">\n'
    '<link rel="apple-touch-icon" href="/apple-touch-icon.png">\n'
    '<link rel="manifest" href="/site.webmanifest">\n',
    encoding="utf-8",
)

# ---------- android resources ----------

ANDROID_RES = ROOT / "android" / "app" / "src" / "main" / "res"
android_densities = {
    "mdpi": (48, 108),
    "hdpi": (72, 162),
    "xhdpi": (96, 216),
    "xxhdpi": (144, 324),
    "xxxhdpi": (192, 432),
}
with Image.open(PNG / "app-icon-fullbleed-1024.png") as legacy_master, \
     Image.open(PNG / "adaptive-foreground-864.png") as fg_master, \
     Image.open(PNG / "adaptive-monochrome-864.png") as mono_master:
    legacy_master = legacy_master.convert("RGB")
    fg_master = fg_master.convert("RGBA")
    mono_master = mono_master.convert("RGBA")
    for density, (legacy_size, fg_size) in android_densities.items():
        out_dir = ANDROID_RES / f"mipmap-{density}"
        out_dir.mkdir(parents=True, exist_ok=True)
        legacy_master.resize((legacy_size, legacy_size), Image.Resampling.LANCZOS).save(
            out_dir / "ic_launcher.png", optimize=True
        )
        fg_master.resize((fg_size, fg_size), Image.Resampling.LANCZOS).save(
            out_dir / "ic_launcher_foreground.png", optimize=True
        )
        mono_master.resize((fg_size, fg_size), Image.Resampling.LANCZOS).save(
            out_dir / "ic_launcher_monochrome.png", optimize=True
        )

# ---------- tokens / licence ----------

(KIT / "brand-tokens.json").write_text(json.dumps({
    "name": {"zh": "第一句", "en": "First Sentence"},
    "positioning": "Local-first language learning for people who own their materials, models, and progress.",
    "colors": {
        "ink": {"hex": INK, "rgb": [12, 40, 66], "role": "Primary type, light-field front ring, deep tiles"},
        "paper": {"hex": PAPER, "rgb": [245, 231, 209], "role": "Dark-field front ring, reversed type"},
        "canvas": {"hex": CANVAS, "rgb": [248, 242, 232], "role": "Paper backgrounds"},
        "seaGlassLight": {"hex": TEAL, "rgb": [47, 200, 195], "role": "Light-field echo ring"},
        "seaGlassDark": {"hex": TEAL_DARK, "rgb": [89, 210, 206], "role": "Dark-field echo ring"},
        "tangerineLight": {"hex": TANGERINE, "rgb": [242, 155, 76], "role": "Light-field echo ring"},
        "tangerineDark": {"hex": TANGERINE_DARK, "rgb": [242, 161, 90], "role": "Dark-field echo ring"},
    },
    "ringStack": {
        "count": 5,
        "outerRadius": RING_R,
        "innerRadius": RING_r,
        "opacities": ALPHAS,
        "smallCut": {"count": 3, "outerRadius": SMALL_RING_R, "innerRadius": SMALL_RING_r, "opacities": SMALL_ALPHAS},
        "backgrounds": {"primary": INK, "light": CANVAS},
    },
    "typography": {
        "wordmark": {"family": "Noto Sans SC", "weight": 800, "trackingEm": ZH_TRACKING, "size": ZH_SIZE},
        "descriptor": {"family": "Noto Sans SC", "weight": 600, "trackingEm": EN_TRACKING, "size": EN_SIZE},
        "licence": "SIL Open Font License 1.1",
    },
    "minimumSizes": {
        "symbolFull": "24 px",
        "symbolSmallCut": "16 px",
        "horizontalLockup": "300 px wide",
        "horizontalCompact": "112 px wide",
        "stackedLockup": "240 px wide",
        "wordmarkBilingual": "220 px wide",
        "wordmarkCompact": "120 px wide",
        "printSymbol": "8 mm",
        "printSmallSymbol": "6 mm",
        "printHorizontal": "50 mm wide",
        "printCompactHorizontal": "18 mm wide",
    },
}, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

license_src = ROOT / "docs" / "branding" / "redesign-2026-11-27" / "OFL-NotoSansSC.txt"
if license_src.exists():
    shutil.copy2(license_src, LICENSES / "OFL-NotoSansSC.txt")

print(f"Built logo kit at {KIT}")
print(f"Updated Android launcher icons under {ANDROID_RES}")
