"""
Filling the parts of an EUV composite that no instrument observed (mostly a
polar cap: from Earth, latitudes beyond ~B0 - 75 deg are never seen).

This is texture synthesis, not measurement: the result is plausible, not
observed. Every filled pixel is flagged in a mask that is exported with the
snapshot, so the viewer can show it on demand.

Method, per connected hole and wavelength, on log intensity:

0. Local projection. The plate-carree texture stretches the poles enormously,
   so each hole is resampled into a Lambert azimuthal equal-area projection
   centred on it (equal area keeps texture statistics uniform).
1. Physics-guided background. PFSS says where the field is open; open regions
   are coronal holes, dark in EUV. In a ring of observed pixels around the
   hole we fit  low-pass log I ~ a + b * open + c * log10(|Br| + 1)  and
   predict it inside. The fit residual is continued harmonically (Laplace) into
   the hole so the background meets the observed edge exactly.
2. Detail. High-pass texture is synthesised by image quilting (Efros &
   Freeman 2001): patches copied from the ring, chosen to agree with what is
   already there on their overlaps and to come from the same field type
   (open/closed) as their destination, blended with feathered overlaps.
3. Seams. Poisson image editing (Perez et al. 2003): inside the hole we solve
   Laplace(f) = div(grad(background + detail)) with the observed values on the
   hole boundary, so gradients come from the synthesis and values join the
   observation without a visible edge.
4. Back to the texture: only hole pixels are replaced.

Swap point: `fill_composite` is the only entry used by the pipeline; another
method (e.g. learned inpainting, see compare_holefill.py) only needs to fill
the NaNs of a (H, W) array.
"""
import numpy as np
import scipy.sparse
import scipy.sparse.linalg
from scipy.ndimage import (binary_dilation, distance_transform_edt, gaussian_filter, label,
                           map_coordinates)

from .grids import car_pixel_centres

PROJ_SIZE = 384            # local projection: PROJ_SIZE x PROJ_SIZE pixels (~texture resolution)
PROJ_MARGIN_DEG = 12.0     # observed margin around the hole inside the projection
RING_PX = 60               # width (projection px) of the training ring around the hole
LOWPASS_SIGMA_PX = 7.0     # background / detail split
FEATURE_SIGMA_PX = 4.5     # smoothing of the open/|Br| guidance maps
PATCH = 28                 # quilting patch size and overlap (projection px)
OVERLAP = 8
CANDIDATES = 300           # random source patches tried per destination patch
CLASS_PENALTY = 4.0        # cost (in units of mean overlap SSD) for a field-type mismatch
SMALL_HOLE_PX = 64         # holes smaller than this (texture px) are only Laplace-filled


# ----------------------------------------------------------------- geometry

def _unit(lon_deg, lat_deg):
    lon, lat = np.deg2rad(lon_deg), np.deg2rad(lat_deg)
    return np.stack([np.cos(lat) * np.cos(lon), np.cos(lat) * np.sin(lon), np.sin(lat)], axis=-1)


class LocalProjection:
    """Lambert azimuthal equal-area projection centred on unit vector `k`, out to `theta_max_deg`."""

    def __init__(self, k: np.ndarray, theta_max_deg: float, n: int = PROJ_SIZE):
        self.k = k / np.linalg.norm(k)
        helper = np.array([0.0, 0.0, 1.0]) if abs(self.k[2]) < 0.9 else np.array([1.0, 0.0, 0.0])
        self.e1 = np.cross(helper, self.k)
        self.e1 /= np.linalg.norm(self.e1)
        self.e2 = np.cross(self.k, self.e1)
        self.n = n
        self.rho_max = 2.0 * np.sin(np.deg2rad(theta_max_deg) / 2.0)
        x = np.linspace(-1.0, 1.0, n) * self.rho_max
        X, Y = np.meshgrid(x, -x)
        rho = np.hypot(X, Y)
        self.inside = rho <= self.rho_max
        c = 2.0 * np.arcsin(np.clip(rho / 2.0, 0, 1))
        a = np.arctan2(Y, X)
        v = (np.cos(c)[..., None] * self.k
             + np.sin(c)[..., None] * (np.cos(a)[..., None] * self.e1 + np.sin(a)[..., None] * self.e2))
        self.lon = np.mod(np.rad2deg(np.arctan2(v[..., 1], v[..., 0])), 360.0)
        self.lat = np.rad2deg(np.arcsin(np.clip(v[..., 2], -1, 1)))

    def to_pixels(self, lon_deg, lat_deg):
        """(row, col) in the projection of texture directions."""
        v = _unit(lon_deg, lat_deg)
        c = np.arccos(np.clip(v @ self.k, -1, 1))
        a = np.arctan2(v @ self.e2, v @ self.e1)
        rho = 2.0 * np.sin(c / 2.0)
        x, y = rho * np.cos(a), rho * np.sin(a)
        col = (x / self.rho_max + 1.0) / 2.0 * (self.n - 1)
        row = (1.0 - y / self.rho_max) / 2.0 * (self.n - 1)
        return row, col


