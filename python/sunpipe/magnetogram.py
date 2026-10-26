"""
Synoptic magnetogram preparation (the PFSS lower boundary condition).
"""
import copy
import warnings
from pathlib import Path

import astropy.units as u
import numpy as np
import sunpy.map

import sunkit_magex.pfss.utils as pfss_utils

# PFSS lower-boundary grid (longitude x sine latitude), as GONG's maps.
PFSS_N_PHI = 360
PFSS_N_S = 180


def load_synoptic_map(path: Path) -> sunpy.map.GenericMap:
    """
    Load a full-sun synoptic Br map and roll it so the left edge is at
    Carrington longitude 0.

    Why roll: sunkit-magex measures its internal phi from the map's left edge.
    With the edge at 0 deg, phi *is* Carrington longitude, so field lines, the
    exported B grid and all textures share one frame without offsets.
    """
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        m = sunpy.map.Map(path)
        pfss_utils.is_cea_map(m, error=True)
        # Larger maps (HMI: 3600 x 1440) are averaged down to GONG's 360 x 180:
        # the PFSS grid follows the map, and its cost grows quickly with size.
        ny, nx = m.data.shape
        if nx > PFSS_N_PHI and nx % PFSS_N_PHI == 0 and ny % PFSS_N_S == 0:
            m = m.superpixel((nx // PFSS_N_PHI, ny // PFSS_N_S) * u.pix, func=np.nanmean)
    # (HMI headers give CDELT1 < 0, a Carrington-time convention; the pixels
    # already run with increasing longitude and sunpy's HMISynopticMap reports
    # the right coordinates, so no flip: checked against GONG, r = 0.87.)

    nphi = m.data.shape[1]
    dphi = m.scale.axis1.to_value(u.deg / u.pix)
    left_edge = (m.wcs.pixel_to_world_values(-0.5, 0)[0]) % 360.0
    shift_px = left_edge / dphi
    if np.isclose(shift_px, np.round(shift_px), atol=1e-3):
        # Exact: shift whole pixels (GONG and HMI maps are on 1 deg / 0.1 deg grids).
        k = int(np.round(shift_px)) % nphi
        data = np.roll(m.data, k, axis=1)
        meta = copy.deepcopy(m.meta)
        meta["crval1"] = (meta["crpix1"] - 0.5) * dphi
        rolled = sunpy.map.Map(data, meta)
    else:
        rolled = pfss_utils.roll_map(m, lh_edge_lon=0 * u.deg)

    data = np.asarray(rolled.data, dtype=float)
    if not np.all(np.isfinite(data)):
        # PFSS needs a finite boundary everywhere; replace gaps by zero field.
        data = np.nan_to_num(data, nan=0.0, posinf=0.0, neginf=0.0)
        rolled = sunpy.map.Map(data, rolled.meta)
    return rolled
