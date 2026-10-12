"""
Function 2 of the project: magnetogram -> PFSS model.

The Potential Field Source Surface model assumes a current-free corona
(curl B = 0, so B = -grad Psi with Laplace's equation for Psi) between the
photosphere (r = 1, where Br is fixed by the magnetogram) and a spherical
"source surface" at r = rss where the field is forced to be purely radial.
sunkit-magex solves this with the finite-difference method of
van Ballegooijen et al. (2000) on a grid uniform in (rho = ln r, s = cos theta, phi).

To swap in a different model (e.g. a spherical-harmonic PFSS, or an NLFFF),
replace `solve` and `sample_b` and keep their signatures.
"""
import numpy as np
import sunpy.map

import sunkit_magex.pfss as pfss


def solve(br_map: sunpy.map.GenericMap, rss: float, nr: int) -> "pfss.Output":
    """Solve the PFSS problem for a rolled (left edge = 0 deg) CEA Br map."""
    pfss_in = pfss.Input(br_map, nr, rss)
    return pfss.pfss(pfss_in)


def sample_b(output: "pfss.Output", xyz: np.ndarray) -> np.ndarray:
    """
    Cartesian B (Gauss) at Carrington-Cartesian points ``xyz`` (N, 3) in R_sun.

    Uses the solver's own trilinear interpolator on (phi, s, rho). Because the
    input map is rolled to start at 0 deg, the solver's phi equals Carrington
    longitude, and the returned components are in the Carrington-Cartesian
    frame (x -> lon 0, z -> north). Points outside [1, rss] are clamped.
    """
    xyz = np.atleast_2d(xyz)
    r = np.linalg.norm(xyz, axis=1)
    phi = np.mod(np.arctan2(xyz[:, 1], xyz[:, 0]), 2 * np.pi)
    s = np.clip(xyz[:, 2] / r, -1.0, 1.0)
    rho = np.clip(np.log(r), 0.0, np.log(output.grid.rss))
    return np.asarray(output._brgi(np.stack([phi, s, rho], axis=-1)))


def export_grid(output: "pfss.Output", n_phi: int, n_s: int, n_rho: int) -> dict:
    """
    Resample B onto a coarse regular (rho, s, phi) grid for interactive
    tracing in Godot. Returns arrays plus the axis definitions.

    Layout: B[k_rho, j_s, i_phi, component], components Cartesian (Bx, By, Bz).
      phi_i = i * 2 pi / n_phi       (periodic, no duplicate column)
      s_j   = -1 + 2 j / (n_s - 1)   (s = sin(lat), includes both poles)
      rho_k = k * ln(rss) / (n_rho - 1)
    """
    rss = output.grid.rss
    phi = np.arange(n_phi) * 2 * np.pi / n_phi
    s = np.linspace(-1.0, 1.0, n_s)
    rho = np.linspace(0.0, np.log(rss), n_rho)
    R, S, P = np.meshgrid(rho, s, phi, indexing="ij")
    pts = np.stack([P.ravel(), S.ravel(), R.ravel()], axis=-1)
    b = np.asarray(output._brgi(pts)).reshape(n_rho, n_s, n_phi, 3)
    return {"b": b.astype(np.float32), "rss": rss, "n_phi": n_phi, "n_s": n_s, "n_rho": n_rho}


def source_surface_br(output: "pfss.Output") -> np.ndarray:
    """Br on the source surface, CEA layout (row 0 = south), Gauss."""
    return np.asarray(output.source_surface_br.data, dtype=float)
