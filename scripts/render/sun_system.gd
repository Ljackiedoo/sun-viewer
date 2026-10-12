class_name SunSystem
extends Node3D
## The Sun with everything attached to it.
##
## Node layout (built in _ready):
##   SunSystem          local units = R_sun; +Z points to Earth; scale = metres per R_sun
##   └ Orientation      rotates the Sun so the sub-Earth point (L0, B0) faces +Z
##     └ Carrington     axis swap: Carrington (x, y, z) -> Godot (x, -z, y), i.e. solar north = up
##       ├ Surface          unit sphere, data texture (sun_surface.gdshader)
##       ├ SourceSurface    sphere of radius rss (source_surface.gdshader)
##       ├ FieldLines       PFSS lines from the pipeline
##       └ SeedLines        lines traced live from points the user picked
##   ├ EarthMarker      arrow towards Earth
##   └ InfoLabel
##
## All data stays in Carrington coordinates; only the two transforms above
## know how it is placed in the room.

signal snapshot_shown(snapshot: Snapshot)

const SURFACE_SHADER := preload("res://shaders/sun_surface.gdshader")
const SOURCE_SHADER := preload("res://shaders/source_surface.gdshader")
const SEED_COLOR := Color(0.3, 1.0, 0.45)
const SEED_RADIUS := 1.01
const MAX_SEED_LINES := 64

## Physical size of 1 R_sun in the room, in metres.
@export var metres_per_rsun := 0.3:
	set(v):
		metres_per_rsun = v
		scale = Vector3.ONE * v

var snapshot: Snapshot
var surface_layer := "euv_171"
var line_options := FieldLineMesh.Options.new()
var seed_points := PackedVector3Array()   ## Carrington positions the user seeded from
var graticule := false
var source_opacity := 0.25
var source_hcs_only := false
var show_age := false:                   ## tint EUV layers by data age
	set(v):
		show_age = v
		_apply_surface_layer()

var orientation_node: Node3D
var carrington: Node3D
var surface: MeshInstance3D
var source_surface: MeshInstance3D
var field_lines: MeshInstance3D
var seed_lines: MeshInstance3D
var rotation_axis: MeshInstance3D
var earth_marker: Node3D
var info_label: Label3D

var _line_generation := 0
var _line_tasks: Array[int] = []
var _surface_mat: ShaderMaterial
var _source_mat: ShaderMaterial
var _line_mat: StandardMaterial3D


func _ready() -> void:
	scale = Vector3.ONE * metres_per_rsun
	orientation_node = Node3D.new()
	_add(orientation_node, self, "Orientation")
	carrington = Node3D.new()
	_add(carrington, orientation_node, "Carrington")
	carrington.basis = Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0))

	_surface_mat = ShaderMaterial.new()
	_surface_mat.shader = SURFACE_SHADER
	_surface_mat.set_shader_parameter("age_colormap", Colormap.texture("viridis"))
	Colormap.sample("inferno", 0.0)   # warm the CPU colour table before worker threads use it
	surface = MeshInstance3D.new()
	_add(surface, carrington, "Surface")
	surface.mesh = _sphere(1.0, 192, 96)
	surface.material_override = _surface_mat

	_source_mat = ShaderMaterial.new()
	_source_mat.shader = SOURCE_SHADER
	_source_mat.render_priority = 1
	_source_mat.set_shader_parameter("colormap", Colormap.texture("RdBu_r"))
	source_surface = MeshInstance3D.new()
	_add(source_surface, carrington, "SourceSurface")
	source_surface.mesh = _sphere(1.0, 128, 64)
	source_surface.material_override = _source_mat
	source_surface.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	source_surface.visible = false

	_line_mat = StandardMaterial3D.new()
	_line_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_line_mat.vertex_color_use_as_albedo = true
	_line_mat.vertex_color_is_srgb = true
	# Lines are 1 px wide; in the opaque pass Forward+'s depth pre-pass and the
	# colour pass rasterise them slightly differently, which leaves gaps. Drawing
	# them in the transparent pass (no pre-pass) keeps them continuous.
	_line_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_line_mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_ALWAYS
	field_lines = MeshInstance3D.new()
	_add(field_lines, carrington, "FieldLines")
	field_lines.material_override = _line_mat
	seed_lines = MeshInstance3D.new()
	_add(seed_lines, carrington, "SeedLines")
	seed_lines.material_override = _line_mat

	rotation_axis = MeshInstance3D.new()
	_add(rotation_axis, carrington, "RotationAxis")
	var axis: Array[PackedVector3Array] = [PackedVector3Array([Vector3(0, 0, -1.35), Vector3(0, 0, 1.35)])]
	rotation_axis.mesh = FieldLineMesh.build_simple(axis, Color(0.6, 0.85, 1.0))
	rotation_axis.material_override = _line_mat
	rotation_axis.visible = false

	_build_earth_marker()
	info_label = Label3D.new()
	_add(info_label, self, "InfoLabel")
	info_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	info_label.pixel_size = 0.0012 / metres_per_rsun
	info_label.font_size = 40
	info_label.outline_size = 8
	info_label.position = Vector3(0, 1.35, 0)


