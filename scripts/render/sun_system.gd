class_name SunSystem
extends Node3D
## The Sun with everything attached to it.
##
## Node layout (built in _ready):
##   SunSystem          local units = R_sun; +Z points to Earth; scale = metres per R_sun
##   └ Orientation      rotates the Sun so the sub-Earth point (L0, B0) faces +Z
##     └ Carrington     axis swap: Carrington (x, y, z) -> Godot (x, -z, y), i.e. solar north = up
##       ├ Surface          unit sphere, data texture (sun_surface.gdshader)
##       ├ Atmosphere       ray-marched glow above the surface (sun_atmosphere.gdshader), Explore style
##       ├ Corona           glow shell (corona.gdshader), Explore style
##       ├ SourceSurface    sphere of radius rss (source_surface.gdshader)
##       ├ CurrentSheet     Br = 0 surface beyond rss (current_sheet.gdshader)
##       ├ FieldLines, FieldLinesPrev   ribbon meshes (field_ribbon.gdshader), cross-faded
##       ├ SeedLines        lines traced live from points the user picked
##       └ PlasmaFlow       solar wind and coronal rain as particles (plasma_flow.gd)
##   ├ EarthMarker      arrow towards Earth
##   ├ Celestial        ICRS axes (celestial.gd): planets, orbits, names in the sky;
##   │                  the sky shader uses the same rotation (sky_basis())
##   └ InfoLabel
##
## All data stays in Carrington coordinates; only the two transforms above
## know how it is placed in the room. Celestial is turned by the same two
## plus the Sun's rotation since J2000 (Ephemeris.icrs_to_carrington).
##
## Styles: EXPLORE (presentational: composite palette, glow, corona, glowing
## ribbons) and SCIENCE (exact colour tables, thin lines, nothing added).
## Quality: POWERFUL (desktop GPU) and PERFORMANCE (standalone headsets, iGPUs).
## Changing snapshots cross-fades textures and lines and rotates the Sun
## smoothly over `transition_time`, so playback looks like a continuous movie.

signal snapshot_shown(snapshot: Snapshot)
signal settings_changed
signal prebuilt(snapshot: Snapshot)       ## meshes of a snapshot are cached and ready
signal meshes_invalidated                  ## line options changed: cached meshes are stale

enum Style { EXPLORE, SCIENCE }
enum Quality { POWERFUL, PERFORMANCE }

const SURFACE_SHADER := preload("res://shaders/sun_surface.gdshader")
const SOURCE_SHADER := preload("res://shaders/source_surface.gdshader")
const RIBBON_SHADER := preload("res://shaders/field_ribbon.gdshader")
const CORONA_SHADER := preload("res://shaders/corona.gdshader")
const SHEET_SHADER := preload("res://shaders/current_sheet.gdshader")
const CHROMO_SHADER := preload("res://shaders/chromosphere.gdshader")
const CHROMO_RADIUS := 1.025
const ATMOSPHERE_SHADER := preload("res://shaders/sun_atmosphere.gdshader")
const ATMOSPHERE_TOP := 0.3                 ## R_sun: the glowing atmosphere reaches r = 1 + this
## Pseudo-layer key of the Explore-style composite (304 + 171 A, warm palette).
const COMPOSITE := "sun"
const SEED_RADIUS := 1.01
const MAX_SEED_LINES := 64
const CORONA_RADIUS := 4.6                  ## the glow fades out by 4.5 R_sun (corona.gdshader `reach`)
const SHEET_OUTER_RADIUS := 4.0
const PictureSettings := preload("res://scripts/render/picture_settings.gd")
const Regions := preload("res://scripts/render/regions.gd")
const Ephemeris := preload("res://scripts/render/ephemeris.gd")
const Celestial := preload("res://scripts/render/celestial.gd")
const PlasmaFlow := preload("res://scripts/render/plasma_flow.gd")
const SunSound := preload("res://scripts/render/sun_sound.gd")
## Carrington (x, y, z) -> Godot axes: solar north (Carrington z) up.
const CARRINGTON_AXES := Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0))
const DEPTH_SCALE := 0.03                   ## R_sun: parallax depth of the darkest lanes at picture depth 1
const ATMOSPHERE_INTENSITY := 0.32          ## at the default "clouds" picture setting (0.7)

## Physical size of 1 R_sun in the room, in metres.
@export var metres_per_rsun := 0.3:
	set(v):
		metres_per_rsun = v
		scale = Vector3.ONE * v

var snapshot: Snapshot
var style := Style.EXPLORE
var quality := Quality.POWERFUL
var surface_layer := COMPOSITE
var line_options := FieldLineMesh.Options.new()
var seed_points := PackedVector3Array()   ## Carrington positions the user seeded from
var transition_time := 1.2                ## seconds for a snapshot change
var graticule := false
var source_opacity := 0.25
var source_hcs_only := false
var show_corona := true
var show_clouds := true                   ## the glowing atmosphere (formerly a cloud layer)
var show_depth := true                    ## parallax depth on the surface (Powerful only)
var show_current_sheet := true
var animate := true                       ## pulses along lines, surface shimmer, sheet flow
var show_synthetic := false               ## hatch regions filled by texture synthesis
var show_age := false:                    ## tint EUV layers by data age
	set(v):
		show_age = v
		_apply_surface_layer()
var show_regions := false                 ## labelled markers for interesting regions (Regions)
## Brightness, contrast, highlights, ... (panel: Picture). Saved between sessions.
var picture := PictureSettings.new()

