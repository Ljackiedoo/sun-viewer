# Sun Viewer: a VR PFSS explorer

Explore the Sun on any date since May 2010, in VR or on the desktop, built from
real observations:

- the **surface** in extreme ultraviolet (SDO/AIA, 171 / 193 / 304 Å) around
  the whole sphere, the far side blended from images taken up to two weeks
  earlier and later, Solar Orbiter (from 2025) for the pole Earth can't
  see, and what is still missing of that polar cap filled in (and flagged),
- the **magnetic field** from a PFSS model of a GONG (or HMI) magnetogram,
  as glowing field lines, a corona and the heliospheric current sheet; trace
  your own lines by pointing at the surface,
- **time**: series of snapshots that play smoothly, with notable events
  marked on the Sun,
- the **sky around it**: the eight planets where they were on that date (JPL
  orbital elements; distances and sizes squeezed to fit the room) in front of
  a real star map, or a procedural sky on lighter hardware.

All physics runs in Python ahead of time (`python/`); Godot loads the results
and draws them (`scripts/`, `shaders/`). A snapshot is a folder of `.npy`
arrays plus `manifest.json`.

**How it all works, file by file and why: [docs/HOW_IT_WORKS.md](docs/HOW_IT_WORKS.md).**

**The rendering in depth, shader by shader: [docs/GRAPHICS_GUIDE.md](docs/GRAPHICS_GUIDE.md).**

## Getting it

The snapshots and the star map are stored with Git LFS, so clone with Git LFS
installed (Git for Windows includes it); a ZIP download or a clone without LFS
only gets small pointer files instead of the data:

```bash
git lfs install
git clone https://github.com/Ljackiedoo/sun-viewer.git
```

You need Godot 4.7; nothing to install, the portable `.exe` is enough. Python
is only needed to build new snapshots (*Python setup* below).

## Running

**Viewer:** open the project in Godot 4.7 and press Play. With an OpenXR runtime
(SteamVR, Meta Link, …) and a headset it starts in VR, otherwise on the desktop.
For a Quest 2 on a PC, the Meta Quest Link app is enough: set it as the active
OpenXR runtime (*Settings → General → OpenXR Runtime*); SteamVR is not needed.

| VR | Desktop |
|---|---|
| trigger: press panel buttons / trace a field line where you point | left-click on the Sun: trace a field line |
| grip: grab, move and rotate the Sun | right-drag: orbit, wheel: zoom, middle-drag: pan |
| both grips: scale and rotate | |
| left stick: walk, right stick: snap turn / fly up-down | Space: play/pause, ←/→: step in time |
| left Y / menu: show the panel in front of you | Tab: hide panel, R: reset view |

**On a light laptop** (integrated graphics, a Quest over Link): the viewer
starts on *Performance* there by itself. What helps most, roughly in order:

1. Run with Godot's lighter *Mobile* renderer: in the editor, *Project →
   Project Settings*, turn on *Advanced Settings*, then *Editor → Run → Main
   Run Args*: `--rendering-method mobile`. It looks nearly the same, and the
   editor itself keeps Forward+.
2. In the Meta Quest Link app (*Devices → Quest 2 → Graphics preferences*):
   72 Hz and a lower render resolution; the viewer renders at what Link asks for.
3. Plug the laptop in and set Windows to *Best performance*; close other apps
   and turn off casting the headset view to the laptop.

**New data:** *Get new data* in the panel runs the pipeline and adds the
snapshots to the library (`%APPDATA%/Godot/app_userdata/SunViewer/snapshots`).
Or from a terminal:

```bash
python/.venv/Scripts/python python/build_snapshot.py --start 2017-09-03T00:00 --count 8 --step-hours 24 --out data/snapshots
```

`--quick` builds a *Data saver* snapshot (fewer images and lines), `--hires` an
*Extra sharp* one (4096 × 2048, full-resolution AIA for the Earth-facing side;
desktop only). Downloads are cached in `python/cache/`.

**Python setup** (once, Python 3.11; the app finds Python via the Project
Setting `sun_viewer/pipeline/python_executable`):

```bash
py -3.11 -m venv python/.venv
python/.venv/Scripts/python -m pip install -r python/requirements.txt
```

**Figures from the command line** (options after `--`, all listed at the top
of `scripts/main.gd`):

```bash
godot --path . -- --desktop --snapshot=20170906T0000 --layer=euv_193 --grid --no-panel --screenshot=fig.png
```

## Checks

```bash
python/.venv/Scripts/python python/validate_snapshot.py data/snapshots/20170906T0000 --png check.png
godot --headless --path . -s tests/test_tracer.gd
godot --headless --path . -s tests/test_pipeline_runner.gd
godot --headless --path . -s tests/test_celestial.gd
```

`test_pipeline_runner.gd` builds a real snapshot into the app's snapshot
folder (`user://snapshots`); delete it afterwards if you don't want it there.
`test_celestial.gd` checks that Earth from the ephemeris lies along the Earth
arrow of every snapshot, i.e. that sky, planets and solar data agree.

**Stereo without a headset:** `--stereo` renders both eyes side by side
through Godot's MobileVR interface (the same multiview path a headset uses),
so VR depth can be checked in a screenshot:

```bash
godot --path . -- --stereo --snapshot=20170906T0000 --no-panel --screenshot=stereo.png
```

On a PC with a VR runtime installed, Godot still starts it at launch (SteamVR
opens, for example). To avoid that for one run, point the OpenXR loader at a
file that doesn't exist: `XR_RUNTIME_JSON=C:\none.json godot …` (Git Bash).
Don't use `--xr-mode off` here: it also turns off the multiview shaders the
stereo view needs.

## Credits

- Solar images: NASA/SDO and the AIA science team; Solar Orbiter EUI: ESA &
  NASA, EUI consortium. Magnetograms: NSO/GONG, NASA/SDO HMI.
- Star map: NASA/Goddard Space Flight Center Scientific Visualization Studio,
  *Deep Star Maps 2020* (https://svs.gsfc.nasa.gov/4851); Gaia DR2:
  ESA/Gaia/DPAC. Converted with `python/make_sky_texture.py` from
  `starmap_2020_8k.exr`.
- Stars: the HYG database v4.1 (https://github.com/astronexus/HYG-Database),
  CC BY-SA 4.0; `assets/sky/stars.npy` is derived from it (same licence),
  converted with `python/make_star_catalog.py`.
- Planet positions: JPL, *Approximate Positions of the Planets*
  (https://ssd.jpl.nasa.gov/planets/approx_pos.html); rotation poles: IAU WGCCRE
  (Archinal et al. 2011).
