# Sun Viewer: a VR PFSS explorer

Explore the Sun on any date since May 2010, in VR or on the desktop, built from
real observations:

- the **surface** in extreme ultraviolet (SDO/AIA, 171 / 193 / 304 Å) around
  the whole sphere, the far side blended from images taken up to two weeks
  earlier and later, Solar Orbiter added where available, and the never-seen
  polar cap filled in (and flagged),
- the **magnetic field** from a PFSS model of a GONG (or HMI) magnetogram,
  as glowing field lines, a corona and the heliospheric current sheet; trace
  your own lines by pointing at the surface,
- **time**: series of snapshots that play smoothly, with notable events
  marked on the Sun.

All physics runs in Python ahead of time (`python/`); Godot loads the results
and draws them (`scripts/`, `shaders/`). A snapshot is a folder of `.npy`
arrays plus `manifest.json`.

**How it all works, file by file and why: [docs/HOW_IT_WORKS.md](docs/HOW_IT_WORKS.md).**

**The rendering in depth, shader by shader: [docs/GRAPHICS_GUIDE.md](docs/GRAPHICS_GUIDE.md).**

## Running

**Viewer:** open the project in Godot 4.7 and press Play. With an OpenXR runtime
(SteamVR, Meta Link, …) and a headset it starts in VR, otherwise on the desktop.

| VR | Desktop |
|---|---|
| trigger: press panel buttons / trace a field line where you point | left-click on the Sun: trace a field line |
| grip: grab, move and rotate the Sun | right-drag: orbit, wheel: zoom, middle-drag: pan |
| both grips: scale and rotate | |
| left stick: walk, right stick: snap turn / fly up-down | Space: play/pause, ←/→: step in time |
| left Y / menu: show the panel in front of you | Tab: hide panel, R: reset view |

**New data:** *Get new data* in the panel runs the pipeline and adds the
snapshots to the library (`%APPDATA%/Godot/app_userdata/SunViewerClaude/snapshots`).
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
```

`test_pipeline_runner.gd` builds a real snapshot into the app's snapshot
folder (`user://snapshots`); delete it afterwards if you don't want it there.
