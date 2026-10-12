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
