#!/usr/bin/env python3
"""Build the three Icon Composer layers and the monochrome status item."""

import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
RES = ROOT / "Resources"
ICON = RES / "Bollard.icon"
WEB = ROOT / "site/assets/mark.svg"

# Keep the quay, cast-iron bollard and mooring line in separate optical planes.
POST = "M17 16h38c-4.3 7.7-5.3 14.5-5.3 20.5 0 6 1.6 12 4.6 16.8-8 4-28.6 4-36.6 0 3.1-5.7 4.6-10.8 4.6-16.8 0-7.5-1.6-14-5.3-20.5Z"
CAP = "M11 16.6C11 10 21.4 5 36 5s25 5 25 11.6c0 5.3-10.5 9.5-25 9.5S11 22 11 16.6Z"
FOOT = "M12 53.8c0-2 2-3.8 4.5-3.8h39c2.5 0 4.5 1.8 4.5 3.8v4.4c0 3.9-10.7 7-24 7s-24-3.1-24-7v-4.4Z"
WRAP = "M21.3 34.2C18 40.1 25.9 44.2 36 44.2c10.2 0 19.9-5.3 15.5-10.4"
LINE = "M51.8 36C44 40.8 22.4 45 4.2 60.2"
GLINT = "M18.6 14.6c2.3-3.3 8.9-5.1 16-5.1"


def path(d, color):
    return f'<path fill="{color}" d="{d}"/>'


def stroke(d, color, width):
    return f'<path d="{d}" fill="none" stroke="{color}" stroke-width="{width}" stroke-linecap="round"/>'


def gradient(name, colors, vertical=False):
    axis = 'x2="0%" y2="100%"' if vertical else 'x2="100%" y2="0%"'
    stops = "".join(
        f'<stop offset="{position}%" stop-color="{color}"/>' for position, color in colors
    )
    return f'<linearGradient id="{name}" {axis}>{stops}</linearGradient>'


def layer(name, defs, body):
    # The width of each imported image must include the same transparent margin.
    (ICON / "Assets" / f"{name}.svg").write_text(
        '<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n'
        f'<defs>{defs}</defs>\n<g transform="translate(137 132) scale(10.65)">{body}</g>\n</svg>\n'
    )


def write_icon():
    (ICON / "Assets").mkdir(parents=True, exist_ok=True)
    steel = gradient("steel", [(0, "#7b2415"), (18, "#cf3912"), (57, "#ce3415"), (100, "#671523")])
    layer(
        "base",
        steel,
        path(FOOT, "url(#steel)")
        + '<ellipse cx="36" cy="53.9" rx="24" ry="6.8" fill="#fc591d"/>'
        + '<ellipse cx="36" cy="53" rx="19" ry="4.3" fill="#902317"/>',
    )
    body = gradient(
        "cast",
        [(0, "#ba280e"), (15, "#f94d12"), (31, "#ff6d26"), (50, "#ff5117"),
         (73, "#ed3409"), (91, "#b7190d"), (100, "#dc3415")],
    )
    cap = gradient("cap", [(3, "#ff9742"), (46, "#ff5b1d"), (76, "#ff4813"), (100, "#e9310a")], True)
    layer(
        "bollard",
        body + cap,
        path(POST, "url(#cast)")
        + path("M18.5 19.7 53 20.9 51.1 27c-7.8 3.7-21.8 3.1-30.5-.5Z", "#a22910")
        + path(CAP, "url(#cap)")
        + stroke(GLINT, "#ffbb70", 2.2),
    )
    line = gradient("line", [(0, "#ffedbb"), (19, "#fff8d5"), (71, "#ffe9ad"), (100, "#f2bc63")], True)
    layer(
        "line",
        line,
        stroke(WRAP, "#e5aa52", 6.8)
        + stroke(WRAP, "url(#line)", 6.4)
        + stroke(LINE, "#b16b29", 7.2)
        + stroke(LINE, "url(#line)", 6.6),
    )

    def group(name, intensity, translucency):
        return {
            "layers": [{
                "image-name": f"{name}.svg",
                "name": name,
                "glass": True,
                "position": {"scale": 1, "translation-in-points": [0, 0]},
            }],
            "shadow": {"kind": "neutral", "opacity": intensity},
            "specular": True,
            "translucency": {"enabled": translucency > 0, "value": translucency},
        }

    spec = {
        "fill": {"linear-gradient": ["srgb:0.61000,0.89400,0.99500,1.00000", "srgb:0.08700,0.35200,0.70000,1.00000"]},
        "fill-specializations": [
            {
                "appearance": "dark",
                "value": {"linear-gradient": ["srgb:0.11800,0.30100,0.49200,1.00000", "srgb:0.01800,0.06300,0.14500,1.00000"]},
            }
        ],
        "groups": [group("line", 0.48, 0.04), group("bollard", 0.29, 0), group("base", 0.44, 0)],
        "supported-platforms": {"squares": "shared"},
    }
    (ICON / "icon.json").write_text(json.dumps(spec, indent=2) + "\n")


def write_mark():
    parts = [
        path(FOOT, "#102d4b"),
        '<ellipse cx="36" cy="53.9" rx="24" ry="6.8" fill="#df3c18"/>',
        path(POST, "#fb5026"),
        path("M38.8 22H52a54.5 54.5 0 0 0-2.3 14.5c0 6 1.6 12 4.6 16.8-3.5 1.8-9 2.5-15.5 2.7 2.3-14 3.2-20.3 0-34Z", "#bd3218"),
        path("M18.5 19.7 53 20.9 51.1 27c-7.8 3.7-21.8 3.1-30.5-.5Z", "#7e301e"),
        path(CAP, "#ff5825"),
        stroke(GLINT, "#ffb168", 3.3),
        stroke("M21 37.6C17.9 41.3 24 46 36 46c13.5 0 21.7-5.7 16-10.9", "#102d4b", 6),
        stroke(WRAP + LINE, "#fff1cd", 5.6),
    ]
    WEB.write_text(
        '<svg xmlns="http://www.w3.org/2000/svg" width="72" height="72" viewBox="0 0 72 72">\n'
        "  <title>Bollard</title>\n  " + "\n  ".join(parts) + "\n</svg>\n"
    )


def write_glyph():
    # Keep one open diagonal for the wrap, even in a 1x menu bar.
    glyph = (
        '<svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="0 0 18 18">'
        '<path d="M2.1 4.3c0-1.9 3.1-3.15 7-3.15s7 1.25 7 3.15c0 1.25-1.2 1.9-2.7 2.3l-.2 1.2-8.1 2.6-.4-3.8c-1.6-.4-2.6-1.05-2.6-2.3Z"/>'
        '<path d="m5.4 14.4 8.1-2.7.3 1c1.6.4 2.6.8 2.6 1.85 0 1.55-3 2.3-7.3 2.3-3.6 0-5.8-.45-6.7-1.35Z"/>'
        + stroke("M1.4 13.9c3.9-2 9.6-3.05 14.05-5.1", "#000", 1.85)
        + "</svg>"
    )
    subprocess.run(
        ["rsvg-convert", "-f", "pdf", "-o", str(RES / "MenuBarIcon.pdf")],
        input=glyph.encode(), check=True,
    )


if __name__ == "__main__":
    write_icon()
    write_mark()
    if "--no-glyph" not in sys.argv:
        write_glyph()
