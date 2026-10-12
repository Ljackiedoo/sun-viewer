"""
toy_pfss_exercise.py - workbook Part B: build a PFSS model yourself.

PFSS = Potential Field Source Surface model of the Sun's coronal magnetic field.
Pipeline: a radial-field map on the solar surface (B1) -> spherical-harmonic
coefficients (B2) -> potential-field solution between the Sun and the source
surface (B3) -> field lines traced through that field (B4) -> JSON/PNG export (B5).

Fill in the functions marked TODO, in order. After each step, run its check.
If you are stuck: hints in the workbook appendix, full solution in solutions/python/toy_pfss.py.

Run a single step with its check:   python toy_pfss_exercise.py 1   (add --plot to see the map)
Run everything and export data:      python toy_pfss_exercise.py all

Units: solar radii. Carrington Cartesian coordinates: z = north, x = longitude 0.
Angles: theta = colatitude (0 at north pole), phi = longitude, both in radians.
"""
import json
import os
import sys

import numpy as np
from scipy.special import sph_harm_y
from scipy.interpolate import RegularGridInterpolator

MAX_DEGREE = 40                  # highest spherical-harmonic degree l used in the expansion
SOURCE_SURFACE_RADIUS = 2.5      # radius (in solar radii) where the field is forced to be purely radial
N_RADIAL = 60                    # number of radial grid points between r = 1 and the source surface
N_COLATITUDE = 120               # number of colatitude (theta) grid points
N_LONGITUDE = 240                # number of longitude (phi) grid points


# ---------------------------------------------------------------- given helpers
def angular_grid(n_colatitude=N_COLATITUDE, n_longitude=N_LONGITUDE):
    """Cell-centred colatitudes theta in (0, pi) and longitudes phi in [0, 2 pi)."""
    colatitudes = (np.arange(n_colatitude) + 0.5) * np.pi / n_colatitude    # offset by half a cell: avoids the poles
    longitudes = np.arange(n_longitude) * 2 * np.pi / n_longitude
    return colatitudes, longitudes


def plot_map(radial_field_map, title="B_r at r = 1"):
    """Show a (colatitude x longitude) map of B_r as a greyscale magnetogram image."""
    import matplotlib.pyplot as plt
    plt.imshow(radial_field_map, origin="upper", extent=[0, 360, -90, 90], cmap="gray", vmin=-20, vmax=20)
    plt.xlabel("Carrington longitude [deg]"); plt.ylabel("latitude [deg]")
    plt.title(title); plt.colorbar(); plt.show()


