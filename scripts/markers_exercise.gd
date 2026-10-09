extends Node3D
## Workbook A5: place small spheres at known (longitude, latitude) positions.
## If they land exactly on the coloured dots of test_map.png, your coordinate mapping is right.

@export var radius := 1.02
@export var points := [Vector2(0, 0), Vector2(90, 0), Vector2(0, 60)]   # (lon, lat) in degrees

static func carrington_to_godot(v: Vector3) -> Vector3:
	# TODO 1: the axis mapping from section A5 (must be the exact inverse of the one in the shader).
	return v

static func lonlat_to_godot(lon_deg: float, lat_deg: float, r: float) -> Vector3:
	# TODO 2: spherical -> Cartesian in Carrington axes (z = north, x = longitude 0),
	#         then convert with carrington_to_godot().
	return Vector3.ZERO

func _ready() -> void:
	for p in points:
		# TODO 3: create a MeshInstance3D with a small SphereMesh (radius 0.03, height 0.06),
		#         give it an unshaded bright material, set its position with lonlat_to_godot,
		#         and add_child() it.
		pass