var orientation_node: Node3D
var carrington: Node3D
var surface: MeshInstance3D
var corona: MeshInstance3D
var chromosphere: MeshInstance3D
var atmosphere: MeshInstance3D
var source_surface: MeshInstance3D
var current_sheet: MeshInstance3D
var current_sheet_prev: MeshInstance3D
var field_lines: MeshInstance3D
var field_lines_prev: MeshInstance3D
var seed_lines: MeshInstance3D
var plasma: Node3D                        ## PlasmaFlow: solar wind and coronal rain
var sound: AudioStreamPlayer3D            ## SunSound: the rumble, from the Sun's centre
var rotation_axis: MeshInstance3D
var earth_marker: Node3D
var celestial: Node3D                     ## Celestial (celestial.gd)
var info_label: Label3D

var _prev_snapshot: Snapshot
var _blend := 1.0                         # 0 -> 1 during a snapshot transition
var _orient_from := Quaternion.IDENTITY
var _orient_to := Quaternion.IDENTITY
var _sky_from := Quaternion.IDENTITY
var _sky_to := Quaternion.IDENTITY
var _time_from := 0.0
var _time_to := 0.0
var _line_generation := 0
var _line_tasks: Array[int] = []
var _surface_mat: ShaderMaterial
var _source_mat: ShaderMaterial
var _corona_mat: ShaderMaterial
var _chromo_mat: ShaderMaterial
var _atmo_mat: ShaderMaterial
var _sheet_mat: ShaderMaterial
var _sheet_prev_mat: ShaderMaterial
var _mesh_cache := {}                     # snapshot id -> {key, ribbons, sheet}
var _prebuilding := {}                    # snapshot id -> options key being built
var _playing_pair: Array = []             # [a, b] while show_blend() drives the view
var _corona_source: Snapshot
var _last_options_key := ""
var _euv_layer := true
var _ribbon_mat: ShaderMaterial
var _ribbon_prev_mat: ShaderMaterial
var _seed_mat: ShaderMaterial
var _line_mat: StandardMaterial3D
var _line_fade := 1.0                     # fade-in of the current line mesh
var _explore_options := FieldLineMesh.Options.new()
var _science_options := FieldLineMesh.Options.new()


func _ready() -> void:
	scale = Vector3.ONE * metres_per_rsun
	picture.load_file()
	_explore_options.color_mode = FieldLineMesh.ColorMode.ARTISTIC
	_explore_options.density = 0.6
	# The radial lines seeded at the source surface mostly add clutter in Explore.
	_explore_options.show_seed_kinds = [true, true, false]
	_science_options.color_mode = FieldLineMesh.ColorMode.POLARITY
	line_options = _explore_options
	Colormap.sample("inferno", 0.0)   # warm the CPU colour table before worker threads use it

	orientation_node = Node3D.new()
	_add(orientation_node, self, "Orientation")
	carrington = Node3D.new()
	_add(carrington, orientation_node, "Carrington")
	carrington.basis = CARRINGTON_AXES

	_surface_mat = ShaderMaterial.new()
	_surface_mat.shader = SURFACE_SHADER
	_surface_mat.set_shader_parameter("age_colormap", Colormap.texture("viridis"))
	surface = _mesh_instance("Surface", _sphere(1.0, 192, 96), _surface_mat)

	_atmo_mat = ShaderMaterial.new()
	_atmo_mat.shader = ATMOSPHERE_SHADER
	_atmo_mat.render_priority = 0
	_atmo_mat.set_shader_parameter("top", ATMOSPHERE_TOP)
	# The rays are computed exactly; the mesh only has to cover the shell, so it
	# is made a little bigger than the true sphere (a polygon lies inside it).
	atmosphere = _mesh_instance("Atmosphere", _sphere((1.0 + ATMOSPHERE_TOP) * 1.01, 96, 48), _atmo_mat)

	_chromo_mat = ShaderMaterial.new()
	_chromo_mat.render_priority = 1
	_chromo_mat.shader = CHROMO_SHADER
	chromosphere = _mesh_instance("Chromosphere", _sphere(CHROMO_RADIUS, 192, 96), _chromo_mat)

	_corona_mat = ShaderMaterial.new()
	_corona_mat.shader = CORONA_SHADER
	_corona_mat.render_priority = -1
	_corona_mat.set_shader_parameter("fibre_tex", _fibre_noise())
	_atmo_mat.set_shader_parameter("fibre_tex", _fibre_noise())
	_corona_mat.set_shader_parameter("reach", CORONA_RADIUS - 0.1)
	corona = _mesh_instance("Corona", _sphere(CORONA_RADIUS, 64, 32), _corona_mat)

	_source_mat = ShaderMaterial.new()
	_source_mat.shader = SOURCE_SHADER
	_source_mat.render_priority = 1
	_source_mat.set_shader_parameter("colormap", Colormap.texture("RdBu_r"))
	source_surface = _mesh_instance("SourceSurface", _sphere(1.0, 128, 64), _source_mat)
	source_surface.visible = false

	_sheet_mat = ShaderMaterial.new()
	_sheet_mat.shader = SHEET_SHADER
	_sheet_prev_mat = ShaderMaterial.new()
	_sheet_prev_mat.shader = SHEET_SHADER
	current_sheet = _mesh_instance("CurrentSheet", null, _sheet_mat)
	current_sheet_prev = _mesh_instance("CurrentSheetPrev", null, _sheet_prev_mat)

	_ribbon_mat = _new_ribbon_material()
	_ribbon_prev_mat = _new_ribbon_material()
	_seed_mat = _new_ribbon_material()
	for mat in [_ribbon_mat, _ribbon_prev_mat, _seed_mat]:
		mat.render_priority = 2
	field_lines = _mesh_instance("FieldLines", null, _ribbon_mat)
	field_lines_prev = _mesh_instance("FieldLinesPrev", null, _ribbon_prev_mat)
	seed_lines = _mesh_instance("SeedLines", null, _seed_mat)
	plasma = PlasmaFlow.new()
	carrington.add_child(plasma)
	sound = SunSound.new()
	add_child(sound)

	_line_mat = StandardMaterial3D.new()
	_line_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_line_mat.vertex_color_use_as_albedo = true
	_line_mat.vertex_color_is_srgb = true
	# 1-px lines lose fragments to Forward+'s depth pre-pass in the opaque pass;
	# the transparent pass has no pre-pass.
	_line_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_line_mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_ALWAYS
	var axis: Array[PackedVector3Array] = [PackedVector3Array([Vector3(0, 0, -1.35), Vector3(0, 0, 1.35)])]
	rotation_axis = _mesh_instance("RotationAxis", FieldLineMesh.build_simple(axis, Color(0.6, 0.85, 1.0)), _line_mat)
	rotation_axis.visible = false

	_build_earth_marker()
	celestial = Celestial.new()
	_add(celestial, self, "Celestial")
	celestial.setup(metres_per_rsun)
	info_label = Label3D.new()
	_add(info_label, self, "InfoLabel")
	info_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	info_label.pixel_size = 0.0010 / metres_per_rsun
	info_label.font_size = 40
	info_label.outline_size = 8
	info_label.modulate = Color(1, 1, 1, 0.8)
	info_label.position = Vector3(0, 1.45, 0)
	_apply_style()


