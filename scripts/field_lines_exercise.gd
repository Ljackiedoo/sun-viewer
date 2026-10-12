extends MeshInstance3D
## Workbook part C: load field lines from JSON and draw them.
## File format: {"rss": 2.5, "lines": [{"open": bool, "polarity": -1|0|1, "points": [[x,y,z], ...]}, ...]}
## Coordinates: Carrington Cartesian, in solar radii.

@export_file("*.json") var path := "res://python/data/field_lines.json"
@export var show_open := true
@export var show_closed := true

var data := {}

func _ready() -> void:
	var parsed = JSON.parse_string(FileAccess.get_file_as_string(path))
	if parsed is Dictionary:
		data = parsed
	print("Loaded %d field lines" % data.get("lines", []).size())
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.vertex_color_use_as_albedo = true
	material_override = mat
	rebuild()

static func carrington_to_godot(p: Array) -> Vector3:
	return Vector3(-p[0], p[2], p[1])

func rebuild() -> void:
	var verts := PackedVector3Array()
	var colors := PackedColorArray()
	for line in data.get("lines", []):
		var is_open: bool = line["open"]
		if (is_open and not show_open) or (not is_open and not show_closed):
			continue
		var color := Color.YELLOW
		if is_open:
			color = Color.RED if line["polarity"] >= 0 else Color.BLUE
		var pts: Array = line["points"]
		for i in range(pts.size() - 1):
			verts.append(carrington_to_godot(pts[i]))
			verts.append(carrington_to_godot(pts[i + 1]))
			colors.append(color)
			colors.append(color)
	if verts.is_empty():
		mesh = null
		return
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_COLOR] = colors
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_LINES, arrays)
	mesh = m
