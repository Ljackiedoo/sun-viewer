# How the Sun Viewer works

This document explains the whole project in one place: what each part does,
why it was built that way, and how the parts fit together. Read it once from
top to bottom (about an hour), then use it as a map. The rendering is explained
in much more detail in [GRAPHICS_GUIDE.md](GRAPHICS_GUIDE.md).

Contents

1. [The big picture](#1-the-big-picture)
2. [The data contract: what a snapshot is](#2-the-data-contract-what-a-snapshot-is)
3. [The pipeline (Python)](#3-the-pipeline-python)
4. [The viewer (Godot)](#4-the-viewer-godot)
5. [Following things through the whole system](#5-following-things-through-the-whole-system)
6. [Why it is built this way](#6-why-it-is-built-this-way)
7. [Where to change what](#7-where-to-change-what)
8. [Glossary](#8-glossary)

---

## 1. The big picture

The viewer shows the Sun on a chosen date, built from real observations: its
surface in extreme ultraviolet (SDO/AIA, 171, 193 and 304 Å) wrapped all the
way around the sphere, the magnetic field above it from a PFSS model (drawn as
glowing field lines, plus the corona and current sheet the model predicts),
and a series of snapshots that can be played like a film.

The project has two halves:

```
          OFFLINE (Python, seconds to minutes per date)              REAL TIME (Godot, 72+ frames per second)

  internet ──► python/build_snapshot.py ──► snapshot folder ──► scripts/  +  shaders/  ──► screen / VR headset
   (GONG/HMI,     sunpipe/*.py               (.npy arrays +       load, arrange, draw,
    AIA, SolO)    physics + images            manifest.json)       interact, play
```

They are split because of time. Solving the PFSS model, tracing 1 450 field
lines and blending about 40 images takes a minute or two, while a VR headset
needs a new frame every 14 ms. So everything slow happens beforehand in
Python, where the scientific libraries are (sunpy, astropy, sunkit-magex), and
Godot only loads the finished arrays and draws them. The one bit of physics
Godot does itself is tracing a single field line where you point (section
4.5). The viewer can also start the pipeline itself (*Get new data*, section
5.4).

### Map of the files

```
python/
  build_snapshot.py        the pipeline's entry point (command line); builds one or more snapshots
  validate_snapshot.py     checks a built snapshot (field lines vs B grid, images vs magnetogram)
  compare_holefill.py      evaluates hole filling by hiding real data and filling it
  export_colormaps.py      writes the colour tables used by the viewer (assets/colormaps)
  make_sky_texture.py      turns NASA's star map into assets/sky/starmap_8k.jpg
  make_star_catalog.py     turns the HYG star catalogue into assets/sky/stars.npy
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
  main.gd                  SunViewerApp: owns everything, time, playback, sky, command-line options
  data/                    reading snapshots: npy.gd, snapshot.gd, snapshot_library.gd, pipeline_runner.gd
  physics/                 field_line_set.gd (the Python lines), field_grid.gd (interactive tracer)
  render/                  sun_system.gd (the Sun and everything attached), ribbon_mesh.gd,
                           field_line_mesh.gd, current_sheet_mesh.gd, plasma_flow.gd, regions.gd,
                           picture_settings.gd, colormap.gd, ephemeris.gd (planets, the Sun's
                           rotation), celestial.gd (planets, orbits, sky names), star_field.gd,
                           sun_sound.gd
  rigs/                    desktop_rig.gd (mouse + 2-D panel), xr_rig.gd (VR controllers + panel on a quad)
  ui/                      control_panel.gd, library_section.gd, ui_kit.gd, layer_info.gd, world_panel.gd
shaders/                   one shader per visible layer, plus noise.gdshaderinc (shared noise)
tests/                     headless Godot checks
data/snapshots/            snapshots shipped with the project (3-10 Sept 2017)
```

---

## 2. The data contract: what a snapshot is

A snapshot is one moment, stored as a folder named after it (`20170906T0000`
is 6 Sept 2017, 00:00 UT). Python writes it, Godot reads it, and nothing else
connects the two halves, which is what makes either half replaceable. A
standard snapshot is about 47 MB.

| File | Shape, type | Content |
|---|---|---|
| `manifest.json` | text | time, observer position, build mode, data sources, display ranges, what each file is |
| `euv_171.npy`, `euv_193.npy`, `euv_304.npy` | (1024, 2048) float16 | brightness in DN/s, the whole sphere |
| `euv_*_age.npy` | same | days between each pixel's image and the snapshot time |
| `euv_*_synthetic.npy` | same | 1 where the pixel was filled in (no telescope saw it) |
| `br_surface.npy` | (360, 720) float16 | radial magnetic field at the surface, gauss |
| `br_source.npy` | (180, 360) float16 | radial field on the source surface (r = 2.5), gauss |
| `open_field.npy` | (180, 360) float16 | +1 / −1 where field lines leave into space (outward / inward), 0 where closed |
| `lines_points.npy`, `lines_offsets.npy`, `lines_bmag.npy`, `lines_polarity.npy`, `lines_seed_kind.npy` | flat arrays | all field lines, see below |
| `bgrid.npy` | (31, 91, 180, 3) float32 | coarse copy of the 3-D field B, for tracing in Godot |

All positions are in Carrington coordinates, which rotate with the Sun
(longitude 0 is a fixed meridian on the Sun, z is the rotation axis, lengths
are in solar radii R☉), so a feature keeps its coordinates while the Sun
turns. Only one place in the viewer turns this frame to face Earth (section
4.3). Every map is a plate carrée grid: row 0 is the north pole, column 0 is
longitude 0, and values are in physical units with NaN where there is no data.
Colours are only applied in the shader, so Science can show exact colour
tables and Explore its own palette from the same data.

The 1 450 field lines have different lengths, so they're stored as one long
list of points plus an index: line *l* is `points[offsets[l] : offsets[l+1]]`
(the usual "CSR" layout for ragged data). Each point has |B|, and each line
its polarity (closed, or open outward or inward) and the seeding strategy that
made it.

`.npy` is NumPy's own format: a short text header with type and shape,
followed by the raw bytes. Godot reads it with about 100 lines of code
(`scripts/data/npy.gd`), and the same files open in Python with `np.load`, so
anything the viewer shows can be checked in a notebook.

---

## 3. The pipeline (Python)

`python/build_snapshot.py → build_one(t)` runs these steps, and the viewer's
progress bar follows the same order:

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

It reads the command line (`--time`, or `--start --count --step-hours` for a
series; `--quick` for data saver, `--hires` for extra sharp) and calls
`build_one` for every time. With `--skip-existing`, snapshots that already
exist with the same resolution and `PIPELINE_REVISION` are skipped; that
number in `config.py` goes up whenever the output changes, so old snapshots
get rebuilt. If one date in a series fails, it is reported as `@@ERROR` and
the rest still get built. Output for Godot goes to stdout as UTF-8 (otherwise
Windows garbles "°" and "Å"), and the build mode is written into the manifest.

### 3.2 `fetch.py`: getting data

Every download goes through `_download(url, file)`, which does nothing if the
file is already in `python/cache/`, and writes to a `.part` file that is only
renamed at the end, so an interrupted download never leaves a broken file.

| Data | Function | Source | Notes |
|---|---|---|---|
| magnetogram | `fetch_gong` | NSO GONG, hourly synoptic maps | the normal source |
| magnetogram (fallback) | `fetch_hmi_synoptic` | JSOC, SDO/HMI, one map per Carrington rotation | when GONG is unreachable; up to ~2 weeks old on the near side |
| AIA images | `fetch_aia` | JSOC, "synoptic" 1024² images every 2 minutes | walks outward from *t* until it finds a good image |
| full-resolution AIA | `fetch_aia_full` | VSO (sunpy Fido) | extra sharp only; the server needs ~100 s per file |
| Solar Orbiter EUI | `solo.fetch_eui` | ESA archive (sunpy-soar) | from March 2025, only for the pole AIA can't see; `--no-solo` turns it off |
| STEREO-A EUVI | `stereo.fetch_euvi` | STEREO Science Center | off by default |

Data servers do fail, so `_get` tries every request three times. A server
that still doesn't answer is written to `cache/down_hosts.json` and skipped
for an hour, also by later builds, so the next download goes straight to the
alternative. `fido_fetch` gives sunpy downloads a 10-minute read timeout and
retries failed files once.

### 3.3 `magnetogram.py`: the lower boundary

A synoptic magnetogram maps the radial field Br over the whole Sun, put
together from a full rotation of observations. It is the bottom boundary of
the PFSS model. `load_synoptic_map` averages large maps (HMI's are 3600 ×
1440) down to the solver's 360 × 180, rolls the map so its left edge is at
Carrington longitude 0 (then the solver's longitude simply *is* Carrington
longitude), and replaces missing values with 0. The map stays in the CEA
projection (rows equally spaced in sin(latitude), so every pixel covers the
same area), which the solver expects; `grids.py` converts between CEA and the
plate carrée textures.

### 3.4 `pfss_model.py`: the magnetic field everywhere

PFSS (potential field source surface) is the simplest global model of the
corona's magnetic field. It assumes no electric currents flow between the
surface and the source surface at r = 2.5 R☉, so B = −∇Ψ for a potential Ψ
that satisfies Laplace's equation. Br at r = 1 comes from the magnetogram, and
at r = 2.5 the field is forced to be radial, because beyond that the solar
wind drags it outward. sunkit-magex solves it with finite differences on a
grid in (ln r, sin latitude, longitude).

`solve(br_map, rss, n_radial)` returns the solution, and `sample_b(points)`
gives B at any points (the validator uses it). `export_grid(...)` resamples B
onto a coarse 180 × 91 × 31 grid (longitude × sin latitude × ln r, about 6 MB)
for interactive tracing in Godot. `source_surface_br(...)` gives Br at r =
2.5; where it changes sign is the heliospheric current sheet.

### 3.5 `fieldlines.py`: which lines to draw

Which lines you draw decides what the picture "says", so `make_seeds`
combines three seeding strategies:

| Kind | Count | Where | Shows |
|---|---|---|---|
| uniform | 500 | evenly over the sphere (Fibonacci points), r = 1.02 | the global structure |
| flux-weighted | 700 | more where \|Br\| is strong | the dense loops of active regions |
| source surface | 250 | just below r = 2.5 | the open field that feeds the solar wind |

`trace` follows B from every seed in both directions and stores the result in
the flat arrays. Near the surface the tracer can "crawl" (hundreds of tiny
steps, small jumps), which showed up as kinks in the glowing ribbons, so
`clean_line` keeps a point only every 0.004 R☉, trims the crawling ends,
removes spikes, smooths a little and resamples evenly.

`open_field_map` traces one line from the centre of every 1° pixel (64 800
lines, about 5 s) and records whether it reaches the source surface (open,
+1 or −1 by polarity) or comes back down (closed, 0). Open regions are coronal
holes: dark in EUV, and the source of the fast solar wind. The map is used by
the hole filling, the corona shader and the region labels.

### 3.6 `euv.py`: wrapping images around the sphere

One AIA image only shows the Earth-facing half of the Sun, with its edges at
grazing angles. To cover the whole sphere, `build_composite` blends about 15
dates per wavelength: the snapshot plus images every 2 days up to ±15 days
around it, since the far side faced Earth about two weeks earlier or later.

1. `_Sampler` works out where each pixel of the 2048 × 1024 map appears in an
   image: the point on the Sun is rotated to the image's time with
   differential rotation (the equator turns faster than the poles) and
   projected into the image with astropy. This is the slowest part, so it is
   computed on every 4th row and column and interpolated (the error, about
   0.02″, is far below a pixel). It also gives μ, the cosine of the viewing
   angle: 1 face-on, 0 at the limb.
2. The image is sampled there, and pixels with μ < 0.1 are dropped.
3. EUV brightens towards the limb, so each instrument's centre-to-limb
   profile I(μ)/I(1) is measured from its first image and divided out.
4. Each image is scaled to match its neighbour in time where both see the
   surface well (median ratio), which chains the brightness scale outward
   from the snapshot image.
5. Everything is blended in log brightness with weights μ³ × e^(−age/5 days),
   in two bands (`_add_image`). The smooth part (Gaussian blur, σ ≈ 2°) is
   averaged with these weights, which leaves no seams; the fine detail uses
   the weights to the power 30, so it comes almost entirely from the single
   best view, because small structures change within hours and averaging them
   across days would blur them.
6. Finally, the snapshot image is laid on top wherever it sees the surface
   well (μ ≥ 0.5), so the Earth-facing side is exactly what was observed that
   day.

Downloads run in 8 threads and image preparation in 4, but blending happens
strictly in time order, since the gains chain from image to image. The
coordinate transforms run one thread at a time (`_TRANSFORM_LOCK`): sunpy
switches differential rotation on through a global flag, and with several
threads one could switch it off while another was still transforming, so
random images were mapped without it and two builds of the same date
differed.

STEREO-A can be added at the snapshot time with `--stereo` (off by default).
Solar Orbiter EUI is treated differently: blended in, its mostly coarser views
made the maps blurrier, so it only fills what the blend leaves empty, the pole
tilted away from Earth (`_fill_from_pole_view`), and only from March 2025
(`solo_from`), when a Venus flyby had tilted its orbit to about 17°. Its
brightness is matched to the blend in a 5° ring around the hole and faded in
over the inner 3°, so no seam shows. These are real observations, so they
aren't flagged as filled-in.

### 3.7 `holefill.py`: what no telescope saw

From Earth's orbit, one polar cap (about 1 % of the sphere) is never seen,
because Earth stays within 7.25° of the solar equator. We fill it with
plausible texture and flag every filled pixel in the `_synthetic` mask, which
the viewer can show (*Show filled-in areas*). `fill_hole` does this per hole:

1. Resample the cap into a local equal-area map centred on the hole (plate
   carrée is badly stretched near the poles).
2. Predict the large-scale brightness from the physics: fit brightness against
   the open/closed map and |Br| in a ring around the hole, and continue the
   fit's error smoothly into the hole with Laplace's equation.
3. Add small-scale texture by copying patches from the ring (image quilting),
   preferring the same field type, so coronal holes get coronal-hole texture.
4. Hide the seams with Poisson blending: keep the synthesised gradients, but
   match the observed values at the edge.
5. Map the result back onto the texture.

`compare_holefill.py` measures how well this works by hiding real data and
filling it.

### 3.8 `export.py`, `config.py`, `progress.py`

`export.write_snapshot` writes the maps as float16 (half the size, precise
enough for display) and the field lines and B grid as float32. It writes into
a temporary folder that is renamed at the end, so the viewer never sees a
half-written snapshot, and it adds display ranges and the filled fraction to
the manifest. `config.py` holds every number that matters, each with a comment
explaining its value. `progress.py` prints the lines the viewer reads
(`@@PROGRESS 0.45 message`, `@@DONE folder`, `@@ERROR message`); anything else
is shown as a log line.

---

## 4. The viewer (Godot)

### 4.1 The scene and the app

`scenes/main.tscn` has only a few nodes; everything else is built in code, so
it can all be read in one place:

```
Main (scripts/main.gd: SunViewerApp)
├── WorldEnvironment      tone mapping and glow (the background itself is black)
├── Floor                 a grid on the floor in VR (comfort), hidden on the desktop
├── SunSystem             the Sun and everything attached to it (sun_system.gd)
├── SnapshotLibrary       finds and loads snapshots (snapshot_library.gd)
├── PipelineRunner        runs Python for new data (pipeline_runner.gd)
└── (added at start)      the sky dome (sky.gdshader), the star field (star_field.gd),
                          and DesktopRig or XRRig, which also creates the control panel
```

`SunViewerApp` (main.gd) runs the viewer. It reads the command-line options
(listed at the top of the file), picks the VR or desktop rig, knows the
current snapshot (`select_snapshot`, `step`), runs playback (section 5.3),
turns the sky with the Sun every frame, and applies the post-processing for
each style (`_apply_environment`). It also offers small services to the UI:
`turn_sun_to` (turn the Sun so a point faces you), `update_hover` (what is
under the pointer) and `reset_sun`. The rest of the program talks to it
through signals (`current_changed`, `playing_changed`, `hover_changed`, …),
and the panel listens to those and updates itself.

### 4.2 Loading data: `scripts/data/`

`npy.gd` reads `.npy` files and turns 2-D arrays into `Image`s without copying
them pixel by pixel. `snapshot.gd` (`Snapshot`) is one snapshot: `from_dir`
reads only the manifest (fast, for the list of dates), and `load_data` reads
the arrays on a worker thread. Textures go to the GPU only when a layer is
first shown, and the age and filled-in masks only when switched on, so long
playback ranges still fit in memory.

`snapshot_library.gd` (`SnapshotLibrary`) finds all snapshots (shipped ones in
`res://data/snapshots`, downloaded ones in `user://snapshots`), sorts them,
loads them in the background and unloads the least recently used ones;
playback pins its whole range. `pipeline_runner.gd` (`PipelineRunner`) starts
`build_snapshot.py` as a child process, reads its output on a thread, and
turns the `@@` lines into signals (`progress`, `log_line`, `finished`). If it
can't find Python, it says so in the panel's log.

### 4.3 The Sun: `scripts/render/sun_system.gd`

`SunSystem` is the largest script, because the Sun has many layers. It builds
this node tree in `_ready`:

```
SunSystem              scale: metres per solar radius (0.3 m on the desktop, 1.8 m in VR); the rigs move/turn this node
├── Orientation        turns the Sun so the side facing Earth on that date faces +Z
│   └── Carrington     swaps axes: Carrington z (solar north) becomes Godot's "up"
│       ├── Surface          unit sphere, sun_surface.gdshader
│       ├── Atmosphere       sphere r = 1.3, sun_atmosphere.gdshader (ray-marched glow)
│       ├── Chromosphere     sphere r = 1.025, chromosphere.gdshader (when the atmosphere is off)
│       ├── Corona           sphere r = 4.6 seen from inside, corona.gdshader
│       ├── SourceSurface    sphere r = 2.5, source_surface.gdshader (off by default)
│       ├── CurrentSheet(+Prev)   current_sheet.gdshader
│       ├── FieldLines(+Prev)     ribbons, field_ribbon.gdshader
│       ├── SeedLines        lines traced where the user clicked
│       ├── PlasmaFlow       solar wind and coronal rain, GPU particles along the lines (plasma_flow.gd)
│       ├── Regions          region labels (regions.gd)
│       └── RotationAxis     shown with the grid
├── EarthMarker        the arrow towards Earth
└── Celestial          ICRS axes: planets, orbits, names in the sky (celestial.gd)
```

The key idea is that only two nodes know how the Sun sits in the room:
`Orientation` turns it for the date (L0 and B0 from the manifest) and
`Carrington` swaps the axes. Everything below is in Carrington coordinates,
exactly as stored in the files, so no data is ever converted, and showing
another date only changes `Orientation`.

`Celestial` does the same for the sky. Its axes are the celestial ones (ICRS),
and its rotation is `Orientation × Carrington × (ICRS → Carrington at that
time)`, the last part from the IAU definition of the Sun's rotation
(`Ephemeris.icrs_to_carrington`). The planets sit inside it, and `main.gd`
gives the same rotation to the sky shader every frame (`sky_basis()`), so
stars, planets and Sun stay consistent even when you grab and turn the Sun.
`tests/test_celestial.gd` checks the chain: Earth from the ephemeris must lie
along the Earth arrow, and it does, to within 0.02°.

`show_snapshot(s)` sets all textures and meshes and starts a smooth
transition: the surface cross-fades two textures, the field lines fade and the
orientation turns. `show_blend(a, b, f)` shows an in-between state for
playback. Both feed the chosen layer to the surface shader
(`_apply_surface_layer`) and also turn `Celestial` and move the planets in
time. Style, quality and the Picture sliders end up in `_apply_style` and
`_apply_depth`, which set shader parameters; the quality is remembered in
`user://settings.cfg`, and the first run on integrated graphics starts on
Performance.

Building the ribbons for 1 450 lines takes about 150 ms, too long for a frame,
so `rebuild_field_lines` and `prebuild` do it on a worker thread and cache the
result per snapshot (`_mesh_cache`). For interaction, `pick` intersects the
pointer ray with the sphere, `probe` reads the data under it, and `add_seed`
traces a new field line from there.

### 4.4 The shaders: `shaders/`

Each visible layer has its own shader, and they all work in Carrington
coordinates, so a texture lookup is just the point's longitude and latitude.

| Shader | Draws | Main ideas |
|---|---|---|
| `sun_surface` | the surface | Explore: three channels (304/171/193 Å) with a colour temperature, a tone curve, multi-scale detail, bicubic sampling close up, soft-clipped highlights, relief from the data's gradient, parallax depth per eye, a slowly boiling surface. Science: the data through its colour table, nothing else |
| `sun_atmosphere` | hot gas above the surface, prominences | ray march through r = 1…1.3: the 171 Å image as optically thin emission with a height that grows with brightness; prominences that glow and absorb on polarity inversion lines |
| `chromosphere` | a soft glowing edge | used when the atmosphere is off |
| `corona` | the white-light corona | ray march out to 4.5 R☉: Baumbach electron density × sunlight, streamers over closed field, stalks along the current sheet, dark coronal holes |
| `plasma_flow`, `plasma_dot` | solar wind, coronal rain | GPU particles riding the field lines, drawn as soft dots ≥ 1.6 px |
| `field_ribbon` | field lines | camera-facing ribbons, bright core and halo, additive blending, pulses along B |
| `current_sheet` | the current sheet | thin glowing layer, brighter edge-on |
| `source_surface` | the source surface | Br at r = 2.5, red/blue |
| `sky` | the night sky | on a sphere around the camera (not a Godot environment sky, whose unused reflection maps failed on some AMD GPUs); the star map without its point stars, or a procedural Milky Way and galaxies |
| `stars` | the ~26 000 brightest stars | one tiny square per star, sized in pixels, so they stay crisp |
| `planet`, `planet_ring`, `orbit` | planets, Saturn's rings, orbits | lit from the Sun by hand; rings cut out of a square; orbits fade near the eyes |
| `floor_grid` | the VR floor | a patch of grid under your feet |
| `noise.gdshaderinc` | shared noise | gradient noise for the surface, atmosphere, chromosphere and corona |

In VR both eyes are drawn in one pass, and Godot's view matrices belong to the
centre of the head, so everything computed from the viewer's position starts
from the eye being drawn (`EYE_OFFSET`); otherwise the depth disappears.
`--stereo` renders both eyes side by side to check this without a headset
(details in GRAPHICS_GUIDE, section E6).

Transparent layers are drawn in a fixed order (`render_priority`): stars (−2),
corona (−1), atmosphere (0), chromosphere and source surface (1), field lines
and label boxes (2), label texts (3, 4). `main.gd → _apply_environment` sets
AgX tone mapping and bloom for Explore, and linear tone mapping without bloom
for Science, so its colours match the colour tables exactly.

### 4.5 Field lines in Godot

`field_line_set.gd` (`FieldLineSet`) holds the Python lines as loaded.
`ribbon_mesh.gd` (`RibbonMesh`) turns them into ribbons: every point becomes
two vertices at the same position, which the vertex shader pushes apart so the
ribbon faces each eye. Each point also carries its arc length along B (for the
pulses), its strength (width and brightness) and a taper, so lines grow out of
the surface instead of ending in a square cut. `field_line_mesh.gd`
(`FieldLineMesh`) decides which lines to show in which colours, and makes
plain 1-pixel lines for helpers.

`field_grid.gd` (`FieldGrid`) holds the coarse copy of B and traces the lines
you start by clicking, with fixed-step Runge–Kutta 4 and trilinear
interpolation. `tests/test_tracer.gd` compares them with the Python lines
(median deviation 0.013 R☉). `current_sheet_mesh.gd` finds where Br = 0 on the
source surface (marching squares) and extrudes that curve outward.

### 4.6 Regions and picture settings

`regions.gd` finds interesting regions in a snapshot (active regions where
the smoothed surface field is strong, large coronal holes, and the day's event
from `LayerInfo.EVENTS`) and draws each as a dot, a leader line and a label.
`picture_settings.gd` holds the Picture sliders with their defaults and ranges
and saves them in `user://picture.cfg`. `colormap.gd` loads the colour tables.

### 4.7 Planets and the sky

`ephemeris.gd` computes the planets' positions from JPL's approximate
Keplerian elements (solving Kepler's equation, then rotating from the orbit's
plane to the celestial equator); compared with astropy it is within a few
arcminutes for 2010–2024. It also gives the rotation from celestial to
Carrington coordinates. `celestial.gd` places the planets: the directions are
real, but the distances are squeezed (`room_distance`, so Mercury is at 5 R☉
and Neptune at 21.5 instead of 83 and 6 500) and the sizes exaggerated, with
labels giving the true distance in light travel time. It also puts the names
of a few galaxies 600 R☉ away, so they look fixed on the sky.

The star map (`assets/sky/starmap_8k.jpg`, 8192 × 4096) is NASA SVS's *Deep
Star Maps 2020*, converted by `python/make_sky_texture.py`; on the GPU it
takes 22 MB with mipmaps. A standalone headset would use the procedural sky
instead, but on a PC the map stays even on Performance, as it is cheaper per
pixel. The stars themselves come from a catalogue, because at 23 texels per
degree the map's stars are blobs that swim as your head moves.
`python/make_star_catalog.py` turns the HYG database (CC BY-SA 4.0) into
`assets/sky/stars.npy` (all stars down to magnitude 7.5), `star_field.gd`
makes one tiny square per star, and the sky shader removes the map's own point
stars so only the Milky Way's glow is left. When exporting the project,
include `*.npy` in the export filter.

### 4.8 The interface: `scripts/ui/` and `scripts/rigs/`

`control_panel.gd` (`ControlPanel`) is the panel: the Explore / Science
buttons and the date at the top, the folding sections (*What you see*,
*Magnetic field*, *Time*, *More tools*, *Settings*, *Picture*, *Get new data*),
and the colour legend and pointer read-out at the bottom. Each section has its
own `_build_…` function, and `_sync_view` updates the panel when settings
change elsewhere. `library_section.gd` covers which moment you're looking at:
the event card (click it to turn the Sun to the event, or download that hour
if it's missing), the *Snapshots* section grouped into series, and *Notable
events*. `ui_kit.gd` has the theme and small widget helpers, and
`layer_info.gd` (`LayerInfo`) holds every text the public reads plus the list
of notable events, so the wording stays consistent.

`desktop_rig.gd` has an orbit camera (right-drag, mouse wheel), shows the
panel as a 2-D overlay and handles keyboard shortcuts. `xr_rig.gd` has two
controllers with laser pointers: grab the Sun to move and turn it, use both
hands to scale it. In VR the Sun starts 3.6 m across with its surface 2.6 m
away (`SUN_HOME_XR`), so you stand inside its corona, and the Earth arrow is
hidden because you're standing where Earth is. `sun_sound.gd` plays an
artistic rumble from the Sun's centre. In VR the panel is the same
`ControlPanel`, rendered onto a quad (`world_panel.gd`), with the laser pointer
turned into mouse events; that's why it has no popups and uses big buttons.

---

## 5. Following things through the whole system

### 5.1 One pixel on the far side, from telescope to screen

Ten days before the snapshot, AIA takes a 171 Å image with our spot near the
disc centre, and `fetch.fetch_aia` downloads it. `euv._Sampler` finds the spot
in that image (rotating it back ten days with differential rotation; μ ≈ 0.9),
`_prepare_job` samples it, corrects for limb brightening and splits it into a
smooth and a fine part, and `_add_image` adds it to the running sums with
weight μ³ × e^(−10/5). Other images that saw the spot add theirs too, and the
best view wins the fine detail. `export` writes the result into `euv_171.npy`
and the age (10 days) into `euv_171_age.npy`.

In Godot, `Snapshot.load_data` reads it into an `Image`, and
`SunSystem._apply_surface_layer` uploads it to `sun_surface.gdshader`. For
every screen pixel on the sphere, the shader finds the longitude and latitude,
reads the value, maps it to a colour and adds relief and glow; tone mapping
and bloom finish the picture. When you point at the spot, `probe` reads the
same value back on the CPU and the panel says "Image taken 10 days from this
date."

### 5.2 A click on the Sun

The rig turns the mouse or laser pointer into a ray, and `SunSystem.pick`
intersects it with the sphere and converts the hit into Carrington
coordinates. `add_seed` calls `FieldGrid.trace`, which follows B in both
directions until the line comes back to the surface or leaves through the
source surface. `RibbonMesh` turns it into a ribbon on `SeedLines`. Since it is
stored in Carrington coordinates, it turns with the Sun, and it is traced
again when you change the date.

### 5.3 Pressing Play

`SunViewerApp.set_playing(true)` picks the range: the series around the
current snapshot (with no gap longer than 4 days), unless you chose one.
`prepare_range` then loads every snapshot in it in the background and builds
their meshes (`SunSystem.prebuild`), within a memory budget of about 2 GB on
Powerful and 0.5 GB on Performance. Every frame, `_advance_playback` moves the
clock forward, finds the two snapshots around it and the fraction *f* between
them, and calls `SunSystem.show_blend(a, b, f)`: the rotation is interpolated
with slerp, the images cross-fade in the shader, and the field lines and
current sheet are drawn twice, one fading out and the other in. Because the
data are in Carrington coordinates, the cross-fade only shows how the Sun
actually changed. Gaps longer than 4 days are jumped with a short transition.

### 5.4 Downloading a new snapshot

*Get new data* (or the event card) calls `PipelineRunner.build`, which starts
`build_snapshot.py … --out user://snapshots`. Python runs through section 3
and prints `@@PROGRESS` lines, which the panel shows as a progress bar and
log. On `@@DONE`, `SnapshotLibrary.rescan` finds the new folder, the app
selects it and the Sun shows it; for an event download, `LibrarySection` then
turns the Sun to the event.

---

## 6. Why it is built this way

| Decision | Alternative | Why this one |
|---|---|---|
| physics offline in Python, drawing in Godot | everything in Godot | the scientific libraries are in Python, and VR needs 14 ms frames |
| snapshots as folders of `.npy` files | a database, one binary blob, Godot resources | readable from both sides, easy to check in a notebook |
| Carrington coordinates everywhere | rotate the data into Earth's view per date | nothing is converted, one node turns the Sun, playback only shows real change |
| plate carrée textures | CEA, cube maps | one simple mapping in every shader; CEA only where the solver needs it |
| colours applied in the shader | coloured images | Science and Explore from the same data, legends match exactly |
| PFSS | MHD or force-free models | fast, standard, needs only a magnetogram |
| three seeding strategies | one | each shows something different |
| blending in log brightness, in two bands | a plain average | EUV spans orders of magnitude, and averaging fine detail across days blurs it |
| fill the polar cap and flag it | leave it grey | a hole is distracting; the flag keeps it honest |
| ribbons built in the vertex shader | 1-pixel lines, tubes | width and glow at any distance, right for each eye, cheap |
| additive blending for lines and glows | normal transparency | no sorting needed, bundles brighten like real plasma |
| meshes built on worker threads and cached | build when needed | 150 ms per snapshot would make playback stutter |
| Explore and Science styles | one look | the public and scientists want different things; Science adds nothing that isn't data |
| panel built in code, no popups | a scene made in the editor | the same panel works on the desktop and in VR with a laser pointer |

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
| how field lines look | `shaders/field_ribbon.gdshader`, `scripts/render/ribbon_mesh.gd` | the mesh attributes listed at the top of the shader |
| the interactive tracer | `scripts/physics/field_grid.gd` | `sample(p)`, `trace(seed)` |
| texts the public reads | `scripts/ui/layer_info.gd` | the keys |
| the notable events | `LayerInfo.EVENTS` | time, label, text, optional position |
| a Picture slider | `scripts/render/picture_settings.gd` (range), `SunSystem._apply_style` (use) | — |

---

## 8. Glossary

| Term | Meaning |
|---|---|
| AIA | Atmospheric Imaging Assembly on NASA's Solar Dynamics Observatory (SDO): full-Sun EUV images every 12 s |
| Carrington coordinates | longitude and latitude fixed on the rotating Sun; one rotation is about 27.3 days |
| CEA | cylindrical equal-area projection: rows equally spaced in sin(latitude) |
| coronal hole | a region of open magnetic field: dark in EUV, source of the fast solar wind |
| DN/s | detector counts per second, AIA's brightness unit |
| EUV | extreme ultraviolet; each wavelength shows gas at a certain temperature (171 Å ≈ 0.6 MK, 193 Å ≈ 1.5 MK, 304 Å ≈ 50 000 K) |
| GONG / HMI | the ground-based network and the SDO instrument that measure the surface magnetic field |
| L0, B0 | Carrington longitude and latitude of the point facing Earth |
| μ (mu) | cosine of the angle between surface normal and line of sight: 1 face-on, 0 at the limb |
| open / closed field | field lines that reach the source surface / come back to the Sun |
| PFSS | potential field source surface model (section 3.4) |
| plate carrée | a map with rows equally spaced in latitude and columns in longitude |
| R☉ | solar radius, 696 000 km |
| snapshot | one moment: a folder of arrays (section 2) |
| source surface | the sphere (r = 2.5 R☉) where the PFSS field is forced to be radial |
| synoptic map | a whole-Sun map put together from observations over a rotation |