def plot_field_lines(closed_line, polar_line):
    """3D plot of the two step-4 field lines on the Sun, drawn to true scale.
    Left: the whole domain. Right: a close-up of the small active-region loop."""
    import matplotlib.pyplot as plt

    def draw_surface(axes, colatitude_range, longitude_range):
        """Draw part of the unit sphere, shaded by the surface field B_r (white = +, black = -)."""
        surface_colatitude, surface_longitude = np.meshgrid(np.linspace(*colatitude_range, 90),
                                                            np.linspace(*longitude_range, 180), indexing="ij")
        shade = np.clip(0.5 + 0.5 * synthetic_br(surface_colatitude, surface_longitude) / 20, 0, 1)
        axes.plot_surface(np.sin(surface_colatitude) * np.cos(surface_longitude),
                          np.sin(surface_colatitude) * np.sin(surface_longitude),
                          np.cos(surface_colatitude),
                          facecolors=plt.cm.gray(shade), alpha=0.6,
                          rstride=1, cstride=1, linewidth=0, shade=False)

    def set_equal_scale(axes, axis_limits):
        """Same scale on every axis, so shapes are not distorted: each axis gets
        a box length proportional to the range of data it shows."""
        axes.set_xlim(*axis_limits[0]); axes.set_ylim(*axis_limits[1]); axes.set_zlim(*axis_limits[2])
        axes.set_box_aspect([high - low for low, high in axis_limits])
        axes.set_xlabel("x [R_sun]"); axes.set_ylabel("y [R_sun]"); axes.set_zlabel("z (north) [R_sun]")

    figure = plt.figure(figsize=(14, 7))

    # Left panel: the whole Sun plus both lines out to the source surface.
    overview = figure.add_subplot(1, 2, 1, projection="3d")
    draw_surface(overview, (0, np.pi), (0, 2 * np.pi))
    overview.plot(*closed_line.T, color="tab:red", linewidth=2, label="closed (active-region loop)")
    overview.plot(*polar_line.T, color="tab:blue", linewidth=2, label="open (north pole)")
    set_equal_scale(overview, [(-1.2, 1.2), (-1.2, 1.2), (-1.2, SOURCE_SURFACE_RADIUS + 0.1)])
    overview.view_init(elev=20, azim=70)                        # look roughly at the first active region (lon 90 deg)
    overview.set_title("whole domain (true scale)")
    overview.legend(loc="upper left")

    # Right panel: zoom on the closed loop, in a cube around it so it keeps its true shape.
    closeup = figure.add_subplot(1, 2, 2, projection="3d")
    loop_center = (closed_line.min(axis=0) + closed_line.max(axis=0)) / 2
    half_size = 0.7 * np.ptp(closed_line, axis=0).max()
    # Surface patch under the loop, sized to fit inside the zoomed box (matplotlib does not clip 3D surfaces).
    center_colatitude = np.arccos(loop_center[2] / np.linalg.norm(loop_center))
    center_longitude = np.arctan2(loop_center[1], loop_center[0])
    patch_half_width = 0.8 * half_size                          # an angle in radians ~ a distance on the unit sphere
    draw_surface(closeup,
                 (center_colatitude - patch_half_width, center_colatitude + patch_half_width),
                 (center_longitude - patch_half_width / np.sin(center_colatitude),
                  center_longitude + patch_half_width / np.sin(center_colatitude)))
    closeup.plot(*closed_line.T, color="tab:red", linewidth=2)
    set_equal_scale(closeup, [(c - half_size, c + half_size) for c in loop_center])
    # Look along the local north direction, i.e. straight at the arch, with "outward from the Sun" pointing up.
    closeup.view_init(elev=90 - np.degrees(center_colatitude), azim=np.degrees(center_longitude) - 180)
    closeup.set_title("close-up of the active-region loop")

    plt.tight_layout(); plt.show()


def make_interpolator(radii, colatitudes, longitudes, field_cartesian):
    """Return field(points): B (Cartesian) at Cartesian points of shape (N, 3), by trilinear interpolation."""
    # Repeat the first longitude column at phi = 2 pi so interpolation wraps smoothly around the periodic seam.
    longitudes_closed = np.append(longitudes, 2 * np.pi)
    field_closed = np.concatenate([field_cartesian, field_cartesian[:, :, :1]], axis=2)
    interpolate_grid = RegularGridInterpolator(
        (radii, colatitudes, longitudes_closed), field_closed, bounds_error=False, fill_value=None)

    def field(points):
        points = np.atleast_2d(points)
        # Convert the Cartesian query points to spherical coordinates (r, theta, phi) to look them up on the grid.
        point_radius = np.linalg.norm(points, axis=1)
        point_colatitude = np.arccos(np.clip(points[:, 2] / point_radius, -1, 1))
        point_longitude = np.mod(np.arctan2(points[:, 1], points[:, 0]), 2 * np.pi)
        # Clamp r and theta to the grid range so points just outside it get the nearest edge value.
        return interpolate_grid(np.stack([np.clip(point_radius, radii[0], radii[-1]),
                                          np.clip(point_colatitude, colatitudes[0], colatitudes[-1]),
                                          point_longitude], axis=1))
    return field


