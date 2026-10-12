"""
Function 1 of the project: SDO/AIA images -> full-sun Carrington texture.

An AIA image only shows the Earth-facing hemisphere. For a full sphere we
build a Carrington composite:

1. The image closest to the snapshot time fills everything it sees well
   (mu = cos(heliocentric angle) >= mu_min).
2. Remaining pixels are filled from progressively older images (one every
   `fill_cadence_days`, back over ~one rotation), most recent first.
3. Older images are optionally rotated forward to the snapshot time with
   differential rotation, so active regions line up instead of smearing.

Each output pixel also records the *age* of the data (days before the
snapshot) so the viewer can show how "live" every part of the sphere is.
"""
import warnings
from contextlib import nullcontext
from datetime import datetime, timedelta, timezone

import astropy.units as u
import numpy as np
import sunpy.map
from astropy.coordinates import SkyCoord
from scipy.ndimage import map_coordinates
from sunpy.coordinates import (HeliographicCarrington, Heliocentric,
                               propagate_with_solar_surface)

from .fetch import DataNotFound, fetch_aia
from .grids import car_pixel_centres
from .progress import warn

# Fill images are taken on a fixed absolute time grid so consecutive snapshots
# reuse the same (cached) downloads.
_FILL_EPOCH = datetime(2010, 5, 1)


def fill_times(t: datetime, cadence_days: float, span_days: float) -> list[datetime]:
    step = timedelta(days=cadence_days)
    k0 = int((t - _FILL_EPOCH) / step)
    first = _FILL_EPOCH + k0 * step
    out = []
    n = int(span_days / cadence_days) + 1
    for k in range(n):
        tk = first - k * step
        if abs((t - tk).total_seconds()) > 6 * 3600:   # the main image covers this
            out.append(tk)
    return out


def load_aia(path) -> sunpy.map.GenericMap:
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        m = sunpy.map.Map(path)
    exptime = float(m.meta.get("exptime", 1.0)) or 1.0
    return sunpy.map.Map(np.asarray(m.data, dtype=np.float32) / exptime, m.meta)   # DN/s


class _Sampler:
    """
    Precomputes, for one observer/time, where each Carrington texture pixel
    lands in the image and its mu. Reused across wavelengths taken at
    (almost) the same moment, since the geometry is identical.
    """

    def __init__(self, ref_map, target_time, width, height, diffrot: bool):
        lon, lat = car_pixel_centres(width, height)
        LON, LAT = np.meshgrid(lon, lat)
        frame = HeliographicCarrington(obstime=target_time, observer="earth")
        surf = SkyCoord(LON * u.deg, LAT * u.deg, 1 * u.R_sun, frame=frame)
        ctx = propagate_with_solar_surface() if diffrot else nullcontext()
        with ctx, warnings.catch_warnings():
            warnings.simplefilter("ignore")
            hcc = surf.transform_to(Heliocentric(observer=ref_map.observer_coordinate,
                                                 obstime=ref_map.date))
            hpc = surf.transform_to(ref_map.coordinate_frame)
        # Heliocentric z points from Sun centre to the observer.
        self.mu = (hcc.z / (1 * u.R_sun)).to_value(u.one)
        px, py = ref_map.wcs.world_to_pixel(hpc)
        self.px, self.py = np.asarray(px), np.asarray(py)
        self.date = ref_map.date

    def sample(self, m) -> np.ndarray:
        vals = map_coordinates(np.asarray(m.data, dtype=float), [self.py, self.px],
                               order=1, mode="constant", cval=np.nan)
        vals[self.mu <= 0] = np.nan
        return vals


def build_composite(t: datetime, cfg, cache_dir, report=None) -> dict:
    """
    Build Carrington composites for all configured wavelengths.

    Returns {wavelength: {"data": (H, W) DN/s, "age": (H, W) days,
                          "sources": [ {file, time, age_days}, ... ]}}
    in the texture convention (row 0 = north, column 0 = lon 0).
    """
    W, H = cfg.width, cfg.height
    times = [t] + fill_times(t, cfg.fill_cadence_days, cfg.fill_span_days)
    target = t.replace(tzinfo=timezone.utc)
    result = {wl: {"data": np.full((H, W), np.nan, np.float32),
                   "age": np.full((H, W), np.nan, np.float32),
                   "sources": []} for wl in cfg.wavelengths}

    for n, tk in enumerate(times):
        if report:
            report(n / len(times), f"EUV {tk:%Y-%m-%d %H:%M} ({n + 1}/{len(times)})")
        sampler = None
        for wl in cfg.wavelengths:
            out = result[wl]
            if not np.isnan(out["data"]).any():
                continue
            try:
                path = fetch_aia(tk, wl, cache_dir, cfg.search_window_minutes)
            except DataNotFound as exc:
                warn(str(exc))
                continue
            m = load_aia(path)
            if sampler is None or abs((m.date - sampler.date).to_value(u.min)) > 5:
                sampler = _Sampler(m, target, W, H, cfg.differential_rotation)
            vals = sampler.sample(m)
            use = np.isnan(out["data"]) & (sampler.mu >= cfg.mu_min) & np.isfinite(vals)
            if not use.any():
                continue
            age_days = float((target - m.date.to_datetime(timezone.utc)).total_seconds() / 86400.0)
            out["data"][use] = vals[use]
            out["age"][use] = age_days
            out["sources"].append({"file": path.name, "time": m.date.isot,
                                   "age_days": round(age_days, 3),
                                   "coverage": round(float(use.mean()), 4)})
    if report:
        report(1.0, "EUV composites done")
    return result
