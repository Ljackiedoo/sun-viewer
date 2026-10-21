"""
Function 1 of the project: SDO/AIA images -> full-sun Carrington texture.

An AIA image only shows the Earth-facing hemisphere, so we build a composite
(optionally with STEREO-A/EUVI at the snapshot time as a second observer, see
stereo.py):
  1. the image nearest the snapshot time and progressively older images
     (closest in time first; with cfg.fill_future also later ones) are all
     sampled onto the Carrington grid, using only pixels each image sees well
     (mu = cos(heliocentric angle) >= cfg.mu_min),
  2. each image is divided by its instrument's centre-to-limb profile I(mu)/I(1),
     so every pixel is in "seen face-on" units (EUV is limb brightened: the
     same patch is brighter near the limb). Without this, matching gains on
     overlaps compares the newer images' low-mu edge with the older image's
     higher-mu view, and the bias compounds along the chain of images,
  3. overlapping images are blended with weight mu**p * exp(-|age| / tau), so
     face-on and recent views dominate and there are no hard seams; each image
     is first scaled (gain matched) to its neighbour in time (on the same
     side of the snapshot). Matching against the blend instead is biased:
     the blend averages slightly misaligned images, and for skewed
     (log-normal like) EUV brightness that raises its median, so every match
     comes out a few percent high and the error compounds along the chain.
     The snapshot image is laid on top, opaque where it sees well and fading
     out towards mu_min, so the near side is the snapshot's data,
  4. optionally, other images are rotated to the snapshot time with
     differential rotation (sunpy.coordinates.propagate_with_solar_surface).
Every output pixel also records the AGE of its data: |time from the snapshot|
in days, weighted the same way as the data. It is unsigned on purpose: with
future images, +13 d and -13 d data meet on the far side, and a signed mean
would read "0 days" there. Signed ages are in each source's "age_days".

Checks: python -m pytest checks/test_phase3_euv.py            (offline)
        python -m pytest checks/test_phase3_euv.py --network  (downloads ~40 MB once)
"""
from contextlib import nullcontext
from datetime import datetime, timedelta, timezone
import warnings

import astropy.units as u
import numpy as np
import sunpy.map
from astropy.coordinates import SkyCoord
from scipy.ndimage import map_coordinates
from sunpy.coordinates import Heliocentric, HeliographicCarrington, propagate_with_solar_surface

from .fetch import DataNotFound, fetch_aia
from .grids import car_pixel_centres
from .progress import warn
from .solo import FIRST_DATA as SOLO_FIRST_DATA
from .solo import fetch_eui, load_eui
from .stereo import fetch_euvi, load_euvi

# Fill images are taken on a fixed absolute time grid so that consecutive
# snapshots reuse the same cached downloads.
FILL_EPOCH = datetime(2010, 5, 1)

# Blending of overlapping images: weight = mu**BLEND_MU_POWER * exp(-|age| / BLEND_AGE_SCALE_DAYS).
BLEND_MU_POWER = 3.0
BLEND_AGE_SCALE_DAYS = 5.0
# The snapshot image covers the blend completely where mu >= this, fading to 0 at cfg.mu_min.
SNAPSHOT_OPAQUE_MU = 0.5
# Fewer overlapping pixels than this and an AIA image keeps gain 1 (a STEREO image is dropped).
GAIN_MIN_OVERLAP = 1000
# Gains are measured only where both images see the surface at least this
# face-on, so residual limb effects don't bias them.
GAIN_MATCH_MIN_MU = 0.5
# Height (R_sun) at which each channel is sampled, roughly its typical emission
# height. Measured by cross-correlating AIA and STEREO-A/EUVI in their overlap
# (2017-09-06, 2019-10-06): the best-fit shift between them changes sign at
# ~1.01 (171, 193: ~7 Mm, quiet corona) and ~1.005 (304, He II transition region).
EMISSION_RADIUS = {94: 1.01, 131: 1.01, 171: 1.01, 193: 1.01, 211: 1.01, 335: 1.01, 304: 1.005}
# Images closer together than this share one geometry (the AIA channels are seconds apart).
SAME_GEOMETRY_MINUTES = 5.0
# Centre-to-limb profile: median brightness in mu bins of this width; bins with
# fewer pixels than CLV_MIN_PIXELS are skipped (interpolated over).
CLV_BIN_WIDTH = 0.05
CLV_MIN_PIXELS = 200
# Future fill images are only used once the newest is at least this old
# (AIA synoptic files appear with some delay).
FUTURE_LATENCY_DAYS = 1.0
# STEREO-A and SDO are typically 80-130 deg apart, so their mu >= 0.5 caps
# (60 deg radius) may not overlap; match their gains on mu >= this instead.
# The centre-to-limb correction keeps that unbiased.
CROSS_MATCH_MIN_MU = 0.3


