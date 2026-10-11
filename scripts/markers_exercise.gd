extends Node3D
## Workbook A5: place small spheres at known (longitude, latitude) positions.
## If they land exactly on the coloured dots of test_map.png, your coordinate mapping is right.

@export var radius := 1.02
@export var points := [Vector2(0, 0), Vector2(90, 0), Vector2(0, 60)]   # (lon, lat) in degrees

static func carrington_to_godot(v: Vector3) -> Vector3:
	# TODO 1: the axis mapping from section A5 (must be the exact inverse of the one in the shader).
	v = Vector3(-v.x, v.z, v.y)
	return v

static func lonlat_to_godot(lon_deg: float, lat_deg: float, r: float) -> Vector3:
	var lon := deg_to_rad(lon_deg)
	var lat := deg_to_rad(lat_deg)
	var c := Vector3(
		r * cos(lat) * cos(lon),
		r * cos(lat) * sin(lon),
		r * sin(lat))
	return carrington_to_godot(c)

func _ready() -> void:
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(1, 0.9, 0)
	for p in points:
		var sphere := SphereMesh.new()
		sphere.radius = 0.03
		sphere.height = 0.06
		sphere.material = mat
		var m := MeshInstance3D.new()
		m.mesh = sphere
		m.position = lonlat_to_godot(p.x, p.y, radius)
		add_child(m)
