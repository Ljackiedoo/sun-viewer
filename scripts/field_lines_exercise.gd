extends MeshInstance3D
## Workbook part C: load field lines from JSON and draw them.
## File format: {"rss": 2.5, "lines": [{"open": bool, "polarity": -1|0|1, "points": [[x,y,z], ...]}, ...]}
## Coordinates: Carrington Cartesian, in solar radii.

@export_file("*.json") var path := "res://data/field_lines.json"
@export var show_open := true
@export var show_closed := true

var data := {}

func _ready() -> void:
	# TODO C1: read the file into a String (FileAccess.get_file_as_string(path)),
	#          parse it with JSON.parse_string(...), store the result in data,
	#          and print how many lines it contains.
	# TODO C2b: create a StandardMaterial3D that is unshaded and uses vertex colours
	#           (vertex_color_use_as_albedo), and assign it to material_override.
	rebuild()

static func carrington_to_godot(p: Array) -> Vector3:
	# TODO C2: the same mapping as in markers_exercise.gd, but p is an Array [x, y, z].
	return Vector3.ZERO

func rebuild() -> void:
	# TODO C2: start with ONLY the first field line. Put its points into a PackedVector3Array
	#          as segment pairs (p0,p1, p1,p2, ...), build an ArrayMesh with PRIMITIVE_LINES
	#          and assign it to `mesh` (hint C2).
	# TODO C3: loop over all lines, skip open/closed ones according to show_open/show_closed,
	#          and add a PackedColorArray with one colour per vertex
	#          (closed: yellow, open +: red, open -: blue).
	pass