# ------------------------------------------------------------------ snapshot

func show_snapshot(s: Snapshot) -> void:
	if s == null or not s.is_loaded:
		return
	_playing_pair = []
	var animate_change := snapshot != null and snapshot != s and transition_time > 0.0
	_prev_snapshot = snapshot if animate_change else null
	snapshot = s
	_orient_from = orientation_node.basis.get_rotation_quaternion()
	_orient_to = orientation_for(s)
	_sky_from = celestial.basis.get_rotation_quaternion()
	_sky_to = celestial_orientation_for(s)
	_time_from = celestial.time if animate_change else s.unix_time
	_time_to = s.unix_time
	_blend = 0.0 if animate_change else 1.0
	if not animate_change:
		orientation_node.basis = Basis(_orient_to)
		celestial.basis = Basis(_sky_to)
		celestial.set_time(s.unix_time)
	source_surface.scale = Vector3.ONE * s.source_surface_radius()
	if surface_layer != COMPOSITE and not s.has_layer(surface_layer):
		surface_layer = COMPOSITE if style == Style.EXPLORE else "euv_171"
	_apply_surface_layer()
	_apply_source_surface()
	_apply_corona(s)
	rebuild_field_lines(animate_change)
	_retrace_seeds()
	_update_plasma(s)
	info_label.text = s.label()
	_update_regions()
	snapshot_shown.emit(s)


## Orientation (as a rotation) that faces the sub-Earth point of `s` to +Z:
## Carrington longitude L0 to +Z, then tilted by B0 so the solar north pole
## leans towards Earth when B0 > 0.
static func orientation_for(s: Snapshot) -> Quaternion:
	var ev := s.earth_view()
	var b := Basis(Vector3.RIGHT, deg_to_rad(ev.y)) * Basis(Vector3.UP, deg_to_rad(-90.0 - ev.x))
	return b.get_rotation_quaternion()


## Orientation of the Celestial node for `s`: ICRS -> Carrington at the
## snapshot's time, then the same placement as the Sun's data.
static func celestial_orientation_for(s: Snapshot) -> Quaternion:
	var b := Basis(orientation_for(s)) * CARRINGTON_AXES * Ephemeris.icrs_to_carrington(s.unix_time)
	return b.get_rotation_quaternion()


## World -> ICRS rotation for the sky shader (follows the Sun when it is moved).
func sky_basis() -> Basis:
	return celestial.global_basis.orthonormalized().transposed()


## One frame of continuous playback: the Sun between snapshots `a` and `b`
## at fraction `f` (0 = a, 1 = b). Rotation is interpolated; textures, field
## lines and the current sheet cross-fade. Both snapshots must be loaded and
## their meshes should be prebuilt (prebuild()).
func show_blend(a: Snapshot, b: Snapshot, f: float) -> void:
	f = clampf(f, 0.0, 1.0)
	if _playing_pair != [a, b]:
		_playing_pair = [a, b]
		_line_generation += 1          # drop pending one-off rebuilds
		_blend = 1.0
		_line_fade = 1.0
		_prev_snapshot = a
		snapshot = b
		source_surface.scale = Vector3.ONE * b.source_surface_radius()
		_apply_surface_layer(true, a)
		_apply_source_surface()
		var ca: Dictionary = _cached_meshes(a)
		var cb: Dictionary = _cached_meshes(b)
		field_lines_prev.mesh = ca.get("ribbons")
		field_lines.mesh = cb.get("ribbons")
		current_sheet_prev.mesh = ca.get("sheet")
		current_sheet.mesh = cb.get("sheet")
		_retrace_seeds()
		_update_plasma(b)
		info_label.text = b.label()
		_update_regions()
		snapshot_shown.emit(b)
	orientation_node.basis = Basis(orientation_for(a).slerp(orientation_for(b), f))
	celestial.basis = Basis(celestial_orientation_for(a).slerp(celestial_orientation_for(b), f))
	celestial.set_time(lerpf(a.unix_time, b.unix_time, f))
	_set_blend(f)
	_ribbon_mat.set_shader_parameter("fade", f)
	_ribbon_prev_mat.set_shader_parameter("fade", 1.0 - f)
	_sheet_mat.set_shader_parameter("fade", f)
	_sheet_prev_mat.set_shader_parameter("fade", 1.0 - f)
	field_lines_prev.visible = field_lines.visible and field_lines_prev.mesh != null
	current_sheet_prev.visible = show_current_sheet and current_sheet_prev.mesh != null
	var near := a if f < 0.5 else b
	if _corona_source != near:
		_apply_corona(near)


## Layers that must be on the GPU to show a snapshot in the current view.
func display_layers() -> Array:
	var out := ["open_field", "br_source_surface"]
	if surface_layer == COMPOSITE:
		out.append_array(["euv_304", "euv_171", "euv_193"])
	else:
		out.append(surface_layer)
	return out


