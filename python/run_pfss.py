"""
run_pfss.py - real data: GONG synoptic magnetogram -> PFSS -> field lines -> data/field_lines.json

Same output format as toy_pfss.py, so the Godot scene does not care which one made the file:
{"rss": 2.5, "units": "R_sun", "frame": "carrington",
 "lines": [{"open": bool, "polarity": -1|0|1, "points": [[x, y, z], ...]}, ...]}

Needs: pip install "sunpy[all]" sunkit-magex streamtracer
Based on the sunkit-magex "GONG PFSS extrapolation" example; not run by the guide's author.
"""
import json
import os

import numpy as np
import astropy.constants as const
import astropy.units as u
from astropy.coordinates import SkyCoord

import sunpy.map
from sunkit_magex import pfss
from sunkit_magex.pfss import tracing

NRHO = 35          # radial grid points (in ln r)
RSS = 2.5          # source-surface radius in solar radii
N_SEEDS = 1000     # number of field lines


def fibonacci_seeds(n, r=1.05):
    """Evenly spread seed points on a sphere of radius r (in solar radii)."""
    i = np.arange(n) + 0.5
    lat = np.arcsin(1 - 2 * i / n)
    lon = np.mod(np.pi * (1 + 5 ** 0.5) * i, 2 * np.pi)
    return lon * u.rad, lat * u.rad, r * const.R_sun


def main(gong_file=None):
    gong_map = sunpy.map.Map(gong_file or pfss.sample_data.get_gong_map())
    print("magnetogram date:", gong_map.date)
    pfss_out = pfss.pfss(pfss.Input(gong_map, NRHO, RSS))

    lon, lat, r = fibonacci_seeds(N_SEEDS)
    seeds = SkyCoord(lon, lat, r, frame=pfss_out.coordinate_frame)
    tracer = tracing.PerformanceTracer()      # fast; if streamtracer is missing use tracing.PythonTracer()
    field_lines = tracer.trace(seeds, pfss_out)

    lines = []
    for fl in field_lines:
        coords = fl.coords
        if len(coords) < 2:
            continue
        coords.representation_type = "cartesian"
        pts = np.stack([(coords.x / const.R_sun).decompose().value,
                        (coords.y / const.R_sun).decompose().value,
                        (coords.z / const.R_sun).decompose().value], axis=1)
        lines.append({"open": bool(fl.is_open), "polarity": int(fl.polarity),
                      "points": np.round(pts[::2], 4).tolist()})

    os.makedirs("data", exist_ok=True)
    with open("data/field_lines.json", "w") as fh:
        json.dump({"rss": RSS, "units": "R_sun", "frame": "carrington", "lines": lines}, fh)
    n_open = sum(l["open"] for l in lines)
    print(f"wrote data/field_lines.json: {len(lines)} lines, {n_open} open")


if __name__ == "__main__":
    main()