# ------------------------------------------------------------------ snapshot

func show_snapshot(s: Snapshot) -> void:
	if s == null or not s.is_loaded:
		return
	snapshot = s
	var ev := s.earth_view()
	# Bring Carrington longitude L0 to +Z (Earth), then tilt by B0 so the
	# solar north pole leans towards Earth when B0 > 0, as seen from Earth.
	orientation_node.basis = Basis(Vector3.RIGHT, deg_to_rad(ev.y)) * Basis(Vector3.UP, deg_to_rad(-90.0 - ev.x))
	source_surface.scale = Vector3.ONE * s.source_surface_radius()
	if not s.textures.has(surface_layer):
		surface_layer = "euv_171" if s.textures.has("euv_171") else s.textures.keys()[0]
	_apply_surface_layer()
	_apply_source_surface()
	rebuild_field_lines()
	_retrace_seeds()
	info_label.text = s.label()
	snapshot_shown.emit(s)


## Layers that can be shown on the photosphere, as [key, display name].
func surface_layers() -> Array:
	var out := []
	if snapshot == null:
		return out
	for key in snapshot.layer_names():
		var meta := snapshot.layer_meta(key)
		match meta.get("kind"):
			"euv":
				out.append([key, "AIA %d Å" % int(meta["wavelength_angstrom"])])
			"magnetogram":
				out.append([key, "Magnetogram Br"])
	return out


func set_surface_layer(key: String) -> void:
	surface_layer = key
	_apply_surface_layer()


func _apply_surface_layer() -> void:
	if snapshot == null or not snapshot.textures.has(surface_layer):
		return
	var meta := snapshot.layer_meta(surface_layer)
	var scale_mode: int = {"log": 0, "linear_symmetric": 1}.get(meta.get("scale"), 2)
	var r: Array = meta["display_range"]
	_surface_mat.set_shader_parameter("data_tex", snapshot.textures[surface_layer])
	_surface_mat.set_shader_parameter("age_tex", snapshot.age_textures.get(surface_layer))
	_surface_mat.set_shader_parameter("colormap", Colormap.texture(meta["colormap"]))
	_surface_mat.set_shader_parameter("scale_mode", scale_mode)
	_surface_mat.set_shader_parameter("display_range", Vector2(r[0], r[1]))
	# Age only exists for EUV composites.
	_surface_mat.set_shader_parameter("show_age", show_age and snapshot.age_textures.has(surface_layer))


func _apply_source_surface() -> void:
	if snapshot == null or not snapshot.textures.has("br_source_surface"):
		return
	var r: Array = snapshot.layer_meta("br_source_surface")["display_range"]
	_source_mat.set_shader_parameter("data_tex", snapshot.textures["br_source_surface"])
	_source_mat.set_shader_parameter("br_max", absf(r[1]))


# ------------------------------------------------------------------ toggles

func set_graticule(on: bool) -> void:
	graticule = on
	_surface_mat.set_shader_parameter("show_graticule", on)
	rotation_axis.visible = on


func set_source_surface(on: bool, opacity: float, hcs_only: bool) -> void:
	source_surface.visible = on
	source_opacity = opacity
	source_hcs_only = hcs_only
	_source_mat.set_shader_parameter("opacity", opacity)
	_source_mat.set_shader_parameter("hcs_only", hcs_only)


func set_earth_marker(on: bool) -> void:
	earth_marker.visible = on


## Rebuilds the PFSS line mesh on a worker thread (a full snapshot has a few
## hundred thousand vertices; building them on the main thread would stutter in VR).
## Results from superseded requests are dropped.
func rebuild_field_lines() -> void:
	_line_generation += 1
	if snapshot == null:
		field_lines.mesh = null
		return
	var gen := _line_generation
	var lines := snapshot.lines
	var opt := line_options.copy()
	_line_tasks.append(WorkerThreadPool.add_task(func() -> void:
		var arrays := FieldLineMesh.build_arrays(lines, opt)
		_on_lines_built.call_deferred(gen, arrays)))


func _on_lines_built(gen: int, arrays: Array) -> void:
	if gen == _line_generation:
		field_lines.mesh = FieldLineMesh.mesh_from_arrays(arrays)


