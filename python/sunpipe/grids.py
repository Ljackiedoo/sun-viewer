"""
Helpers for the two map projections used in the pipeline.

* CEA (cylindrical equal area): rows uniform in s = sin(lat). This is what the
  PFSS solver needs and what GONG/HMI synoptic maps are delivered in.
* CAR (plate carree): rows uniform in latitude. All textures sent to Godot are
  CAR, so the shader only has to know one mapping.

Array conventions for everything exported to Godot ("texture convention"):
  shape (height, width), row 0 = north pole (+90 deg), column 0 starts at
  Carrington longitude 0 deg and longitude increases with column index.
  Pixel (i, j) covers lon [j, j+1] * 360/width, lat 90 - [i, i+1] * 180/height.
"""
import numpy as np


def car_pixel_centres(width: int, height: int):
    """Carrington longitude/latitude (deg) of CAR texture pixel centres."""
    lon = (np.arange(width) + 0.5) * 360.0 / width
    lat = 90.0 - (np.arange(height) + 0.5) * 180.0 / height
    return lon, lat


def cea_to_car(data_cea: np.ndarray, width: int, height: int) -> np.ndarray:
    """
    Resample a full-sun CEA map to the CAR texture convention (bilinear).

    ``data_cea`` uses the FITS convention: row 0 = south, column 0 starts at
    longitude 0 (i.e. the map has already been rolled).
    """
    ns, nphi = data_cea.shape
    lon, lat = car_pixel_centres(width, height)

    # Fractional source row for each output latitude (cell centres in s).
    s = np.sin(np.deg2rad(lat))
    fr = np.clip((s + 1.0) / (2.0 / ns) - 0.5, 0, ns - 1)
    r0 = np.floor(fr).astype(int)
    r1 = np.minimum(r0 + 1, ns - 1)
    wr = (fr - r0)[:, None]
    rows = data_cea[r0] * (1 - wr) + data_cea[r1] * wr          # (height, nphi)

    # Fractional source column, periodic in longitude.
    fc = lon / (360.0 / nphi) - 0.5
    c0 = np.floor(fc).astype(int)
    wc = (fc - c0)[None, :]
    c1 = (c0 + 1) % nphi
    c0 = c0 % nphi
    return rows[:, c0] * (1 - wc) + rows[:, c1] * wc


def fibonacci_sphere(n: int):
    """Quasi-uniform points on the unit sphere; returns (lon_deg, lat_deg)."""
    i = np.arange(n) + 0.5
    lat = np.rad2deg(np.arcsin(1 - 2 * i / n))
    lon = np.rad2deg(np.pi * (1 + 5 ** 0.5) * i) % 360.0
    return lon, lat
