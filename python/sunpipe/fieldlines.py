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
    (360 x 180 = 64 800 lines, ~5 s). Open regions are the PFSS coronal holes, where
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


def clean_line(xyz: np.ndarray, spacing: float = 0.01, foot_r: float = 1.006) -> np.ndarray:
    """
    Tidy a traced polyline for display. Near the photosphere the tracer can
    crawl: hundreds of steps of ~1e-5 R_sun with tiny jumps in between, and
    occasionally the line doubles back. Rendered as ribbons those show up as
    kinks, notches and over-bright patches. Steps:
      1. keep a point only if it is >= 0.4 * spacing from the last kept one,
      2. trim crawling ends: start/stop where the line rises above `foot_r`
         (keeping one point below it, so footpoints still touch the surface),
      3. remove spikes (turns of more than 60 deg between steps),
      4. light 1-2-1 smoothing, then resample evenly every `spacing` R_sun.
    """
    if len(xyz) < 4:
        return xyz
    # One point per 0.4 * spacing of arc length (collapses crawling steps).
    arc = np.concatenate([[0.0], np.cumsum(np.linalg.norm(np.diff(xyz, axis=0), axis=1))])
    _, first = np.unique(np.floor(arc / (0.4 * spacing)), return_index=True)
    p = xyz[np.union1d(first, [len(xyz) - 1])]
    r = np.linalg.norm(p, axis=1)
    up = np.flatnonzero(r >= foot_r)
    if len(up) >= 2:
        p = p[max(up[0] - 1, 0):min(up[-1] + 2, len(p))]
    for _ in range(4):                       # spikes: a point where the line turns back
        if len(p) < 4:
            break
        d = np.diff(p, axis=0)
        d /= np.linalg.norm(d, axis=1)[:, None] + 1e-12
        cos_turn = np.sum(d[1:] * d[:-1], axis=1)
        spike = np.concatenate([[False], cos_turn < 0.5, [False]])
        if not spike.any():
            break
        p = p[~spike]
    if len(p) < 3:
        return p
    for _ in range(2):                       # 1-2-1 smoothing, ends fixed
        p[1:-1] = 0.25 * p[:-2] + 0.5 * p[1:-1] + 0.25 * p[2:]
    s = np.concatenate([[0.0], np.cumsum(np.linalg.norm(np.diff(p, axis=0), axis=1))])
    if s[-1] < 2 * spacing:
        return p
    t = np.linspace(0.0, s[-1], max(int(round(s[-1] / spacing)) + 1, 2))
    return np.stack([np.interp(t, s, p[:, k]) for k in range(3)], axis=-1)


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
        # The solver's own Cartesian points: with the map rolled to start at
        # lon 0 (magnetogram.py) they are Carrington-Cartesian in R_sun, and
        # skipping one SkyCoord per line saves ~15 s per snapshot.
        # (validate_snapshot.py checks lines against the B grid.)
        xyz = clean_line(np.stack([fl._x, fl._y, fl._z], axis=-1))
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
