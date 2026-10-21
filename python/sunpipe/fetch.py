"""
Data download with a local cache.

Two sources, both public and without registration:

* GONG zero-point-corrected hourly synoptic magnetograms (``mrzqs``), NSO:
  https://gong2.nso.edu/oQR/zqs/YYYYMM/mrzqsYYMMDD/
* SDO/AIA "synoptic" level-1.5 images (1024x1024, 2 min cadence), JSOC:
  https://jsoc1.stanford.edu/data/aia/synoptic/YYYY/MM/DD/HHH00/

Swap this module out (e.g. for sunpy.net.Fido or HMI synoptic maps from JSOC)
without touching the rest of the pipeline: callers only need a local path.
"""
import re
import urllib.error
import urllib.request
from datetime import datetime, timedelta
from pathlib import Path

GONG_ROOT = "https://gong2.nso.edu/oQR/zqs"
AIA_ROOT = "https://jsoc1.stanford.edu/data/aia/synoptic"
_GONG_RE = re.compile(r'href="(mrzqs(\d{6})t(\d{4})c\d{4}_\d{3}\.fits\.gz)"')
_TIMEOUT = 60
_HEADERS = {"User-Agent": "sun-viewer-pipeline/1.0 (research visualisation)"}


class DataNotFound(RuntimeError):
    pass


def _get(url: str) -> bytes:
    req = urllib.request.Request(url, headers=_HEADERS)
    with urllib.request.urlopen(req, timeout=_TIMEOUT) as resp:
        return resp.read()


def _download(url: str, dest: Path) -> Path:
    """Download to ``dest`` atomically (a crash never leaves a half file)."""
    if dest.exists() and dest.stat().st_size > 0:
        return dest
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(dest.suffix + ".part")
    tmp.write_bytes(_get(url))
    tmp.replace(dest)
    return dest


# --------------------------------------------------------------------------- GONG

def _gong_listing(day: datetime, cache_dir: Path) -> list[tuple[datetime, str]]:
    """List (time, filename) of all mrzqs maps for one UT day (cached)."""
    folder = f"{GONG_ROOT}/{day:%Y%m}/mrzqs{day:%y%m%d}/"
    listing_cache = cache_dir / "gong" / f"listing_{day:%Y%m%d}.txt"
    if listing_cache.exists():
        html = listing_cache.read_text()
    else:
        try:
            html = _get(folder).decode("utf-8", "replace")
        except urllib.error.HTTPError as exc:
            if exc.code == 404:
                return []
            raise
        # Only cache days that are fully in the past (complete listings).
        if day.date() < (datetime.utcnow() - timedelta(days=2)).date():
            listing_cache.parent.mkdir(parents=True, exist_ok=True)
            listing_cache.write_text(html)
    out = []
    for name, ymd, hm in _GONG_RE.findall(html):
        t = datetime.strptime(ymd + hm, "%y%m%d%H%M")
        out.append((t, name))
    return out


def fetch_gong(t: datetime, cache_dir: Path, max_days: int = 3) -> Path:
    """Nearest GONG mrzqs synoptic map to ``t`` (searching up to ``max_days``)."""
    candidates = []
    for d in range(-max_days, max_days + 1):
        day = datetime(t.year, t.month, t.day) + timedelta(days=d)
        candidates += _gong_listing(day, cache_dir)
        # Stop early once we have something within the same day window.
        if candidates and d >= 0 and min(abs((c[0] - t).total_seconds()) for c in candidates) < 3 * 3600:
            break
    if not candidates:
        raise DataNotFound(f"No GONG synoptic map within {max_days} days of {t:%Y-%m-%d %H:%M}")
    when, name = min(candidates, key=lambda c: abs((c[0] - t).total_seconds()))
    url = f"{GONG_ROOT}/{when:%Y%m}/mrzqs{when:%y%m%d}/{name}"
    return _download(url, cache_dir / "gong" / name)


# --------------------------------------------------------------------------- AIA

def _aia_url(t: datetime, wavelength: int) -> tuple[str, str]:
    name = f"AIA{t:%Y%m%d_%H%M}_{wavelength:04d}.fits"
    return f"{AIA_ROOT}/{t:%Y/%m/%d}/H{t:%H}00/{name}", name


def _aia_is_good(path: Path) -> bool:
    from astropy.io import fits
    try:
        with fits.open(path) as hdul:
            hdr = hdul[-1].header
            return int(hdr.get("QUALITY", 0)) == 0 and float(hdr.get("EXPTIME", 0)) > 0
    except Exception:
        return False


