extends MeshInstance3D
## The real stars, brighter than magnitude 7.5 (about 26 000), drawn as crisp
## points in front of the sky (shaders/stars.gdshader). The list comes from the
## HYG database (python/make_star_catalog.py -> assets/sky/stars.npy).
##
## The node's basis turns ICRS into the room (the same rotation the sky shader
## gets, SunSystem.sky_basis()) and its origin follows the camera, so the stars
## are at infinity: they turn with the Sun and the planets but never get closer.

const STARS := "res://assets/sky/stars.npy"
const SHADER := preload("res://shaders/stars.gdshader")

var material: ShaderMaterial
var count := 0


func _init() -> void:
	name = "Stars"
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	material = ShaderMaterial.new()
	material.shader = SHADER
	material_override = material
	# Drawn after the sky, with the other glowing things.
	material.render_priority = -2
	mesh = _build()
	# The vertices are unit vectors, moved far out in the shader: keep the
	# mesh from being culled by its (tiny) bounds.
	custom_aabb = AABB(Vector3.ONE * -1e5, Vector3.ONE * 2e5)


func _build() -> ArrayMesh:
	if not FileAccess.file_exists(STARS):
		push_warning("StarField: %s missing (python/make_star_catalog.py)" % STARS)
		return null
	var npy := Npy.load_file(STARS)
	if npy == null or npy.shape.size() != 2 or npy.shape[1] != 7:
		return null
	var f := npy.to_float32()
	count = npy.shape[0]
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var cols := PackedColorArray()
	var idx := PackedInt32Array()
	verts.resize(count * 4)
	uvs.resize(count * 4)
	uv2s.resize(count * 4)
	cols.resize(count * 4)
	idx.resize(count * 6)
	var corners := [Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)]
	for i in count:
		var o := i * 7
		var d := Vector3(f[o], f[o + 1], f[o + 2])
		var m := Vector2(f[o + 3], 0.0)
		var c := Color(f[o + 4], f[o + 5], f[o + 6])
		for k in 4:
			verts[i * 4 + k] = d
			uvs[i * 4 + k] = corners[k]
			uv2s[i * 4 + k] = m
			cols[i * 4 + k] = c
		var b := i * 4
		idx[i * 6] = b
		idx[i * 6 + 1] = b + 1
		idx[i * 6 + 2] = b + 2
		idx[i * 6 + 3] = b
		idx[i * 6 + 4] = b + 2
		idx[i * 6 + 5] = b + 3
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_COLOR] = cols
	arrays[Mesh.ARRAY_INDEX] = idx
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return am


## Follow the camera and the sky's orientation (call every frame).
func place(icrs_to_world: Basis, camera_position: Vector3) -> void:
	global_transform = Transform3D(icrs_to_world, camera_position)


func set_brightness(v: float) -> void:
	material.set_shader_parameter("brightness", v)
