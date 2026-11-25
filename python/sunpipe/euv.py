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
import threading
import warnings

import astropy.units as u
import numpy as np
import sunpy.map
from astropy.coordinates import SkyCoord
from concurrent.futures import ThreadPoolExecutor
from scipy.ndimage import distance_transform_edt, gaussian_filter, map_coordinates
from sunpy.coordinates import Heliocentric, HeliographicCarrington, propagate_with_solar_surface

from .fetch import DataNotFound, fetch_aia, fetch_aia_full, prefetch_aia_full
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
# Solar Orbiter only fills the hole the AIA blend leaves (the far pole). Its
# brightness is matched to the blend in a ring this wide just outside the
# hole, and it fades in over the inner part of that ring, so no seam shows.
POLE_MATCH_RING_DEG = 5.0
POLE_FEATHER_DEG = 3.0
# Geometry (sky position, mu) is smooth, so it is computed on a grid this many
# times coarser in each direction and interpolated (16x fewer coordinate
# transforms; interpolation error ~0.02 arcsec against 2.4 arcsec pixels).
GEOMETRY_STEP = 4
# Two-band blending (Burt & Adelson 1983, as in panorama stitching), in log
# brightness: the coarse band (Gaussian sigma below, in pixels of a 1024-wide
# map) is averaged with the blend weights, so there are no seams; the fine band
# uses weights**DETAIL_SHARPNESS, i.e. it comes almost only from the single best
# view of each pixel. Quiet-Sun detail changes within hours, so averaging two
# views taken days apart blurs it: with plain averaging the far side kept only
# ~40-50 % of the near side's fine-detail contrast and looked flat; with this,
# 79 % (171 A) and 105 % (304 A) on quiet Sun, 2017-09-06.
BLEND_LOWPASS_SIGMA = 6.0
DETAIL_SHARPNESS = 30.0
# Downloads run in parallel; so does the per-image preparation.
FETCH_WORKERS = 8
PREPARE_WORKERS = 4
# sunpy's propagate_with_solar_surface() (and the transform_with_sun_center()
# inside it) switch differential rotation on through a module-global flag. With
# several worker threads, one thread leaving the context switched it off while
# another was still transforming, so random images were mapped without
# differential rotation (features off by degrees at high latitudes) and two
# builds of the same date differed. Only one thread transforms at a time; the
# rest of the preparation (loading, sampling, filtering) stays parallel.
_TRANSFORM_LOCK = threading.Lock()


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
      # Coarse grid: every GEOMETRY_STEP-th row/column, plus the last row and a
      # wrap-around column so interpolation covers the whole map.
      rows = np.unique(np.r_[0:height:GEOMETRY_STEP, height - 1])
      cols = np.r_[0:width:GEOMETRY_STEP]
      lon_c = np.append(lon[cols], lon[cols[0]] + 360.0)
      LON, LAT = np.meshgrid(lon_c, lat[rows])
      frame = HeliographicCarrington(obstime=target_time, observer="earth")
      surf = SkyCoord(LON * u.deg, LAT * u.deg, radius * u.R_sun, frame=frame)
      ctx = propagate_with_solar_surface() if diffrot else nullcontext()
      with _TRANSFORM_LOCK, ctx, warnings.catch_warnings():
         warnings.simplefilter("ignore")
         hcc = surf.transform_to(Heliocentric(observer=ref_map.observer_coordinate,
                                              obstime=ref_map.date))
         hpc = surf.transform_to(ref_map.coordinate_frame)
      fr = np.interp(np.arange(height), rows, np.arange(len(rows)))
      fc = np.interp(np.arange(width), np.append(cols, width), np.arange(len(cols) + 1))
      R, C = np.meshgrid(fr, fc, indexing="ij")
      up = lambda a: map_coordinates(np.asarray(a, dtype=float), [R, C], order=1, mode="nearest")
      self.mu = up((hcc.z / (radius * u.R_sun)).to_value(u.one))   # cos(angle to local vertical)
      self.tx = up(hpc.Tx.to_value(u.arcsec)) * u.arcsec
      self.ty = up(hpc.Ty.to_value(u.arcsec)) * u.arcsec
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


def _masked_lowpass(L, valid, sigma):
   """Gaussian low-pass of L that ignores invalid pixels (normalised convolution)."""
   num = gaussian_filter(np.where(valid, L, 0.0), sigma, mode=("nearest", "wrap"))
   den = gaussian_filter(valid.astype(float), sigma, mode=("nearest", "wrap"))
   with np.errstate(invalid="ignore", divide="ignore"):
      return np.where(den > 1e-6, num / np.maximum(den, 1e-12), 0.0)


