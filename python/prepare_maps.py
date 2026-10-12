"""
prepare_maps.py - turn real solar data into textures for the Godot Sun.

  python prepare_maps.py aia      -> data/aia_193.png       (SDO/AIA image, Earth-facing side)
  python prepare_maps.py gong     -> data/magnetogram.png   (GONG synoptic magnetogram, full Sun)

Every output is a plate carree (CAR) map in Carrington coordinates:
longitude 0..360 deg from left to right, latitude +90 (top) .. -90 (bottom).
That is exactly what sun_surface.gdshader expects.

Needs: pip install "sunpy[all]" sunkit-magex reproject matplotlib pillow
NOTE: written against the sunpy / sunkit-magex documentation (autumn 2026) but not run
by the author of this guide; if an API call has changed, the docs examples cited in the
guide show the current form.
"""
import os
import sys

import numpy as np
import astropy.units as u
import matplotlib.pyplot as plt
from matplotlib import colors
from PIL import Image

import sunpy.map
from sunpy.coordinates import get_earth
from sunpy.map.header_helper import make_heliographic_header

OUT = "data"
NLAT, NLON = 720, 1440                     # 0.25 deg per pixel

# An AIA 193 A synoptic image (1024x1024, freely downloadable without registration).
# Pick a date close to your magnetogram's date.
AIA_URL = "http://jsoc.stanford.edu/data/aia/synoptic/2020/09/01/H1300/AIA20200901_1300_0193.fits"


def to_carrington_car(m):
    """Reproject any sunpy map onto a full-Sun Carrington CAR grid with lon 0 in column 0."""
    header = make_heliographic_header(m.date, get_earth(m.date), (NLAT, NLON),
                                      frame="carrington", map_center_longitude=180 * u.deg)
    car = m.reproject_to(header)
    data = np.asarray(car.data, dtype=float)
    # safety net: make sure column 0 really is longitude ~0 deg
    lon0 = car.pixel_to_world(0 * u.pix, (NLAT // 2) * u.pix).lon.to_value(u.deg) % 360
    if lon0 > 180:
        lon0 -= 360
    data = np.roll(data, int(round(lon0 / (360 / NLON))), axis=1)
    return np.flipud(data)                 # FITS row 0 is the south pole; images start at the top


def save_rgb(rgb, name):
    os.makedirs(OUT, exist_ok=True)
    Image.fromarray((np.clip(rgb[..., :3], 0, 1) * 255).astype(np.uint8)).save(os.path.join(OUT, name))
    print("wrote", os.path.join(OUT, name))


def aia():
    m = sunpy.map.Map(AIA_URL)
    data = to_carrington_car(m)            # far side of the Sun = NaN (not observed)
    finite = data[np.isfinite(data)]
    norm = colors.LogNorm(vmin=max(np.percentile(finite, 1), 1.0), vmax=np.percentile(finite, 99.9))
    rgb = m.cmap(norm(np.nan_to_num(data, nan=norm.vmin)))   # sunpy's official AIA colour map
    rgb[~np.isfinite(data)] = (0.05, 0.05, 0.05, 1)          # unobserved side: dark grey
    save_rgb(rgb, f"aia_{int(m.wavelength.to_value(u.angstrom))}.png")


def gong(saturation=20.0):
    from sunkit_magex.pfss import sample_data
    m = sunpy.map.Map(sample_data.get_gong_map())   # replace with your own GONG file
    data = to_carrington_car(m)
    grey = np.clip(0.5 + 0.5 * np.nan_to_num(data) / saturation, 0, 1)
    save_rgb(plt.get_cmap("gray")(grey), "magnetogram.png")


if __name__ == "__main__":
    {"aia": aia, "gong": gong}[sys.argv[1] if len(sys.argv) > 1 else "aia"]()
