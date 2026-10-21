"""
Function 3 of the project: PFSS model -> 3D magnetic field lines.

Seeding strategy matters for what a picture "says": uniform seeds show the
global topology, flux-weighted seeds (density ~ |Br|) mimic how real field
lines bunch up in active regions, and seeds just below the source surface pick
out the open flux that feeds the solar wind. We combine all three; each line
remembers which strategy produced it so Godot can filter by it.
"""
import warnings

import astropy.units as u
import numpy as np
import sunpy.map
from astropy.coordinates import SkyCoord

import sunkit_magex.pfss as pfss
from sunkit_magex.pfss.tracing import PerformanceTracer

from .grids import fibonacci_sphere
from .pfss_model import sample_b

SEED_UNIFORM, SEED_FLUX, SEED_SOURCE_SURFACE = 0, 1, 2


def flux_weighted_seeds(br_map: sunpy.map.GenericMap, n: int, rng: np.random.Generator):
    """Sample (lon, lat) with probability ~ |Br| (CEA pixels are equal-area)."""
    data = np.abs(np.asarray(br_map.data, dtype=float))
    ns, nphi = data.shape
    p = data.ravel() / data.sum()
    idx = rng.choice(data.size, size=n, p=p)
    j, i = np.divmod(idx, nphi)               # j = row (s), i = column (phi)
    lon = (i + rng.random(n)) * 360.0 / nphi
    s = -1.0 + (j + rng.random(n)) * 2.0 / ns
    lat = np.rad2deg(np.arcsin(np.clip(s, -1, 1)))
    return lon, lat


def make_seeds(br_map, cfg, rss: float):
    rng = np.random.default_rng(cfg.random_seed)
    groups = []
    lon, lat = fibonacci_sphere(cfg.n_uniform_seeds)
    groups.append((lon, lat, np.full(lon.size, cfg.seed_radius), SEED_UNIFORM))
    lon, lat = flux_weighted_seeds(br_map, cfg.n_flux_weighted_seeds, rng)
    groups.append((lon, lat, np.full(lon.size, cfg.seed_radius), SEED_FLUX))
    lon, lat = fibonacci_sphere(cfg.n_source_surface_seeds)
    groups.append((lon, lat, np.full(lon.size, cfg.source_seed_radius_fraction * rss), SEED_SOURCE_SURFACE))
    lon = np.concatenate([g[0] for g in groups])
    lat = np.concatenate([g[1] for g in groups])
    r = np.concatenate([g[2] for g in groups])
    kind = np.concatenate([np.full(g[0].size, g[3], dtype=np.int8) for g in groups])
    # Avoid exact poles (singular in the tracer's coordinates).
    lat = np.clip(lat, -89.5, 89.5)
    return lon, lat, r, kind


def open_field_map(output: "pfss.Output", width: int = 360, height: int = 180,
                   radius: float = 1.01) -> np.ndarray:
    """
    Where the field is open, in the texture convention (row 0 = north):
    +1 / -1 open with outward / inward Br, 0 closed.

    One field line per pixel centre, traced from just above the photosphere
    (16k lines take ~1.5 s). Open regions are the PFSS coronal holes, where
    the fast solar wind escapes; they are dark in EUV, which the hole filling
    (holefill.py) uses as guidance.
    """
    from .grids import car_pixel_centres
    lon, lat = car_pixel_centres(width, height)
    LON, LAT = np.meshgrid(lon, np.clip(lat, -89.5, 89.5))
    seeds = SkyCoord(LON.ravel() * u.deg, LAT.ravel() * u.deg, radius * u.R_sun,
                     frame=output.coordinate_frame)
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        flines = PerformanceTracer(step_size=1).trace(seeds, output)
    return np.array([fl.polarity for fl in flines], dtype=np.int8).reshape(height, width)


def trace(output: "pfss.Output", br_map, cfg) -> dict:
    """
    Trace field lines and pack them into flat arrays for export.

    Returns
      points  (N, 3) float32  Carrington-Cartesian, units R_sun
      offsets (L+1,) int32    line l = points[offsets[l]:offsets[l+1]]
      bmag    (N,)   float32  |B| in Gauss at every point
      polarity(L,)   int8     0 closed, +1/-1 open with outward/inward Br at the photosphere
      seed_kind (L,) int8     SEED_* constant of the seed that produced the line
    """
    rss = output.grid.rss
    lon, lat, r, seed_kind = make_seeds(br_map, cfg, rss)
    seeds = SkyCoord(lon * u.deg, lat * u.deg, r * u.R_sun, frame=output.coordinate_frame)

    tracer = PerformanceTracer(step_size=cfg.step_size)
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        flines = tracer.trace(seeds, output)

    pts, offs, pol, kinds = [], [0], [], []
    for fl, k in zip(flines, seed_kind):
        if len(fl) < cfg.min_points:
            continue
        c = fl.coords
        xyz = np.stack([c.cartesian.x, c.cartesian.y, c.cartesian.z], axis=-1).to_value(u.R_sun)
        pts.append(xyz)
        offs.append(offs[-1] + len(xyz))
        pol.append(int(fl.polarity))
        kinds.append(k)

    points = np.concatenate(pts).astype(np.float32)
    bmag = np.linalg.norm(sample_b(output, points.astype(float)), axis=1).astype(np.float32)
    return {
        "points": points,
        "offsets": np.asarray(offs, dtype=np.int32),
        "bmag": bmag,
        "polarity": np.asarray(pol, dtype=np.int8),
        "seed_kind": np.asarray(kinds, dtype=np.int8),
    }
