#!/usr/bin/env python3
"""Fail if colors of the iOS app are too close to read (US-304).

Reads Lociate/Colors.xcassets, so the check cannot disagree with the app. WCAG 2.2 asks
for 4.5:1 for text and 3:1 for icons and the edges of controls, in light and in dark.

    python3 scripts/check-contrast.py
"""

from __future__ import annotations

import json
import os
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CATALOG = os.path.join(REPO, "Lociate", "Colors.xcassets")

TEXT, ICON = 4.5, 3.0
SURFACES = ["Paper", "Card", "Water"]
CATEGORIES = [
    f"Category{name}"
    for name in "General Food Shopping Parking Health Travel Tip Warning Home Outdoor".split()
]

# (foreground, background, lowest ratio), as Palette and the views pair them.
PAIRS = [
    *((color, surface, TEXT) for color in ("Ink", "InkSecondary") for surface in SURFACES),
    *(("AccentColor", surface, TEXT) for surface in ("Paper", "Card")),
    ("AccentColor", "Water", ICON),
    *(("Signal", surface, TEXT) for surface in ("Paper", "Card")),
    *(("Success", surface, ICON) for surface in ("Paper", "Card")),
    ("OnBrand", "AccentColor", TEXT),
    ("OnBrand", "Signal", TEXT),
    ("Paper", "Ink", TEXT),  # the undo bar
    ("Ink", "WidgetBackground", TEXT),
    ("InkSecondary", "WidgetBackground", TEXT),
    *(("OnBrand", category, ICON) for category in CATEGORIES),
    *((category, surface, ICON) for category in CATEGORIES for surface in ("Card", "Water")),
]


def load(name: str) -> dict[str, tuple[float, float, float]]:
    """The color in light and in dark."""
    with open(os.path.join(CATALOG, f"{name}.colorset", "Contents.json")) as file:
        entries = json.load(file)["colors"]
    colors = {}
    for entry in entries:
        components = entry["color"]["components"]
        if float(components["alpha"]) != 1:
            raise SystemExit(f"{name} is see-through, so its contrast depends on what is behind it")
        appearance = "dark" if entry.get("appearances") else "light"
        colors[appearance] = tuple(
            int(value, 16) / 255 if value.startswith("0x") else float(value)
            for value in (components[channel] for channel in ("red", "green", "blue"))
        )
    if set(colors) != {"light", "dark"}:
        raise SystemExit(f"{name} needs a light and a dark color")
    return colors


def luminance(color: tuple[float, float, float]) -> float:
    linear = [c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4 for c in color]
    return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]


def contrast(a: tuple[float, float, float], b: tuple[float, float, float]) -> float:
    lighter, darker = sorted((luminance(a), luminance(b)), reverse=True)
    return (lighter + 0.05) / (darker + 0.05)


def main() -> int:
    if round(contrast((0, 0, 0), (1, 1, 1))) != 21:
        raise SystemExit("check-contrast.py is broken")

    names = {name for foreground, background, _ in PAIRS for name in (foreground, background)}
    colors = {name: load(name) for name in names}

    lowest, failures = 21.0, []
    for foreground, background, wanted in PAIRS:
        for appearance in ("light", "dark"):
            ratio = contrast(colors[foreground][appearance], colors[background][appearance])
            lowest = min(lowest, ratio)
            if ratio < wanted:
                failures.append(
                    f"{foreground} on {background} ({appearance}): {ratio:.2f}, needs {wanted}"
                )

    if failures:
        print(f"{len(failures)} pair(s) of colors are too close:", file=sys.stderr)
        for failure in failures:
            print(f"  {failure}", file=sys.stderr)
        return 1

    print(f"{len(PAIRS)} pairs of colors are readable in light and dark (lowest {lowest:.2f}:1)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