def prefetch_aia_full(t: datetime, wavelengths, cache_dir: Path, window_minutes: int = 2) -> None:
    """
    Download the full-resolution images of several channels in one VSO query.
    Call from the main thread: Fido runs its own asyncio loop and does not
    work from worker threads. Failures are silent (fetch_aia_full reports them).
    """
    import astropy.units as u
    import warnings
    from sunpy.net import Fido
    from sunpy.net import attrs as a
    todo = [wl for wl in wavelengths
            if not sorted((cache_dir / "aia_full" / f"{wl:04d}").glob(f"*{wl}A_{t:%Y_%m_%dT%H_%M}*.fits"))]
    if not todo:
        return
    window = timedelta(minutes=window_minutes)
    wl_attr = a.Wavelength(todo[0] * u.angstrom)
    for wl in todo[1:]:
        wl_attr |= a.Wavelength(wl * u.angstrom)
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        res = Fido.search(a.Time(t - window, t + window), a.Instrument.aia, wl_attr)
        tmp = cache_dir / "aia_full" / "incoming"
        tmp.mkdir(parents=True, exist_ok=True)
        for block, wl in zip(res, todo):
            if len(block) == 0:
                continue
            files = Fido.fetch(block[:1], path=str(tmp / "{file}"), progress=False)
            for f in files:
                p = Path(f)
                folder = cache_dir / "aia_full" / f"{wl:04d}"
                folder.mkdir(parents=True, exist_ok=True)
                p.replace(folder / f"aia_{wl}A_{t:%Y_%m_%dT%H_%M}_{p.name}")


def fetch_aia_full(t: datetime, wavelength: int, cache_dir: Path, window_minutes: int = 2) -> Path:
    """
    Nearest full-resolution (4096^2, level 1) AIA image via the Virtual Solar
    Observatory (sunpy Fido, no registration). ~12 MB per file, so it is only
    used for the snapshot image in high-resolution builds.
    """
    import astropy.units as u
    import warnings
    from sunpy.net import Fido
    from sunpy.net import attrs as a
    folder = cache_dir / "aia_full" / f"{wavelength:04d}"
    stem = f"{t:%Y_%m_%dT%H_%M}"
    hit = sorted(folder.glob(f"*{wavelength}A_{stem}*.fits"))
    if hit:
        return hit[0]
    import threading
    if threading.current_thread() is not threading.main_thread():
        raise DataNotFound(f"No full-resolution AIA {wavelength} image near {t:%Y-%m-%d %H:%M} (download failed)")
    window = timedelta(minutes=window_minutes)
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        res = Fido.search(a.Time(t - window, t + window), a.Instrument.aia,
                          a.Wavelength(wavelength * u.angstrom))
    if len(res) == 0 or len(res[0]) == 0:
        raise DataNotFound(f"No full-resolution AIA {wavelength} image near {t:%Y-%m-%d %H:%M}")
    folder.mkdir(parents=True, exist_ok=True)
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        files = Fido.fetch(res[0][:1], path=str(folder / "{file}"), progress=False)
    if not files:
        raise DataNotFound(f"Download of full-resolution AIA {wavelength} near {t:%Y-%m-%d %H:%M} failed")
    # Name it after the requested time so the cache lookup above finds it.
    p = Path(files[0])
    named = folder / f"aia_{wavelength}A_{stem}_{p.name}"
    p.replace(named)
    return named


def fetch_aia(t: datetime, wavelength: int, cache_dir: Path, window_minutes: int = 60) -> Path:
    """
    Nearest good-quality AIA synoptic image to ``t``.

    Files exist every 2 minutes, but there are gaps (calibrations, eclipses)
    and some frames have QUALITY != 0; we walk outwards from ``t`` until we
    find a clean frame.
    """
    t0 = t.replace(second=0, microsecond=0) - timedelta(minutes=t.minute % 2)
    offsets = [0]
    for k in range(2, window_minutes + 1, 2):
        offsets += [k, -k]
    for off in offsets:
        tc = t0 + timedelta(minutes=off)
        url, name = _aia_url(tc, wavelength)
        dest = cache_dir / "aia" / f"{wavelength:04d}" / name
        bad_marker = dest.with_suffix(".bad")
        if bad_marker.exists():
            continue
        try:
            path = _download(url, dest)
        except urllib.error.HTTPError as exc:
            if exc.code == 404:
                continue
            raise
        if _aia_is_good(path):
            return path
        bad_marker.parent.mkdir(parents=True, exist_ok=True)
        bad_marker.touch()
    raise DataNotFound(f"No usable AIA {wavelength} image within ±{window_minutes} min of {t:%Y-%m-%d %H:%M}")