# ---------------------------------------------------------------- B1
def synthetic_br(colatitude, longitude):
    """B1: radial field B_r at r = 1. colatitude and longitude are in radians.
    Must work element-wise on NumPy arrays."""
    radial_field = 2.0 * np.cos(colatitude)                     # weak global dipole (given)
    # TODO B1: add two active regions. Each is a pair of Gaussian blobs of opposite sign:
    #   region 1 at latitude +20 deg, longitude  90 deg
    #   region 2 at latitude -15 deg, longitude 240 deg
    #   blobs 8 deg east/west of the centre, width 5 deg, amplitudes +25 and -25.
    #   Careful: longitude wraps around at 360 deg (hint B1).
    blob_width = np.radians(5)
    blob_offset = np.radians(8)
    blob_amplitude = 25.0

    def gaussian_blob(center_latitude, center_longitude, amplitude):
        """Gaussian blob of B_r: amplitude * exp(-(dtheta^2 + dphi^2) / (2 sigma^2))."""
        colatitude_difference = colatitude - (np.pi / 2 - center_latitude)
        # Wrap the longitude difference into [-pi, pi) so blobs near the 0/360 deg seam are not cut off.
        longitude_difference = (longitude - center_longitude + np.pi) % (2 * np.pi) - np.pi
        return amplitude * np.exp(-(colatitude_difference ** 2 + longitude_difference ** 2) / (2 * blob_width ** 2))

    # (latitude, longitude) of each active-region centre, in radians.
    active_regions = [(np.radians(20), np.radians(90)),
                      (np.radians(-15), np.radians(240))]
    for region_latitude, region_longitude in active_regions:
        # Positive blob to the west (smaller longitude), negative blob to the east.
        radial_field = radial_field + gaussian_blob(region_latitude, region_longitude - blob_offset, +blob_amplitude)
        radial_field = radial_field + gaussian_blob(region_latitude, region_longitude + blob_offset, -blob_amplitude)
    return radial_field


# ---------------------------------------------------------------- B2
def decompose(radial_field_func, max_degree=MAX_DEGREE):
    """B2: spherical-harmonic coefficients b_lm of radial_field_func, as a dict {(l, m): complex}.
    b_lm = integral over the sphere of B_r * conj(Y_lm) dOmega   (hint B2)"""
    colatitudes, longitudes = angular_grid()
    colatitude_grid, longitude_grid = np.meshgrid(colatitudes, longitudes, indexing="ij")   # shape (theta, phi)
    harmonic_coefficients = {}
    # TODO B2: evaluate radial_field_func on the grid, build the solid-angle weights dOmega,
    #          and fill harmonic_coefficients[(l, m)] for 0 <= l <= max_degree, -l <= m <= l.
    #          Y_lm(theta, phi) = sph_harm_y(l, m, theta, phi)
    # Evaluate the radial field on the grid (once: it doesn't depend on l or m)
    B_r = radial_field_func(colatitude_grid, longitude_grid)
    # Compute the solid angle weights dOmega = sin(theta) dtheta dphi
    dOmega = np.sin(colatitude_grid) * (np.pi / N_COLATITUDE) * (2 * np.pi / N_LONGITUDE)
    for l in range(max_degree + 1):
        for m in range(-l, l + 1):
            # Compute the spherical harmonic Y_lm on the grid
            Y_lm = sph_harm_y(l, m, colatitude_grid, longitude_grid)
            # Compute the integral for b_lm
            b_lm = np.sum(B_r * np.conj(Y_lm) * dOmega)
            harmonic_coefficients[(l, m)] = b_lm
    return harmonic_coefficients
    #raise NotImplementedError("TODO B2: decompose")


def reconstruct(harmonic_coefficients, colatitude, longitude):
    """B2: sum of b_lm Y_lm(theta, phi). Returns the real part."""
    # TODO B2: the inverse of decompose
    result = np.zeros_like(colatitude, dtype=np.complex128)
    for (l, m), b_lm in harmonic_coefficients.items():
        Y_lm = sph_harm_y(l, m, colatitude, longitude)
        result += b_lm * Y_lm
    return np.real(result)
    #raise NotImplementedError("TODO B2: reconstruct")