## Surface layer keys available now (the composite only in Explore style), in
## the order the panel explains them: the combined view, then from the surface
## upward (304 Å lower atmosphere, 171 Å loops, 193 Å corona), the magnetic map last.
func surface_layers() -> Array[String]:
	var out: Array[String] = []
	if snapshot == null:
		return out
	if style == Style.EXPLORE and snapshot.has_layer("euv_304") and snapshot.has_layer("euv_171"):
		out.append(COMPOSITE)
	var rest: Array[String] = []
	for key in snapshot.layer_names():
		if snapshot.layer_meta(key).get("kind") in ["euv", "magnetogram"]:
			rest.append(key)
	var order := ["euv_304", "euv_171", "euv_193", "br_surface"]
	rest.sort_custom(func(a, b): return (order.find(a) if a in order else 99) < (order.find(b) if b in order else 99))
	out.append_array(rest)
	return out


func set_surface_layer(key: String) -> void:
	surface_layer = key
	if _playing_pair.is_empty():
		_apply_surface_layer(false)
	else:
		_apply_surface_layer(true, _playing_pair[0])
	settings_changed.emit()


## `keep_transition`: keep cross-fading from `from` (default: the previous snapshot).
func _apply_surface_layer(keep_transition := true, from: Snapshot = null) -> void:
	if snapshot == null:
		return
	var m := _surface_mat
	var layer := surface_layer
	var composite := layer == COMPOSITE
	if composite:
		layer = "euv_304"
	if not snapshot.has_layer(layer):
		return
	var meta := snapshot.layer_meta(layer)
	var r: Array = meta["display_range"]
	m.set_shader_parameter("data_tex", snapshot.texture(layer))
	m.set_shader_parameter("scale_mode", {"log": 0, "linear_symmetric": 1}.get(meta.get("scale"), 2))
	m.set_shader_parameter("display_range", Vector2(r[0], r[1]))
	m.set_shader_parameter("use_composite", composite)
	if composite:
		var r2: Array = snapshot.layer_meta("euv_171")["display_range"]
		m.set_shader_parameter("comp_tex", snapshot.texture("euv_171"))
		m.set_shader_parameter("comp_range", Vector2(r2[0], r2[1]))
		m.set_shader_parameter("colormap", _warm_palette())
		var hot := snapshot.has_layer("euv_193")
		m.set_shader_parameter("use_hot", hot)
		if hot:
			var r3: Array = snapshot.layer_meta("euv_193")["display_range"]
			m.set_shader_parameter("hot_tex", snapshot.texture("euv_193"))
			m.set_shader_parameter("hot_range", Vector2(r3[0], r3[1]))
	else:
		m.set_shader_parameter("use_hot", false)
		m.set_shader_parameter("colormap", Colormap.texture(meta["colormap"]))
	# Previous snapshot for the cross-fade (same layer).
	var prev: Snapshot = null
	if keep_transition:
		prev = from if from != null else (_prev_snapshot if _blend < 1.0 else null)
	if prev != null and not (prev.has_layer(layer) and (not composite or prev.has_layer("euv_171"))):
		prev = null
	m.set_shader_parameter("data_prev", prev.texture(layer) if prev != null else snapshot.texture(layer))
	if composite:
		m.set_shader_parameter("comp_prev", prev.texture("euv_171") if prev != null else snapshot.texture("euv_171"))
		if snapshot.has_layer("euv_193"):
			var hp: Snapshot = prev if prev != null and prev.has_layer("euv_193") else snapshot
			m.set_shader_parameter("hot_prev", hp.texture("euv_193"))
	if prev == null:
		_set_blend(1.0)
	elif _playing_pair.is_empty():
		_set_blend(_blend)
	# The glowing atmosphere: the hot loops (171 A) in the combined view, else the layer itself.
	var atmo_layer := "euv_171" if composite else layer
	var ameta := snapshot.layer_meta(atmo_layer)
	var ar: Array = ameta["display_range"]
	_atmo_mat.set_shader_parameter("src_tex", snapshot.texture(atmo_layer))
	_atmo_mat.set_shader_parameter("src_prev", prev.texture(atmo_layer) if prev != null and prev.has_layer(atmo_layer) else snapshot.texture(atmo_layer))
	_atmo_mat.set_shader_parameter("src_range", Vector2(ar[0], ar[1]))
	_atmo_mat.set_shader_parameter("scale_mode", 0 if ameta.get("scale") == "log" else 2)
	_atmo_mat.set_shader_parameter("palette", _warm_palette() if composite else Colormap.texture(meta["colormap"]))
	_atmo_mat.set_shader_parameter("palette_span", Vector2(0.55, 0.42) if composite else Vector2(0.45, 0.5))
	# Prominences stand on the polarity inversion lines of the magnetogram.
	if snapshot.has_layer("br_surface"):
		_atmo_mat.set_shader_parameter("br_tex", snapshot.texture("br_surface"))
	# Overlays are read from disk only when switched on.
	_euv_layer = meta.get("kind") == "euv"
	_apply_depth()
	var age_tex: Texture2D = snapshot.age_texture(layer) if show_age else null
	m.set_shader_parameter("show_age", age_tex != null)
	m.set_shader_parameter("age_tex", age_tex)
	var syn_tex: Texture2D = snapshot.synthetic_texture(layer) if show_synthetic else null
	m.set_shader_parameter("show_synthetic", syn_tex != null)
	m.set_shader_parameter("synth_tex", syn_tex)


func _apply_source_surface() -> void:
	if snapshot == null or not snapshot.has_layer("br_source_surface"):
		return
	var r: Array = snapshot.layer_meta("br_source_surface")["display_range"]
	_source_mat.set_shader_parameter("data_tex", snapshot.texture("br_source_surface"))
	_source_mat.set_shader_parameter("br_max", absf(r[1]))


