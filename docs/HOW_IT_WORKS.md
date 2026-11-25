# How the Sun Viewer works

This document explains the whole project in one place: what each part does,
why it is built that way, and how the parts fit together. It is meant to be
read from top to bottom once (about an hour), then used as a map. The
rendering side is explained in much more detail, line by line, in
[GRAPHICS_GUIDE.md](GRAPHICS_GUIDE.md).

Contents

1. [The big picture](#1-the-big-picture)
2. [The data contract: what a snapshot is](#2-the-data-contract-what-a-snapshot-is)
3. [The pipeline (Python)](#3-the-pipeline-python)
4. [The viewer (Godot)](#4-the-viewer-godot)
5. [Following things through the whole system](#5-following-things-through-the-whole-system)
6. [Why it is built this way](#6-why-it-is-built-this-way)
7. [Where to change what](#7-where-to-change-what)
8. [Limitations to state in a write-up](#8-limitations-to-state-in-a-write-up)
9. [Glossary](#9-glossary)

---

## 1. The big picture

The viewer shows the Sun on a chosen date, built from real observations:

- the **surface** in extreme ultraviolet (SDO/AIA images, 171 / 193 / 304 Å),
  wrapped all the way around the sphere,
- the **magnetic field** above it: a model (PFSS) computed from a magnetogram,
  drawn as glowing field lines, plus the corona and the heliospheric current
  sheet that the model predicts,
- **time**: a series of snapshots that can be played like a film.

The project has two halves that never run at the same time on the same data:

```
          OFFLINE (Python, seconds to minutes per date)              REAL TIME (Godot, 72+ frames per second)

  internet ──► python/build_snapshot.py ──► snapshot folder ──► scripts/  +  shaders/  ──► screen / VR headset
   (GONG/HMI,     sunpipe/*.py               (.npy arrays +       load, arrange, draw,
    AIA, SolO)    physics + images            manifest.json)       interact, play
```

**Why two halves?** The physics (solving the PFSS model, tracing 1 450 field
lines, blending 40 images onto a sphere) takes tens of seconds. A VR headset
needs a new frame every 14 ms. So everything slow happens beforehand, in
Python, where the scientific libraries are (sunpy, astropy, sunkit-magex), and
the result is written to disk. Godot only loads ready-made arrays and draws
them. The only physics Godot does itself is tracing a single field line where
you point, using a coarse copy of the field (section 4.5).

The viewer can start the pipeline itself (*Get new data*): it runs Python as a
child process and watches its progress (section 5.4).

### Map of the files

```
python/
  build_snapshot.py        the pipeline's entry point (command line); builds one or more snapshots
  validate_snapshot.py     checks a built snapshot (field lines vs B grid, images vs magnetogram)
  compare_holefill.py      evaluates hole filling by hiding real data and filling it
  export_colormaps.py      writes the colour tables used by the viewer (assets/colormaps)
  sunpipe/                 the pipeline itself, one module per job:
    config.py                every tunable number, in one place
    fetch.py                 downloads (GONG, HMI, AIA, full-resolution AIA) with cache and retries
    solo.py, stereo.py       extra observers: Solar Orbiter EUI, STEREO-A EUVI
    magnetogram.py           synoptic magnetogram -> PFSS lower boundary
    pfss_model.py            the PFSS model: solve, sample B, export a coarse B grid
    fieldlines.py            seeds, tracing, tidying lines, open/closed map
    euv.py                   images -> Carrington composite of the whole sphere
    holefill.py              fill what no telescope saw (texture synthesis)
    grids.py                 the two map projections (CEA, plate carree)
    export.py                writes the snapshot folder
    progress.py              the "@@PROGRESS" lines Godot reads

scenes/main.tscn           the one scene: Main, WorldEnvironment, SunSystem, SnapshotLibrary, PipelineRunner, Floor
scripts/
  main.gd                  SunViewerApp: owns everything, time, playback, command-line options
  data/                    reading snapshots: npy.gd, snapshot.gd, snapshot_library.gd, pipeline_runner.gd
  physics/                 field_line_set.gd (the Python lines), field_grid.gd (interactive tracer)
  render/                  sun_system.gd (the Sun and everything attached), ribbon_mesh.gd,
                           field_line_mesh.gd, current_sheet_mesh.gd, regions.gd,
                           picture_settings.gd, colormap.gd, ephemeris.gd (planets, the
                           Sun's rotation), celestial.gd (planets, orbits, sky names)
  rigs/                    desktop_rig.gd (mouse + 2-D panel), xr_rig.gd (VR controllers + panel on a quad)
  ui/                      control_panel.gd, library_section.gd, ui_kit.gd, layer_info.gd, world_panel.gd
shaders/                   one shader per visible layer, plus noise.gdshaderinc (shared noise)
tests/                     headless Godot checks
data/snapshots/            snapshots shipped with the project (Sept 2017)
```

---

## 2. The data contract: what a snapshot is

A **snapshot** is one moment in time, stored as a folder named after it
(`20170906T0000` = 6 Sept 2017, 00:00 UT). Python writes it, Godot reads it,
and nothing else connects the two halves. That is what makes either half
replaceable.

| File | Shape, type | Content |
|---|---|---|
| `manifest.json` | text | time, observer position, build mode, data sources, display ranges, what each file is |
| `euv_171.npy`, `euv_193.npy`, `euv_304.npy` | (1024, 2048) float16 | brightness, DN/s, the whole sphere |
| `euv_*_age.npy` | same | how many days lie between each pixel's image and the snapshot time |
| `euv_*_synthetic.npy` | same | 1 where the pixel was filled in (no telescope saw it) |
| `br_surface.npy` | (360, 720) | radial magnetic field at the surface, gauss |
| `br_source.npy` | (180, 360) | radial field on the source surface (r = 2.5), gauss |
| `open_field.npy` | (180, 360) | +1 / −1 where field lines leave to space (outward / inward), 0 closed |
| `lines_points.npy`, `lines_offsets.npy`, `lines_bmag.npy`, `lines_polarity.npy`, `lines_seed_kind.npy` | flat arrays | all field lines, see below |
| `bgrid.npy` | (31, 91, 180, 3) float16 | coarse copy of the 3-D field B, for tracing in Godot |

Two conventions make every file mean the same thing everywhere:

- **Frame: Carrington.** All positions use the Carrington coordinate system,
  which rotates with the Sun (longitude 0 is a fixed meridian on the Sun, the
  z axis is the rotation axis, lengths in solar radii R☉). A feature on the
  Sun keeps its Carrington coordinates while the Sun rotates. Only one place in
  the viewer turns the Carrington frame so that the side facing Earth on that
  date faces Earth (section 4.3).
- **Textures: plate carrée.** Every map is a longitude × latitude grid: row 0
  is the north pole, column 0 starts at longitude 0, longitude increases with
  the column. Values are physical units (DN/s, gauss), NaN where there is no
  data. The colours are applied only in the shader, so Science style can show
  exact colour tables and Explore can choose its own palette from the same
  data.

**Field lines in flat arrays.** 1 450 lines of different lengths are stored as
one long list of points plus an index: line *l* is
`points[offsets[l] : offsets[l+1]]`. Per point there is |B|, per line its
polarity (closed, or open outward / inward) and which seeding strategy made it.
This is the standard way to store ragged data compactly ("CSR" layout).

**Why `.npy`?** It is NumPy's own format: a short text header (type and shape)
followed by the raw bytes. Godot reads it with ~100 lines of code
(`scripts/data/npy.gd`), and the same files open in Python with `np.load`, so
everything the viewer shows can be checked in a notebook.

---

## 3. The pipeline (Python)

`python/build_snapshot.py → build_one(t)` runs these steps in order. The
progress bar in the viewer follows the same order.

```
 time t
   │
   ├─ 1. magnetogram ── fetch.fetch_magnetogram ── magnetogram.load_synoptic_map
   │                                                    │ Br on the whole sphere (360 x 180)
   ├─ 2. PFSS model  ── pfss_model.solve ◄──────────────┘
   │                        │ the 3-D field B everywhere between r = 1 and 2.5
   ├─ 3. field lines ── fieldlines.trace, export_grid, source_surface_br, open_field_map
   │
   ├─ 4. EUV images  ── euv.build_composite ── fetch (AIA, ~40 images), solo, stereo
   │                        │ three whole-sphere textures + data age
   ├─ 5. hole filling ─ holefill.fill_composite  (uses the open/closed map from step 3)
   │
   └─ 6. export ─────── export.write_snapshot  ──►  data/snapshots/<id>/  or  user://snapshots/<id>/
```

### 3.1 `build_snapshot.py`: the conductor

Parses the command line (`--time`, or `--start --count --step-hours` for a
series; `--quick` = data saver, `--hires` = extra sharp), sets up the
configuration, and calls `build_one` for every time. Things worth knowing:

- **`--skip-existing`** skips snapshots that already exist with the same
  resolution and `PIPELINE_REVISION`. The revision number in `config.py` goes
  up whenever the pipeline's output changes, so old snapshots get rebuilt.
- **One failure doesn't stop a series**: each time is wrapped in try/except,
  reported as `@@ERROR`, and the next one is built.
- **Output for Godot** goes only to stdout, as UTF-8 (Windows would otherwise
  use its own code page and garble "°" and "Å").
- The **build mode** (data saver / standard / extra sharp) is written into the
  manifest.

### 3.2 `fetch.py`: getting data

Every download goes through `_download(url, file)`, which does nothing if the
file is already in the cache (`python/cache/`), and writes atomically (to
`.part`, then renames), so an interrupted download never leaves a broken file.

| Data | Function | Source | Notes |
|---|---|---|---|
| magnetogram | `fetch_gong` | NSO GONG, hourly synoptic maps | the normal source |
| magnetogram (fallback) | `fetch_hmi_synoptic` | JSOC, SDO/HMI, one map per Carrington rotation | used when GONG is unreachable; a rotation map, so up to ~2 weeks old on the near side |
| AIA images | `fetch_aia` | JSOC, "synoptic" 1024² images every 2 minutes | walks outward from *t* until it finds a good image |
| full-resolution AIA | `fetch_aia_full` | VSO (sunpy Fido) | extra sharp only; the server needs ~100 s to prepare each file |
| Solar Orbiter EUI | `solo.fetch_eui` | ESA archive (sunpy-soar) | only from March 2025, only for the pole AIA cannot see; remembers dates without data; `--no-solo` turns it off |
| STEREO-A EUVI | `stereo.fetch_euvi` | STEREO Science Center | off by default |

**Robustness, because data servers fail.** `_get` retries 3 times with pauses.
A server that still doesn't answer is written to `cache/down_hosts.json` and
skipped for an hour, also by later builds, so the next download switches to the
alternative at once instead of waiting for timeouts again. `fido_fetch` gives
sunpy downloads a 10-minute read timeout (the slow full-resolution exports) and
retries failed files once.

### 3.3 `magnetogram.py`: the lower boundary

A **synoptic magnetogram** is a map of the radial magnetic field Br over the
whole Sun, assembled from many days of observations (the Sun rotates every 27
days, so each longitude is seen face-on once per rotation). It is the bottom
boundary condition of the PFSS model. `load_synoptic_map` does three things:

1. averages large maps (HMI: 3600 × 1440) down to 360 × 180, the grid the
   PFSS solver runs on (its cost grows quickly with size),
2. **rolls** the map so its left edge is at Carrington longitude 0: the solver
   measures longitude from the map's edge, so after the roll its longitude *is*
   Carrington longitude, and no offset has to be carried around,
3. replaces missing values by 0 (the solver needs a value everywhere).

The map is in **CEA** projection (rows equally spaced in sin(latitude), so
every pixel covers the same area), which is what the solver expects.
`grids.py` converts between CEA and the plate carrée textures.

### 3.4 `pfss_model.py`: the magnetic field everywhere

**PFSS** (potential field source surface) is the simplest global model of the
corona's magnetic field. It assumes there are **no electric currents** between
the surface and a sphere at r = 2.5 R☉ (the "source surface"). Without
currents, B = −∇Ψ for a potential Ψ, and Ψ satisfies Laplace's equation, which
is fast to solve. Two boundary conditions: Br at r = 1 comes from the
magnetogram; at r = 2.5 the field is forced to be purely radial (beyond that,
the solar wind drags it outward). sunkit-magex solves it with finite
differences on a grid in (ln r, sin latitude, longitude).

- `solve(br_map, rss, n_radial)`: the solution object.
- `sample_b(points)`: B at any points (used by the validator).
- `export_grid(...)`: B resampled onto a small regular grid
  (180 × 91 × 31, in longitude × sin latitude × ln r) for interactive tracing
  in Godot. Coarse on purpose: 3 MB as float16.
- `source_surface_br(...)`: Br at r = 2.5. Where it changes sign is the
  heliospheric current sheet.

### 3.5 `fieldlines.py`: which lines to draw

A field line is a curve that follows B. Which lines you draw decides what the
picture "says", so three seeding strategies are combined (`make_seeds`):

| Kind | Count | Where | Shows |
|---|---|---|---|
| uniform | 500 | evenly over the sphere (Fibonacci points), r = 1.02 | the global structure |
| flux-weighted | 700 | more where \|Br\| is strong | the dense loops of active regions |
| source surface | 250 | just below r = 2.5 | the open field that feeds the solar wind |

`trace` follows B from every seed in both directions (sunkit-magex's tracer)
and stores the result in the flat arrays of section 2. Every line goes through
`clean_line` first: near the surface the tracer can "crawl" (hundreds of tiny
steps, small jumps, sometimes a step back), which looked like kinks once the
lines were drawn as glowing ribbons. It keeps a point only every 0.004 R☉ of arc
length, trims the crawling ends, removes spikes, smooths lightly and
resamples evenly.

`open_field_map` traces one line from the centre of every 1° pixel (64 800
lines, ~5 s) and records
whether it reaches the source surface (open: +1 or −1 by its polarity) or
returns to the surface (closed: 0). Open regions are **coronal holes**: dark in
EUV, the source of the fast solar wind. The map is used three times: by the
hole filling (dark texture belongs in open regions), by the corona shader
(dark above open field), and by the region labels in the viewer.

### 3.6 `euv.py`: wrapping images around the sphere

One AIA image shows only the Earth-facing half of the Sun, and its edges are
seen at grazing angles. To cover the whole sphere, `build_composite` blends
about 15 dates per wavelength: the snapshot itself plus images every 2 days up
to ±15 days around it (the far side was facing Earth about two weeks earlier
or later). For every image:

1. **Where does each texture pixel appear in this image?** (`_Sampler`) For
   every pixel of the 2048 × 1024 map: its point on the Sun, rotated to the
   image's time with **differential rotation** (the equator turns faster than
   the poles), projected into the image (astropy coordinate transforms). This
   is the slowest part, so it is computed on every 4th row and column and
   interpolated: positions vary smoothly, and the error (~0.02″) is far below
   a pixel (2.4″). The same pass gives **μ**, the cosine of the viewing angle
   (1 = face-on, 0 = at the limb).
2. **Sample** the image there (bilinear), and drop pixels with μ < 0.1.
3. **Centre-to-limb correction**: EUV gets brighter towards the limb (you look
   through more corona). Each instrument's profile I(μ)/I(1) is measured from
   its first image (median brightness per μ bin) and divided out, so values
   mean "as seen face-on".
4. **Gain matching**: each image is scaled to agree with its neighbour in time
   where both see the surface well (median ratio, robust against changes).
   This chains the brightness scale outward from the snapshot image.
5. **Blend**, in log brightness, with weights μ³ × e^(−age/5 days): face-on and
   recent views dominate; grazing views only count where nothing better
   exists. **Two bands** (`_add_image`): the smooth part (Gaussian blur, σ ≈ 2°)
   is averaged with these weights, so there are no seams; the fine detail is
   averaged with weights to the power 30, so it comes almost entirely from the
   single best view. Averaging fine detail from days apart would blur it,
   because small structures change within hours.
6. The snapshot image itself is laid on top wherever it sees the surface
   well (μ ≥ 0.5): the Earth-facing side is exactly what was observed that day.

Downloads run in 8 threads, image preparation in 4 threads, but blending
happens strictly in time order (the gains chain from image to image). The
coordinate transforms are done one thread at a time (`_TRANSFORM_LOCK`):
sunpy switches differential rotation on through a global flag, and with
several threads one of them switched it off while another was still
transforming, so random images were mapped without it and two builds of the
same date differed. With the lock, builds are reproducible.
STEREO-A (with `--stereo`, off by default) can be added as an extra observer at
the snapshot time, gain-matched to the AIA snapshot image.

Solar Orbiter EUI is used differently: not blended in (its views, mostly coarser
than AIA's, made the maps visibly blurrier), but only to cover what the blend
leaves empty, the pole tilted away from Earth (`_fill_from_pole_view`). Only from
March 2025 (`solo_from` in `config.py`): the Venus flyby of 18 February 2025
tilted its orbit to about 17°, so it sees that pole; before, it saw the poles no
better than Earth. Its brightness is matched to the finished blend in a 5° ring
around the hole and faded in over the inner 3°, so no seam shows. These texels
are real observations, so they are not flagged as filled-in.

### 3.7 `holefill.py`: what no telescope saw

From Earth's orbit, one polar cap (about 1 % of the sphere) is never seen,
because Earth stays within 7.25° of the solar equator. Instead of leaving a
grey hole, it is filled with plausible texture, and every filled pixel is
recorded in the `_synthetic` mask, which the viewer can show
(*Show filled-in areas*). From March 2025, Solar Orbiter covers part or all of
that cap with real data first (section 3.6); only what is still empty is
synthesised. Per hole (`fill_hole`):

1. **Flatten**: resample the cap into a local equal-area map centred on the
   hole (a plate carrée map is badly stretched near the poles).
2. **Large scale from physics**: in a ring around the hole, fit brightness
   against the open/closed map and |Br|; predict inside; continue the fit's
   error into the hole smoothly (Laplace's equation).
3. **Small scale from real texture** (image quilting): copy patches of
   observed texture from the ring, preferring patches from the same field type
   (coronal-hole texture into coronal holes).
4. **Hide the seams** (Poisson blending): keep the synthesised gradients, but
   make the values match the observation at the edge.
5. Map the result back onto the texture.

`compare_holefill.py` measures how well this works by hiding real data and
filling it.

### 3.8 `export.py`, `config.py`, `progress.py`

`export.write_snapshot` writes all arrays as float16 (half the size; enough
precision for display) into a temporary folder and renames it at the end, so
the viewer never sees a half-written snapshot. It also computes display ranges
(robust percentiles) and the filled fraction for the manifest.

`config.py` holds every number that matters (wavelengths, texture size, μ
limit, blending cadence, seed counts, source-surface radius, grid sizes),
with a comment saying why. If you want to cite a parameter, it is there.

`progress.py` prints the lines the viewer reads: `@@PROGRESS 0.45 message`,
`@@DONE folder`, `@@ERROR message`; everything else is shown as a log line.

---

## 4. The viewer (Godot)

### 4.1 The scene and the app

`scenes/main.tscn` contains only a few nodes; everything else is built in
code, so it is readable in one place:

```
Main (scripts/main.gd: SunViewerApp)
├── WorldEnvironment      the night sky (sky.gdshader), tone mapping, glow
├── Floor                 a grid on the floor in VR (comfort), hidden on the desktop
├── SunSystem             the Sun and everything attached to it (sun_system.gd)
├── SnapshotLibrary       finds and loads snapshots (snapshot_library.gd)
├── PipelineRunner        runs Python for new data (pipeline_runner.gd)
└── (added at start)      DesktopRig or XRRig, which also creates the control panel
```

**`SunViewerApp` (main.gd)** is the conductor of the viewer. It:

- reads the command-line options (all listed at the top of the file:
  `--snapshot`, `--style`, `--screenshot`, `--picture`, …),
- chooses the **rig**: VR if an OpenXR headset is running, otherwise desktop,
- knows the **current snapshot** (`select_snapshot`, `step`) and asks the
  library to load it,
- runs **playback** (section 5.3),
- applies the post-processing per style (`_apply_environment`: glow, tone
  mapping, exposure, saturation),
- offers small services to the UI: `turn_sun_to` (turn the Sun so a point
  faces you), `update_hover` (what is under the pointer), `reset_sun`.

The rest of the program talks to it through **signals**
(`current_changed`, `playing_changed`, `hover_changed`, `view_changed`, …): the
panel listens and updates itself; nothing reaches into the panel from outside.

### 4.2 Loading data: `scripts/data/`

- **`npy.gd`** reads `.npy` files (header + raw bytes) and turns 2-D arrays
  into `Image`s without copying pixel by pixel.
- **`snapshot.gd` (`Snapshot`)** is one snapshot. `from_dir` reads only the
  manifest (fast, for the list of dates). `load_data` reads the arrays (slow,
  so it runs on a worker thread). Textures are uploaded to the GPU only when a
  layer is first shown (`texture()`), and the age and filled-in masks only
  when switched on, so a long playback range fits in memory. It also knows
  its build mode (`mode()`) and whether it was downloaded.
- **`snapshot_library.gd` (`SnapshotLibrary`)** finds all snapshots (shipped
  in `res://data/snapshots`, downloaded in `user://snapshots`), sorts them by
  time, loads them in the background, and keeps a few in memory
  (least recently used ones are unloaded). Playback **pins** its whole range so
  nothing in it is unloaded.
- **`pipeline_runner.gd` (`PipelineRunner`)** starts `build_snapshot.py` as a
  child process, reads its output line by line on a thread, and turns the
  `@@` lines into signals (`progress`, `log_line`, `finished`).

### 4.3 The Sun: `scripts/render/sun_system.gd`

`SunSystem` is the largest script because the Sun has many layers. Its node
tree, built in `_ready`:

```
SunSystem              scale: metres per solar radius (0.3 m desktop, 0.5 m VR); the rigs move/turn this node
└── Orientation        turns the Sun so the side facing Earth on that date faces +Z
    └── Carrington     swaps axes: Carrington z (solar north) becomes Godot's "up"
        ├── Surface          unit sphere, sun_surface.gdshader
        ├── Atmosphere       sphere r = 1.3, sun_atmosphere.gdshader (ray-marched glow)
        ├── Chromosphere     sphere r = 1.025, chromosphere.gdshader (when there is no atmosphere)
        ├── Corona           sphere r = 4.6 seen from inside, corona.gdshader
        ├── SourceSurface    sphere r = 2.5, source_surface.gdshader (off by default)
        ├── CurrentSheet(+Prev)   current_sheet.gdshader
        ├── FieldLines(+Prev)     ribbons, field_ribbon.gdshader
        ├── SeedLines        lines traced where the user clicked
        ├── PlasmaFlow       solar wind and coronal rain, GPU particles along the lines (plasma_flow.gd)
        ├── Regions          region labels (regions.gd)
        └── RotationAxis     shown with the grid
├── EarthMarker        the arrow towards Earth
└── Celestial          ICRS axes: planets, orbits, names in the sky (celestial.gd)
```

**The key idea: only two nodes know how the Sun sits in the room.**
`Orientation` turns the Sun for the date (Earth's view: L0, B0 from the
manifest); `Carrington` swaps axes. Everything below is in Carrington
coordinates, exactly as stored in the snapshot files, so no data is ever
converted. To show another date, only `Orientation` changes.

`Celestial` is the same idea for the sky: its axes are the celestial ones
(ICRS: x towards right ascension 0h, z towards the celestial north pole). Its
rotation is `Orientation × Carrington × (ICRS → Carrington at that time)`, the
last part from the IAU definition of the Sun's rotation
(`Ephemeris.icrs_to_carrington`). Planets sit inside it at their ICRS
positions, and `main.gd` hands the same rotation to the sky shader every
frame (`sky_basis()`), so stars, planets and Sun stay consistent, also when
you grab and turn the Sun. `tests/test_celestial.gd` checks the chain: Earth
from the ephemeris must lie along the Earth arrow (it does, within 0.02°).

What `SunSystem` does, grouped:

- **Showing a snapshot.** `show_snapshot(s)` sets all textures and meshes and
  starts a smooth transition from the previous snapshot (the surface shader
  cross-fades two textures, the field-line meshes fade, the orientation turns).
  `show_blend(a, b, f)` shows an in-between state for playback. Both call
  `_apply_surface_layer`, which feeds the chosen layer's texture and colour
  scale to the surface shader.
- **Style, quality, picture.** `set_style` (Explore / Science), `set_quality`
  (Powerful / Performance; remembered in `user://settings.cfg`, and on the
  first run Performance on integrated graphics) and the user's Picture sliders (`picture`,
  `PictureSettings`) end in `_apply_style` and `_apply_depth`, which set shader
  parameters. Many small `set_…` functions switch single layers on and off.
- **Field-line meshes.** Building ribbons for 1 450 lines takes ~150 ms, too
  long for a frame. `rebuild_field_lines` and `prebuild` build them on a worker
  thread (`_build_task`) and cache them per snapshot (`_mesh_cache`), so
  playback never waits.
- **Picking.** `pick` intersects the pointer ray with the sphere, `probe`
  reads the data under that point (for the read-out), `add_seed` traces a new
  field line from there.
- **Regions.** `_update_regions` asks `regions.gd` to find and draw the labels.
- **Sky and planets.** `show_snapshot` / `show_blend` / `_process` also turn
  `Celestial` (`celestial_orientation_for`) and move the planets in time
  (`celestial.set_time`), interpolated like the Sun's own rotation.

### 4.4 The shaders: `shaders/`

Each visible layer has one shader. All work in Carrington coordinates (the
mesh's own coordinates), so a texture lookup is just longitude/latitude of the
point.

| Shader | Draws | Main ideas |
|---|---|---|
| `sun_surface` | the Sun's surface | data → colour scale; Explore: three channels (304/171/193 Å) with a colour temperature, a tone curve, multi-scale detail enhancement, bicubic sampling close up, HDR boost of the brightest regions, a soft top of the colour scale so they keep detail, relief from the data's gradient (bump mapping, lit from a fixed direction in the room), animated plasma detail from noise, parallax depth (ray march into a height field, per eye), limb brightening; Science: the data through its colour table, nothing added. Mipmapped textures read with `textureGrad` |
| `sun_atmosphere` | the hot gas above the surface, prominences | volume ray march through a shell r = 1…1.3: the 171 Å image as optically thin emission, exp(−h/H) with H growing with brightness; prominences as glowing and absorbing sheets on the magnetogram's polarity inversion lines (dark filaments on the disc, red at the limb) |
| `chromosphere` | a soft glowing edge | only visible at grazing angles, flickering noise; used when the atmosphere is not shown |
| `corona` | the white-light corona | volume ray march to 4.5 R☉: Baumbach electron density × sunlight, helmet streamers over closed field, stalks along the current sheet, dark coronal holes, radial striations |
| `plasma_flow`, `plasma_dot` | solar wind, coronal rain | GPU particles that ride the snapshot's field lines (paths in a float texture); soft dots ≥ 1.6 px |
| `field_ribbon` | field lines | ribbons turned towards the camera in the vertex shader; bright core + soft halo; additive blending; pulses along B |
| `current_sheet` | the heliospheric current sheet | thin glowing layer, brighter seen edge-on |
| `source_surface` | the source surface | Br at r = 2.5, red/blue |
| `sky` | the night sky (on a sphere around the camera, `SkyDome` in main.gd, not an environment sky: that made Godot build unused reflection maps, which failed on some AMD GPUs) | each background pixel's direction turned into right ascension and declination: a real star map (equirectangular texture, its point stars clipped away when the catalogue stars are drawn) or procedural Milky Way and galaxies |
| `stars` | the ~26 000 brightest stars | one tiny square per star, sized in pixels in the vertex shader: crisp points at any resolution (`star_field.gd`) |
| `planet`, `planet_ring`, `orbit` | planets, Saturn's rings, orbits | lit from the Sun by hand (Lambert); rings cut out of a square; orbit lines fade near the eyes |
| `floor_grid` | VR floor | a patch of grid under the user's feet, fading within ~2 m |
| `noise.gdshaderinc` | shared noise functions | gradient noise used by surface, atmosphere, chromosphere, corona |

**Stereo (VR).** A headset draws both eyes in one pass (multiview). In
Godot, `VIEW_MATRIX`, `MODELVIEW_MATRIX` and `CAMERA_POSITION_WORLD` then
belong to the centre of the head for *both* eyes; only the projection and
`EYE_OFFSET` differ. Anything computed per pixel from the viewer's position
(the parallax depth, the atmosphere and corona ray marches, the ribbons'
orientation) must start from the eye being drawn,
`(INV_VIEW_MATRIX * vec4(EYE_OFFSET, 1.0)).xyz`, or both eyes get the same
image and the depth reads as flat paint on a ball. `--stereo` renders both
eyes side by side through Godot's MobileVR interface (the same multiview
path) to check this without a headset; `--screenshot` saves left | right.

**Drawing order** matters for transparent layers. It is fixed with
`render_priority`: stars (−2) and corona (−1) first, then the atmosphere (0), chromosphere and source
surface (1), field lines and label boxes (2), label texts (3, 4). Glow (bloom) and tone
mapping are set in `main.gd → _apply_environment`: Explore uses ACES tone
mapping and bloom; Science uses linear tone mapping and no bloom, so colours
match the colour tables exactly.

### 4.5 Field lines in Godot

- **`field_line_set.gd` (`FieldLineSet`)**: the Python lines, as loaded
  (points, offsets, |B|, polarity, seed kind).
- **`ribbon_mesh.gd` (`RibbonMesh`)**: turns lines into ribbon meshes. Every
  line point becomes **two vertices at the same position**; the vertex shader
  pushes them apart sideways, perpendicular to the line and to the view
  direction, so the ribbon always faces the camera (in VR: each eye
  separately). Also per point: arc length along B (for the pulses), strength
  (width, brightness), a taper at the footpoints (lines grow out of the
  surface instead of ending in a square cut).
- **`field_line_mesh.gd` (`FieldLineMesh`)**: which lines to show and in
  which colours (`Options`), plus plain 1-pixel lines for helpers.
- **`field_grid.gd` (`FieldGrid`)**: the coarse copy of B and a tracer
  (fixed-step Runge–Kutta 4) for lines you start by clicking. Interpolates B
  trilinearly in (longitude, sin latitude, ln r). `tests/test_tracer.gd`
  checks these lines against the Python ones (median deviation 0.013 R☉).
- **`current_sheet_mesh.gd`**: finds where Br = 0 on the source-surface map
  (marching squares) and extrudes that curve outward into a surface.

### 4.6 Regions and picture settings

- **`regions.gd`** finds "interesting regions" in a snapshot: active regions
  (where the surface field, averaged over 5°, is strong), coronal holes (large
  open-field areas), and the day's event (from `LayerInfo.EVENTS`, at its
  reported position). It also draws them: a dot, a leader line, a label with a
  dark box.
- **`picture_settings.gd`** holds the Picture sliders (brightness, contrast,
  highlights, glow, …) with their defaults and ranges, and saves them in
  `user://picture.cfg`.
- **`colormap.gd`** loads the colour tables exported from matplotlib/sunpy.

### 4.7 Planets and the sky

- **`ephemeris.gd`** computes where the planets are from JPL's approximate
  Keplerian elements (six numbers per planet and how they change per
  century; solve Kepler's equation, rotate from the orbit's plane to the
  ecliptic to the celestial equator). Compared with astropy's full ephemeris
  it is within a few arcminutes for 2010–2024. It also gives the rotation from
  celestial to Carrington coordinates for any moment.
- **`celestial.gd`** places the planets: the direction is real, the distance is
  squeezed (`room_distance`: each doubling of the true distance adds 2.6 solar
  radii, so Mercury is at 5 and Neptune at 21.5 instead of 83 and 6 500) and
  the size exaggerated (`room_radius`). Labels give the true distance in light
  travel time. It also places the names of a few galaxies far away (600 R☉),
  so they look fixed on the sky.
- **The star map** (`assets/sky/starmap_8k.jpg`, 8192 × 4096) comes from NASA
  SVS's *Deep Star Maps 2020*: `python/make_sky_texture.py` reads the HDR
  `.exr`, scales it so the brightest stars reach white and saves it as an sRGB
  JPEG; Godot stores it compressed on the GPU (22 MB with mipmaps). On
  Performance on a standalone headset the procedural sky is used instead (no
  texture); on a PC the map stays, as it costs less GPU time per pixel.
- **The stars** themselves are drawn from a catalogue, not the map: at 23
  texels per degree the map's stars are blobs a few headset pixels wide that
  swim as the head moves. `python/make_star_catalog.py` turns the HYG
  database (CC BY-SA 4.0) into `assets/sky/stars.npy` (position, magnitude,
  colour from B−V; magnitude ≤ 7.5); `star_field.gd` makes one tiny square
  per star, which `stars.gdshader` keeps one to two pixels wide. The sky
  shader then removes the map's own point stars (each pixel clipped to just
  above a blurred copy) and keeps the Milky Way's unresolved glow. In an
  export, include `*.npy` in the export filter.

### 4.7 The interface: `scripts/ui/` and `scripts/rigs/`

- **`control_panel.gd` (`ControlPanel`)**: the panel: header with Explore /
  Science, date banner, then folding sections (*What you see*, *Magnetic
  field*, *Time*, *More tools*, *Settings*, *Picture*, *Get new data*), and at
  the bottom the colour legend and the pointer read-out. Every section is
  built by one `_build_…` function; `_sync_view` brings the panel up to date
  when settings change elsewhere.
- **`library_section.gd`**: the parts about *which moment you look at*: the
  event card under the date (click → the Sun turns to the event; download if
  the library has no snapshot of that hour), the *Snapshots* section (the
  library grouped into series of consecutive days, with build mode, events,
  Play) and *Notable events*.
- **`ui_kit.gd`**: colours, fonts, theme and small widget helpers (label,
  card, button row, slider, number stepper). Knows nothing about the Sun.
- **`layer_info.gd` (`LayerInfo`)**: all texts for the public (what each layer
  and switch shows, legend words) and the list of notable events, in one place
  so the wording stays consistent.
- **Rigs.** `desktop_rig.gd`: orbit camera (right-drag, wheel), the panel as a
  2-D overlay, keyboard shortcuts. `xr_rig.gd`: two VR controllers with laser
  pointers; grab the Sun to move/turn it, both hands to scale (a short
  vibration when you grab or trace a line). In VR the Sun starts huge, 3.6 m
  across with its surface 2.6 m away (`SUN_HOME_XR`): you stand inside its
  corona, field lines arch over you. The Earth arrow is hidden (you stand
  where Earth is). `sun_sound.gd` plays an artist's rumble from the Sun's
  centre in 3-D (generated at startup; space is silent). The panel is
  the same `ControlPanel`, rendered into a texture on a quad
  (`world_panel.gd`); the laser pointer is converted into mouse events, so the
  whole panel works in VR unchanged. This is also why the panel avoids popups
  and uses big buttons.

---

## 5. Following things through the whole system

### 5.1 One pixel on the far side, from telescope to screen

1. Ten days before the snapshot, AIA takes a 171 Å image in which this spot is
   near disc centre. `fetch.fetch_aia` downloads it (or finds it in the cache).
2. `euv._Sampler` computes where the spot was in that image (rotating it back
   ten days with differential rotation) and its μ (≈ 0.9: seen almost
   face-on).
3. `_prepare_job` samples the brightness there, divides by the centre-to-limb
   profile, takes the log, and splits it into a smooth and a fine part.
4. `_add_image` adds it to the running sums with weight μ³ × e^(−10/5) for the
   smooth part and that weight to the power 30 for the fine part. Other images
   that saw the spot add their contributions; the best view wins the fine
   detail.
5. `export` writes the result into `euv_171.npy` (float16, DN/s) and the
   view's age (10 days) into `euv_171_age.npy`.
6. In Godot, `Snapshot.load_data` reads it into an `Image`;
   `SunSystem._apply_surface_layer` uploads it as a texture and passes it to
   `sun_surface.gdshader`.
7. For every screen pixel of the sphere, the shader finds its longitude and
   latitude, reads the value, maps it logarithmically into 0…1, looks up the
   palette, adds relief and glow. Tone mapping and bloom turn it into the
   colour on screen.
8. When you point at it, `probe` reads the same value back from the CPU-side
   image, and the panel says "Image taken 10 days from this date."

### 5.2 A click on the Sun

1. The rig turns the mouse position (or laser pointer) into a ray.
2. `SunSystem.pick` intersects the ray with the sphere and converts the hit
   point into Carrington coordinates.
3. `add_seed` → `FieldGrid.trace` follows B from that point (RK4 steps
   through the coarse grid) in both directions until the line returns to the
   surface or leaves through the source surface.
4. `RibbonMesh` turns it into a ribbon, drawn on `SeedLines`. It stays in
   Carrington coordinates, so it turns with the Sun and is re-traced when you
   change the date.

### 5.3 Pressing Play

1. `SunViewerApp.set_playing(true)` picks the range: the series around the
   current snapshot (no gap longer than 4 days), unless you set one.
2. `prepare_range` loads every snapshot in the range in the background,
   uploads their textures and builds their meshes (`SunSystem.prebuild`). The
   panel shows "Loading 5 of 8…". A memory budget limits the range (about 2 GB
   on Powerful, 0.5 GB on Performance).
3. Every frame, `_advance_playback` moves the clock forward (days per second),
   finds the two snapshots around it and the fraction *f* between them, and
   calls `SunSystem.show_blend(a, b, f)`:
   - the **rotation** is interpolated with slerp (smooth, constant speed),
   - the **images** are cross-faded in the shader (both textures, mixed by *f*),
   - **field lines and current sheet** are drawn twice, fading out and in.

   Because everything is stored in Carrington coordinates, the rotation is
   handled by turning one node, and the cross-fade only has to show how the
   Sun *changed*.
4. A gap longer than 4 days is jumped with a short transition instead of
   being "played".

### 5.4 Downloading a new snapshot

1. *Get new data* (or the event card) calls `PipelineRunner.build`, which
   starts `python build_snapshot.py --start … --out user://snapshots …`.
2. Python runs section 3 and prints `@@PROGRESS` lines; the runner's thread
   reads them and the panel shows the progress bar and the log.
3. `@@DONE folder` → `SnapshotLibrary.rescan` finds the new folder →
   `SunViewerApp` selects it → the library loads it → `SunSystem` shows it.
4. If it was an event download, `LibrarySection` then turns the Sun to the
   event.

---

## 6. Why it is built this way

| Decision | Alternative | Why this one |
|---|---|---|
| physics offline in Python, drawing in Godot | do everything in Godot | the scientific libraries exist in Python; VR needs 14 ms frames |
| snapshots as folders of `.npy` files | a database, one binary blob, Godot resources | readable from both sides, checkable in a notebook, one file per quantity |
| Carrington coordinates everywhere | rotate data into Earth's view per date | data never needs converting; only one node turns the Sun; playback cross-fades only evolution |
| plate carrée textures | CEA, cube maps | one simple mapping in every shader; CEA only inside the pipeline where the solver needs it |
| colours applied in the shader | coloured images | Science and Explore from the same data; legends match exactly |
| PFSS | MHD or non-linear force-free models | fast, standard, needs only a magnetogram; its limits are well known (section 8) |
| three seeding strategies | one | each shows something different (structure, active regions, open field) |
| blend in log brightness, two bands | plain average | EUV spans orders of magnitude; averaging fine detail across days blurs it |
| fill the polar cap, and flag it | leave it grey | a hole distracts the public; the flag keeps it honest |
| ribbons built in the vertex shader | 1-pixel lines; tubes | width and glow at any distance, correct per eye in VR, cheap |
| additive blending for lines and glows | normal transparency | order doesn't matter (no sorting), bundles get brighter like real optically thin plasma |
| meshes built on worker threads and cached | build when needed | 150 ms per snapshot would stutter playback |
| Explore and Science styles | one look | the public and scientific use want different things; Science never adds anything that isn't data |
| panel built in code, no popups | an editor-made scene | the same panel works on the desktop and on a quad in VR with a laser pointer |

---

## 7. Where to change what

| To change… | Look at | Keep the same |
|---|---|---|
| a physics or image-processing parameter | `python/sunpipe/config.py` | — |
| where data comes from | `python/sunpipe/fetch.py` | functions return a local file path |
| the coronal model | `python/sunpipe/pfss_model.py` (`solve`, `sample_b`, `export_grid`) | B in Carrington-Cartesian, R☉, gauss |
| which field lines are traced | `python/sunpipe/fieldlines.py → make_seeds` | the flat line arrays |
| how images are blended | `python/sunpipe/euv.py` (`_add_image`, constants at the top) | output in the texture convention |
| the look of the surface | `shaders/sun_surface.gdshader` | its uniforms, set in `SunSystem._apply_surface_layer` / `_apply_style` |
| how field lines look | `shaders/field_ribbon.gdshader`, `scripts/render/ribbon_mesh.gd` | mesh attributes listed at the top of the shader |
| the interactive tracer | `scripts/physics/field_grid.gd` | `sample(p)`, `trace(seed)` |
| texts the public reads | `scripts/ui/layer_info.gd` | the keys |
| the notable events | `LayerInfo.EVENTS` | time, label, text, optional position |
| a Picture slider | `scripts/render/picture_settings.gd` (range) and `SunSystem._apply_style` (use) | — |

---

## 8. Limitations to state in a write-up

- **PFSS assumes no currents** below 2.5 R☉. Active regions, whose field is
  twisted before flares, are only approximated. The source-surface radius is a
  free parameter (`--rss`).
- **Synoptic magnetograms** are assembled over a rotation: the far side and
  the poles are days to weeks old, and the poles are poorly observed. With
  the HMI fallback the whole map is a rotation average.
- **The far side of the EUV images** comes from older and newer images (the
  *Age of the images* overlay shows how old). Real evolution in between is not
  seen, and seams can remain where the views differ.
- **Filled-in areas** (about 1 % of the sphere) are plausible texture, not
  observations; they are flagged.
- **Interactive field lines** use a coarser copy of B than the Python lines
  (median deviation 0.013 R☉).
- **AIA brightness** is corrected for exposure time, not for the instrument's
  slow degradation (use `aiapy` for quantitative comparisons across years).
- **Explore style** adds decoration (palette, glow, relief, noise detail,
  glowing atmosphere, prominences (placed on inversion lines, not observed
  off the limb), the corona's shape (a model from PFSS, not images), the
  moving plasma). Science style shows only the data.

---

## 9. Glossary

| Term | Meaning |
|---|---|
| AIA | Atmospheric Imaging Assembly on NASA's Solar Dynamics Observatory (SDO): full-Sun EUV images every 12 s |
| Carrington coordinates | longitude/latitude fixed on the rotating Sun; one Carrington rotation ≈ 27.3 days |
| CEA | cylindrical equal-area projection: rows equally spaced in sin(latitude) |
| coronal hole | region of open magnetic field: dark in EUV, source of fast solar wind |
| DN/s | detector counts per second: AIA's brightness unit |
| EUV | extreme ultraviolet; each wavelength shows gas at a certain temperature (171 Å ≈ 0.6 MK, 193 Å ≈ 1.5 MK, 304 Å ≈ 50 000 K) |
| GONG / HMI | the ground-based telescope network / SDO instrument that measure the surface magnetic field |
| L0, B0 | Carrington longitude and latitude of the point facing Earth |
| μ (mu) | cosine of the angle between the surface normal and the line of sight: 1 face-on, 0 at the limb |
| open / closed field | field lines that reach the source surface / return to the Sun |
| PFSS | potential field source surface model (section 3.4) |
| plate carrée | map with rows equally spaced in latitude, columns in longitude |
| R☉ | solar radius, 696 000 km |
| snapshot | one moment: a folder of arrays (section 2) |
| source surface | the sphere (r = 2.5 R☉) where the PFSS field is forced radial |
| synoptic map | a whole-Sun map assembled from observations over a rotation |
