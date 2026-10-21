# Sun Viewer: a VR PFSS explorer

Explore the Sun's coronal magnetic field in VR (or on the desktop) from real
observations:

1. **SDO/AIA EUV images → full-sun Carrington texture** on a sphere
   (171 / 193 / 304 Å; the far side is blended from images up to ±13 days away,
   rotated with differential rotation and corrected for limb brightening, and
   every pixel knows how old its data is). From mid-2020 Solar Orbiter's EUI
   joins as a second viewpoint at the snapshot time; from 2025 its inclined
   orbit shows the poles (`solo.py`; e.g. 2025-04-30: unobserved area
   0.78 % -> 0.02 %). What no telescope saw (a polar cap,
   ~1 % of the sphere) is filled by **physics-guided texture synthesis**
   (`holefill.py`: regression on the PFSS open/closed map, image quilting,
   Poisson blending) and flagged in a mask; `compare_holefill.py` evaluates it.
2. **GONG synoptic magnetogram → PFSS model** (potential field source surface,
   solved with `sunkit-magex`).
3. **PFSS → 3-D magnetic field lines**: precomputed lines plus lines you trace
   live by pointing at the surface.

All physics runs in Python ahead of time; Godot only loads and draws the
results. A snapshot is a folder of `.npy` arrays plus `manifest.json`, so
everything the viewer shows can also be opened in Python.

```
python/                    data pipeline (runs outside Godot, or launched from the app)
  build_snapshot.py        CLI: one or more snapshot times → snapshot folders
  validate_snapshot.py     registration checks + quick-look figure for a snapshot
  export_colormaps.py      sunpy/matplotlib colour tables → assets/colormaps/*.png
  sunpipe/
	fetch.py               GONG + AIA downloads with cache (no registration needed)
	euv.py                 function 1: AIA → Carrington composite (+ data age)
	magnetogram.py         synoptic map → PFSS boundary (rolled to start at lon 0)
	pfss_model.py          function 2: magnetogram → PFSS (+ B grid export)
	fieldlines.py          function 3: PFSS → field lines (seeding + tracing)
	export.py              snapshot file format
	config.py              every physics/numerics parameter in one place
data/snapshots/            shipped snapshots (Git LFS)
scenes/main.tscn           entry scene
scripts/
  main.gd                  app glue: library, playback, rig selection, CLI options
  data/                    npy reader, Snapshot, SnapshotLibrary, PipelineRunner
  physics/                 FieldGrid (interactive RK4 tracer), FieldLineSet
  render/                  SunSystem (scene graph + frames), FieldLineMesh, Colormap
  rigs/                    xr_rig.gd (OpenXR), desktop_rig.gd (mouse/keyboard)
  ui/                      ControlPanel (shared), WorldPanel (panel on a quad in VR)
shaders/                   sun surface, source surface, star field, floor grid
tests/                     headless Godot checks (pipeline runner, tracer vs Python)
```

## Running

**Viewer:** open the project in Godot 4.7 and press Play. With an OpenXR runtime
(SteamVR, Oculus/Meta Link, …) and a headset connected it starts in VR,
otherwise in desktop mode.

| VR | Desktop |
|---|---|
| trigger: press panel buttons / trace a field line where you point | left-click on the Sun: trace a field line |
| grip: grab, move and rotate the Sun | right-drag: orbit, wheel: zoom, middle-drag: pan |
| both grips: scale and rotate | |
| left stick: walk, right stick: snap turn / fly up-down | Space: play/pause, ←/→: step in time |
| left Y / menu: show the panel in front of you | Tab: hide panel, R: reset view |

**Getting new data:** use the *Get data* tab in the app, which runs the
pipeline and adds the snapshots to the timeline. Or run it from a terminal:

```bash
python/.venv/Scripts/python python/build_snapshot.py --start 2017-09-03T00:00 --count 8 --step-hours 24 --out data/snapshots
```

Snapshots built from the app go to `user://snapshots`
(`%APPDATA%/Godot/app_userdata/SunViewerClaude/snapshots`). Shipped ones live in
`data/snapshots`. The first snapshot of a period downloads roughly 40 AIA
images (~1 MB each); later dates reuse the cache in `python/cache/`.

**Setting up Python** (once, Python 3.11):

```bash
py -3.11 -m venv python/.venv
python/.venv/Scripts/python -m pip install -r python/requirements.txt
```

The app looks for Python at `sun_viewer/pipeline/python_executable` in
Project Settings.