def sample_texture(tex: np.ndarray, lon_deg, lat_deg, order: int = 1) -> np.ndarray:
    """Sample a texture-convention array at (lon, lat), periodic in longitude, NaN-propagating."""
    h, w = tex.shape
    padded = np.concatenate([tex[:, -1:], tex, tex[:, :1]], axis=1)
    col = np.asarray(lon_deg) / 360.0 * w - 0.5 + 1.0
    row = np.clip((90.0 - np.asarray(lat_deg)) / 180.0 * h - 0.5, 0, h - 1)
    return map_coordinates(padded, [row, col], order=order, mode="nearest")


# ----------------------------------------------------------------- numerics

def _masked_blur(a: np.ndarray, valid: np.ndarray, sigma: float) -> np.ndarray:
    """Gaussian blur that ignores invalid pixels (normalised convolution)."""
    num = gaussian_filter(np.where(valid, a, 0.0), sigma)
    den = gaussian_filter(valid.astype(float), sigma)
    with np.errstate(invalid="ignore", divide="ignore"):
        return num / den


def poisson_fill(target: np.ndarray, hole: np.ndarray, source: np.ndarray | None = None) -> np.ndarray:
    """
    Solve Laplace(f) = Laplace(source) inside `hole`, f = target on the hole's
    neighbours (Dirichlet). With source None this is harmonic (membrane) fill.
    Neighbours that are neither hole nor finite in target are ignored (Neumann).
    """
    h, w = target.shape
    idx = -np.ones((h, w), dtype=np.int64)
    ys, xs = np.nonzero(hole)
    idx[ys, xs] = np.arange(len(ys))
    rows, cols, vals = [], [], []
    b = np.zeros(len(ys))
    diag = np.zeros(len(ys))
    known = np.isfinite(target) & ~hole
    src = source if source is not None else np.zeros_like(target)
    for dy, dx in ((-1, 0), (1, 0), (0, -1), (0, 1)):
        ny, nx = ys + dy, xs + dx
        inb = (ny >= 0) & (ny < h) & (nx >= 0) & (nx < w)
        ny_c, nx_c = np.clip(ny, 0, h - 1), np.clip(nx, 0, w - 1)
        nb_hole = inb & hole[ny_c, nx_c]
        nb_known = inb & known[ny_c, nx_c]
        use = nb_hole | nb_known
        diag += use
        # guidance: source difference along this edge
        b += np.where(use, src[ys, xs] - src[ny_c, nx_c], 0.0)
        b += np.where(nb_known, target[ny_c, nx_c], 0.0)
        r = np.nonzero(nb_hole)[0]
        rows.append(r)
        cols.append(idx[ny_c[r], nx_c[r]])
        vals.append(-np.ones(len(r)))
    rows.append(np.arange(len(ys)))
    cols.append(np.arange(len(ys)))
    vals.append(np.maximum(diag, 1.0))
    A = scipy.sparse.csr_matrix((np.concatenate(vals), (np.concatenate(rows), np.concatenate(cols))),
                                shape=(len(ys), len(ys)))
    out = target.copy()
    out[ys, xs] = scipy.sparse.linalg.spsolve(A, b)
    return out