func _process(_delta: float) -> void:
	# Worker tasks must be waited on once finished to release them.
	for i in range(_line_tasks.size() - 1, -1, -1):
		if WorkerThreadPool.is_task_completed(_line_tasks[i]):
			WorkerThreadPool.wait_for_task_completion(_line_tasks[i])
			_line_tasks.remove_at(i)


# ------------------------------------------------------------------ picking & seeding

## Intersect a world-space ray with the photosphere.
## Returns {} on miss, else {carrington: Vector3 (unit sphere), world: Vector3,
## distance: float (world units), lon: deg, lat: deg}.
func pick(origin: Vector3, direction: Vector3) -> Dictionary:
	var inv := carrington.global_transform.affine_inverse()
	var o := inv * origin
	var d := (inv.basis * direction).normalized()
	var b := o.dot(d)
	var disc := b * b - (o.dot(o) - 1.0)
	if disc < 0.0:
		return {}
	var t := -b - sqrt(disc)
	if t < 0.0:
		t = -b + sqrt(disc)
		if t < 0.0:
			return {}
	var p := o + d * t
	var world := carrington.global_transform * p
	return {
		"carrington": p, "world": world, "distance": origin.distance_to(world),
		"lon": fposmod(rad_to_deg(atan2(p.y, p.x)), 360.0), "lat": rad_to_deg(asin(clampf(p.z, -1, 1))),
	}


## Human-readable data values under a picked point.
func describe(hit: Dictionary) -> String:
	if hit.is_empty() or snapshot == null:
		return ""
	var lon: float = hit["lon"]
	var lat: float = hit["lat"]
	var txt := "Carrington lon %.1f°  lat %+.1f°" % [lon, lat]
	var br := snapshot.sample_layer("br_surface", lon, lat)
	if not is_nan(br):
		txt += "\nBr = %+.1f G" % br
	var meta := snapshot.layer_meta(surface_layer)
	if meta.get("kind") == "euv":
		var v := snapshot.sample_layer(surface_layer, lon, lat)
		var age := snapshot.sample_layer(surface_layer, lon, lat, true)
		txt += "\n%d Å: %s" % [int(meta["wavelength_angstrom"]),
				"no data" if is_nan(v) else "%.0f DN/s (%.1f d old)" % [v, age]]
	return txt


## Trace a field line from a point on (or above) the photosphere.
func add_seed(carrington_point: Vector3) -> void:
	seed_points.append(carrington_point.normalized() * SEED_RADIUS)
	if seed_points.size() > MAX_SEED_LINES:
		seed_points.remove_at(0)
	_retrace_seeds()


func clear_seeds() -> void:
	seed_points.clear()
	_retrace_seeds()


## Seeds are fixed in Carrington coordinates, so stepping through time shows
## how the field line from the same footpoint evolves.
func _retrace_seeds() -> void:
	var polylines: Array[PackedVector3Array] = []
	if snapshot != null and snapshot.grid != null:
		for p in seed_points:
			polylines.append(snapshot.grid.trace(p))
	seed_lines.mesh = FieldLineMesh.build_simple(polylines, SEED_COLOR)


# ------------------------------------------------------------------ helpers

func _build_earth_marker() -> void:
	earth_marker = Node3D.new()
	_add(earth_marker, self, "EarthMarker")
	var shaft := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 0.015
	cyl.bottom_radius = 0.015
	cyl.height = 0.6
	shaft.mesh = cyl
	shaft.rotation = Vector3(PI / 2, 0, 0)
	shaft.position = Vector3(0, 0, 2.9)
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(0.4, 0.7, 1.0)
	shaft.material_override = mat
	earth_marker.add_child(shaft)
	var tip := MeshInstance3D.new()
	var cone := CylinderMesh.new()
	cone.top_radius = 0.0
	cone.bottom_radius = 0.06
	cone.height = 0.18
	tip.mesh = cone
	tip.rotation = Vector3(PI / 2, 0, 0)
	tip.position = Vector3(0, 0, 3.29)
	tip.material_override = mat
	earth_marker.add_child(tip)
	var label := Label3D.new()
	label.text = "to Earth (215 R☉)"
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.pixel_size = 0.0006 / metres_per_rsun
	label.font_size = 32
	label.outline_size = 6
	label.modulate = Color(0.6, 0.8, 1.0)
	label.position = Vector3(0, 0.15, 3.4)
	earth_marker.add_child(label)


static func _sphere(radius: float, segments: int, rings: int) -> SphereMesh:
	var m := SphereMesh.new()
	m.radius = radius
	m.height = radius * 2.0
	m.radial_segments = segments
	m.rings = rings
	return m


func _add(node: Node, parent: Node, node_name: String) -> void:
	node.name = node_name
	parent.add_child(node)