func _apply_corona(s: Snapshot) -> void:
	if s == null:
		return
	_corona_source = s
	_corona_mat.set_shader_parameter("rss", s.source_surface_radius())
	if s.has_layer("open_field"):
		_corona_mat.set_shader_parameter("open_tex", s.texture("open_field"))
	if s.has_layer("br_source_surface"):
		_corona_mat.set_shader_parameter("br_ss_tex", s.texture("br_source_surface"))
		var r: Array = s.layer_meta("br_source_surface")["display_range"]
		_corona_mat.set_shader_parameter("br_ss_max", absf(r[1]))


# ------------------------------------------------------------------ style & quality

func set_style(s: Style) -> void:
	style = s
	line_options = _explore_options if s == Style.EXPLORE else _science_options
	if s == Style.SCIENCE and surface_layer == COMPOSITE:
		surface_layer = "euv_171"
	elif s == Style.EXPLORE and surface_layer == "euv_171":
		surface_layer = COMPOSITE
	_apply_style()
	_apply_surface_layer(false)
	rebuild_field_lines()
	_retrace_seeds()
	settings_changed.emit()


func set_quality(q: Quality) -> void:
	quality = q
	surface.mesh = _sphere(1.0, 192, 96) if q == Quality.POWERFUL else _sphere(1.0, 96, 48)
	_explore_options.density = 0.6 if q == Quality.POWERFUL else 0.3
	_apply_style()
	rebuild_field_lines()
	settings_changed.emit()


func _apply_style() -> void:
	var explore := style == Style.EXPLORE
	var powerful := quality == Quality.POWERFUL
	var m := _surface_mat
	m.set_shader_parameter("explore", explore)
	m.set_shader_parameter("relief", (0.35 if powerful else 0.0) * picture.value("relief"))
	m.set_shader_parameter("contrast", picture.value("contrast"))
	m.set_shader_parameter("highlight_detail", picture.value("highlight_detail"))
	# The procedural "boiling" detail is off: real structure, brought out by
	# the detail enhancement, looks better than invented granulation.
	m.set_shader_parameter("shimmer", 0.0)
	m.set_shader_parameter("boil", 2.2 if (explore and animate) else 0.0)
	m.set_shader_parameter("flicker", 0.18 if (explore and animate) else 0.0)
	m.set_shader_parameter("detail_gain", picture.value("detail") if explore else 0.0)
	m.set_shader_parameter("boil_speed", 0.08 if animate else 0.0)
	_chromo_mat.set_shader_parameter("animate", animate)
	var glow := picture.value("corona")
	_chromo_mat.set_shader_parameter("intensity", 1.6 * glow)
	_corona_mat.set_shader_parameter("intensity", glow)
	_corona_mat.set_shader_parameter("fine_rays", powerful)
	_corona_mat.set_shader_parameter("max_steps", 72 if powerful else 24)
	_apply_depth()
	m.set_shader_parameter("hdr_gain", picture.value("highlights"))
	m.set_shader_parameter("rim_strength", 1.4 if explore else 0.0)
	corona.visible = explore and show_corona and glow > 0.0
	current_sheet.visible = show_current_sheet
	current_sheet_prev.visible = show_current_sheet and current_sheet_prev.mesh != null and _line_fade < 1.0
	for mat in [_sheet_mat, _sheet_prev_mat]:
		mat.set_shader_parameter("animate", animate)
		mat.set_shader_parameter("intensity", 0.25 if explore else 0.2)
	info_label.visible = not explore     # the panel shows the date in Explore
	_plasma_wanted = explore and animate and powerful
	sound.set_level(picture.value("sound"))
	_sync_plasma()
	for mat in [_ribbon_mat, _ribbon_prev_mat, _seed_mat]:
		mat.set_shader_parameter("width", 0.0075 if explore else 0.0035)
		mat.set_shader_parameter("core_sharpness", 12.0 if explore else 4.0)
		mat.set_shader_parameter("min_pixel_width", 1.1 if explore else 1.8)
		mat.set_shader_parameter("intensity", (0.75 if explore else 1.0) * picture.value("lines"))
		mat.set_shader_parameter("pulse_strength", 1.2 if (explore and animate) else 0.0)
	_seed_mat.set_shader_parameter("intensity", (1.6 if explore else 1.2) * picture.value("lines"))


func _set_blend(e: float) -> void:
	_surface_mat.set_shader_parameter("blend", e)
	_atmo_mat.set_shader_parameter("blend", e)


## Depth (parallax) and the glowing atmosphere: Explore style, ultraviolet layers only.
## Without the atmosphere (other layers) a thin chromosphere shell softens the limb.
func _apply_depth() -> void:
	var on := style == Style.EXPLORE and _euv_layer
	var powerful := quality == Quality.POWERFUL
	var strength := picture.value("clouds")
	atmosphere.visible = on and show_clouds and strength > 0.0
	_atmo_mat.set_shader_parameter("intensity", ATMOSPHERE_INTENSITY * strength / 0.7)
	_atmo_mat.set_shader_parameter("max_steps", 80 if powerful else 12)
	var prom := picture.value("prominences")
	_atmo_mat.set_shader_parameter("prominences", powerful and prom > 0.0 and snapshot != null and snapshot.has_layer("br_surface"))
	_atmo_mat.set_shader_parameter("prom_gain", 16.0 * prom)
	_atmo_mat.set_shader_parameter("swirl", 0.25 if powerful else 0.0)
	_atmo_mat.set_shader_parameter("drift", 0.06 if animate else 0.0)
	chromosphere.visible = style == Style.EXPLORE and picture.value("corona") > 0.0 and not atmosphere.visible
	var depth := picture.value("depth")
	_surface_mat.set_shader_parameter("depth_steps", 24 if (on and powerful and show_depth and depth > 0.0) else 0)
	_surface_mat.set_shader_parameter("depth_scale", DEPTH_SCALE * depth)


