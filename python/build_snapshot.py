"""
Build one or more viewer snapshots.

Examples
--------
  python build_snapshot.py --time 2017-09-06T12:00 --out ../data/snapshots
  python build_snapshot.py --start 2017-09-04T12:00 --count 5 --step-hours 24 --out ...

Godot calls this script and follows the ``@@PROGRESS`` lines on stdout
(see sunpipe/progress.py).
"""
import argparse
import sys
import time as _time
import traceback
import warnings
from datetime import datetime, timedelta
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
# One output stream only: Godot reads stdout, and an unread stderr pipe could
# fill up and block the process.
sys.stderr = sys.stdout
# Godot reads the pipe as UTF-8; Windows would otherwise write cp1252 ("±" -> "�").
sys.stdout.reconfigure(encoding="utf-8")

from sunpipe import progress as P                                   # noqa: E402
from sunpipe.config import PIPELINE_REVISION, PipelineConfig        # noqa: E402
from sunpipe.export import snapshot_id                              # noqa: E402


def parse_time(s: str) -> datetime:
    for fmt in ("%Y-%m-%dT%H:%M:%S", "%Y-%m-%dT%H:%M", "%Y-%m-%d %H:%M", "%Y-%m-%d"):
        try:
            return datetime.strptime(s, fmt)
        except ValueError:
            pass
    raise argparse.ArgumentTypeError(f"Unrecognised time '{s}' (use YYYY-MM-DDTHH:MM)")


