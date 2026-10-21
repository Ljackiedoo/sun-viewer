class_name FieldLineMesh
extends RefCounted
## Builds a line mesh from field lines. Pure function of (lines, options), so
## the rendering style can be swapped (e.g. for camera-facing ribbons or tubes)
## by replacing this file only.

enum ColorMode { POLARITY, FIELD_STRENGTH, SEED_KIND, ARTISTIC }

const CLOSED_COLOR := Color(0.92, 0.92, 0.88)
const OPEN_POSITIVE_COLOR := Color(1.0, 0.35, 0.25)    # outward Br at the photosphere
const OPEN_NEGATIVE_COLOR := Color(0.25, 0.6, 1.0)     # inward Br
const SEED_COLORS := [Color(0.95, 0.95, 0.95), Color(1.0, 0.75, 0.2), Color(0.5, 1.0, 0.6)]


class Options:
	var show_closed := true
	var show_open_positive := true
	var show_open_negative := true
	var show_seed_kinds := [true, true, true]   # FieldLineSet.Seed order
	var density := 0.5                          # fraction of lines drawn
	var color_mode := ColorMode.POLARITY

	func copy() -> Options:
		var o := Options.new()
		o.show_closed = show_closed
		o.show_open_positive = show_open_positive
		o.show_open_negative = show_open_negative
		o.show_seed_kinds = show_seed_kinds.duplicate()
		o.density = density
		o.color_mode = color_mode
		return o


static func build(lines: FieldLineSet, opt: Options) -> ArrayMesh:
	var arrays := build_arrays(lines, opt)
	return _mesh(arrays[0], arrays[1])


## Vertex + colour arrays only (safe to run on a worker thread).
## Returns [PackedVector3Array, PackedColorArray].
static func build_arrays(lines: FieldLineSet, opt: Options) -> Array:
	var verts := PackedVector3Array()
	var colors := PackedColorArray()
	if lines == null:
		return [verts, colors]
	var n := lines.line_count()
	# Deterministic thinning: keep every k-th line so density changes are stable.
	var stride := maxi(1, int(round(1.0 / clampf(opt.density, 0.01, 1.0))))
	var log_lo := log(lines.bmag_range.x)
	var log_span := maxf(log(lines.bmag_range.y) - log_lo, 1e-6)

	for l in range(0, n, stride):
		var pol := lines.polarity[l]
		if (pol == 0 and not opt.show_closed) or (pol > 0 and not opt.show_open_positive) \
				or (pol < 0 and not opt.show_open_negative):
			continue
		if not opt.show_seed_kinds[clampi(lines.seed_kind[l], 0, 2)]:
			continue
		var base := _line_color(lines, l, opt.color_mode)
		var a := lines.offsets[l]
		var b := lines.offsets[l + 1]
		for i in range(a, b - 1):
			verts.append(lines.points[i])
			verts.append(lines.points[i + 1])
			if opt.color_mode == ColorMode.FIELD_STRENGTH:
				colors.append(_strength_color(lines.bmag[i], log_lo, log_span))
				colors.append(_strength_color(lines.bmag[i + 1], log_lo, log_span))
			else:
				colors.append(base)
				colors.append(base)
	return [verts, colors]


static func mesh_from_arrays(arrays: Array) -> ArrayMesh:
	return _mesh(arrays[0], arrays[1])


## Mesh for user-seeded lines (single colour, one PackedVector3Array per line).
static func build_simple(polylines: Array[PackedVector3Array], color: Color) -> ArrayMesh:
	var verts := PackedVector3Array()
	var colors := PackedColorArray()
	for pts in polylines:
		for i in pts.size() - 1:
			verts.append(pts[i])
			verts.append(pts[i + 1])
			colors.append(color)
			colors.append(color)
	return _mesh(verts, colors)


static func _mesh(verts: PackedVector3Array, colors: PackedColorArray) -> ArrayMesh:
	if verts.is_empty():
		return null
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_COLOR] = colors
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_LINES, arrays)
	return mesh


static func _line_color(lines: FieldLineSet, l: int, mode: ColorMode) -> Color:
	match mode:
		ColorMode.SEED_KIND:
			return SEED_COLORS[clampi(lines.seed_kind[l], 0, 2)]
		_:
			var pol := lines.polarity[l]
			return CLOSED_COLOR if pol == 0 else (OPEN_POSITIVE_COLOR if pol > 0 else OPEN_NEGATIVE_COLOR)


static func _strength_color(bmag: float, log_lo: float, log_span: float) -> Color:
	return Colormap.sample("inferno", clampf((log(maxf(bmag, 1e-6)) - log_lo) / log_span, 0.0, 1.0) * 0.9 + 0.1)