func set_clouds(on: bool) -> void:
	show_clouds = on
	_apply_depth()
	settings_changed.emit()


## The filled-in (synthesised) part of the shown layer: {"fraction": area
## fraction of the sphere, "centre": Carrington unit vector of the larger filled
## cap, ZERO if none}. Empty if the layer has no synthetic mask (magnetograms).
func synthetic_region() -> Dictionary:
	if snapshot == null:
		return {}
	var layer := "euv_304" if surface_layer == COMPOSITE else surface_layer
	var meta := snapshot.layer_meta(layer)
	var img := snapshot.synthetic_image(layer) if meta.has("synthetic_file") else null
	if img == null:
		return {}
	var key := snapshot.id + "/" + layer
	if not _synthetic_regions.has(key):
		# Area-weighted mean direction per hemisphere (every 4th pixel is plenty);
		# the two polar caps would cancel out if averaged together.
		var sums := [Vector3.ZERO, Vector3.ZERO]
		var areas := [0.0, 0.0]
		var w := img.get_width()
		var h := img.get_height()
		for y in range(0, h, 4):
			var lat := deg_to_rad(90.0 - (y + 0.5) / h * 180.0)
			var c := cos(lat)
			var k := 0 if lat >= 0.0 else 1
			for x in range(0, w, 4):
				if img.get_pixel(x, y).r > 0.5:
					var lon := (x + 0.5) / w * TAU
					sums[k] += Vector3(c * cos(lon), c * sin(lon), sin(lat)) * c
					areas[k] += c
		var big := 0 if areas[0] >= areas[1] else 1
		_synthetic_regions[key] = {"fraction": float(meta.get("synthetic_fraction", 0.0)),
				"centre": (sums[big] as Vector3).normalized() if areas[big] > 0.0 else Vector3.ZERO}
	return _synthetic_regions[key]

var _synthetic_regions := {}              # "id/layer" -> synthetic_region() result


## Change one picture setting (see PictureSettings.RANGES); saved shortly after.
func set_picture(key: String, v: float) -> void:
	picture.set_value(key, v)
	apply_picture()
	_save_picture_soon()


func reset_picture() -> void:
	picture.reset()
	apply_picture()
	_save_picture_soon()


## Apply `picture` after changing it directly (without saving it).
func apply_picture() -> void:
	_apply_style()
	settings_changed.emit()


var _picture_save_pending := false

func _save_picture_soon() -> void:
	# Sliders fire on every step while dragged; write the file once per frame at most.
	if not _picture_save_pending:
		_picture_save_pending = true
		(func() -> void:
			_picture_save_pending = false
			picture.save_file()).call_deferred()


func set_animate(on: bool) -> void:
	animate = on
	_apply_style()
	settings_changed.emit()


func set_corona(on: bool) -> void:
	show_corona = on
	_apply_style()
	settings_changed.emit()


func set_current_sheet(on: bool) -> void:
	show_current_sheet = on
	_apply_style()
	settings_changed.emit()


func set_show_regions(on: bool) -> void:
	show_regions = on
	_update_regions()
	settings_changed.emit()


## Carrington unit vector of the current snapshot's event `e` (Vector3.ZERO if
## it has no position).
func event_direction(e: Dictionary) -> Vector3:
	var p = Regions.event_position(snapshot, e) if snapshot != null else null
	return Vector3.ZERO if p == null else Regions.unit(p.x, p.y)


## Rebuild the region markers for the shown snapshot (cached per snapshot).
func _update_regions() -> void:
	if _regions_node == null:
		_regions_node = Node3D.new()
		_add(_regions_node, carrington, "Regions")
	for c in _regions_node.get_children():
		c.queue_free()
	_regions_node.visible = show_regions
	if not show_regions or snapshot == null or not snapshot.is_loaded:
		return
	if not _region_cache.has(snapshot.id):
		_region_cache[snapshot.id] = Regions.find(snapshot)
	Regions.add_markers(_regions_node, _region_cache[snapshot.id], _line_mat, 0.0007 / metres_per_rsun)


var _regions_node: Node3D
var _region_cache := {}                   # snapshot id -> Regions.find() result


func set_show_synthetic(on: bool) -> void:
	show_synthetic = on
	_apply_surface_layer(false)
	settings_changed.emit()


func set_graticule(on: bool) -> void:
	graticule = on
	_surface_mat.set_shader_parameter("show_graticule", on)
	rotation_axis.visible = on
	settings_changed.emit()


func set_source_surface(on: bool, opacity: float, hcs_only: bool) -> void:
	source_surface.visible = on
	source_opacity = opacity
	source_hcs_only = hcs_only
	_source_mat.set_shader_parameter("opacity", opacity)
	_source_mat.set_shader_parameter("hcs_only", hcs_only)
	settings_changed.emit()


func set_earth_marker(on: bool) -> void:
	earth_marker.visible = on
	settings_changed.emit()


func set_planets(on: bool) -> void:
	celestial.planets.visible = on
	settings_changed.emit()


func set_sky_names(on: bool) -> void:
	celestial.sky_names.visible = on
	settings_changed.emit()


# ------------------------------------------------------------------ field lines

## Shows the PFSS ribbons and current sheet of the current snapshot, from the
## mesh cache or built on a worker thread (a full snapshot has a few hundred
## thousand vertices, too slow for the main thread in VR). With `crossfade`,
## the old meshes fade out while the new ones fade in. Superseded results are
## dropped.
func rebuild_field_lines(crossfade := false) -> void:
	_line_generation += 1
	if snapshot == null:
		field_lines.mesh = null
		return
	_check_options_changed()
	if not _playing_pair.is_empty():
		return                          # playback shows prebuilt meshes; the app prebuilds again
	var cached := _cached_meshes(snapshot)
	if not cached.is_empty():
		_show_meshes(cached, crossfade)
		return
	var gen := _line_generation
	var show_meshes := func(meshes: Dictionary) -> void:
		if gen == _line_generation:
			_show_meshes(meshes, crossfade)
	_line_tasks.append(WorkerThreadPool.add_task(_build_task(snapshot, show_meshes)))