def build_one(t: datetime, out_root: Path, cfg: PipelineConfig, stage: P.Stage) -> Path:
    # Imports are deferred so `--help` and argument errors are instant.
    import astropy.units as u
    import numpy as np
    from sunpy.coordinates import sun

    from sunpipe import euv, export, fetch, fieldlines, grids, holefill, magnetogram, pfss_model

    stage(0.0, f"{t:%Y-%m-%d %H:%M}: fetching the synoptic magnetogram")
    mag_path, mag_source = fetch.fetch_magnetogram(t, cfg.cache_dir)
    br_map = magnetogram.load_synoptic_map(mag_path)

    stage(0.08, "solving PFSS")
    out = pfss_model.solve(br_map, cfg.pfss.source_surface_radius, cfg.pfss.n_radial)

    stage(0.15, "tracing field lines")
    lines = fieldlines.trace(out, br_map, cfg.fieldlines)

    stage(0.25, "resampling B grid")
    g = cfg.grid
    grid = pfss_model.export_grid(out, g.n_phi, g.n_s, g.n_rho)
    mg = cfg.magnetogram
    br_surface = grids.cea_to_car(np.asarray(br_map.data, float), mg.width, mg.height)
    br_source = grids.cea_to_car(pfss_model.source_surface_br(out), mg.width // 2, mg.height // 2)

    stage(0.27, "mapping open and closed field")
    open_map = fieldlines.open_field_map(out)

    composites = euv.build_composite(t, cfg.euv, cfg.cache_dir, report=stage.sub(0.3, 0.93))
    if cfg.euv.fill_holes:
        stage(0.94, "filling unobserved regions (texture synthesis)")
        holefill.fill_composite(composites, open_map, br_surface)

    stage(0.96, "writing files")
    meta = {
        "observer": {
            "name": "earth",
            "carrington_longitude_deg": float(sun.L0(t).to_value(u.deg)),
            "b0_deg": float(sun.B0(t).to_value(u.deg)),
            "distance_au": float(sun.earth_distance(t).to_value(u.AU)),
        },
        "carrington_rotation": float(sun.carrington_rotation_number(t)),
        "build": {"mode": cfg.mode},
        "magnetogram": {"source": mag_source, "file": mag_path.name,
                        "time": br_map.date.isot},
        "pfss": {"solver": "sunkit-magex finite-difference",
                 "source_surface_radius": cfg.pfss.source_surface_radius,
                 "n_radial": cfg.pfss.n_radial,
                 "grid_shape_s_phi": list(br_map.data.shape)},
        "euv": {"source": "JSOC AIA synoptic (level 1.5, 1024^2)",
                "mu_min": cfg.euv.mu_min,
                "fill_cadence_days": cfg.euv.fill_cadence_days,
                "fill_span_days": cfg.euv.fill_span_days,
                "differential_rotation": cfg.euv.differential_rotation,
                "fill_future": cfg.euv.fill_future,
                "stereo_a": cfg.euv.stereo_a,
                "solar_orbiter": cfg.euv.solar_orbiter,
                "solar_orbiter_from": cfg.euv.solo_from.date().isoformat(),
                "holes_filled": cfg.euv.fill_holes,
                "hires": cfg.euv.hires,
                "pipeline_revision": PIPELINE_REVISION,
                "texture_size": [cfg.euv.width, cfg.euv.height]},
    }
    return export.write_snapshot(out_root, t, meta, composites, br_surface, br_source, lines, grid,
                                 open_map=open_map)


def _exists(folder: Path, hires: bool) -> bool:
    """A finished snapshot at the requested resolution is already there."""
    import json
    man = folder / "manifest.json"
    if not man.exists():
        return False
    try:
        euv = json.loads(man.read_text()).get("euv", {})
        return bool(euv.get("hires", False)) == hires and euv.get("pipeline_revision") == PIPELINE_REVISION
    except ValueError:
        return False


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--time", type=parse_time, action="append", default=[],
                    help="snapshot time (UTC), may be repeated")
    ap.add_argument("--start", type=parse_time, help="first time of a series")
    ap.add_argument("--count", type=int, default=1, help="number of snapshots in the series")
    ap.add_argument("--step-hours", type=float, default=24.0, help="spacing of the series")
    ap.add_argument("--out", type=Path, required=True, help="snapshot root directory")
    ap.add_argument("--cache", type=Path, help="download cache directory")
    ap.add_argument("--skip-existing", action="store_true", help="don't rebuild snapshots that exist")
    ap.add_argument("--no-diffrot", action="store_true", help="disable differential rotation of fill images")
    ap.add_argument("--no-fill", action="store_true", help="leave unobserved regions empty (NaN)")
    ap.add_argument("--stereo", action="store_true", help="add STEREO-A/EUVI as a second observer")
    ap.add_argument("--no-solo", action="store_true",
                    help="don't use Solar Orbiter EUI for the pole AIA cannot see (from 2025)")
    ap.add_argument("--hires", action="store_true",
                    help="4096 x 2048 textures with full-resolution AIA for the snapshot (larger download)")
    ap.add_argument("--rss", type=float, help="source surface radius (R_sun)")
    ap.add_argument("--quick", action="store_true", help="fewer seeds and fill images (for testing)")
    args = ap.parse_args(argv)

    times = list(args.time)
    if args.start:
        times += [args.start + timedelta(hours=args.step_hours * k) for k in range(args.count)]
    if not times:
        ap.error("give --time or --start")

    cfg = PipelineConfig()
    if args.cache:
        cfg.cache_dir = args.cache
    if args.no_diffrot:
        cfg.euv.differential_rotation = False
    if args.no_fill:
        cfg.euv.fill_holes = False
    if args.stereo:
        cfg.euv.stereo_a = True
    if args.no_solo:
        cfg.euv.solar_orbiter = False
    if args.hires:
        cfg.mode = "extra_sharp"
        cfg.euv.hires = True
        cfg.euv.width, cfg.euv.height = 4096, 2048
    if args.rss:
        cfg.pfss.source_surface_radius = args.rss
    if args.quick:
        cfg.mode = "data_saver" if not args.hires else cfg.mode
        cfg.fieldlines.n_uniform_seeds = 150
        cfg.fieldlines.n_flux_weighted_seeds = 150
        cfg.fieldlines.n_source_surface_seeds = 60
        cfg.euv.fill_cadence_days = 6.0
    args.out.mkdir(parents=True, exist_ok=True)
    warnings.simplefilter("ignore")
    from sunpipe import fetch
    fetch.remember_down_hosts(cfg.cache_dir)     # servers an earlier run gave up on

    failures = 0
    for n, t in enumerate(times):
        stage = P.Stage(n / len(times), (n + 1) / len(times))
        if args.skip_existing and _exists(args.out / snapshot_id(t), cfg.euv.hires):
            P.log(f"{t:%Y-%m-%d %H:%M}: exists, skipping")
            P.done(args.out / snapshot_id(t))
            continue
        t0 = _time.time()
        try:
            folder = build_one(t, args.out, cfg, stage)
            P.log(f"{t:%Y-%m-%d %H:%M}: done in {_time.time() - t0:.0f} s -> {folder}")
            P.done(folder)
        except Exception as exc:          # keep going with the rest of the series
            failures += 1
            traceback.print_exc(file=sys.stdout)
            P.error(f"{t:%Y-%m-%d %H:%M}: {exc}")
    P.progress(1.0, "finished")
    return 1 if failures == len(times) else 0


if __name__ == "__main__":
    sys.exit(main())
