"""
STEREO-A/EUVI images as a second EUV observer.

STEREO-A trails Earth around the Sun (about 130 deg away in 2017, 80 deg in
2019, near Earth again in 2023), so it sees part of the far side *at the
snapshot time*. That is exactly the region an Earth-only composite has to fill
with ~3-week-old data.

Source: STEREO Science Center, level-0 files (public, no registration):
  https://stereo-ssc.nascom.nasa.gov/data/ins_data/secchi/L0/a/img/euvi/YYYYMMDD/
File names don't say the wavelength, so we read the monthly summary
(sccA{YYYYMM}.img.eu: file, time, size, wavelength, ...) first.

Level 0 is not fully calibrated (no flat field, vignetting or pointing
refinement, which secchi_prep in IDL would do). We only subtract the bias and
divide by the exposure time; the composite divides out the centre-to-limb
profile and matches the gain to AIA anyway.
"""
from datetime import datetime, timedelta
from pathlib import Path
import urllib.error
import warnings

import numpy as np
import sunpy.map

from .fetch import DataNotFound, _download, _get

SSC_ROOT = "https://stereo-ssc.nascom.nasa.gov/data/ins_data/secchi/L0/a"
# AIA channel -> nearest EUVI channel (EUVI has 171, 195, 284, 304).
EUVI_CHANNEL = {171: 171, 193: 195, 195: 195, 304: 304, 284: 284}
FULL_SIZE = 2048     # skip the 512 px space-weather beacon copies


def _summary(month: datetime, cache_dir: Path) -> list[tuple[datetime, int, str]]:
    """(time, wavelength, file name) of all full-size EUVI-A images in one month."""
    name = f"sccA{month:%Y%m}.img.eu"
    path = cache_dir / "euvi" / "summary" / name
    if path.exists():
        text = path.read_text()
    else:
        try:
            text = _get(f"{SSC_ROOT}/summary/{name}").decode("utf-8", "replace")
        except urllib.error.HTTPError as exc:
            if exc.code == 404:
                return []
            raise
        # Only cache months that are complete (the summary grows until then).
        next_month = (month.replace(day=28) + timedelta(days=4)).replace(day=1)
        if next_month + timedelta(days=7) < datetime.utcnow():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
    out = []
    for line in text.splitlines():
        cols = [c.strip() for c in line.split("|")]
        if len(cols) < 8 or not cols[0].endswith(".fts"):
            continue
        try:
            t = datetime.strptime(cols[1], "%Y/%m/%d %H:%M:%S")
            size, wavelength = int(cols[4]), int(float(cols[7]))
        except ValueError:
            continue
        if size == FULL_SIZE:
            out.append((t, wavelength, cols[0]))
    return out


def fetch_euvi(t: datetime, wavelength: int, cache_dir: Path, window_minutes: int = 120) -> Path:
    """Nearest full-size STEREO-A/EUVI image to `t` in the channel matching AIA `wavelength`."""
    if wavelength not in EUVI_CHANNEL:
        raise DataNotFound(f"EUVI has no channel close to AIA {wavelength}")
    channel = EUVI_CHANNEL[wavelength]
    window = timedelta(minutes=window_minutes)
    months = {datetime((t - window).year, (t - window).month, 1),
              datetime((t + window).year, (t + window).month, 1)}
    candidates = [(abs((tc - t).total_seconds()), name)
                  for month in months for tc, wl, name in _summary(month, cache_dir)
                  if wl == channel and abs(tc - t) <= window]
    if not candidates:
        raise DataNotFound(f"No EUVI-A {channel} image within ±{window_minutes} min of {t:%Y-%m-%d %H:%M}")
    _, name = min(candidates)
    url = f"{SSC_ROOT}/img/euvi/{name[:8]}/{name}"
    return _download(url, cache_dir / "euvi" / f"{channel:04d}" / name)


def load_euvi(path) -> sunpy.map.GenericMap:
    """Load a level-0 EUVI file as a Map in DN/s: (data - BIASMEAN) / EXPTIME."""
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        m = sunpy.map.Map(path)
    bias = float(m.meta.get("biasmean", 0.0))
    exptime = float(m.meta.get("exptime", 1.0)) or 1.0
    data = (np.asarray(m.data, dtype=np.float32) - bias) / exptime
    return sunpy.map.Map(data, m.meta)