func _check_options_changed() -> void:
	var key := _options_key()
	if key != _last_options_key:
		_last_options_key = key
		meshes_invalidated.emit()


## Build and cache the meshes of `s` in the background (for playback ranges).
## Emits `prebuilt(s)` when done, immediately if already cached.
func prebuild(s: Snapshot) -> void:
	if not _cached_meshes(s).is_empty():
		prebuilt.emit(s)
		return
	if _prebuilding.get(s.id, "") == _options_key():
		return
	_prebuilding[s.id] = _options_key()
	var done := func(_meshes: Dictionary) -> void:
		_prebuilding.erase(s.id)
		prebuilt.emit(s)
	_line_tasks.append(WorkerThreadPool.add_task(_build_task(s, done)))


## Drop cached meshes except those of the snapshots in `keep` (by id).
func trim_mesh_cache(keep: Array) -> void:
	for id in _mesh_cache.keys():
		if not id in keep:
			_mesh_cache.erase(id)


func _cached_meshes(s: Snapshot) -> Dictionary:
	if s == null:
		return {}
	var c: Dictionary = _mesh_cache.get(s.id, {})
	return c if c.get("key", "") == _options_key() else {}


## A worker task that builds the arrays of `s`, then (on the main thread)
## turns them into meshes, caches them and calls `done(meshes)`.
func _build_task(s: Snapshot, done: Callable) -> Callable:
	var lines := s.lines
	var grid := s.grid
	var opt := line_options.copy()
	var br_ss: Image = s.images.get("br_source_surface")
	var rss := s.source_surface_radius()
	var key := _options_key()
	var id := s.id
	var euv: Image = s.images.get("euv_171")
	var er: Array = s.layer_meta("euv_171").get("display_range", [10.0, 3000.0]) if euv != null else [10.0, 3000.0]
	var euv_range := Vector2(er[0], er[1])
	return func() -> void:
		var ribbons := RibbonMesh.build_arrays(lines, opt, grid, Color(0, 0, 0, 0), euv, euv_range)
		var sheet := CurrentSheetMesh.build_arrays(br_ss, rss, SHEET_OUTER_RADIUS)
		_on_arrays_built.call_deferred(id, key, ribbons, sheet, done)


func _on_arrays_built(id: String, key: String, ribbons: Array, sheet: Array, done: Callable) -> void:
	var meshes := {"key": key, "ribbons": RibbonMesh.mesh_from_arrays(ribbons),
			"sheet": CurrentSheetMesh.mesh_from_arrays(sheet)}
	if key == _options_key():
		_mesh_cache[id] = meshes
	done.call(meshes)


func _show_meshes(meshes: Dictionary, crossfade: bool) -> void:
	if crossfade and field_lines.mesh != null:
		field_lines_prev.mesh = field_lines.mesh
		current_sheet_prev.mesh = current_sheet.mesh
		_line_fade = 0.0
	else:
		field_lines_prev.mesh = null
		current_sheet_prev.mesh = null
		_line_fade = 1.0
	field_lines.mesh = meshes.get("ribbons")
	current_sheet.mesh = meshes.get("sheet")
	_update_fades()


## Everything that changes the look of the line meshes.
func _options_key() -> String:
	var o := line_options
	return "%d|%d%d%d|%s|%.2f|%d" % [style, int(o.show_closed), int(o.show_open_positive),
		int(o.show_open_negative), str(o.show_seed_kinds), o.density, o.color_mode]


func _process(delta: float) -> void:
	_sync_plasma()
	# Worker tasks must be waited on once finished to release them.
	for i in range(_line_tasks.size() - 1, -1, -1):
		if WorkerThreadPool.is_task_completed(_line_tasks[i]):
			WorkerThreadPool.wait_for_task_completion(_line_tasks[i])
			_line_tasks.remove_at(i)
	if not _playing_pair.is_empty():
		return                          # show_blend() drives everything
	var step := delta / maxf(transition_time, 1e-3)
	if _blend < 1.0:
		_blend = minf(_blend + step, 1.0)
		var e := smoothstep(0.0, 1.0, _blend)
		orientation_node.basis = Basis(_orient_from.slerp(_orient_to, e))
		celestial.basis = Basis(_sky_from.slerp(_sky_to, e))
		celestial.set_time(lerpf(_time_from, _time_to, e))
		_set_blend(e)
		if _blend >= 1.0:
			_prev_snapshot = null
	if _line_fade < 1.0:
		_line_fade = minf(_line_fade + step, 1.0)
		_update_fades()


func _update_fades() -> void:
	var e := smoothstep(0.0, 1.0, _line_fade)
	_ribbon_mat.set_shader_parameter("fade", e)
	_ribbon_prev_mat.set_shader_parameter("fade", 1.0 - e)
	_sheet_mat.set_shader_parameter("fade", e)
	_sheet_prev_mat.set_shader_parameter("fade", 1.0 - e)
	field_lines_prev.visible = field_lines.visible and _line_fade < 1.0 and field_lines_prev.mesh != null
	current_sheet_prev.visible = show_current_sheet and _line_fade < 1.0 and current_sheet_prev.mesh != null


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


