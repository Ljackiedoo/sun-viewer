class_name FieldLineMesh
extends RefCounted
## What field lines to show and in which colours (Options, ColorMode, the
## polarity / seed colours), used by RibbonMesh, which builds the glowing
## ribbons the viewer draws. Plus build_simple(): plain 1-pixel lines for
## helpers (the rotation axis, the leaders of the region labels).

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


## A 1-pixel line mesh in one colour, one PackedVector3Array per polyline.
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
