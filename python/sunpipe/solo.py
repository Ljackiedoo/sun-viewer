"""
Solar Orbiter / EUI Full Sun Imager (FSI) as an extra EUV observer.

Solar Orbiter's orbit is inclined to the solar equator and the inclination
grows over the mission (about 17 deg in 2025, up to ~33 deg by 2029), so from
2025 on it sees the polar regions that no Earth-based or Earth-orbit telescope
can. FSI images the full Sun at 174 A (close to AIA 171, used for 171 and
193) and 304 A.

Source: ESA Solar Orbiter Archive (SOAR) via the sunpy-soar Fido plugin, level
2 (calibrated) files, public, no registration. ~5 MB per image.
"""
import re
import warnings
from datetime import datetime, timedelta
from pathlib import Path

import numpy as np
import sunpy.map

from .fetch import DataNotFound

# AIA channel -> FSI channel.
FSI_CHANNEL = {171: 174, 193: 174, 304: 304}
# FSI science data start in 2020; before that, don't even query the archive.
FIRST_DATA = datetime(2020, 5, 1)
_NAME_TIME = re.compile(r"_(\d{8}T\d{6})\d*_")


def _cached(folder: Path, t: datetime, window: timedelta):
    best = None
    for p in folder.glob("*.fits"):
        m = _NAME_TIME.search(p.name)
        if not m:
            continue
        dt = abs(datetime.strptime(m.group(1), "%Y%m%dT%H%M%S") - t)
        if dt <= window and (best is None or dt < best[0]):
            best = (dt, p)
    return best[1] if best else None


def fetch_eui(t: datetime, wavelength: int, cache_dir: Path, window_minutes: int = 60) -> Path:
    """Nearest level-2 EUI/FSI image to `t` in the channel matching AIA `wavelength`."""
    if t < FIRST_DATA:
        raise DataNotFound(f"No Solar Orbiter EUI data before {FIRST_DATA:%Y-%m}")
    if wavelength not in FSI_CHANNEL:
        raise DataNotFound(f"EUI/FSI has no channel close to AIA {wavelength}")
    channel = FSI_CHANNEL[wavelength]
    folder = cache_dir / "eui" / f"{channel:04d}"
    window = timedelta(minutes=window_minutes)
    hit = _cached(folder, t, window)
    if hit is not None:
        return hit
    # Archive queries take seconds; remember searches that found nothing.
    none_file = cache_dir / "eui" / "no_data.txt"
    key = f"{channel} {t:%Y-%m-%dT%H:%M} {window_minutes}"
    if none_file.exists() and key in none_file.read_text().splitlines():
        raise DataNotFound(f"No EUI/FSI {channel} image within ±{window_minutes} min of {t:%Y-%m-%d %H:%M} (cached)")

    import sunpy_soar  # noqa: F401  registers the SOAR client with Fido
    from sunpy.net import Fido
    from sunpy.net import attrs as a
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        res = Fido.search(a.Time(t - window, t + window), a.Instrument("EUI"), a.Level(2),
                          a.soar.Product(f"eui-fsi{channel}-image"))
    if len(res) == 0 or len(res[0]) == 0:
        none_file.parent.mkdir(parents=True, exist_ok=True)
        with open(none_file, "a") as fh:
            fh.write(key + "\n")
        raise DataNotFound(f"No EUI/FSI {channel} image within ±{window_minutes} min of {t:%Y-%m-%d %H:%M}")
    table = res[0]
    from astropy.time import Time
    starts = list(Time(table["Start time"]).to_datetime())
    i = int(np.argmin([abs((s - t).total_seconds()) for s in starts]))
    folder.mkdir(parents=True, exist_ok=True)
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        files = Fido.fetch(table[i:i + 1], path=str(folder / "{file}"), progress=False)
    if not files:
        raise DataNotFound(f"Download of EUI/FSI {channel} near {t:%Y-%m-%d %H:%M} failed")
    return Path(files[0])


def load_eui(path) -> sunpy.map.GenericMap:
    """Load a level-2 FSI file as a Map in DN/s (L2 is already calibrated)."""
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        m = sunpy.map.Map(path)
    data = np.asarray(m.data, dtype=np.float32)
    unit = str(m.meta.get("bunit", "")).lower()
    if "/s" not in unit:                          # older L2 files are in DN
        data = data / (float(m.meta.get("xposure", m.meta.get("exptime", 1.0))) or 1.0)
    return sunpy.map.Map(data, m.meta)