def _prepare_job(job, paths, target, W, H, cfg, profiles=None):
   """
   The expensive, independent part of using one observation time: load each
   wavelength, sample it onto the Carrington grid, divide out its own
   centre-to-limb profile and split log brightness into a coarse band. Runs in
   a worker thread (numpy/scipy release the GIL). Returns one dict per usable image.

   `profiles` maps (instrument, wavelength) to the centre-to-limb profile to
   divide out; each instrument uses the profile of its first image, so all its
   images are normalised the same way. Missing ones are measured here and
   returned in the image dict ("clv").
   """
   inst, tk, _fetch, load = job
   samplers = {}                                 # radius -> _Sampler
   out = []
   for wl, path in paths:
      m = load(path)
      radius = EMISSION_RADIUS.get(wl, 1.0)
      sampler = samplers.get(radius)
      if sampler is None or abs((m.date - sampler.date).to_value(u.min)) > SAME_GEOMETRY_MINUTES:
         sampler = samplers[radius] = _Sampler(m, target, W, H, cfg.differential_rotation, radius)
      vals = sampler.sample(m)
      mu = sampler.mu
      ok = (mu >= cfg.mu_min) & np.isfinite(vals)
      if not ok.any():
         continue
      prof = (profiles or {}).get((inst, wl))
      if prof is None:
         prof = _clv_profile(vals, mu, ok, cfg.mu_min)
      vals = vals / np.interp(mu, *prof)                              # -> face-on units
      good = ok & (vals > 0)
      L = np.log(np.where(good, vals, 1.0))
      low = _masked_lowpass(L, good, BLEND_LOWPASS_SIGMA * W / 1024.0)
      age_days = float((target - m.date.to_datetime(timezone.utc)).total_seconds() / 86400)
      out.append({"wl": wl, "inst": inst, "path": path, "time": m.date.isot, "age_days": age_days,
                  "clv": prof,
                  "vals": vals.astype(np.float32), "mu": mu.astype(np.float32), "ok": ok,
                  "good": good, "L": L.astype(np.float32), "low": low.astype(np.float32)})
   return out


def _add_image(a, img, cfg):
   """
   Blend one prepared image into the accumulator `a` of its wavelength, in
   visiting order: its gain is matched to the previous image on the same side
   of the snapshot in time (or, for another observer, to the AIA snapshot).
   Returns False if it was not used.
   """
   inst, vals, mu, ok, path = img["inst"], img["vals"], img["mu"], img["ok"], img["path"]
   age_days = img["age_days"]
   side = 1 if age_days >= 0 else -1

   if inst == "EUI-FSI":
      # Not blended: kept for the hole the blend leaves (_fill_from_pole_view).
      a["pole"] = img
      return True
   if inst != "AIA":
      # Another observer at the snapshot time: match it to the AIA snapshot
      # directly (no evolution in between), or drop it: without overlap its
      # gain is unknown, and EUVI DN/s differ from AIA DN/s by a large factor.
      ref = a["snapshot"]
      gain = None if ref is None else _match_gain(ref, vals, mu, CROSS_MATCH_MIN_MU)
      if gain is None:
         warn(f"{inst} {path.name}: no usable overlap with the AIA snapshot, skipped")
         return False
   else:
      ref = a["prev"].get(side)
      gain = 1.0 if ref is None else _match_gain(ref, vals, mu, GAIN_MATCH_MIN_MU) or 1.0
   scaled = np.where(ok, gain * vals, np.nan)
   if inst == "AIA" and ref is None:          # the snapshot: reference for both sides
      a["snapshot"] = (scaled, mu)
      a["prev"] = {1: a["snapshot"], -1: a["snapshot"]}
      x = np.clip((mu - cfg.mu_min) / (SNAPSHOT_OPAQUE_MU - cfg.mu_min), 0, 1)
      alpha = np.where(ok, x * x * (3 - 2 * x), 0.0)                  # smoothstep
      a["top"] = (np.where(ok, vals, 0.0), alpha, abs(age_days))
   elif inst == "AIA":
      a["prev"][side] = (scaled, mu)

   good = img["good"]
   log_gain = np.log(gain)
   w = np.where(good, np.clip(mu, 0, None).astype(float) ** BLEND_MU_POWER, 0.0)
   w *= np.exp(-abs(age_days) / BLEND_AGE_SCALE_DAYS)
   wd = w ** DETAIL_SHARPNESS
   a["lo"] += w * np.where(good, img["low"] + log_gain, 0.0)
   a["den"] += w
   a["hi"] += wd * np.where(good, img["L"] - img["low"], 0.0)
   a["hden"] += wd
   a["age"] += w * abs(age_days)
   a["sources"].append({"instrument": inst, "file": path.name, "time": img["time"],
                        "age_days": round(age_days, 3),
                        "coverage": round(float(ok.mean()), 4),
                        "gain": round(gain, 4)})
   return True


