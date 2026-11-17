# Report (SIGGRAPH style)

The project report in the ACM `acmart` class, `sigconf` format: the format of
SIGGRAPH (and many other ACM) papers. Target: about 8 pages of main text,
plus references and an appendix for whoever continues the project.

## Build

```bash
cd report
latexmk -pdf -outdir=build main.tex
```

The PDF is `build/main.pdf`. MiKTeX already has everything needed (`acmart`,
TikZ, `dirtree`, …). Overleaf works too: upload the whole `report/` folder.

## Files

| File | What goes in it |
|---|---|
| `main.tex` | title, author, abstract, CCS concepts, keywords, teaser figure; includes the sections |
| `sections/01-introduction.tex` … `09-conclusion.tex` | one file per section |
| `sections/appendix-handover.tex` | repository map, how to run and check, where to start reading |
| `figures/` | images; `overview.tex` is the system diagram (TikZ) |
| `references.bib` | bibliography (**check every entry**, see the note at its top) |

Each section file starts with a comment block: what the section is for, how
long it should be, which facts belong in it, and where in the repository
(`docs/HOW_IT_WORKS.md`, `docs/GRAPHICS_GUIDE.md`) to find them.

Red `[TODO: …]` marks the places still to write. Set `\draftfalse` in
`main.tex` to hide them. `\placeholder{height}{text}` draws a grey box for a
figure that doesn't exist yet. For a draft with line numbers (for comments),
add `review` to the class options.

## How a SIGGRAPH paper reads

- **The teaser** (the figure under the title) is the most important picture:
  the best honest image of the result.
- **Introduction** ends with a bullet list of contributions. Each one is
  something a reader can check in the paper.
- **Method sections** explain *the problem → the idea → the choice made and
  why*, with equations and figures rather than code.
- **Results** show pictures *and* numbers: accuracy against a reference,
  timings on stated hardware.
- **Limitations** are stated plainly; it makes the rest more credible.
- Every figure has a caption that can be understood without the text, and a
  `\Description{…}` (alt text for screen readers; `acmart` asks for it).
- Write *we* ("we blend the images …"), present tense, short sentences.

## Making figures

Screenshots come straight from the viewer (options at the top of
`scripts/main.gd`). Run from the repository root; the `--picture` values
below are the defaults, so the figures don't depend on your saved Picture
settings, and `sound:0` keeps it quiet:

```bash
godot --path . --resolution 1600x900 -- --desktop --no-welcome --frames=120 \
  --snapshot=20170906T0000 --no-panel --camera=25,-8,0.85 --no-planets --no-sky-names \
  --picture=brightness:1,contrast:0.6,highlights:1.3,highlight_detail:0.8,glow:1,saturation:1,relief:1,detail:0.25,depth:1,prominences:1,clouds:0.7,lines:1,corona:1,sky:1,sound:0 \
  --screenshot=report/figures/teaser_closeup.png
```

(`--camera=yaw,pitch,distance` in degrees and metres; `--style=science`,
`--layer=euv_193`, `--grid`, `--regions`, `--no-corona`, `--no-lines`, … switch
layers for the layer-by-layer figure.) The two teaser images in `figures/`
were made this way from snapshot 20170906T0000; `teaser_system.png` used
`--camera=30,-30,7` with planets on.
