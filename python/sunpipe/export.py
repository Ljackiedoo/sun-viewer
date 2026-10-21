"""
Writes one snapshot directory that Godot can load.

Layout (all arrays are .npy, little endian; see grids.py for the texture
convention, fieldlines.py for the line arrays, pfss_model.export_grid for B):

  <id>/manifest.json         metadata, units, display ranges, provenance
  <id>/euv_171.npy, ...      float16 (H, W)   DN/s   (NaN = no data)
  <id>/euv_171_age.npy ...   float16 (H, W)   |days| between data and snapshot time
  <id>/euv_171_synthetic.npy float16 (H, W)   1 = filled by texture synthesis (holefill.py)
  <id>/open_field.npy        float16 (H, W)   +1/-1 open field (outward/inward), 0 closed
  <id>/br_surface.npy        float16 (H, W)   Gauss, PFSS lower boundary
  <id>/br_source.npy         float16 (H, W)   Gauss, Br at r = rss
  <id>/lines_points.npy      float32 (N, 3)   R_sun, Carrington-Cartesian
  <id>/lines_offsets.npy     int32   (L+1,)
  <id>/lines_bmag.npy        float32 (N,)     Gauss
  <id>/lines_polarity.npy    int8    (L,)
  <id>/lines_seed_kind.npy   int8    (L,)
  <id>/bgrid.npy             float32 (n_rho, n_s, n_phi, 3)  Gauss

The directory is written under a temporary name and renamed at the end, so a
directory that has a manifest.json is always complete.
"""
import json
import shutil
from pathlib import Path

import numpy as np

from .config import FORMAT_VERSION


def snapshot_id(t) -> str:
    return f"{t:%Y%m%dT%H%M}"


def _save(folder: Path, name: str, arr: np.ndarray, dtype) -> str:
    np.save(folder / name, np.ascontiguousarray(arr, dtype=dtype))
    return name


def _area_fraction(mask: np.ndarray) -> float:
    """Fraction of the sphere's area covered by mask > 0.5 (texture rows are not equal-area)."""
    h = mask.shape[0]
    w = np.cos(np.deg2rad(90.0 - (np.arange(h) + 0.5) * 180.0 / h))[:, None]
    return round(float((w * (mask > 0.5)).sum() / (w.sum() * mask.shape[1])), 5)


def _log_range(data: np.ndarray) -> list[float]:
    v = data[np.isfinite(data) & (data > 0)]
    if v.size == 0:
        return [1.0, 1000.0]
    return [float(np.percentile(v, 1.0)), float(np.percentile(v, 99.8))]


def write_snapshot(out_root: Path, t, meta: dict, euv: dict, br_surface: np.ndarray,
                   br_source: np.ndarray, lines: dict, grid: dict, open_map=None) -> Path:
    sid = snapshot_id(t)
    final = out_root / sid
    tmp = out_root / f".{sid}.tmp"
    if tmp.exists():
        shutil.rmtree(tmp)
    tmp.mkdir(parents=True)

    layers = {}
    for wl, comp in euv.items():
        layers[f"euv_{wl}"] = {
            "kind": "euv",
            "wavelength_angstrom": wl,
            "file": _save(tmp, f"euv_{wl}.npy", comp["data"], np.float16),
            "age_file": _save(tmp, f"euv_{wl}_age.npy", comp["age"], np.float16),
            "unit": "DN/s",
            "scale": "log",
            "display_range": _log_range(comp["data"]),
            "colormap": f"sdoaia{wl}",
            "sources": comp["sources"],
        }
        if "synthetic" in comp:
            layers[f"euv_{wl}"]["synthetic_file"] = _save(tmp, f"euv_{wl}_synthetic.npy",
                                                          comp["synthetic"], np.float16)
            layers[f"euv_{wl}"]["synthetic_fraction"] = _area_fraction(comp["synthetic"])
    bmax = float(np.nanpercentile(np.abs(br_surface), 99.5))
    layers["br_surface"] = {
        "kind": "magnetogram",
        "file": _save(tmp, "br_surface.npy", br_surface, np.float16),
        "unit": "G", "scale": "linear_symmetric",
        "display_range": [-min(bmax, 50.0), min(bmax, 50.0)],
        "colormap": "gray",
    }
    smax = float(np.nanmax(np.abs(br_source)))
    layers["br_source_surface"] = {
        "kind": "source_surface",
        "file": _save(tmp, "br_source.npy", br_source, np.float16),
        "unit": "G", "scale": "linear_symmetric",
        "display_range": [-smax, smax],
        "colormap": "RdBu_r",
    }

    if open_map is not None:
        layers["open_field"] = {
            "kind": "open_field",
            "file": _save(tmp, "open_field.npy", open_map, np.float16),
            "unit": "", "scale": "linear_symmetric",
            "display_range": [-1.0, 1.0],
            "colormap": "RdBu_r",
        }

    fieldlines = {
        "points": _save(tmp, "lines_points.npy", lines["points"], np.float32),
        "offsets": _save(tmp, "lines_offsets.npy", lines["offsets"], np.int32),
        "bmag": _save(tmp, "lines_bmag.npy", lines["bmag"], np.float32),
        "polarity": _save(tmp, "lines_polarity.npy", lines["polarity"], np.int8),
        "seed_kind": _save(tmp, "lines_seed_kind.npy", lines["seed_kind"], np.int8),
        "count": int(lines["polarity"].size),
        "open_count": int(np.count_nonzero(lines["polarity"])),
        "bmag_range": [float(np.percentile(lines["bmag"], 1)), float(np.percentile(lines["bmag"], 99))],
    }
    field_grid = {
        "file": _save(tmp, "bgrid.npy", grid["b"], np.float32),
        "layout": "[rho, s, phi, xyz]; phi_i = i*2pi/n_phi, s_j = -1 + 2j/(n_s-1), rho_k = k*ln(rss)/(n_rho-1)",
        "n_phi": grid["n_phi"], "n_s": grid["n_s"], "n_rho": grid["n_rho"],
        "unit": "G",
    }

    manifest = {
        "format_version": FORMAT_VERSION,
        "id": sid,
        "time": t.strftime("%Y-%m-%dT%H:%M:%S"),
        "conventions": {
            "frame": "Carrington (HeliographicCarrington, observer=earth); x -> lon 0, z -> solar north",
            "length_unit": "R_sun",
            "textures": "plate carree, row 0 = +90 lat, column 0 starts at lon 0, lon increases with column",
        },
        **meta,
        "layers": layers,
        "fieldlines": fieldlines,
        "field_grid": field_grid,
    }
    (tmp / "manifest.json").write_text(json.dumps(manifest, indent=2))

    if final.exists():
        shutil.rmtree(final)
    tmp.rename(final)
    return final