def quilt(detail: np.ndarray, known: np.ndarray, hole: np.ndarray, source_ok: np.ndarray,
          guide: np.ndarray, rng: np.random.Generator) -> np.ndarray:
    """
    Image quilting of `detail` into `hole`. Source patches must lie entirely in
    `source_ok`; `guide` (e.g. open-field indicator) should match between a
    patch's source and destination.
    """
    h, w = detail.shape
    out = np.where(known, detail, 0.0)
    filled = known.copy()
    step = PATCH - OVERLAP
    # Valid top-left corners of source patches.
    ok_int = np.cumsum(np.cumsum(source_ok.astype(np.int32), 0), 1)
    def window_sum(ii, y, x):
        tot = ii[y + PATCH - 1, x + PATCH - 1]
        tot -= np.where(y > 0, ii[np.maximum(y - 1, 0), x + PATCH - 1], 0)
        tot -= np.where(x > 0, ii[y + PATCH - 1, np.maximum(x - 1, 0)], 0)
        tot += np.where((y > 0) & (x > 0), ii[np.maximum(y - 1, 0), np.maximum(x - 1, 0)], 0)
        return tot
    yy, xx = np.mgrid[0:h - PATCH, 0:w - PATCH]
    full = window_sum(ok_int, yy, xx) == PATCH * PATCH
    sy, sx = np.nonzero(full)
    if len(sy) == 0:
        return out
    src_guide = np.array([guide[y:y + PATCH, x:x + PATCH].mean() for y, x in zip(sy, sx)])

    # Feather weights for blending overlaps.
    ramp = np.ones(PATCH)
    ramp[:OVERLAP] = np.linspace(0.1, 1.0, OVERLAP)
    ramp[-OVERLAP:] = np.linspace(1.0, 0.1, OVERLAP)
    feather = np.outer(ramp, ramp)

    hy, hx = np.nonzero(hole)
    y0, y1 = max(hy.min() - OVERLAP, 0), min(hy.max() + 1, h - PATCH)
    x0, x1 = max(hx.min() - OVERLAP, 0), min(hx.max() + 1, w - PATCH)
    acc = np.zeros((h, w))
    wsum = np.zeros((h, w))
    for ty in range(y0, y1 + step, step):
        ty = min(ty, h - PATCH)
        for tx in range(x0, x1 + step, step):
            tx = min(tx, w - PATCH)
            sl = (slice(ty, ty + PATCH), slice(tx, tx + PATCH))
            if not hole[sl].any():
                continue
            have = filled[sl]
            cur = np.where(wsum[sl] > 0, acc[sl] / np.maximum(wsum[sl], 1e-9), out[sl])
            pick = rng.choice(len(sy), size=min(CANDIDATES, len(sy)), replace=False)
            patches = np.stack([detail[sy[i]:sy[i] + PATCH, sx[i]:sx[i] + PATCH] for i in pick])
            if have.any():
                ssd = (((patches - cur) ** 2) * have).sum(axis=(1, 2)) / have.sum()
            else:
                ssd = np.zeros(len(pick))
            scale = np.median(ssd) + 1e-9
            cost = ssd + CLASS_PENALTY * scale * np.abs(src_guide[pick] - guide[sl].mean())
            best = np.flatnonzero(cost <= cost.min() * 1.1 + 1e-12)
            patch = patches[rng.choice(best)]
            acc[sl] += feather * patch * hole[sl]
            wsum[sl] += feather * hole[sl]
            filled[sl] |= hole[sl]
            # Keep `out` current for later overlap tests.
            upd = hole[sl] & (wsum[sl] > 0)
            out[sl] = np.where(upd, acc[sl] / np.maximum(wsum[sl], 1e-9), out[sl])
    return out


# ----------------------------------------------------------------- per hole

def _holes(data: np.ndarray):
    """Connected NaN regions of a texture (longitude wraps)."""
    nan = np.isnan(data)
    lab, n = label(nan)
    # Merge components that touch across the 0/360 seam.
    for a, b in zip(lab[:, 0], lab[:, -1]):
        if a and b and a != b:
            lab[lab == b] = a
    return [lab == k for k in np.unique(lab) if k != 0]


def _projection_for(mask: np.ndarray) -> LocalProjection:
    lon, lat = car_pixel_centres(mask.shape[1], mask.shape[0])
    LON, LAT = np.meshgrid(lon, lat)
    v = _unit(LON[mask], LAT[mask])
    w = np.cos(np.deg2rad(LAT[mask]))[:, None]
    k = (v * w).sum(axis=0)
    if np.linalg.norm(k) < 1e-6:
        k = np.array([0.0, 0.0, 1.0])
    k /= np.linalg.norm(k)
    radius = np.rad2deg(np.arccos(np.clip(v @ k, -1, 1)).max())
    return LocalProjection(k, min(radius + PROJ_MARGIN_DEG, 89.0))