def _fill_from_pole_view(logd, age, seen, img, H):
   """
   Fill the texels the AIA blend left empty (the pole tilted away from Earth)
   from one extra view at the snapshot time (Solar Orbiter on its inclined
   orbit), and nothing else: blended in everywhere, its coarser image blurred
   the AIA detail. Its brightness is matched to the blend in a ring
   POLE_MATCH_RING_DEG wide just outside the hole, and it fades in over the
   inner POLE_FEATHER_DEG of that ring, so no seam shows. What it does not
   cover stays empty for holefill.py.

   `logd` (log brightness), `age` and `seen` are the finished blend; they are
   changed in place. Returns (texels filled, gain), or (0, None) if the view
   sees none of the hole or does not overlap the blend enough to match it.
   """
   usable = img["good"]
   fill = ~seen & usable
   if not fill.any():
      return 0, None
   px_per_deg = H / 180.0
   dist = distance_transform_edt(seen)           # seen texels: distance (px) to the nearest hole texel
   ring = seen & usable & (dist <= POLE_MATCH_RING_DEG * px_per_deg)
   if ring.sum() < GAIN_MIN_OVERLAP:
      warn(f"{img['inst']} {img['path'].name}: too little overlap around the hole "
           f"({int(ring.sum())} texels), not used")
      return 0, None
   L = np.log(np.where(usable, img["vals"], 1.0))
   log_gain = float(np.median(logd[ring] - L[ring]))   # in log brightness: robust ratio
   L += log_gain
   logd[fill] = L[fill]
   age[fill] = abs(img["age_days"])
   feather = seen & usable & (dist <= POLE_FEATHER_DEG * px_per_deg)
   w = 1.0 - dist[feather] / (POLE_FEATHER_DEG * px_per_deg)   # 1 at the hole's edge, 0 further out
   logd[feather] = (1.0 - w) * logd[feather] + w * L[feather]
   age[feather] = (1.0 - w) * age[feather] + w * abs(img["age_days"])
   seen |= fill
   return int(fill.sum()), float(np.exp(log_gain))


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
   cfg.mu_min to 1 at SNAPSHOT_OPAQUE_MU. With cfg.solar_orbiter (from
   cfg.solo_from), the Solar Orbiter image at `t` then covers what is still
   empty, the pole AIA cannot see (_fill_from_pole_view). "age" is combined the
   same way as the data; "coverage" is the fraction of the grid an image
   contributes to.
   """
   W, H = cfg.width, cfg.height
   times = image_times(t, cfg)
   target = t.replace(tzinfo=timezone.utc)
   # Running weighted sums per wavelength: sum(w * gain * vals), sum(w), sum(w * age)
   # "top": the AIA snapshot layer (vals, opacity, age).
   # "snapshot", "prev": (gain * vals, mu) of the AIA snapshot, and of the last
   # AIA image visited on each side of it (+1 before, -1 after), the
   # references for the next images' gains.
   acc = {wl: {"lo": np.zeros((H, W)), "den": np.zeros((H, W)), "hi": np.zeros((H, W)),
               "hden": np.zeros((H, W)), "age": np.zeros((H, W)),
               "top": None, "clv": {}, "snapshot": None, "prev": {}, "sources": [], "pole": None}
          for wl in cfg.wavelengths}

   # (instrument, time, fetch, load) in visiting order: STEREO-A right after the
   # AIA snapshot, so it is matched to it before anything else is added
   # (Solar Orbiter is only set aside there, its place does not matter).
   jobs = [("AIA", tk, lambda tk, wl: fetch_aia(tk, wl, cache_dir, cfg.search_window_minutes),
            load_aia) for tk in times]
   if cfg.hires:
      # Full-resolution AIA (4096^2, VSO) for the snapshot itself; the far side
      # keeps the 1024^2 synoptic images. Fetched here, on the main thread
      # (Fido cannot run in worker threads); falls back to the synoptic image.
      if report:
         report(0.0, "downloading full-resolution AIA images")
      try:
         prefetch_aia_full(t, cfg.wavelengths, cache_dir)
      except Exception as exc:                      # network trouble: fall back below
         warn(f"full-resolution AIA download failed: {exc}")
      def snapshot_image(tk, wl):
         try:
            return fetch_aia_full(tk, wl, cache_dir)
         except DataNotFound as exc:
            warn(f"{exc}; using the synoptic image instead")
            return fetch_aia(tk, wl, cache_dir, cfg.search_window_minutes)
      jobs[0] = ("AIA", t, snapshot_image, load_aia)
   if cfg.stereo_a:
      jobs.insert(1, ("EUVI-A", t,
                      lambda tk, wl: fetch_euvi(tk, wl, cache_dir, cfg.stereo_window_minutes),
                      load_euvi))
   if cfg.solar_orbiter and t >= max(SOLO_FIRST_DATA, cfg.solo_from):
      jobs.insert(1, ("EUI-FSI", t,
                      lambda tk, wl: fetch_eui(tk, wl, cache_dir, cfg.solo_window_minutes),
                      load_eui))

   # Download everything first, in parallel (each file is fetched independently).
   if report:
      report(0.0, f"downloading {len(jobs) * len(cfg.wavelengths)} images")
   def get(job, wl):
      try:
         return job[2](job[1], wl)
      except DataNotFound as exc:
         return exc
      except Exception as exc:
         # Extra observers (STEREO, Solar Orbiter) are optional: a server that is
         # down only drops them. Without AIA there is no composite: fail loudly.
         if job[0] == "AIA":
            raise
         return DataNotFound(f"{job[0]} {wl}: {exc}")
   with ThreadPoolExecutor(FETCH_WORKERS) as pool:
      futures = {(n, wl): pool.submit(get, job, wl) for n, job in enumerate(jobs) for wl in cfg.wavelengths}
   fetched = {k: f.result() for k, f in futures.items()}

   def paths_of(k):
      return [(wl, fetched[(k, wl)]) for wl in cfg.wavelengths
              if not isinstance(fetched[(k, wl)], DataNotFound)]

   # The first image of each instrument fixes its centre-to-limb profiles.
   first = {}
   for k, job in enumerate(jobs):
      first.setdefault(job[0], k)
   prepared = {}
   profiles = {}
   for inst, k in first.items():
      prepared[k] = _prepare_job(jobs[k], paths_of(k), target, W, H, cfg)
      for img in prepared[k]:
         profiles[(inst, img["wl"])] = img["clv"]

   # The rest in parallel (a few observation times ahead, to bound memory),
   # blended strictly in visiting order (gains chain in time).
   lookahead = PREPARE_WORKERS + 1
   with ThreadPoolExecutor(PREPARE_WORKERS) as pool:
      for n, job in enumerate(jobs):
         for k in range(n, min(n + lookahead, len(jobs))):
            if k not in prepared:
               prepared[k] = pool.submit(_prepare_job, jobs[k], paths_of(k), target, W, H, cfg, profiles)
         if report:
            report(0.2 + 0.8 * n / len(jobs), f"EUV {job[0]} {job[1]:%Y-%m-%d %H:%M} ({n + 1}/{len(jobs)})")
         for wl in cfg.wavelengths:
            if isinstance(fetched[(n, wl)], DataNotFound):
               warn(str(fetched[(n, wl)]))
         items = prepared.pop(n)
         for img in (items if isinstance(items, list) else items.result()):
            _add_image(acc[img["wl"]], img, cfg)

   result = {}
   for wl, a in acc.items():
      seen = a["den"] > 0
      data = np.full((H, W), np.nan, np.float32)
      age = np.full((H, W), np.nan, np.float32)
      logd = np.zeros((H, W))
      logd[seen] = a["lo"][seen] / a["den"][seen] + a["hi"][seen] / np.maximum(a["hden"][seen], 1e-300)
      age[seen] = a["age"][seen] / a["den"][seen]
      if a["top"] is not None:
         top_vals, alpha, top_age = a["top"]
         top_log = np.log(np.where(top_vals > 0, top_vals, 1.0))
         alpha = np.where(top_vals > 0, alpha, 0.0)
         logd[seen] = (alpha * top_log + (1 - alpha) * logd)[seen]
         age[seen] = (alpha * top_age + (1 - alpha) * age)[seen]
      if a["pole"] is not None:
         img = a["pole"]
         n, gain = _fill_from_pole_view(logd, age, seen, img, H)
         if n:
            a["sources"].append({"instrument": img["inst"], "file": img["path"].name, "time": img["time"],
                                 "age_days": round(img["age_days"], 3),
                                 "coverage": round(n / (H * W), 4), "gain": round(gain, 4)})
      data[seen] = np.exp(logd[seen])
      result[wl] = {"data": data, "age": age, "sources": a["sources"]}
   if report:
      report(1.0, "EUV composites done")
   return result