def fill_times(t: datetime, cadence_days: float, span_days: float) -> list[datetime]:
   """
   Times of the older "fill" images for a snapshot at time `t`.

   Rules (the checks test exactly these):
   * times lie on the grid FILL_EPOCH + k * cadence (k integer),
   * the newest is the last grid time <= t, then going back in steps of
      `cadence_days`, int(span_days / cadence_days) + 1 grid times in total,
   * drop any grid time within 6 hours of t (the main image covers it),
   * newest first.
   """
   step = timedelta(days=cadence_days)
   first = FILL_EPOCH + ((t - FILL_EPOCH) // step) * step
   n = int(span_days / cadence_days) + 1
   times = [first - i * step for i in range(n)]
   return [time for time in times if abs((t - time).total_seconds()) > 6 * 3600]


def future_fill_times(t: datetime, cadence_days: float, span_days: float) -> list[datetime]:
   """Mirror image of fill_times: grid times after `t`, oldest (closest to t) first."""
   step = timedelta(days=cadence_days)
   first = FILL_EPOCH + ((t - FILL_EPOCH) // step + 1) * step     # first grid time > t
   n = int(span_days / cadence_days) + 1
   times = [first + i * step for i in range(n)]
   return [time for time in times if abs((time - t).total_seconds()) > 6 * 3600]


def image_times(t: datetime, cfg, now: datetime | None = None) -> list[datetime]:
   """
   The snapshot time, then the fill times, closest to `t` first.

   With cfg.fill_future, half the span goes each way, but only if every future
   image already exists (the newest one at least FUTURE_LATENCY_DAYS before
   `now`); otherwise past only, so a recent snapshot never loses coverage.
   """
   if cfg.fill_future:
      # Half a rotation each way, plus one cadence so the two sides overlap on the far side.
      half = cfg.fill_span_days / 2 + cfg.fill_cadence_days
      future = future_fill_times(t, cfg.fill_cadence_days, half)
      now = now or datetime.now(timezone.utc).replace(tzinfo=None)
      if future and future[-1] + timedelta(days=FUTURE_LATENCY_DAYS) <= now:
         fills = fill_times(t, cfg.fill_cadence_days, half) + future
         return [t] + sorted(fills, key=lambda x: abs((x - t).total_seconds()))
   return [t] + fill_times(t, cfg.fill_cadence_days, cfg.fill_span_days)


def load_aia(path) -> sunpy.map.GenericMap:
   """Load an AIA FITS file and return a Map with data in DN/s (divide by EXPTIME)."""
   with warnings.catch_warnings():
      warnings.simplefilter("ignore")
      m = sunpy.map.Map(path)
   exptime = float(m.meta.get("exptime", 1.0)) or 1.0
   return sunpy.map.Map(np.asarray(m.data, dtype=np.float32) / exptime, m.meta)


class _Sampler:
   """
   The output grid as seen by one observer at one time: sky position and mu.

   The coordinate transforms are the expensive part and depend only on the
   observer, time and sampling radius, not the wavelength, so one sampler is
   reused for all channels with the same radius taken within a few minutes of
   each other.

   `radius` (R_sun) is the height the emission is mapped to. EUV lines form
   above the photosphere; projecting them onto r = 1 shifts every feature away
   from the observer's disc centre by ~h tan(theta), so two observers (or one
   observer days apart) disagree by up to a few degrees near their limbs.
   """

   def __init__(self, ref_map, target_time, width, height, diffrot, radius=1.0):
      lon, lat = car_pixel_centres(width, height)
      LON, LAT = np.meshgrid(lon, lat)                                # both (H, W)
      frame = HeliographicCarrington(obstime=target_time, observer="earth")
      surf = SkyCoord(LON * u.deg, LAT * u.deg, radius * u.R_sun, frame=frame)
      ctx = propagate_with_solar_surface() if diffrot else nullcontext()
      with ctx, warnings.catch_warnings():
         warnings.simplefilter("ignore")
         hcc = surf.transform_to(Heliocentric(observer=ref_map.observer_coordinate,
                                              obstime=ref_map.date))
         hpc = surf.transform_to(ref_map.coordinate_frame)
      self.mu = (hcc.z / (radius * u.R_sun)).to_value(u.one)       # cos(angle to local vertical)
      self.tx, self.ty = hpc.Tx, hpc.Ty
      self.date = ref_map.date
      self.radius = radius

   def sample(self, m):
      """Brightness of `m` on the output grid; NaN off the image and on the far side."""
      # Reuse the sky coordinates, not pixel positions: each channel has its own
      # pointing and plate scale, and world -> pixel through the WCS is cheap.
      ux, uy = m.wcs.wcs.cunit[0], m.wcs.wcs.cunit[1]
      px, py = m.wcs.world_to_pixel_values(self.tx.to_value(ux), self.ty.to_value(uy))
      vals = map_coordinates(np.asarray(m.data, dtype=float), [py, px],
                             order=1, mode="constant", cval=np.nan)
      vals[self.mu <= 0] = np.nan
      return vals


def _clv_profile(vals, mu, ok, mu_min):
   """
   Centre-to-limb profile of one image as (mu_nodes, I(mu) / I(1)), for np.interp.

   The median per mu bin is robust against the few active regions in a bin.
   """
   edges = np.arange(mu_min, 1.0 + 1e-9, CLV_BIN_WIDTH)
   nodes, levels = [], []
   for lo, hi in zip(edges, edges[1:]):
      sel = ok & (mu >= lo) & (mu < hi) & (vals > 0)
      if sel.sum() >= CLV_MIN_PIXELS:
         nodes.append(0.5 * (lo + hi))
         levels.append(np.median(vals[sel]))
   if len(nodes) < 2:
      return np.array([0.0, 1.0]), np.array([1.0, 1.0])
   levels = np.asarray(levels)
   return np.asarray(nodes), levels / levels[-1]


def _match_gain(ref, vals, mu, min_mu):
   """
   Scale that makes `vals` agree with `ref` (a reference image, already scaled,
   NaN where unusable) where both see the surface with mu >= min_mu. None if
   they overlap on fewer than GAIN_MIN_OVERLAP pixels.
   """
   ref_vals, ref_mu = ref
   overlap = (mu >= min_mu) & (ref_mu >= min_mu) & (vals > 0) & (ref_vals > 0)   # False where NaN
   if overlap.sum() < GAIN_MIN_OVERLAP:
      return None
   # Median of the ratio: robust against regions that evolved between the two images.
   g = float(np.median(ref_vals[overlap] / vals[overlap]))
   return g if np.isfinite(g) and g > 0 else None


def _add_image(a, inst, m, path, sampler, target, cfg):
   """
   Blend one image `m` of instrument `inst` ("AIA" or "EUVI-A") into the
   accumulator `a` of its wavelength. Returns False if it was not used.
   """
   vals = sampler.sample(m)
   ok = (sampler.mu >= cfg.mu_min) & np.isfinite(vals)
   if not ok.any():
      return False

   # Each instrument has its own centre-to-limb profile (different passbands).
   if inst not in a["clv"]:
      a["clv"][inst] = _clv_profile(vals, sampler.mu, ok, cfg.mu_min)
   vals = vals / np.interp(sampler.mu, *a["clv"][inst])               # -> face-on units
   age_days = float((target - m.date.to_datetime(timezone.utc)).total_seconds() / 86400)
   side = 1 if age_days >= 0 else -1

   if inst != "AIA":
      # Another observer at the snapshot time: match it to the AIA snapshot
      # directly (no evolution in between), or drop it: without overlap its
      # gain is unknown, and EUVI DN/s differ from AIA DN/s by a large factor.
      ref = a["snapshot"]
      gain = None if ref is None else _match_gain(ref, vals, sampler.mu, CROSS_MATCH_MIN_MU)
      if gain is None and inst == "EUI-FSI" and ref is not None:
         # Solar Orbiter is often far from the Sun-Earth line, so its view may
         # not overlap the AIA snapshot at all. Both are in face-on units (CLV
         # divided out), so the median brightness of what each sees well is a
         # usable, if rougher, calibration.
         mine = vals[(sampler.mu >= CROSS_MATCH_MIN_MU) & (vals > 0)]
         theirs = ref[0][(ref[1] >= CROSS_MATCH_MIN_MU) & (ref[0] > 0)]
         if mine.size > GAIN_MIN_OVERLAP and theirs.size > GAIN_MIN_OVERLAP:
            gain = float(np.median(theirs) / np.median(mine))
            warn(f"{inst} {path.name}: no overlap with the AIA snapshot, gain from medians ({gain:.3g})")
      if gain is None:
         warn(f"{inst} {path.name}: no usable overlap with the AIA snapshot, skipped")
         return False
   else:
      ref = a["prev"].get(side)
      gain = 1.0 if ref is None else _match_gain(ref, vals, sampler.mu, GAIN_MATCH_MIN_MU) or 1.0
   scaled = np.where(ok, gain * vals, np.nan)
   if inst == "AIA" and ref is None:          # the snapshot: reference for both sides
      a["snapshot"] = (scaled, sampler.mu)
      a["prev"] = {1: a["snapshot"], -1: a["snapshot"]}
      x = np.clip((sampler.mu - cfg.mu_min) / (SNAPSHOT_OPAQUE_MU - cfg.mu_min), 0, 1)
      alpha = np.where(ok, x * x * (3 - 2 * x), 0.0)                  # smoothstep
      a["top"] = (np.where(ok, vals, 0.0), alpha, abs(age_days))
   elif inst == "AIA":
      a["prev"][side] = (scaled, sampler.mu)

   w = np.where(ok, np.clip(sampler.mu, 0, None) ** BLEND_MU_POWER, 0.0)
   w *= np.exp(-abs(age_days) / BLEND_AGE_SCALE_DAYS)
   a["num"] += w * np.where(ok, scaled, 0.0)
   a["den"] += w
   a["age"] += w * abs(age_days)
   a["sources"].append({"instrument": inst, "file": path.name, "time": m.date.isot,
                        "age_days": round(age_days, 3),
                        "coverage": round(float(ok.mean()), 4),
                        "gain": round(gain, 4)})
   return True


def build_composite(t: datetime, cfg, cache_dir, report=None) -> dict:
   """
   Carrington composites for all wavelengths in cfg.wavelengths.

   Returns {wavelength: {"data": (H, W) float32 DN/s, NaN = no data,
                        "age":  (H, W) float32 |days from t|, NaN = no data,
                        "sources": [{"instrument", "file", "time", "age_days",
                                     "coverage", "gain"}, ...]}}
   in the texture convention of grids.py, with W, H = cfg.width, cfg.height.
   `report(fraction, message)`, if given, is called to report progress.

   Every image is divided by its instrument's centre-to-limb profile (from
   its first image), then contributes where mu >= cfg.mu_min, with weight
   mu**BLEND_MU_POWER * exp(-|age| / BLEND_AGE_SCALE_DAYS). AIA images are
   visited closest in time first and each is gain matched to its neighbour in
   time, so the AIA snapshot sets the brightness scale. With cfg.stereo_a, the
   STEREO-A/EUVI image nearest `t` is gain matched to the AIA snapshot. The AIA
   snapshot is then laid over the blend with opacity rising smoothly from 0 at
   cfg.mu_min to 1 at SNAPSHOT_OPAQUE_MU. "age" is combined the same way as the
   data; "coverage" is the fraction of the grid an image contributes to.
   """
   W, H = cfg.width, cfg.height
   times = image_times(t, cfg)
   target = t.replace(tzinfo=timezone.utc)
   # Running weighted sums per wavelength: sum(w * gain * vals), sum(w), sum(w * age)
   # "top": the AIA snapshot layer (vals, opacity, age).
   # "clv": {instrument: (mu_nodes, I(mu) / I(1))} from its first image.
   # "snapshot", "prev": (gain * vals, mu) of the AIA snapshot, and of the last
   # AIA image visited on each side of it (+1 before, -1 after), the
   # references for the next images' gains.
   acc = {wl: {"num": np.zeros((H, W)), "den": np.zeros((H, W)), "age": np.zeros((H, W)),
               "top": None, "clv": {}, "snapshot": None, "prev": {}, "sources": []}
          for wl in cfg.wavelengths}

   # (instrument, time, fetch, load) in visiting order: STEREO-A right after the
   # AIA snapshot, so it is matched to it before anything else is added.
   jobs = [("AIA", tk, lambda tk, wl: fetch_aia(tk, wl, cache_dir, cfg.search_window_minutes),
            load_aia) for tk in times]
   if cfg.stereo_a:
      jobs.insert(1, ("EUVI-A", t,
                      lambda tk, wl: fetch_euvi(tk, wl, cache_dir, cfg.stereo_window_minutes),
                      load_euvi))
   if cfg.solar_orbiter and t >= SOLO_FIRST_DATA:
      jobs.insert(1, ("EUI-FSI", t,
                      lambda tk, wl: fetch_eui(tk, wl, cache_dir, cfg.solo_window_minutes),
                      load_eui))

   for n, (inst, tk, fetch, load) in enumerate(jobs):
      if report:
         report(n / len(jobs), f"EUV {inst} {tk:%Y-%m-%d %H:%M} ({n + 1}/{len(jobs)})")
      samplers = {}                                 # radius -> _Sampler
      for wl in cfg.wavelengths:
         try:
            path = fetch(tk, wl)
         except DataNotFound as exc:
            warn(str(exc))
            continue
         m = load(path)
         radius = EMISSION_RADIUS.get(wl, 1.0)
         sampler = samplers.get(radius)
         if sampler is None or abs((m.date - sampler.date).to_value(u.min)) > SAME_GEOMETRY_MINUTES:
            sampler = samplers[radius] = _Sampler(m, target, W, H, cfg.differential_rotation, radius)
         _add_image(acc[wl], inst, m, path, sampler, target, cfg)

   result = {}
   for wl, a in acc.items():
      seen = a["den"] > 0
      data = np.full((H, W), np.nan, np.float32)
      age = np.full((H, W), np.nan, np.float32)
      data[seen] = a["num"][seen] / a["den"][seen]
      age[seen] = a["age"][seen] / a["den"][seen]
      if a["top"] is not None:
         top_vals, alpha, top_age = a["top"]
         data[seen] = (alpha * top_vals + (1 - alpha) * data)[seen]
         age[seen] = (alpha * top_age + (1 - alpha) * age)[seen]
      result[wl] = {"data": data, "age": age, "sources": a["sources"]}
   if report:
      report(1.0, "EUV composites done")
   return result
