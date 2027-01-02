#!/usr/bin/env python3
"""Makes assets/film_looks/tungsten.cube from balanced.cube beside it.

Film made for lamps, used in daylight. It is drawn after photographs on such film rather than
measured: skies and shadows go navy to indigo, midtones violet, and highlights peach to cream,
with more contrast and stronger colors. Three steps, after the balanced look:

1. Colors get stronger. Where there is more blue than green or red, green loses some and red
   gains some, so that blues turn from azure towards indigo. Greys stay.
2. Each channel gets a curve. Those are what colors the greys, by how light they are.
3. Linear light again. Black stays black.

Once the look is released its file must not change; see docs/development.md.
"""
from math import exp
from pathlib import Path

N = 33
LOOKS = Path(__file__).resolve().parent.parent / "assets" / "film_looks"

SATURATION = 1.18
INDIGO = 0.26
VIOLET = 0.09
# Below this share of the light a channel eases towards 0, which it would be cut off at otherwise.
EASED = 0.5
# Tones of sRGB: a grey, and the red, green and blue that it becomes.
CURVES = [
    (0.00, 0.000, 0.000, 0.000),
    (0.20, 0.110, 0.110, 0.245),
    (0.35, 0.285, 0.245, 0.420),
    (0.50, 0.525, 0.410, 0.580),
    (0.65, 0.745, 0.595, 0.700),
    (0.80, 0.905, 0.770, 0.820),
    (0.92, 0.980, 0.895, 0.910),
    (1.00, 1.000, 0.960, 0.955),
]


def to_light(v):
    return v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4


def to_tone(v):
    return v * 12.92 if v <= 0.0031308 else 1.055 * v ** (1 / 2.4) - 0.055


def smooth(points):
    """A curve through the points that never turns back (Fritsch and Carlson)."""
    x, y = zip(*points)
    n = len(x)
    d = [(y[i + 1] - y[i]) / (x[i + 1] - x[i]) for i in range(n - 1)]
    m = [d[0]] + [2 * a * b / (a + b) if a * b > 0 else 0 for a, b in zip(d, d[1:])] + [d[-1]]

    def at(v):
        v = min(max(v, 0), 1)
        i = next(i for i in range(n - 1) if v <= x[i + 1])
        h = x[i + 1] - x[i]
        t = (v - x[i]) / h
        return (
            (1 + 2 * t) * (1 - t) ** 2 * y[i] + t * (1 - t) ** 2 * h * m[i]
            + t * t * (3 - 2 * t) * y[i + 1] + t * t * (t - 1) * h * m[i + 1]
        )

    return at


curves = [smooth([(p[0], p[k]) for p in CURVES]) for k in (1, 2, 3)]


def eased(v, start):
    return v if v >= start or start <= 0 else start * exp(v / start - 1)


def look(rgb):
    light = 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]
    r, g, b = (eased(light + SATURATION * (v - light), EASED * light) for v in rgb)
    g, r = max(0, g - INDIGO * max(0, b - g)), r + VIOLET * max(0, b - r)
    return [to_light(curve(to_tone(v))) for curve, v in zip(curves, (r, g, b))]


def main():
    lines = (LOOKS / "balanced.cube").read_text().splitlines()
    grid = [[float(v) for v in l.split()] for l in lines if l[:1] in tuple("-0123456789")]
    assert len(grid) == N**3
    with open(LOOKS / "tungsten.cube", "w", encoding="utf-8", newline="\n") as f:
        f.write('TITLE "Film Look - tungsten; linear Rec.709 in and out, by tools/tungsten_look.py"\n')
        f.write(f"LUT_3D_SIZE {N}\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1\n")
        for rgb in grid:
            f.write("%.7f %.7f %.7f\n" % tuple(look(rgb)))


if __name__ == "__main__":
    main()
