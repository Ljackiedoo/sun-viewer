"""
Export the colormaps used by the viewer as 256x1 PNG lookup textures into
../assets/colormaps, so Godot uses exactly the same tables as sunpy/matplotlib.

  python export_colormaps.py
"""
from pathlib import Path

import matplotlib
import numpy as np
import sunpy.visualization.colormaps  # noqa: F401  registers sdoaia*, hmimag
from matplotlib import pyplot as plt

OUT = Path(__file__).resolve().parent.parent / "assets" / "colormaps"
NAMES = ["sdoaia171", "sdoaia193", "sdoaia304", "hmimag", "gray", "RdBu_r", "inferno", "viridis"]


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    x = np.linspace(0, 1, 256)
    for name in NAMES:
        rgba = matplotlib.colormaps[name](x)[None, :, :]
        plt.imsave(OUT / f"{name}.png", rgba)
        print("wrote", OUT / f"{name}.png")


if __name__ == "__main__":
    main()
