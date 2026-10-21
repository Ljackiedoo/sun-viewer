"""
Evaluate hole-filling methods by hiding observed regions and filling them.

  python compare_holefill.py <snapshot_dir> [--png out.png] [--methods laplace,guided,lama]

For each test disc (radius ~15 deg, the size of a typical polar hole) the
observed data are removed, filled by each method, and compared with the truth
in log10 intensity:

  lowpass_mae  large-scale brightness error (Gaussian sigma ~2 deg); the part a
               method can actually predict
  detail_ratio std of the filled high-pass detail / std of the true detail
               (1 = same texture contrast; << 1 = blurry)
  seam         mean |log jump| across the hole boundary relative to inside
               (1 = seam invisible; >> 1 = visible edge)

Methods are functions (data, hole, open_map, br_map) -> filled data; add your
own to METHODS. "lama" (learned inpainting, Suvorov et al. 2022) needs the
optional `simple-lama-inpainting` package (PyTorch) and is skipped otherwise.
"""
import argparse
import json
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sunpipe import holefill                                    # noqa: E402
from sunpipe.grids import car_pixel_centres                     # noqa: E402


def m_laplace(data, hole, open_map, br):
    return holefill._laplace_fill_texture(np.where(hole, np.nan, data), hole)


def _guided(data, hole, open_map, br, use_guides=True):
    d = np.where(hole, np.nan, data)
    proj = holefill._projection_for(hole)
    guides = {}
    if use_guides:
        guides["open"] = np.abs(holefill.sample_texture(open_map.astype(float), proj.lon, proj.lat, order=0))
        guides["log_br"] = np.log10(np.abs(holefill.sample_texture(br, proj.lon, proj.lat)) + 1.0)
    return holefill.fill_hole(d, hole, proj, guides, np.random.default_rng(1))


def m_guided(data, hole, open_map, br):
    return _guided(data, hole, open_map, br, True)


def m_unguided(data, hole, open_map, br):
    return _guided(data, hole, open_map, br, False)


def m_lama(data, hole, open_map, br):
    """Learned inpainting (LaMa) on an 8-bit log image in the local projection."""
    from holefill_lama import lama_fill            # optional dependency
    return lama_fill(np.where(hole, np.nan, data), hole)


METHODS = {"laplace": m_laplace, "guided": m_guided, "unguided": m_unguided, "lama": m_lama}


def disc(shape, lon0, lat0, radius_deg):
    lon, lat = car_pixel_centres(shape[1], shape[0])
    LON, LAT = np.meshgrid(lon, lat)
    v = holefill._unit(LON, LAT)
    c = holefill._unit(lon0, lat0)
    return np.rad2deg(np.arccos(np.clip(v @ c, -1, 1))) <= radius_deg


def metrics(truth, filled, hole):
    from scipy.ndimage import binary_dilation, binary_erosion, gaussian_filter
    lt, lf = np.log10(truth), np.log10(filled)
    sig = 6
    lo_t, lo_f = gaussian_filter(lt, sig), gaussian_filter(lf, sig)
    inner = binary_erosion(hole, iterations=sig)
    lowpass_mae = float(np.mean(np.abs(lo_t - lo_f)[inner]))
    detail_ratio = float(np.std((lf - lo_f)[inner]) / np.std((lt - lo_t)[inner]))
    edge = binary_dilation(hole) & ~hole
    gy, gx = np.gradient(lf)
    grad = np.hypot(gx, gy)
    seam = float(np.mean(grad[edge]) / np.mean(grad[inner]))
    return {"lowpass_mae": round(lowpass_mae, 4), "detail_ratio": round(detail_ratio, 3), "seam": round(seam, 3)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("snapshot", type=Path)
    ap.add_argument("--wavelength", type=int, default=193)
    ap.add_argument("--methods", default="laplace,unguided,guided,lama")
    ap.add_argument("--png", type=Path)
    a = ap.parse_args()
    man = json.loads((a.snapshot / "manifest.json").read_text())
    data = np.load(a.snapshot / f"euv_{a.wavelength}.npy").astype(float)
    open_map = np.load(a.snapshot / man["layers"]["open_field"]["file"]).astype(float)
    br = np.load(a.snapshot / "br_surface.npy").astype(float)
    synth = man["layers"][f"euv_{a.wavelength}"].get("synthetic_file")
    real = np.ones(data.shape, bool) if synth is None else np.load(a.snapshot / synth) < 0.5
    l0 = man["observer"]["carrington_longitude_deg"]
    # Test discs on observed data: near disc centre, at high latitude, and across the
    # boundary between open and closed field.
    tests = [(l0, 0.0), (l0 + 30, 55.0), (l0 - 40, -50.0), (l0 + 90, 20.0)]
    names = [m for m in a.methods.split(",") if m in METHODS]
    results, panels = {}, []
    for lon0, lat0 in tests:
        hole = disc(data.shape, lon0 % 360, lat0, 15.0)
        if not real[hole].all():
            continue
        key = f"({lon0 % 360:.0f},{lat0:+.0f})"
        results[key] = {}
        row = [("truth", data)]
        for name in names:
            try:
                filled = METHODS[name](data, hole, open_map, br)
            except ImportError as exc:
                print(f"skipping {name}: {exc}")
                continue
            results[key][name] = metrics(data, filled, hole)
            row.append((name, filled))
        panels.append((key, hole, row))
    print(json.dumps(results, indent=1))
    for name in names:
        vals = [r[name] for r in results.values() if name in r]
        if vals:
            print(f"{name:9s} " + "  ".join(f"{k} {np.mean([v[k] for v in vals]):.3f}" for k in vals[0]))
    if a.png and panels:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        import sunpy.visualization.colormaps  # noqa: F401
        lo, hi = np.percentile(np.log10(data), [1, 99.8])
        ncol = max(len(r) for _, _, r in panels)
        fig, axs = plt.subplots(len(panels), ncol, figsize=(3 * ncol, 3 * len(panels)), squeeze=False)
        for i, (key, hole, row) in enumerate(panels):
            ys, xs = np.nonzero(hole)
            pad = 25
            y0, y1 = max(ys.min() - pad, 0), min(ys.max() + pad, data.shape[0])
            xs_c = np.arange(xs.min() - pad, xs.max() + pad) % data.shape[1]
            for j, (name, img) in enumerate(row):
                axs[i, j].imshow(np.log10(img[y0:y1][:, xs_c]), cmap=f"sdoaia{a.wavelength}", vmin=lo, vmax=hi)
                axs[i, j].contour(hole[y0:y1][:, xs_c], [0.5], colors="c", linewidths=0.5)
                axs[i, j].set_title(f"{key} {name}", fontsize=8)
                axs[i, j].axis("off")
        fig.tight_layout()
        fig.savefig(a.png, dpi=80)
        print("wrote", a.png)


if __name__ == "__main__":
    main()