**Two styles, two quality levels.** *Explore* (default) is for the public:
plain-language menus, a warm HDR Sun with relief and limb glow, a PFSS-shaped
corona, glowing field-line ribbons with light pulses along the field, the
current sheet as a 3-D surface, bloom, and smooth rotation/cross-fades between
snapshots during playback. *Science* shows the exact colour tables and thin
lines. *Powerful* targets desktop GPUs; *Performance* (fewer lines, no relief,
less bloom) targets standalone headsets and integrated GPUs.

**Extra sharp snapshots.** `build_snapshot.py --hires` (or *Extra sharp* under
*Get new data*) builds 4096 x 2048 textures, using the full-resolution AIA
images (via the Virtual Solar Observatory, ~12 MB each) for the Earth-facing
side. About 4 minutes per snapshot and roughly 3x the memory: desktop only.

**How the far side keeps its detail.** Images are blended in two bands: the
coarse brightness is averaged (no seams), the fine detail comes from the single
best view of each pixel (`euv.py`, two-band blending). Averaging views taken
days apart would blur the quickly changing quiet-Sun detail.

**Time playback.** Play runs continuously: solar time advances at a chosen
number of days per second, and every frame shows the Sun interpolated between
the two neighbouring snapshots (smooth rotation, cross-faded images, field
lines and current sheet). The *From / To* range is loaded and its meshes are
built before playback starts, so it never pauses (about 25 MB of RAM and GPU
memory per snapshot; up to 60 snapshots at *Powerful*, 15 at *Performance*).

**Figures from the command line** (user arguments after `--`, see `scripts/main.gd`
for all, e.g. `--style=science`, `--quality=performance`, `--synthetic`,
`--camera=yaw,pitch,distance`, `--play`):

```bash
godot --path . -- --desktop --snapshot=20170906T0000 --layer=euv_193 --source-surface --grid --seeds="120,-9;300,10" --screenshot=fig.png
```

**Checks**

```bash
python/.venv/Scripts/python python/validate_snapshot.py data/snapshots/20170906T0000 --png check.png
godot --headless --path . -s tests/test_tracer.gd
godot --headless --path . -s tests/test_pipeline_runner.gd
```

## Conventions (the data contract between Python and Godot)

* **Frame:** Carrington heliographic (observer = Earth). Cartesian x points to
  Carrington longitude 0, z to solar north, and lengths are in R☉.
* **Textures:** plate carrée, row 0 = +90° latitude, column 0 starts at
  longitude 0°, longitude increases with column. Values are physical
  (DN/s for EUV, Gauss for Br), with NaN where there is no data. Colour scales
  are applied in the shader.
* **In Godot** only two nodes know how the Sun sits in the room:
  `SunSystem/Orientation` turns the sub-Earth point (L0, B0) towards +Z (Earth),
  and `Orientation/Carrington` swaps axes so solar north is up. Everything
  below them is in Carrington coordinates.

## Swapping parts

Each step sits behind a small interface so it can be replaced:

| Want to change… | Replace | Keep |
|---|---|---|
| data source (e.g. HMI synoptic maps, Fido) | `sunpipe/fetch.py` | return a local file path |
| coronal model (e.g. spherical-harmonic PFSS, NLFFF) | `sunpipe/pfss_model.py` (`solve`, `sample_b`, `export_grid`) | Carrington-Cartesian B |
| seeding strategy | `sunpipe/fieldlines.py: make_seeds` | arrays in `trace()` |
| line rendering (ribbons/tubes) | `scripts/render/field_line_mesh.gd` | `build(lines, options) -> Mesh` |
| interactive tracer (e.g. compute shader) | `scripts/physics/field_grid.gd` | `sample(p)`, `trace(seed)` |
| surface look | `shaders/sun_surface.gdshader` | uniforms set in `SunSystem._apply_surface_layer` |

## Scientific caveats (worth stating in a write-up)

* **PFSS** assumes no currents (∇×B = 0) below rss = 2.5 R☉. Active-region
  fields, which are strongly sheared before flares, are therefore only
  approximated. The source-surface radius is a free parameter (`--rss`).
* **Synoptic magnetograms** are assembled over a full rotation. The far side and
  the poles are weeks old or poorly observed (GONG `mrzqs` fills the poles).
* **EUV far side** comes from older images. The *data age* overlay shows how
  old each pixel is. Seams between images remain (centre-to-limb variation,
  real evolution), and |lat| > ~70° is left empty because Earth only sees the
  poles at grazing angles.
* **Interactive lines** use a coarser copy of B (180 × 91 × 31 in φ, sin lat,
  ln r) and fixed-step RK4. `tests/test_tracer.gd` measures how far they
  deviate from the Python lines.
* **AIA intensities** are normalised by exposure time but not corrected for
  instrument degradation (use `aiapy` for quantitative work across years).
  During large flares AIA shortens its exposures, so the image is noisier.