# ---------------------------------------------------------------- B3
def solve_pfss(harmonic_coefficients, source_surface_radius=SOURCE_SURFACE_RADIUS):
    """B3: the PFSS field on a grid in (r, theta, phi).
    Returns radii, colatitudes, longitudes and field with shape (N_RADIAL, N_COLATITUDE, N_LONGITUDE, 3)
    in CARTESIAN components."""
    colatitudes, longitudes = angular_grid()
    radii = np.exp(np.linspace(0, np.log(source_surface_radius), N_RADIAL))     # log-spaced radii (given)
    colatitude_grid, longitude_grid = np.meshgrid(colatitudes, longitudes, indexing="ij")
    magnetic_potential = np.zeros((N_RADIAL, len(colatitudes), len(longitudes)))
    # TODO B3a: fill the potential Phi = sum_lm c_lm f_l(r) Y_lm (real part), with
    #           f_l(r) = r^l - rss^(2l+1) r^-(l+1)  and  c_lm = -b_lm / (l + (l+1) rss^(2l+1)),
    #           where rss = source_surface_radius.
    #           Skip l = 0. Tip: for each l, first sum over m on the angular grid, then
    #           multiply by f_l(r) using broadcasting (hint B3).
    for l in range(1, MAX_DEGREE + 1):
        f_l = radii ** l - source_surface_radius ** (2 * l + 1) * radii ** (-(l + 1))
        c_lm_sum = np.zeros((len(colatitudes), len(longitudes)), dtype=np.complex128)
        for m in range(-l, l + 1):
            b_lm = harmonic_coefficients.get((l, m), 0.0)
            c_lm = -b_lm / (l + (l + 1) * source_surface_radius ** (2 * l + 1))
            Y_lm = sph_harm_y(l, m, colatitude_grid, longitude_grid)
            c_lm_sum += c_lm * Y_lm
        magnetic_potential += np.real(c_lm_sum[None, :, :] * f_l[:, None, None])

    # TODO B3b: B = -grad(Phi) in spherical components:
    #           Br = -dPhi/dr, Bth = -(1/r) dPhi/dtheta, Bph = -(1/(r sin theta)) dPhi/dphi
    #           (np.gradient for r and theta; Phi is periodic in phi, so use np.roll).
    # edge_order=2: the surface (r = 1) is the first grid point, where the default one-sided
    # difference is only first-order accurate and fails the step-3 accuracy check.
    Br = -np.gradient(magnetic_potential, radii, axis=0, edge_order=2)
    Bth = -(1 / radii[:, None, None]) * np.gradient(magnetic_potential, colatitudes, axis=1, edge_order=2)
    Bph = -(1 / (radii[:, None, None] * np.sin(colatitude_grid))) * (np.roll(magnetic_potential, -1, axis=2) - np.roll(magnetic_potential, 1, axis=2)) / (2 * (2 * np.pi / N_LONGITUDE))
    # TODO B3c: convert (Br, Bth, Bph) to Cartesian (Bx, By, Bz) and return
    #           radii, colatitudes, longitudes, np.stack([Bx, By, Bz], axis=-1)
    Bx = (Br * np.sin(colatitude_grid) * np.cos(longitude_grid) +
          Bth * np.cos(colatitude_grid) * np.cos(longitude_grid) -
          Bph * np.sin(longitude_grid))
    By = (Br * np.sin(colatitude_grid) * np.sin(longitude_grid) +
          Bth * np.cos(colatitude_grid) * np.sin(longitude_grid) +
          Bph * np.cos(longitude_grid))
    Bz = (Br * np.cos(colatitude_grid) -
          Bth * np.sin(colatitude_grid))
    field_cartesian = np.stack([Bx, By, Bz], axis=-1)
    return radii, colatitudes, longitudes, field_cartesian
    raise NotImplementedError("TODO B3: solve_pfss")


# ---------------------------------------------------------------- B4
def rk4_step(direction_func, position, step_size):
    """B4: one classical Runge-Kutta step for dx/ds = direction_func(x)."""
    # Sample the slope at the start, twice at the midpoint, and at the end, then take a weighted average.
    k1 = direction_func(position)
    k2 = direction_func(position + 0.5 * step_size * k1)
    k3 = direction_func(position + 0.5 * step_size * k2)
    k4 = direction_func(position + step_size * k3)
    return position + step_size / 6 * (k1 + 2 * k2 + 2 * k3 + k4)


def trace_line(field, seed_point, step_size=0.01, max_steps=1000, source_surface_radius=SOURCE_SURFACE_RADIUS):
    """B4: trace the field line through `seed_point` in BOTH directions until it leaves 1 < r < source_surface_radius.
    Returns an (N, 3) array of points ordered from one end to the other."""
    # TODO B4: integrate dx/ds = +B/|B| and then -B/|B| with rk4_step, stop when r < 1 or r > source_surface_radius,
    #          and join the two halves (the backward half reversed) into one array (hint B4).
    #          field(x) returns an array of shape (1, 3) for a single point x.
    seed_point = np.asarray(seed_point, dtype=float)

    def trace_half(direction_sign):
        """Follow the field from the seed in one direction; returns the points visited after the seed."""
        def unit_direction(position):
            field_vector = field(position)[0]
            # Unit vector along B (or against it), so each step moves exactly step_size along the line.
            return direction_sign * field_vector / (np.linalg.norm(field_vector) + 1e-12)

        points = []
        position = seed_point
        for _ in range(max_steps):
            position = rk4_step(unit_direction, position, step_size)
            points.append(position)
            radius = np.linalg.norm(position)
            if radius < 1 or radius > source_surface_radius:   # left the domain: keep this last point and stop
                break
        return points

    forward_points = trace_half(+1)
    backward_points = trace_half(-1)
    # backward end ... seed ... forward end
    return np.array(backward_points[::-1] + [seed_point] + forward_points)


