"""
Turn the HYG star database into the viewer's star list.

  python make_star_catalog.py cache/sky/hygdata_v41.csv ../assets/sky/stars.npy [--mag 7.5]

Source: the HYG database v4.1 (Hipparcos, Yale Bright Star and Gliese
catalogues combined), https://github.com/astronexus/HYG-Database, licensed
CC BY-SA 4.0. The output file is a derived work under the same licence.

Why a list and not only the star map: the map (starmap_8k.jpg) has about 23
texels per degree, about as coarse as a headset's pixels, so every star in
it is a soft blob a few pixels wide that swims as the head moves. The viewer
draws the stars of this list as points exactly one or two pixels wide at
their true positions (shaders/stars.gdshader), crisp at any resolution, and
uses the map only for the unresolved glow of the Milky Way behind them.

Output: float32 array (N, 7), brightest first:
  x, y, z   unit vector in ICRS (x towards right ascension 0h, z towards the
            north celestial pole), J2000 positions
  mag       apparent visual magnitude
  r, g, b   colour from the B-V index (linear light, brightest channel 1)
"""
import argparse
import csv
from pathlib import Path

import numpy as np


def bv_to_rgb(bv: float) -> tuple[float, float, float]:
    """Linear RGB of a star of colour index B-V, brightest channel = 1.

    B-V -> temperature (Ballesteros 2012), then the colour of a black body of
    that temperature (a fit to the CIE colour-matching functions, Tanner
    Helland), desaturated halfway: to the eye stars look much paler than
    their black-body colour, because they are faint.
    """
    bv = min(max(bv, -0.4), 2.0)
    t = 4600.0 * (1.0 / (0.92 * bv + 1.7) + 1.0 / (0.92 * bv + 0.62))
    t /= 100.0
    if t <= 66:
        r = 255.0
        g = 99.4708025861 * np.log(t) - 161.1195681661
        b = 0.0 if t <= 19 else 138.5177312231 * np.log(t - 10) - 305.0447927307
    else:
        r = 329.698727446 * (t - 60) ** -0.1332047592
        g = 288.1221695283 * (t - 60) ** -0.0755148492
        b = 255.0
    srgb = np.clip(np.array([r, g, b]) / 255.0, 0.0, 1.0)
    lin = np.where(srgb <= 0.04045, srgb / 12.92, ((srgb + 0.055) / 1.055) ** 2.4)
    lin = 0.5 * lin / lin.max() + 0.5
    return tuple(lin / lin.max())


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("csv", type=Path, help="hygdata_v41.csv")
    ap.add_argument("out", type=Path, help="output .npy")
    ap.add_argument("--mag", type=float, default=7.5, help="faintest magnitude kept (default 7.5)")
    a = ap.parse_args()

    rows = []
    with open(a.csv, newline="") as f:
        for r in csv.DictReader(f):
            if r["proper"] == "Sol":
                continue
            try:
                mag = float(r["mag"])
                ra = float(r["rarad"])
                dec = float(r["decrad"])
            except ValueError:
                continue
            if mag > a.mag:
                continue
            try:
                bv = float(r["ci"])
            except ValueError:
                bv = 0.6
            col = bv_to_rgb(bv)
            rows.append((np.cos(dec) * np.cos(ra), np.cos(dec) * np.sin(ra), np.sin(dec), mag) + col)
    arr = np.array(sorted(rows, key=lambda r: r[3]), dtype=np.float32)
    a.out.parent.mkdir(parents=True, exist_ok=True)
    np.save(a.out, arr)
    print(f"{len(arr)} stars to magnitude {a.mag} -> {a.out} ({a.out.stat().st_size / 1e6:.1f} MB)")


if __name__ == "__main__":
    main()
