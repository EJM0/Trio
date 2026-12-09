#!/usr/bin/env python3
"""Generates the color theme's app icons: Trio's icon (Resources/Icons/liqglass.icon) with every hue of its
three leaves turned by a multiple of STEP degrees. The app shows the one closest to the theme's hue
(`ThemeIcon` in Trio/Sources/Helpers/Theme/TrioTheme.swift: keep STEP and the names in step with it).

Only the leaves' gradient colors change; the background, the glass and the layout stay Trio's. Run it again
after changing liqglass.icon:

    python3 scripts/generate_theme_icons.py
"""

import colorsys
import pathlib
import re
import shutil
import sys

STEP = 30  # degrees; ThemeIcon.step
ROOT = pathlib.Path(__file__).resolve().parent.parent
ICONS = ROOT / "Trio" / "Resources" / "Icons"
SOURCE = ICONS / "liqglass.icon"
STOP_COLOR = re.compile(r'stop-color="#([0-9a-fA-F]{6})"')


def turned(hex_color: str, degrees: int) -> str:
    """The color with its hue turned by `degrees`, saturation and brightness kept (as ThemeHue.themed)."""
    red, green, blue = (int(hex_color[i : i + 2], 16) / 255 for i in (0, 2, 4))
    hue, saturation, value = colorsys.rgb_to_hsv(red, green, blue)
    if saturation <= 0.001:
        return hex_color
    hue = (hue + degrees / 360) % 1
    red, green, blue = colorsys.hsv_to_rgb(hue, saturation, value)
    return "".join(f"{round(channel * 255):02x}" for channel in (red, green, blue))


def main() -> int:
    if not (SOURCE / "icon.json").is_file():
        print(f"missing {SOURCE}", file=sys.stderr)
        return 1
    svgs = sorted((SOURCE / "Assets").glob("*.svg"))
    for degrees in range(STEP, 360, STEP):
        target = ICONS / f"trioTheme{degrees:03d}.icon"
        if target.exists():
            shutil.rmtree(target)
        (target / "Assets").mkdir(parents=True)
        shutil.copyfile(SOURCE / "icon.json", target / "icon.json")
        for svg in svgs:
            text = svg.read_text()
            text = STOP_COLOR.sub(lambda m: f'stop-color="#{turned(m.group(1), degrees)}"', text)
            (target / "Assets" / svg.name).write_text(text)
        print(f"wrote {target.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
