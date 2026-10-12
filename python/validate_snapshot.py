"""
Sanity checks + quick-look figure for a snapshot directory.

  python validate_snapshot.py <snapshot_dir> [--png out.png]

Checks
  1. Field-line tangents are parallel to B from the exported grid
     (catches frame/longitude offsets between lines and grid).
  2. Open-line footpoint polarity matches sign(Br) of the surface texture
     (catches texture orientation / longitude offsets).
  3. Bright EUV pixels coincide with strong |Br| on the front side
     (catches EUV-vs-magnetogram misregistration).
"""
import argparse
import json
from pathlib import Path

import numpy as np


def load(folder: Path):
    man = json.loads((folder / "manifest.json").read_text())
    arr = lambda name: np.load(folder / name)
    return man, arr


def sample_texture(tex: np.ndarray, lon_deg, lat_deg):
    h, w = tex.shape
    j = np.clip((np.mod(lon_deg, 360.0) / 360.0 * w).astype(int), 0, w - 1)
    i = np.clip(((90.0 - lat_deg) / 180.0 * h).astype(int), 0, h - 1)
    return tex[i, j]


def grid_b(grid: np.ndarray, rss: float, xyz: np.ndarray) -> np.ndarray:
    """Trilinear interpolation, identical maths to scripts/physics/field_grid.gd."""
    n_rho, n_s, n_phi, _ = grid.shape
    r = np.linalg.norm(xyz, axis=1)
    phi = np.mod(np.arctan2(xyz[:, 1], xyz[:, 0]), 2 * np.pi)
    fp = phi / (2 * np.pi) * n_phi
    fs = (np.clip(xyz[:, 2] / r, -1, 1) + 1) / 2 * (n_s - 1)
    fr = np.clip(np.log(r) / np.log(rss), 0, 1) * (n_rho - 1)
    i0 = np.floor(fp).astype(int); tp = fp - i0; i0 %= n_phi; i1 = (i0 + 1) % n_phi
    j0 = np.clip(np.floor(fs).astype(int), 0, n_s - 2); ts = fs - j0; j1 = j0 + 1
    k0 = np.clip(np.floor(fr).astype(int), 0, n_rho - 2); tr = fr - k0; k1 = k0 + 1
    out = 0
    for kk, wr in ((k0, 1 - tr), (k1, tr)):
        for jj, ws in ((j0, 1 - ts), (j1, ts)):
            for ii, wp in ((i0, 1 - tp), (i1, tp)):
                out = out + grid[kk, jj, ii] * (wr * ws * wp)[:, None]
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("folder", type=Path)
    ap.add_argument("--png", type=Path)
    a = ap.parse_args()
    man, arr = load(a.folder)
    rss = man["pfss"]["source_surface_radius"]
    pts = arr("lines_points.npy").astype(float)
    off = arr("lines_offsets.npy")
    pol = arr("lines_polarity.npy")
    grid = arr("bgrid.npy")
    br = arr("br_surface.npy").astype(float)
    ok = True

    # 1. tangent vs B
    seg = np.diff(pts, axis=0)
    valid = np.ones(len(seg), bool)
    valid[off[1:-1] - 1] = False                        # segments across line boundaries
    mid = 0.5 * (pts[1:] + pts[:-1])
    r_mid = np.linalg.norm(mid, axis=1)
    valid &= (r_mid > 1.05) & (r_mid < rss * 0.95)        # away from boundary layers
    b = grid_b(grid, rss, mid[valid])
    t = seg[valid]
    cosang = np.abs(np.sum(b * t, 1)) / (np.linalg.norm(b, axis=1) * np.linalg.norm(t, axis=1) + 1e-30)
    med = float(np.median(cosang))
    print(f"[1] |cos(tangent, B_grid)| median = {med:.4f}, 5th pct = {np.percentile(cosang, 5):.4f}")
    ok &= med > 0.98

    # 2. open-line footpoint polarity vs surface Br
    agree, total = 0, 0
    for l in np.flatnonzero(pol != 0):
        p = pts[off[l]:off[l + 1]]
        foot = p[np.argmin(np.linalg.norm(p, axis=1))]
        lon = np.rad2deg(np.arctan2(foot[1], foot[0]))
        lat = np.rad2deg(np.arcsin(foot[2] / np.linalg.norm(foot)))
        v = sample_texture(br, lon, lat)
        if abs(v) > 1.0:
            total += 1
            agree += np.sign(v) == pol[l]
    frac = agree / max(total, 1)
    print(f"[2] open footpoint polarity agrees with surface Br: {agree}/{total} = {frac:.3f}")
    ok &= frac > 0.9

    # 3. EUV brightness vs |Br| (front side, where age ~ 0)
    for key, layer in man["layers"].items():
        if layer["kind"] != "euv":
            continue
        e = arr(layer["file"]).astype(float)
        age = arr(layer["age_file"]).astype(float)
        h, w = e.shape
        brr = br[(np.arange(h) * br.shape[0]) // h][:, (np.arange(w) * br.shape[1]) // w]
        m = np.isfinite(e) & (age < 0.5) & (e > 0)
        c = np.corrcoef(np.log(e[m]), np.abs(brr[m]))[0, 1]
        # Shifting the EUV by 90 degrees should destroy the correlation.
        e_shift = np.roll(e, w // 4, axis=1)
        m2 = m & np.isfinite(e_shift) & (e_shift > 0)
        c2 = np.corrcoef(np.log(e_shift[m2]), np.abs(brr[m2]))[0, 1]
        print(f"[3] {key}: corr(log I, |Br|) = {c:.3f} (vs {c2:.3f} when rolled 90 deg); "
              f"coverage {np.isfinite(e).mean():.2f}")
        ok &= c > c2 + 0.1

    print("ALL CHECKS PASSED" if ok else "SOME CHECKS FAILED")

    if a.png:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        euv_keys = [k for k, v in man["layers"].items() if v["kind"] == "euv"]
        fig, axs = plt.subplots(2, 3, figsize=(15, 6.5))
        ext = [0, 360, -90, 90]
        for ax, k in zip(axs[0], euv_keys):
            L = man["layers"][k]
            ax.imshow(np.log10(np.clip(arr(L["file"]).astype(float), *L["display_range"])),
                      extent=ext, cmap=f"sdoaia{L['wavelength_angstrom']}" if True else "gray")
            ax.set_title(f"{k} (log DN/s)")
        ax = axs[1, 0]
        ax.imshow(arr(man["layers"][euv_keys[0]]["age_file"]).astype(float), extent=ext, cmap="viridis")
        ax.set_title("data age (days)")
        ax = axs[1, 1]
        ax.imshow(br, extent=ext, cmap="gray", vmin=-50, vmax=50)
        for l in range(len(pol)):
            p = pts[off[l]:off[l + 1]]
            lon = np.rad2deg(np.mod(np.arctan2(p[:, 1], p[:, 0]), 2 * np.pi))
            lat = np.rad2deg(np.arcsin(p[:, 2] / np.linalg.norm(p, axis=1)))
            br_ = np.abs(np.diff(lon)) > 180
            lon = np.where(np.concatenate([[False], np.cumsum(br_) > 0]), np.nan, lon)
            ax.plot(lon, lat, lw=0.4, color={0: "w", 1: "r", -1: "c"}[int(pol[l])])
        ax.set_xlim(0, 360); ax.set_ylim(-90, 90)
        ax.set_title("surface Br + field lines")
        ax = axs[1, 2]
        ax.imshow(arr("br_source.npy").astype(float), extent=ext, cmap="RdBu_r")
        ax.set_title("Br at source surface")
        fig.suptitle(f"{man['time']}  (Earth L0 = {man['observer']['carrington_longitude_deg']:.1f} deg)")
        fig.tight_layout()
        fig.savefig(a.png, dpi=90)
        print("wrote", a.png)


if __name__ == "__main__":
    import sunpy.visualization.colormaps  # noqa: F401  (registers sdoaia colormaps)
    main()
