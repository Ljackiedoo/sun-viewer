"""
Central configuration for the snapshot pipeline.

Every tunable number lives here so that the physics choices are visible in one
place (and can be quoted in a thesis). Command-line flags in build_snapshot.py
override these defaults.
"""
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path

PIPELINE_DIR = Path(__file__).resolve().parent.parent
DEFAULT_CACHE_DIR = PIPELINE_DIR / "cache"

# Bumped whenever the on-disk snapshot format changes; Godot checks it.
FORMAT_VERSION = 1
# Bumped when the pipeline's output changes visibly (not the format), so that
# re-requesting a date rebuilds snapshots made by an older pipeline.
PIPELINE_REVISION = 3


@dataclass
class EUVConfig:
    wavelengths: tuple = (171, 193, 304)
    # Output Carrington (plate carree) grid for the EUV textures. 2048 wide is
    # 0.18 deg per pixel, about what the 1024^2 AIA synoptic images resolve at
    # disc centre (finer needs full-resolution AIA and 4x the GPU memory).
    width: int = 2048
    height: int = 1024
    # High resolution (--hires): 4096 x 2048 textures and the full-resolution
    # AIA image (VSO) for the snapshot itself. ~36 MB more download per
    # snapshot and 4x the GPU memory: desktop only.
    hires: bool = False
    # Pixels whose cosine of heliocentric angle mu is below this are treated as
    # unusable. 0.1 (not 0.25) because the centre-to-limb correction and the
    # mu**3 blend weights keep grazing views from mattering where anything
    # better exists, while they are the only real data of the near pole
    # (on 2017-09-06: polar hole 4.0 % of the sphere at 0.25, 1.3 % at 0.1).
    mu_min: float = 0.1
    # Fill what no instrument saw (a polar cap) by texture synthesis
    # (holefill.py); filled pixels are flagged in a mask.
    fill_holes: bool = True
    # Far side is filled with older images, sampled every `fill_cadence_days`
    # going back `fill_span_days` (one synodic rotation covers everything).
    fill_cadence_days: float = 2.0
    fill_span_days: float = 26.0
    # Also use images AFTER the snapshot: half the span goes back, half forward,
    # so the oldest data is ~half as old and the seam moves to the far side.
    # Only for retrospective snapshots (future images of "now" don't exist,
    # so they are skipped). On by default; the near side is identical either way.
    fill_future: bool = True
    # Add STEREO-A/EUVI at the snapshot time as a second observer (sees part
    # of the far side now). Skipped when it has no usable overlap with AIA.
    stereo_a: bool = False
    # EUVI cadence varies by channel and year, so search further than for AIA.
    stereo_window_minutes: int = 120
    # Use Solar Orbiter EUI/FSI at the snapshot time to cover the pole that
    # AIA cannot see, and only that (euv._fill_from_pole_view): blended in
    # everywhere, its mostly coarser views made the maps visibly blurrier.
    # Only from `solo_from`: the Venus flyby of 18 Feb 2025 tilted its orbit
    # to ~17 deg; before that it saw the poles no better than Earth does.
    # Skipped automatically when there is no data (--no-solo: never).
    solar_orbiter: bool = True
    solo_from: datetime = datetime(2025, 3, 1)
    solo_window_minutes: int = 60
    # Rotate older images forward to the snapshot time with differential
    # rotation (sunpy.coordinates.propagate_with_solar_surface).
    differential_rotation: bool = True
    # Search window when the exact AIA timestamp is missing.
    search_window_minutes: int = 60


@dataclass
class PFSSConfig:
    source_surface_radius: float = 2.5   # R_sun
    n_radial: int = 40                   # cells in rho = ln(r)


@dataclass
class FieldLineConfig:
    # Seeds near the photosphere, half uniform, half weighted by |Br| so strong
    # active regions get proportionally more lines.
    n_uniform_seeds: int = 500
    n_flux_weighted_seeds: int = 700
    seed_radius: float = 1.02            # R_sun
    # Seeds just below the source surface to sample the open flux / HCS.
    n_source_surface_seeds: int = 250
    source_seed_radius_fraction: float = 0.98
    step_size: float = 0.5               # fraction of a radial cell
    min_points: int = 4                  # drop degenerate lines
    random_seed: int = 42


@dataclass
class FieldGridConfig:
    """Coarse copy of B exported for interactive tracing inside Godot."""
    n_phi: int = 180
    n_s: int = 91
    n_rho: int = 31


@dataclass
class MagnetogramConfig:
    # Plate carree texture size for display of the surface Br.
    width: int = 720
    height: int = 360


@dataclass
class PipelineConfig:
    cache_dir: Path = DEFAULT_CACHE_DIR
    euv: EUVConfig = field(default_factory=EUVConfig)
    pfss: PFSSConfig = field(default_factory=PFSSConfig)
    fieldlines: FieldLineConfig = field(default_factory=FieldLineConfig)
    grid: FieldGridConfig = field(default_factory=FieldGridConfig)
    magnetogram: MagnetogramConfig = field(default_factory=MagnetogramConfig)
    # How much was built: "data_saver" (--quick: fewer far-side images and
    # field lines), "standard", or "extra_sharp" (--hires). Recorded in the manifest.
    mode: str = "standard"