## Data values under a picked point: {lon, lat, br, layer, value, age, synthetic}.
func probe(hit: Dictionary) -> Dictionary:
	if hit.is_empty() or snapshot == null:
		return {}
	var lon: float = hit["lon"]
	var lat: float = hit["lat"]
	var layer := "euv_171" if surface_layer == COMPOSITE else surface_layer
	return {
		"lon": lon, "lat": lat, "layer": layer,
		"br": snapshot.sample_layer("br_surface", lon, lat),
		"open": snapshot.sample_layer("open_field", lon, lat),
		"value": snapshot.sample_layer(layer, lon, lat),
		"age": snapshot.sample_layer(layer, lon, lat, true),
		"synthetic": snapshot.sample_synthetic(layer, lon, lat),
	}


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
	if snapshot == null or snapshot.grid == null or seed_points.is_empty():
		seed_lines.mesh = null
		return
	var fls := FieldLineSet.new()
	fls.offsets.append(0)
	for p in seed_points:
		var line := snapshot.grid.trace(p)
		for q in line:
			fls.points.append(q)
			fls.bmag.append(snapshot.grid.sample(q).length())
		fls.offsets.append(fls.points.size())
		fls.polarity.append(1 if absf(line[0].length() - line[-1].length()) > 0.1 else 0)
		fls.seed_kind.append(0)
	fls.bmag_range = snapshot.lines.bmag_range
	var opt := FieldLineMesh.Options.new()
	opt.color_mode = FieldLineMesh.ColorMode.SEED_KIND
	var arrays := RibbonMesh.build_arrays(fls, opt, snapshot.grid, _seed_color())
	seed_lines.mesh = RibbonMesh.mesh_from_arrays(arrays)


func _seed_color() -> Color:
	return Color(0.45, 0.95, 1.0) if style == Style.EXPLORE else Color(0.3, 1.0, 0.45)


# ------------------------------------------------------------------ helpers

## Paths for the moving plasma, from the lines of `s` (only while it is shown).
func _update_plasma(s: Snapshot) -> void:
	if s == null or not plasma.visible or s.lines == null:
		return
	_plasma_source = s
	var euv: Image = s.images.get("euv_171")
	var er: Array = s.layer_meta("euv_171").get("display_range", [10.0, 3000.0]) if euv != null else [10.0, 3000.0]
	plasma.set_lines(s.lines, s.source_surface_radius(), euv, Vector2(er[0], er[1]))

var _plasma_source: Snapshot
var _plasma_wanted := false


## The plasma flows along the field lines: shown with them (checked every
## frame, as the panel switches the lines directly).
func _sync_plasma() -> void:
	var on := _plasma_wanted and field_lines.visible
	if on != plasma.visible:
		plasma.visible = on
	if on and snapshot != null and _plasma_source != snapshot and _playing_pair.is_empty():
		_update_plasma(snapshot)


## The colour scale a surface layer is shown with (for legends and swatches).
func palette_texture(key: String) -> Texture2D:
	if key == COMPOSITE:
		return _warm_palette()
	var cmap := "gray"
	if snapshot != null and snapshot.layer_meta(key).has("colormap"):
		cmap = snapshot.layer_meta(key)["colormap"]
	return Colormap.texture(cmap)


## Warm "artist's view" palette: deep red shadows, orange, gold, white-hot.
func _warm_palette() -> Texture2D:
	if _warm == null:
		var g := Gradient.new()
		g.offsets = PackedFloat32Array([0.0, 0.25, 0.55, 0.8, 1.0])
		g.colors = PackedColorArray([Color(0.05, 0.0, 0.0), Color(0.45, 0.06, 0.0),
				Color(0.95, 0.38, 0.05), Color(1.0, 0.72, 0.28), Color(1.0, 0.96, 0.85)])
		_warm = GradientTexture1D.new()
		_warm.gradient = g
		_warm.width = 256
	return _warm

var _warm: GradientTexture1D


## Seamless noise in (longitude, latitude) for the corona's fine radial
## structure: a function of direction only, so it draws streaks along radii.
func _fibre_noise() -> NoiseTexture2D:
	if _fibre != null:
		return _fibre
	var n := FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	n.frequency = 0.012
	n.fractal_type = FastNoiseLite.FRACTAL_FBM
	n.fractal_octaves = 4
	n.seed = 7
	var tex := NoiseTexture2D.new()
	tex.width = 1024
	tex.height = 512
	tex.seamless = true
	tex.normalize = true
	tex.generate_mipmaps = true
	tex.noise = n
	_fibre = tex
	return tex

var _fibre: NoiseTexture2D


func _new_ribbon_material() -> ShaderMaterial:
	var m := ShaderMaterial.new()
	m.shader = RIBBON_SHADER
	return m


func _mesh_instance(node_name: String, mesh: Mesh, material: Material) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = material
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_add(mi, carrington, node_name)
	return mi


func _build_earth_marker() -> void:
	earth_marker = Node3D.new()
	_add(earth_marker, self, "EarthMarker")
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(0.4, 0.7, 1.0, 0.7)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	var shaft := MeshInstance3D.new()
	var cyl := CylinderMesh.new()
	cyl.top_radius = 0.01
	cyl.bottom_radius = 0.01
	cyl.height = 0.6
	shaft.mesh = cyl
	shaft.rotation = Vector3(PI / 2, 0, 0)
	shaft.position = Vector3(0, 0, 2.9)
	shaft.material_override = mat
	earth_marker.add_child(shaft)
	var tip := MeshInstance3D.new()
	var cone := CylinderMesh.new()
	cone.top_radius = 0.0
	cone.bottom_radius = 0.045
	cone.height = 0.14
	tip.mesh = cone
	tip.rotation = Vector3(PI / 2, 0, 0)
	tip.position = Vector3(0, 0, 3.27)
	tip.material_override = mat
	earth_marker.add_child(tip)
	var label := Label3D.new()
	label.text = "towards Earth"
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.pixel_size = 0.0005 / metres_per_rsun
	label.font_size = 32
	label.outline_size = 6
	label.modulate = Color(0.6, 0.8, 1.0, 0.8)
	label.position = Vector3(0, 0.12, 3.35)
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
