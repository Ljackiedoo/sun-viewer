"""
Data download with a local cache.

Two sources, both public and without registration:

* GONG zero-point-corrected hourly synoptic magnetograms (``mrzqs``), NSO:
  https://gong2.nso.edu/oQR/zqs/YYYYMM/mrzqsYYMMDD/
* SDO/AIA "synoptic" level-1.5 images (1024x1024, 2 min cadence), JSOC:
  https://jsoc1.stanford.edu/data/aia/synoptic/YYYY/MM/DD/HHH00/
* Fallback magnetogram when NSO is unreachable: SDO/HMI synoptic Br maps,
  one per Carrington rotation, JSOC: https://jsoc1.stanford.edu/data/hmi/synoptic/

Every request is retried (_RETRIES) with a pause. A host that still does not
answer is remembered as down for DOWN_HOLD_S, also by later builds (the marks
are kept in <cache>/down_hosts.json, see remember_down_hosts), so requests to
it fail at once (SourceUnavailable) and callers switch to their alternative
instead of each waiting for the connect timeout again.

Swap this module out (e.g. for sunpy.net.Fido or HMI synoptic maps from JSOC)
without touching the rest of the pipeline: callers only need a local path.
"""
import json
import re
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timedelta
from pathlib import Path

GONG_ROOT = "https://gong2.nso.edu/oQR/zqs"
AIA_ROOT = "https://jsoc1.stanford.edu/data/aia/synoptic"
HMI_ROOT = "https://jsoc1.stanford.edu/data/hmi/synoptic"
_GONG_RE = re.compile(r'href="(mrzqs(\d{6})t(\d{4})c\d{4}_\d{3}\.fits\.gz)"')
_TIMEOUT = 60
_RETRIES = 3
_RETRY_PAUSE_S = (2.0, 6.0)          # before the 2nd and the 3rd attempt
_HEADERS = {"User-Agent": "sun-viewer-pipeline/1.0 (research visualisation)"}
DOWN_HOLD_S = 3600.0                 # a host that did not answer is skipped this long
_down_hosts: dict[str, float] = {}   # host -> unix time it was given up on
_down_file: Path | None = None
_down_lock = threading.Lock()


class DataNotFound(RuntimeError):
    pass


class SourceUnavailable(RuntimeError):
    """A data server did not answer (down, blocked or offline), even after retries."""


def remember_down_hosts(cache_dir: Path) -> None:
    """
    Share down-host marks with other runs through <cache_dir>/down_hosts.json:
    the viewer starts one pipeline process per download, and the second one
    should not wait for a server the first one already gave up on.
    """
    global _down_file
    _down_file = cache_dir / "down_hosts.json"
    try:
        marks = json.loads(_down_file.read_text())
    except (OSError, ValueError):
        marks = {}
    now = time.time()
    with _down_lock:
        _down_hosts.update({h: float(t) for h, t in marks.items() if now - float(t) < DOWN_HOLD_S})


def _save_down_hosts() -> None:
    """Write the marks (caller holds _down_lock). Best effort: a failure only costs waiting time."""
    if _down_file is None:
        return
    try:
        _down_file.parent.mkdir(parents=True, exist_ok=True)
        tmp = _down_file.with_suffix(".tmp")
        tmp.write_text(json.dumps(_down_hosts, indent=1))
        tmp.replace(_down_file)
    except OSError:
        pass


def _get(url: str) -> bytes:
    host = urllib.parse.urlparse(url).netloc
    with _down_lock:
        since = _down_hosts.get(host)
        if since is not None:
            age = time.time() - since
            if age < DOWN_HOLD_S:
                raise SourceUnavailable(f"{host} did not answer {age / 60:.0f} min ago; "
                                        f"not trying it again for {(DOWN_HOLD_S - age) / 60:.0f} min")
    req = urllib.request.Request(url, headers=_HEADERS)
    err: Exception | None = None
    for attempt in range(_RETRIES):
        try:
            with urllib.request.urlopen(req, timeout=_TIMEOUT) as resp:
                data = resp.read()
            if since is not None:                 # an expired mark: the host is back
                with _down_lock:
                    _down_hosts.pop(host, None)
                    _save_down_hosts()
            return data
        except urllib.error.HTTPError as exc:
            if exc.code < 500 or attempt == _RETRIES - 1:
                raise                     # 404 etc. is an answer, not a failure to retry
            err = exc
        except (urllib.error.URLError, TimeoutError, ConnectionError) as exc:
            err = exc
        if attempt < _RETRIES - 1:
            print(f"  {host}: no answer ({_reason(err)}), trying again", flush=True)
            time.sleep(_RETRY_PAUSE_S[attempt])
    with _down_lock:
        _down_hosts[host] = time.time()
        _save_down_hosts()
    raise SourceUnavailable(f"{host} is not answering ({_reason(err)}); "
                            f"using alternatives for the next {DOWN_HOLD_S / 60:.0f} min") from err


