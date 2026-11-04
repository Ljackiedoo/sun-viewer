class_name FieldLineSet
extends RefCounted
## Field lines traced by the Python pipeline (python/sunpipe/fieldlines.py).
##
## Line l consists of points[offsets[l] .. offsets[l + 1] - 1], positions in
## Carrington-Cartesian coordinates (R_sun). Per point: |B| in Gauss.

enum Seed { UNIFORM = 0, FLUX_WEIGHTED = 1, SOURCE_SURFACE = 2 }

var points := PackedVector3Array()
var offsets := PackedInt32Array()
var bmag := PackedFloat32Array()
var polarity := PackedInt32Array()     ## 0 closed, +1 / -1 open (sign of Br at the photosphere)
var seed_kind := PackedInt32Array()
var bmag_range := Vector2(0.1, 100.0)  ## display range for |B| colouring (Gauss)


static func from_files(dir: String, meta: Dictionary) -> FieldLineSet:
	var fls := FieldLineSet.new()
	var p := Npy.load_file(dir.path_join(meta["points"]))
	var o := Npy.load_file(dir.path_join(meta["offsets"]))
	var m := Npy.load_file(dir.path_join(meta["bmag"]))
	var pol := Npy.load_file(dir.path_join(meta["polarity"]))
	var sk := Npy.load_file(dir.path_join(meta["seed_kind"]))
	if p == null or o == null or m == null or pol == null or sk == null:
		return null
	var flat := p.to_float32()
	@warning_ignore("integer_division")
	fls.points.resize(flat.size() / 3)
	for i in fls.points.size():
		fls.points[i] = Vector3(flat[3 * i], flat[3 * i + 1], flat[3 * i + 2])
	fls.offsets = o.to_int32()
	fls.bmag = m.to_float32()
	fls.polarity = pol.to_int32()
	fls.seed_kind = sk.to_int32()
	var br: Array = meta.get("bmag_range", [0.1, 100.0])
	fls.bmag_range = Vector2(maxf(br[0], 1e-3), maxf(br[1], br[0] * 10.0))
	return fls


func line_count() -> int:
	return polarity.size()
