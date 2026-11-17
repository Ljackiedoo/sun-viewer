class_name FieldGrid
extends RefCounted
## Coarse copy of the PFSS magnetic field, used to trace field lines
## interactively from wherever the user points.
##
## Storage (see python/sunpipe/pfss_model.py: export_grid):
##   b[((k * n_s + j) * n_phi + i) * 3 + c],  Cartesian components c = x, y, z
##   phi_i = i * 2pi / n_phi   (periodic)
##   s_j   = -1 + 2j / (n_s - 1)        s = sin(latitude)
##   rho_k = k * ln(rss) / (n_rho - 1)  rho = ln(r)
## All positions are Carrington-Cartesian in units of R_sun.
##
## Replaceable: anything with `sample(p) -> Vector3` and `trace(seed) ->
## PackedVector3Array` can stand in (e.g. a compute-shader tracer).

var b: PackedFloat32Array
var n_phi: int
var n_s: int
var n_rho: int
var rss: float
var _ln_rss: float


static func from_npy(npy: Npy, source_surface_radius: float) -> FieldGrid:
	if npy == null or npy.shape.size() != 4 or npy.shape[3] != 3:
		push_error("FieldGrid: expected array of shape (n_rho, n_s, n_phi, 3)")
		return null
	var g := FieldGrid.new()
	g.n_rho = npy.shape[0]
	g.n_s = npy.shape[1]
	g.n_phi = npy.shape[2]
	g.b = npy.to_float32()
	g.rss = source_surface_radius
	g._ln_rss = log(source_surface_radius)
	return g


## Trilinearly interpolated B (Gauss) at Carrington-Cartesian point p.
func sample(p: Vector3) -> Vector3:
	var r := p.length()
	var phi := fposmod(atan2(p.y, p.x), TAU)
	var fp := phi / TAU * n_phi
	var fs := (clampf(p.z / r, -1.0, 1.0) + 1.0) * 0.5 * (n_s - 1)
	var fr := clampf(log(r) / _ln_rss, 0.0, 1.0) * (n_rho - 1)

	var i0 := int(floor(fp))
	var tp := fp - i0
	i0 = posmod(i0, n_phi)
	var i1 := (i0 + 1) % n_phi
	var j0 := clampi(int(floor(fs)), 0, n_s - 2)
	var ts := fs - j0
	var k0 := clampi(int(floor(fr)), 0, n_rho - 2)
	var t_r := fr - k0

	var out := Vector3.ZERO
	for dk in 2:
		var wr := t_r if dk == 1 else 1.0 - t_r
		for dj in 2:
			var ws := ts if dj == 1 else 1.0 - ts
			var row := ((k0 + dk) * n_s + (j0 + dj)) * n_phi
			var w0 := wr * ws * (1.0 - tp)
			var w1 := wr * ws * tp
			var a := (row + i0) * 3
			var c := (row + i1) * 3
			out.x += b[a] * w0 + b[c] * w1
			out.y += b[a + 1] * w0 + b[c + 1] * w1
			out.z += b[a + 2] * w0 + b[c + 2] * w1
	return out


func _direction(p: Vector3, sgn: float) -> Vector3:
	var v := sample(p)
	var l := v.length()
	return Vector3.ZERO if l < 1e-12 else v * (sgn / l)


## Follow the field from `seed` in both directions with fixed-step RK4
## (arc length step `ds`, in R_sun) until the line leaves [1, rss].
## Returns the points ordered from one end to the other.
func trace(seed: Vector3, ds: float = 0.01, max_steps: int = 3000) -> PackedVector3Array:
	var halves: Array[PackedVector3Array] = []
	for sgn in [-1.0, 1.0]:
		var pts := PackedVector3Array()
		var p := seed
		for n in max_steps:
			var k1 := _direction(p, sgn)
			var k2 := _direction(p + k1 * (ds * 0.5), sgn)
			var k3 := _direction(p + k2 * (ds * 0.5), sgn)
			var k4 := _direction(p + k3 * ds, sgn)
			var step := (k1 + 2.0 * k2 + 2.0 * k3 + k4) * (ds / 6.0)
			if step.length_squared() < 1e-14:
				break
			p += step
			var r := p.length()
			if r < 1.0 or r > rss:
				pts.append(p * (clampf(r, 1.0, rss) / r))   # end exactly on the boundary
				break
			pts.append(p)
		halves.append(pts)
	var line := halves[0].duplicate()
	line.reverse()
	line.append(seed)
	line.append_array(halves[1])
	return line