def classify(field, line_points, source_surface_radius=SOURCE_SURFACE_RADIUS):
    """B4: (is_open, polarity). Open = one end reaches the source surface.
    polarity = sign of B_r at the footpoint on the surface (+1 outwards, -1 inwards); 0 if closed."""
    end_points = line_points[[0, -1]]
    end_radii = np.linalg.norm(end_points, axis=1)
    reaches_source_surface = end_radii >= source_surface_radius
    if not reaches_source_surface.any():
        return False, 0                                         # both ends land back on the Sun: closed
    # The footpoint is the end that is NOT on the source surface (pick the lower one if both are).
    footpoint = end_points[np.argmin(end_radii)]
    radial_unit_vector = footpoint / np.linalg.norm(footpoint)
    radial_field = float(field(footpoint)[0] @ radial_unit_vector)
    return True, int(np.sign(radial_field))


def fibonacci_seeds(n_seeds, radius=1.01):
    """Return n_seeds roughly evenly spaced points on a sphere of the given radius (Fibonacci spiral),
    used as starting points for field-line tracing."""
    index = np.arange(n_seeds) + 0.5
    z = 1 - 2 * index / n_seeds                                 # evenly spaced heights from +1 to -1
    longitude = np.pi * (1 + 5 ** 0.5) * index                  # golden-angle steps in longitude
    ring_radius = np.sqrt(1 - z ** 2)                           # radius of the circle at height z
    return radius * np.stack([ring_radius * np.cos(longitude), ring_radius * np.sin(longitude), z], axis=1)