def fill_hole(data: np.ndarray, hole_tex: np.ndarray, proj: LocalProjection,
              guides: dict, rng: np.random.Generator) -> np.ndarray:
    """Fill one hole of one texture (positive values, log domain). Returns a full copy."""
    L_tex = np.log(np.where(data > 0, data, np.nan))
    L = np.where(proj.inside, sample_texture(L_tex, proj.lon, proj.lat), np.nan)
    hole = proj.inside & np.isnan(L)
    known = proj.inside & ~hole
    if not hole.any():
        return data

    # 1. background: guided regression in a ring, harmonic continuation of its residual.
    dist = distance_transform_edt(~hole)
    ring = known & (dist <= RING_PX)
    L_lo = _masked_blur(L, known, LOWPASS_SIGMA_PX)
    X = [np.ones_like(L)] + [gaussian_filter(np.nan_to_num(g), FEATURE_SIGMA_PX) for g in guides.values()]
    X = np.stack(X, axis=-1)
    coef, *_ = np.linalg.lstsq(X[ring], L_lo[ring], rcond=None)
    pred = X @ coef
    resid = np.where(known, L_lo - pred, np.nan)
    resid = poisson_fill(resid, hole)
    background = pred + resid

    # 2. detail: quilting from the ring, matched by field type.
    detail = np.where(known, L - L_lo, 0.0)
    guide = gaussian_filter(np.nan_to_num(guides.get("open", np.zeros_like(L))), FEATURE_SIGMA_PX)
    source_ok = ring & (dist >= 2)
    synth = quilt(detail, known, hole, source_ok, guide, rng)
    # Averaging overlapping patches lowers contrast; restore the ring's detail amplitude.
    s_hole, s_ring = np.std(synth[hole]), np.std(detail[ring])
    if s_hole > 0:
        synth = np.where(hole, synth * (s_ring / s_hole), synth)

    # 3. seamless composition.
    filled = poisson_fill(np.where(known, L, np.nan), hole, source=background + synth)

    # 4. back to the texture.
    lon, lat = car_pixel_centres(data.shape[1], data.shape[0])
    LON, LAT = np.meshgrid(lon, lat)
    r, c = proj.to_pixels(LON[hole_tex], LAT[hole_tex])
    vals = map_coordinates(np.where(proj.inside, filled, np.nan), [r, c], order=1, mode="nearest")
    out = data.copy()
    out[hole_tex] = np.exp(vals)
    return out


def fill_composite(composite: dict, open_map: np.ndarray | None, br_map: np.ndarray | None,
                   seed: int = 0) -> dict:
    """
    Fill the NaN holes of every wavelength in an euv.build_composite() result,
    in place. Adds "synthetic": (H, W) float32 mask (1 = synthesised) per wavelength.

    open_map, br_map: texture-convention maps (any resolution) of open-field
    polarity (fieldlines.open_field_map) and surface Br, used as guidance.
    """
    for wl, comp in composite.items():
        data = comp["data"]
        mask = np.zeros(data.shape, np.float32)
        for hole_tex in _holes(data):
            mask[hole_tex] = 1.0
            if hole_tex.sum() < SMALL_HOLE_PX:
                comp["data"] = data = _laplace_fill_texture(data, hole_tex)
                continue
            proj = _projection_for(hole_tex)
            guides = {}
            if open_map is not None:
                guides["open"] = np.abs(sample_texture(open_map.astype(float), proj.lon, proj.lat, order=0))
            if br_map is not None:
                guides["log_br"] = np.log10(np.abs(sample_texture(br_map, proj.lon, proj.lat)) + 1.0)
            data = fill_hole(data, hole_tex, proj, guides, np.random.default_rng(seed + wl))
            comp["data"] = data
        # Anything still missing (degenerate cases): harmonic fill on the texture.
        if np.isnan(data).any():
            comp["data"] = _laplace_fill_texture(data, np.isnan(data))
        comp["synthetic"] = mask
    return composite


def _laplace_fill_texture(data: np.ndarray, hole: np.ndarray) -> np.ndarray:
    L = np.log(np.where(data > 0, data, np.nan))
    # Pad periodically in longitude so the fill wraps.
    pad = 4
    Lp = np.concatenate([L[:, -pad:], L, L[:, :pad]], axis=1)
    hp = np.concatenate([hole[:, -pad:], hole, hole[:, :pad]], axis=1)
    hp |= np.isnan(Lp) & binary_dilation(hp, iterations=2)
    f = poisson_fill(np.where(hp, np.nan, Lp), hp)
    return np.exp(f[:, pad:-pad]).astype(data.dtype)