def _reason(exc: Exception) -> str:
    r = getattr(exc, "reason", exc)
    if isinstance(r, TimeoutError) or getattr(r, "winerror", None) == 10060:
        return "connection timed out"
    return str(r)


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


# --------------------------------------------------------------------------- HMI (fallback)

def fetch_hmi_synoptic(t: datetime, cache_dir: Path) -> Path:
    """
    The SDO/HMI synoptic radial-field map of the Carrington rotation that
    contains ``t``: the polar-field-filled version if it exists (better poles
    for PFSS), else the plain or near-real-time map. A rotation map is built
    from central-meridian data over ~27 days, so unlike GONG's hourly maps the
    near side at ``t`` may be up to two weeks old. ~4 MB.
    """
    from sunpy.coordinates import sun
    cr = int(sun.carrington_rotation_number(t))
    for name in (f"hmi.Synoptic_Mr_polfil.{cr}.fits", f"hmi.Synoptic_Mr.{cr}.fits",
                 f"hmi.Synoptic_Mr_nrt.{cr}.fits"):
        try:
            return _download(f"{HMI_ROOT}/{name}", cache_dir / "hmi" / name)
        except urllib.error.HTTPError as exc:
            if exc.code != 404:
                raise
    raise DataNotFound(f"No HMI synoptic map for Carrington rotation {cr}")


def fetch_magnetogram(t: datetime, cache_dir: Path) -> tuple[Path, str]:
    """
    (path, source description) of the magnetogram for ``t``: GONG if NSO
    answers and has a map near ``t``, else the HMI rotation map from JSOC.
    """
    try:
        return fetch_gong(t, cache_dir), "NSO GONG mrzqs"
    except (SourceUnavailable, DataNotFound) as exc:
        print(f"WARNING: GONG magnetogram unavailable ({exc}); using the SDO/HMI synoptic "
              "map of this Carrington rotation instead", flush=True)
    path = fetch_hmi_synoptic(t, cache_dir)
    rotation = path.name.split(".")[-2]
    return path, f"SDO HMI synoptic, Carrington rotation {rotation} (whole-rotation map)"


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


# Archive exports through the VSO (e.g. sdo7.nascom.nasa.gov/cgi-bin/drms_export.cgi)
# prepare the whole file before sending its first byte: ~100 s for one
# full-resolution AIA image (measured Oct 2026), past parfive's default of 90 s
# without data. So sunpy downloads may stay silent this long.
FIDO_READ_TIMEOUT_S = 600.0
FIDO_CONNECTIONS = 4


def fido_fetch(*queries, path: str):
    """
    sunpy Fido.fetch with FIDO_READ_TIMEOUT_S and one retry of failed files
    (parfive reports failures in `.errors` instead of raising).
    """
    import aiohttp
    import parfive
    from sunpy.net import Fido

    def downloader():
        cfg = parfive.SessionConfig(file_progress=False,
                                    timeouts=aiohttp.ClientTimeout(total=0, sock_read=FIDO_READ_TIMEOUT_S))
        return parfive.Downloader(max_conn=FIDO_CONNECTIONS, progress=False, config=cfg)

    files = Fido.fetch(*queries, path=path, downloader=downloader())
    if files.errors:
        print(f"  {len(files.errors)} download(s) failed, trying once more", flush=True)
        files = Fido.fetch(files, path=path, downloader=downloader())
    return files


def prefetch_aia_full(t: datetime, wavelengths, cache_dir: Path, window_minutes: int = 2) -> None:
    """
    Download the full-resolution images of several channels in one VSO query,
    in parallel (each export takes the server ~100 s to prepare).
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
        blocks = [block[:1] for block in res if len(block) > 0]
        if not blocks:
            return
        files = fido_fetch(*blocks, path=str(tmp / "{file}"))
    for f in files:
        # VSO names carry the channel, e.g. aia.lev1.171A_2024_05_10T11_58_09.35Z.image_lev1.fits
        p = Path(f)
        wl = next((w for w in todo if re.search(rf"(?<!\d){w}a[_.]", p.name.lower())), None)
        if wl is None:
            continue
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
        files = fido_fetch(res[0][:1], path=str(folder / "{file}"))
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