# ---------------------------------------------------------------- B5
def export(field, lines, path="data/field_lines.json"):
    """Write all traced field lines (with open/closed flag and polarity) to a JSON file for the viewer."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    exported_lines = []
    for line_points in lines:
        is_open, polarity = classify(field, line_points)
        # Keep every 3rd point (rounded) to shrink the file.
        exported_lines.append({"open": is_open, "polarity": polarity,
                               "points": np.round(line_points[::3], 4).tolist()})
    with open(path, "w") as output_file:
        json.dump({"rss": SOURCE_SURFACE_RADIUS, "units": "R_sun", "frame": "carrington",
                   "lines": exported_lines}, output_file)
    print(f"wrote {path}: {len(exported_lines)} lines, {sum(entry['open'] for entry in exported_lines)} open")


def export_magnetogram_png(path="data/magnetogram.png", n_latitude=180, n_longitude=360, saturation=20.0):
    """Render synthetic_br as an 8-bit greyscale PNG (mid-grey = 0, black/white = -/+saturation)."""
    from PIL import Image
    latitude = np.radians(90 - (np.arange(n_latitude) + 0.5) * 180 / n_latitude)      # row 0 = north
    longitude = np.radians((np.arange(n_longitude) + 0.5) * 360 / n_longitude)        # column 0 = lon 0
    latitude_grid, longitude_grid = np.meshgrid(latitude, longitude, indexing="ij")
    grey_level = np.clip(
        0.5 + 0.5 * synthetic_br(np.pi / 2 - latitude_grid, longitude_grid) / saturation, 0, 1)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    Image.fromarray((grey_level * 255).astype(np.uint8)).save(path)
    print("wrote", path)


# ================================================================ checks
def check_1():
    """Check B1: the synthetic map has the right pole signs and strong active regions."""
    colatitudes, longitudes = angular_grid(180, 360)
    colatitude_grid, longitude_grid = np.meshgrid(colatitudes, longitudes, indexing="ij")
    radial_field_map = synthetic_br(colatitude_grid, longitude_grid)
    assert radial_field_map.shape == colatitude_grid.shape, "synthetic_br must work element-wise on arrays"
    assert radial_field_map[0].mean() > 0 > radial_field_map[-1].mean(), \
        "north pole should be positive, south negative"
    assert radial_field_map.max() > 15 and radial_field_map.min() < -15, \
        "expected strong active regions (|B| > 15)"
    print("step 1 OK: max %.1f, min %.1f" % (radial_field_map.max(), radial_field_map.min()))
    if "--plot" in sys.argv:
        plot_map(radial_field_map)


def check_2():
    """Check B2: decomposing and reconstructing the map reproduces it to within a few percent."""
    colatitudes, longitudes = angular_grid()
    colatitude_grid, longitude_grid = np.meshgrid(colatitudes, longitudes, indexing="ij")
    true_map = synthetic_br(colatitude_grid, longitude_grid)
    for max_degree in (5, 10, 20, 40):
        reconstructed_map = reconstruct(decompose(synthetic_br, max_degree), colatitude_grid, longitude_grid)
        relative_rms_error = np.sqrt(np.mean((reconstructed_map - true_map) ** 2) / np.mean(true_map ** 2))
        print(f"  lmax = {max_degree:2d}: relative rms error {relative_rms_error:.3f}")
    assert relative_rms_error < 0.06, "with lmax = 40 the error should be a few percent"
    print("step 2 OK")


def check_3():
    """Check B3: the solution matches B_r at the surface and is purely radial at the source surface."""
    radii, colatitudes, longitudes, field_cartesian = solve_pfss(decompose(synthetic_br))
    colatitude_grid, longitude_grid = np.meshgrid(colatitudes, longitudes, indexing="ij")
    # Unit radial vector at every angular grid point, in Cartesian components.
    radial_unit_vector = np.stack([np.sin(colatitude_grid) * np.cos(longitude_grid),
                                   np.sin(colatitude_grid) * np.sin(longitude_grid),
                                   np.cos(colatitude_grid)], -1)
    surface_radial_field = (field_cartesian[0] * radial_unit_vector).sum(-1)       # B . r_hat at r = 1
    true_map = synthetic_br(colatitude_grid, longitude_grid)
    surface_error = np.sqrt(np.mean((surface_radial_field - true_map) ** 2) / np.mean(true_map ** 2))
    source_surface_radial = (field_cartesian[-1] * radial_unit_vector).sum(-1)     # B . r_hat at r = rss
    source_surface_tangential = np.linalg.norm(
        field_cartesian[-1] - source_surface_radial[..., None] * radial_unit_vector, axis=-1)
    tangential_to_radial_ratio = np.median(source_surface_tangential / np.abs(source_surface_radial))
    print(f"  surface B_r error {surface_error:.3f}   "
          f"|B_tangential|/|B_r| at source surface {tangential_to_radial_ratio:.1e}")
    assert surface_error < 0.06 and tangential_to_radial_ratio < 1e-6
    print("step 3 OK")
    return radii, colatitudes, longitudes, field_cartesian


def check_4():
    """Check B4: a line from the active region is closed; a line from the north pole is open and positive."""
    field = make_interpolator(*check_3())
    # Seed one point near the first active region (lat 20 deg, lon 82 deg) and one near the north pole.
    closed_line = trace_line(field, [np.cos(np.radians(20)) * np.cos(np.radians(82)),
                                     np.cos(np.radians(20)) * np.sin(np.radians(82)),
                                     np.sin(np.radians(20))])
    polar_line = trace_line(field, [0.05, 0.0, 1.0])
    closed_end_radii = np.linalg.norm(closed_line[[0, -1]], axis=1)
    polar_end_radii = np.linalg.norm(polar_line[[0, -1]], axis=1)
    print(f"  active-region line ends at r = {closed_end_radii.round(3)}, "
          f"polar line ends at r = {polar_end_radii.round(3)}")
    assert classify(field, closed_line) == (False, 0), "line from the active region should be closed"
    assert classify(field, polar_line) == (True, 1), "line from the north pole should be open and positive"
    print("step 4 OK")
    if "--plot" in sys.argv:
        plot_field_lines(closed_line, polar_line)
    return field


def run_all():
    """Run all checks, trace 400 field lines from evenly spread seeds, and export the results."""
    field = check_4()
    lines = [trace_line(field, seed_point) for seed_point in fibonacci_seeds(400)]
    export(field, lines)
    export_magnetogram_png()


if __name__ == "__main__":
    step = sys.argv[1] if len(sys.argv) > 1 else "all"
    {"1": check_1, "2": check_2, "3": check_3, "4": check_4, "all": run_all}[step]()
