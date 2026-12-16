# Sun Viewer VR

Sun Viewer lets you look at the Sun on any date since May 2010, in VR or on the
desktop, built from real observations. You can walk around it, see its surface
in extreme ultraviolet, follow the magnetic field lines out into the corona,
and play through a series of days to see how it changes.

What you see:

- **The surface**, from NASA's SDO/AIA images at 171, 193 and 304 Å, wrapped
  around the whole sphere. The far side comes from images taken up to two
  weeks earlier and later.
- **The magnetic field**, from a PFSS model of a GONG (or HMI) magnetogram,
  drawn as glowing field lines together with the corona and the current sheet.
  You can trace your own field lines by pointing at the surface.
- **Time**: series of snapshots that play smoothly
- **The sky around it**: the planets in front of a real star map.

The project has two parts. A Python pipeline (`python/`) does all the physics
ahead of time and writes each date as a *snapshot*, a folder of `.npy` arrays
plus a `manifest.json`. The Godot viewer (`scripts/`, `shaders/`) loads these
snapshots and draws them in real time.

[docs/HOW_IT_WORKS.md](docs/HOW_IT_WORKS.md) goes through the project
file by file. [docs/GRAPHICS_GUIDE.md](docs/GRAPHICS_GUIDE.md) explains the
rendering in depth, shader by shader.

## Getting it

The snapshots and the star map are stored with Git LFS, so you need Git LFS to
get them. A ZIP download, or a clone
without LFS, only gives you small placeholder files instead of the data.

```bash
git lfs install
git clone https://github.com/Ljackiedoo/sun-viewer.git
```

You also need Godot 4.7. Python is only needed if you want to build new snapshots (see *Getting
new data* below).

## Running it

Open the project in Godot 4.7 and press Play. If a VR headset is connected
through an OpenXR runtime (Meta Quest Link, SteamVR, …), it starts in VR,
otherwise on the desktop.

The controls:

| VR | Desktop |
|---|---|
| trigger: press panel buttons, or trace a field line where you point | left-click on the Sun: trace a field line |
| grip: grab, move and turn the Sun | right-drag: orbit, wheel: zoom, middle-drag: pan |
| both grips: scale and turn | |
| left stick: walk, right stick: snap turn / fly up and down | Space: play/pause, ←/→: step in time |
| left Y / menu: bring the panel in front of you | Tab: hide the panel, R: reset the view |

On a lighter laptop (integrated graphics, or a Quest over Link), the viewer
starts on the *Performance* setting. If it's still too slow, these
help most, roughly in this order:

1. Use Godot's lighter *Mobile* renderer. In the editor, open *Project → Project
   Settings*, turn on *Advanced Settings*, and enter `--rendering-method mobile`
   under *Editor → Run → Main Run Args*.
2. In the Meta Quest Link app (*Devices → Quest 2 → Graphics preferences*),
   choose 72 Hz and a lower render resolution.
3. Plug the laptop in, set Windows to *Best performance*, close other apps, and
   turn off casting the headset view to the laptop.

## Getting new data

The *Get new data* section in the panel runs the pipeline for you and adds the
new snapshots to your library (in
`%APPDATA%/Godot/app_userdata/SunViewer/snapshots`). You can also run it from a
terminal, for example for eight days in a row:

```bash
python/.venv/Scripts/python python/build_snapshot.py --start 2017-09-03T00:00 --count 8 --step-hours 24 --out data/snapshots
```

`--quick` builds a smaller *data saver* snapshot (fewer images and lines), and
`--hires` an *extra sharp* one (4096 × 2048, with full-resolution images for
the Earth-facing side; meant for desktops). Downloads are cached in
`python/cache/`, so each file is only downloaded once.

To set up Python once (Python 3.11):

```bash
py -3.11 -m venv python/.venv
python/.venv/Scripts/python -m pip install -r python/requirements.txt
```

The viewer looks for Python in that folder. If yours is somewhere else, change
the project setting `sun_viewer/pipeline/python_executable`.

## Making figures

The viewer can save screenshots from the command line. The options go after
`--`, and all of them are listed at the top of `scripts/main.gd`:

```bash
godot --path . -- --desktop --snapshot=20170906T0000 --layer=euv_193 --grid --no-panel --screenshot=fig.png
```

`--stereo` renders both eyes side by side, so you can
check the VR depth in a screenshot without a headset:

```bash
godot --path . -- --stereo --snapshot=20170906T0000 --no-panel --screenshot=stereo.png
```

If a VR runtime is installed on the PC, Godot starts it at launch, even in
stereo mode (SteamVR opens, for example). To avoid that for a single run, point
it at a file that doesn't exist: `XR_RUNTIME_JSON=C:\none.json godot …` in Git
Bash. Don't use `--xr-mode off` for this, because it also switches off the
shaders the stereo view needs.

`--stats` prints the frame rate and the CPU and GPU time per frame every
second, which is handy for comparing settings or machines.

## Checks

```bash
python/.venv/Scripts/python python/validate_snapshot.py data/snapshots/20170906T0000 --png check.png
godot --headless --path . -s tests/test_tracer.gd
godot --headless --path . -s tests/test_celestial.gd
godot --headless --path . -s tests/test_pipeline_runner.gd
```

`validate_snapshot.py` checks a built snapshot. `test_tracer.gd` compares the
field lines the viewer traces itself with the ones from Python, and
`test_celestial.gd` checks that the sky, the planets and the solar data line up
(Earth from the planet calculation has to lie along the Earth arrow of every
snapshot). Be aware that `test_pipeline_runner.gd` builds a real snapshot into
your library; delete it afterwards if you don't want it there.

## Credits

- Solar images: NASA/SDO and the AIA science team; Solar Orbiter EUI: ESA &
  NASA, EUI consortium. Magnetograms: NSO/GONG, NASA/SDO HMI.
- Star map: NASA/Goddard Space Flight Center Scientific Visualization Studio,
  *Deep Star Maps 2020* (https://svs.gsfc.nasa.gov/4851), with Gaia DR2 data
  from ESA/Gaia/DPAC; converted with `python/make_sky_texture.py`.
- Stars: the HYG database v4.1 (https://github.com/astronexus/HYG-Database),
  CC BY-SA 4.0. `assets/sky/stars.npy` is derived from it under the same
  licence, converted with `python/make_star_catalog.py`.
- Planet positions: JPL, *Approximate Positions of the Planets*
  (https://ssd.jpl.nasa.gov/planets/approx_pos.html); rotation poles from the
  IAU working group on cartographic coordinates (Archinal et al. 2011).
