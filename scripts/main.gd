class_name SunViewerApp
extends Node3D
## Application glue: owns the snapshot library, time playback and the data
## pipeline, and picks the VR or desktop rig at startup.
##
## Command line (after `--`):
##   --desktop               never try OpenXR
##   --xr-rig                use the VR rig even without a headset (debugging)
##   --stereo                VR rig, both eyes side by side via MobileVR (multiview, debugging)
##   --screenshot=<file>     save a frame once the first snapshot is shown, then quit
##   --snapshot=<id>         start at this snapshot (e.g. 20170906T1200)
## View options, handy for reproducible figures:
##   --layer=<key>           surface layer, e.g. euv_193 or br_surface
##   --source-surface        show the source surface (--hcs-only for just the current sheet)
##   --grid --age            Carrington grid / data-age tint
##   --seeds=lon,lat;...     trace field lines from these Carrington positions (deg)
##   --no-lines              hide the PFSS field lines
##   --style=science         Science style (default: explore)
##   --quality=performance   for standalone headsets / integrated GPUs (default: the last choice;
##                           first run: performance on integrated graphics, else powerful)
##   --no-animate            no pulses / shimmer / flow
##   --no-corona --no-sheet  hide the corona glow / the current sheet
##   --no-clouds --no-depth  hide the glowing atmosphere / the parallax depth
##   --no-panel              hide the desktop panel (clean figures)
##   --picture=glow:0,contrast:1   picture settings for this run (not saved; keys in picture_settings.gd)
##   --synthetic             show regions filled by texture synthesis
##   --regions               label interesting regions (active regions, coronal holes, events)
##   --sky=map|simple        night sky: real star map (default on Powerful) or procedural
##   --no-planets --no-sky-names   hide the planets / the names of galaxies in the sky
##   --play                  start time playback
##   --frames=<n>            frames to wait before --screenshot (default 40)
##   --stats                 print frame rate, CPU/GPU render time and playback state every second

signal current_changed(index: int)
signal playing_changed(playing: bool)
signal hover_changed(info: Dictionary)   ## SunSystem.probe() result, {} when not on the Sun
signal view_changed
signal playback_changed                 ## range, preparation progress or rate changed
signal play_time_changed(unix_time: float)

const XR_RIG := preload("res://scripts/rigs/xr_rig.gd")
const DESKTOP_RIG := preload("res://scripts/rigs/desktop_rig.gd")
const StarField := preload("res://scripts/render/star_field.gd")

## Where the Sun sits in the room at start / on reset (desktop: the orbit
## camera frames it).
const SUN_HOME := Transform3D(Basis.IDENTITY, Vector3(0, 1.35, -1.6))
## In VR the Sun starts huge: 3.6 m across, its centre 4.4 m in front of you
## and above eye level, about 50 degrees of your view, its surface 2.6 m
## away. You stand inside its corona and within reach of its field lines,
## which arch over you, and the solar wind streams past (a small ball close
## by reads as a model on a table). Grab it with both hands to scale it down.
const SUN_HOME_XR := Transform3D(Basis.IDENTITY, Vector3(0, 2.1, -4.4))
const XR_METRES_PER_RSUN := 1.8
## The real night sky (NASA SVS Deep Star Maps 2020; python/make_sky_texture.py).
const SKY_MAP := "res://assets/sky/starmap_8k.jpg"
const SKY_SHADER := preload("res://shaders/sky.gdshader")
const SKY_DISTANCE := 2500.0            ## metres: the sky dome, behind the stars (1500 m), inside the cameras' far plane
## Settings that are not about the picture (the graphics quality), kept between sessions.
const SETTINGS := "user://settings.cfg"

@onready var sun: SunSystem = $SunSystem
@onready var library: SnapshotLibrary = $SnapshotLibrary
@onready var runner: PipelineRunner = $PipelineRunner
@onready var environment: Environment = $WorldEnvironment.environment
@onready var floor_grid: MeshInstance3D = $Floor
var _sky_mat: ShaderMaterial
var sky_dome: MeshInstance3D            ## the night sky, a sphere around the camera (sky.gdshader)

var current_index := -1
var playing := false
var sky_map := false                    ## the real star map is shown (else the procedural sky)
var stars: MeshInstance3D               ## StarField: the real stars as crisp points
var rig: Node3D

## Continuous playback: solar time runs at `play_rate` days per second and
## every rendered frame shows the Sun interpolated between the two snapshots
## around that moment (rotation, textures, field lines). Playback runs over
## the snapshots range_lo..range_hi, which are loaded and prebuilt first
## ("prepared") so it never has to wait.
var play_rate := 1.0                    ## days per second
var range_lo := 0
var range_hi := -1                      ## -1: last snapshot
var prepared := false
var preparing := false
var prepare_done := 0
var prepare_total := 0
var play_time := 0.0                    ## unix seconds of the frame on screen

var _prepare_ids := {}                  # id -> true while waiting for it
var _range_chosen := false              # the user picked From / To

## Gaps longer than this are not "played" (that would interpolate the Sun's
## rotation over weeks); playback jumps across them with a short transition.
const MAX_PLAY_GAP_DAYS := 4.0
var _args := {}
var _screenshot_frames := -1
var _stats_clock := 0.0
var _loop_hold := 0.0


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		_args[kv[0]] = kv[1] if kv.size() > 1 else ""

	library.snapshot_loaded.connect(_on_snapshot_loaded)
	library.snapshot_failed.connect(func(s, why): push_warning("Snapshot %s failed: %s" % [s.id, why]))
	library.library_changed.connect(_on_library_changed)
	runner.snapshot_built.connect(_on_snapshot_built)

	sun.transition_time = 1.0
	sun.settings_changed.connect(_apply_environment)
	sun.prebuilt.connect(_on_prebuilt)
	sun.meshes_invalidated.connect(_on_meshes_invalidated)
	_build_sky_dome()
	stars = StarField.new()
	add_child(stars)
	_sky_mat.set_shader_parameter("catalog_stars", stars.count > 0)
	_apply_view_args()          # before the rig builds its panel, so the panel shows this state
	rig = _create_rig()
	if rig.name == "XRRig":
		# In VR you stand where Earth is: the arrow would point at your face and
		# sit in the middle of the Sun. The panel can bring it back.
		sun.earth_marker.visible = false
	add_child(rig)
	reset_sun()
	# The floor grid is a comfort aid in VR (a patch of ground under your feet
	# that follows you); on the desktop it only clutters.
	floor_grid.visible = in_vr()
	_apply_environment()
	if _args.has("play"):
		set_playing.call_deferred(true)

	if library.snapshots.is_empty():
		push_warning("No snapshots found. Build some via the Data tab or python/build_snapshot.py.")
	else:
		var start := library.index_of_id(_args.get("snapshot", ""))
		select_snapshot(start if start >= 0 else library.snapshots.size() - 1)


func _create_rig() -> Node3D:
	if _args.has("stereo"):
		# Debugging: render both eyes side by side through Godot's built-in
		# MobileVR interface. It uses the same multiview path as a headset
		# (one pass, two views, per-eye EYE_OFFSET), so stereo depth can be
		# checked in screenshots without one. No lens distortion.
		var mvr := XRServer.find_interface("Native mobile")
		if mvr != null:
			mvr.k1 = 0.0
			mvr.k2 = 0.0
			mvr.eye_height = 1.6
			mvr.iod = 6.4
			if mvr.initialize():
				XRServer.primary_interface = mvr
				get_viewport().use_xr = true
				print("Stereo debug view (MobileVR, multiview)")
				return XR_RIG.new(self)
		push_warning("--stereo: MobileVR interface not available")
	if _args.has("xr-rig"):
		return XR_RIG.new(self)     # debugging: VR rig without a headset (camera at the origin)
	if not _args.has("desktop"):
		var xr := XRServer.find_interface("OpenXR")
		if xr != null and xr.is_initialized():
			get_viewport().use_xr = true
			DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
			print("OpenXR active: starting VR rig")
			return XR_RIG.new(self)
	print("No headset / OpenXR runtime: starting desktop rig")
	return DESKTOP_RIG.new(self)


# ------------------------------------------------------------------ time

func select_snapshot(index: int) -> void:
	if library.snapshots.is_empty():
		return
	if playing:
		set_playing(false)
	current_index = clampi(index, 0, library.snapshots.size() - 1)
	if not _range_chosen:
		_auto_range()
	current_changed.emit(current_index)
	library.request(current_index)


func step(delta: int) -> void:
	select_snapshot(current_index + delta)


func current_snapshot() -> Snapshot:
	return library.snapshots[current_index] if current_index >= 0 and current_index < library.snapshots.size() else null


# ------------------------------------------------------------------ continuous playback

## Most snapshots kept prepared at once: a memory budget (about 2 GB on a
## desktop, 0.5 GB on a standalone headset) divided by what one snapshot needs
## (~35 MB at 2048 px, ~95 MB at 4096 px).
func max_range_size() -> int:
	var budget := 2000.0 if sun.quality == SunSystem.Quality.POWERFUL else 500.0
	var per := 35.0
	if not library.snapshots.is_empty():
		per = library.snapshots[clampi(range_lo, 0, library.snapshots.size() - 1)].memory_estimate_mb()
	return maxi(2, int(budget / per))


## Memory the current range needs when prepared (MB).
func range_memory_mb() -> float:
	var total := 0.0
	for i in range_indices():
		total += library.snapshots[i].memory_estimate_mb()
	return total


func range_indices() -> Array[int]:
	var out: Array[int] = []
	var n := library.snapshots.size()
	if n == 0:
		return out
	var hi := n - 1 if range_hi < 0 else mini(range_hi, n - 1)
	var lo := clampi(range_lo, 0, hi)
	for i in range(lo, mini(hi, lo + max_range_size() - 1) + 1):
		out.append(i)
	return out


func set_range(lo: int, hi: int) -> void:
	_range_chosen = true
	var n := library.snapshots.size()
	range_lo = clampi(lo, 0, maxi(n - 1, 0))
	range_hi = clampi(hi, range_lo, maxi(n - 1, 0))
	_unprepare()


func set_play_rate(days_per_second: float) -> void:
	play_rate = days_per_second
	playback_changed.emit()


## Load every snapshot of the range and build its meshes in the background.
## playback_changed reports progress; play starts by itself once ready if
## Play was pressed.
func prepare_range() -> void:
	var idx := range_indices()
	if idx.size() < 2:
		return
	var list: Array = []
	var ids: Array = []
	for i in idx:
		list.append(library.snapshots[i])
		ids.append(library.snapshots[i].id)
	library.prewarm_layers = sun.display_layers()
	library.pin(list)
	sun.trim_mesh_cache(ids)
	_prepare_ids.clear()
	for id in ids:
		_prepare_ids[id] = true
	prepare_total = ids.size()
	prepare_done = 0
	prepared = false
	preparing = true
	playback_changed.emit()
	for i in idx:
		var s := library.snapshots[i]
		if s.is_loaded:
			s.create_textures(library.prewarm_layers)
			sun.prebuild(s)
		else:
			library.prefetch(i)


func _unprepare() -> void:
	prepared = false
	preparing = false
	_prepare_ids.clear()
	prepare_done = 0
	if playing:
		set_playing(false)
	playback_changed.emit()


func _on_prebuilt(s: Snapshot) -> void:
	if not _prepare_ids.has(s.id):
		return
	_prepare_ids.erase(s.id)
	prepare_done = prepare_total - _prepare_ids.size()
	if _prepare_ids.is_empty():
		preparing = false
		prepared = true
	playback_changed.emit()


func _on_meshes_invalidated() -> void:
	# Line options changed: cached meshes are stale. Rebuild the range if it was in use.
	if prepared or preparing:
		var was_playing := playing
		prepare_range()
		playing = was_playing


## Default range: the run of snapshots around the current one with no gap
## longer than MAX_PLAY_GAP_DAYS (one series, e.g. "3 to 10 Sept 2017").
func _auto_range() -> void:
	var snaps := library.snapshots
	if snaps.is_empty():
		return
	var i := clampi(current_index, 0, snaps.size() - 1)
	var gap := MAX_PLAY_GAP_DAYS * 86400.0
	var lo := i
	var hi := i
	while lo > 0 and snaps[lo].unix_time - snaps[lo - 1].unix_time <= gap:
		lo -= 1
	while hi < snaps.size() - 1 and snaps[hi + 1].unix_time - snaps[hi].unix_time <= gap:
		hi += 1
	if lo == range_lo and hi == range_hi:
		return
	range_lo = lo
	range_hi = hi
	_unprepare()


func set_playing(on: bool) -> void:
	if on and not _range_chosen:
		_auto_range()
	if on and range_indices().size() < 2:
		on = false
	playing = on
	if on:
		var idx := range_indices()
		var t_lo := library.snapshots[idx[0]].unix_time
		var t_hi := library.snapshots[idx[-1]].unix_time
		var cur := current_snapshot()
		play_time = cur.unix_time if cur != null and cur.unix_time >= t_lo and cur.unix_time < t_hi else t_lo
		if not prepared and not preparing:
			prepare_range()
	playing_changed.emit(playing)


func _process(delta: float) -> void:
	if playing and prepared:
		_advance_playback(delta)
	# The sky turns with the Sun (snapshot changes, playback, the user moving it).
	var to_icrs := sun.sky_basis()
	_sky_mat.set_shader_parameter("world_to_icrs", to_icrs)
	var cam := get_viewport().get_camera_3d()
	if cam != null:
		stars.place(to_icrs.transposed(), cam.global_position)
		sky_dome.global_position = cam.global_position
	if _args.has("stats"):
		_stats_clock += delta
		if _stats_clock >= 1.0:
			_stats_clock = 0.0
			# fps is capped by vsync; the measured render times show the real cost.
			var vp := get_viewport().get_viewport_rid()
			RenderingServer.viewport_set_measure_render_time(vp, true)
			print("[stats] t=%.1fs fps=%d cpu=%.2fms gpu=%.2fms prepared=%s %d/%d playing=%s play_time=%s" % [
				Time.get_ticks_msec() / 1000.0, Engine.get_frames_per_second(),
				RenderingServer.viewport_get_measured_render_time_cpu(vp),
				RenderingServer.viewport_get_measured_render_time_gpu(vp), prepared,
				prepare_done, prepare_total, playing,
				Time.get_datetime_string_from_unix_time(int(play_time))])
	if _args.has("screenshot") and _screenshot_frames < 0 and sun.snapshot != null:
		_screenshot_frames = int(_args.get("frames", "40"))
	if _screenshot_frames > 0:
		_screenshot_frames -= 1
		if _screenshot_frames == 0:
			_save_screenshot()


func _advance_playback(delta: float) -> void:
	var idx := range_indices()
	if idx.size() < 2:
		return
	var t_lo := library.snapshots[idx[0]].unix_time
	var t_hi := library.snapshots[idx[-1]].unix_time
	if _loop_hold > 0.0:
		_loop_hold -= delta             # turning back to the start of the loop
		return
	play_time += delta * play_rate * 86400.0
	if play_time >= t_hi:
		# Loop: turn smoothly back to the first snapshot, then continue.
		play_time = t_lo
		_loop_hold = sun.transition_time
		sun.show_snapshot(library.snapshots[idx[0]])
		current_index = idx[0]
		current_changed.emit(current_index)
		return
	# Bracketing snapshots a <= play_time < b.
	var k := 0
	while k < idx.size() - 2 and library.snapshots[idx[k + 1]].unix_time <= play_time:
		k += 1
	var a := library.snapshots[idx[k]]
	var b := library.snapshots[idx[k + 1]]
	if b.unix_time - a.unix_time > MAX_PLAY_GAP_DAYS * 86400.0:
		# A long gap: jump to the next snapshot with a short transition.
		play_time = b.unix_time
		_loop_hold = sun.transition_time
		sun.show_snapshot(b)
		current_index = idx[k + 1]
		current_changed.emit(current_index)
		return
	var f := (play_time - a.unix_time) / maxf(b.unix_time - a.unix_time, 1.0)
	sun.show_blend(a, b, f)
	var nearest := idx[k] if f < 0.5 else idx[k + 1]
	if nearest != current_index:
		current_index = nearest
		current_changed.emit(current_index)
	play_time_changed.emit(play_time)


func _on_snapshot_loaded(s: Snapshot) -> void:
	if _prepare_ids.has(s.id):
		sun.prebuild(s)               # part of the playback range
	if playing or s != current_snapshot():
		return          # a prefetch finished; it will be used later
	sun.show_snapshot(s)
	library.prefetch((current_index + 1) % library.snapshots.size())


func _apply_view_args() -> void:
	if _args.get("style", "") == "science":
		sun.set_style(SunSystem.Style.SCIENCE)
	var q := _saved_quality()
	if _args.has("quality"):
		q = SunSystem.Quality.PERFORMANCE if _args["quality"] == "performance" else SunSystem.Quality.POWERFUL
	if q != sun.quality:
		sun.set_quality(q)
	set_sky_map(_args.get("sky", "map" if _default_sky_map(q) else "simple") == "map")
	if _args.has("no-planets"):
		sun.set_planets(false)
	if _args.has("no-sky-names"):
		sun.set_sky_names(false)
	if _args.has("no-animate"):
		sun.set_animate(false)
	if _args.has("no-corona"):
		sun.set_corona(false)
	if _args.has("no-sheet"):
		sun.set_current_sheet(false)
	if _args.has("no-clouds"):
		sun.set_clouds(false)
	if _args.has("no-depth"):
		sun.show_depth = false
	if _args.has("synthetic"):
		sun.set_show_synthetic(true)
	if _args.has("regions"):
		sun.set_show_regions(true)
	if _args.has("picture"):
		for pair in str(_args["picture"]).split(",", false):
			var kv := pair.split(":")
			if kv.size() == 2 and sun.picture.RANGES.has(kv[0]):
				sun.picture.set_value(kv[0], float(kv[1]))
		sun.apply_picture()
	if _args.has("layer"):
		sun.set_surface_layer(_args["layer"])
	if _args.has("source-surface") or _args.has("hcs-only"):
		sun.set_source_surface(true, 0.25, _args.has("hcs-only"))
	if _args.has("grid"):
		sun.set_graticule(true)
	if _args.has("age"):
		sun.show_age = true
	if _args.has("no-lines"):
		sun.field_lines.visible = false
	for pair in str(_args.get("seeds", "")).split(";", false):
		var ll := pair.split_floats(",")
		if ll.size() == 2:
			var lon := deg_to_rad(ll[0])
			var lat := deg_to_rad(ll[1])
			sun.add_seed(Vector3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat)))


func _on_library_changed() -> void:
	var cur := current_snapshot()
	if cur != null:
		current_index = library.snapshots.find(cur)
	current_changed.emit(current_index)


func _on_snapshot_built(dir: String) -> void:
	library.rescan()
	var s := Snapshot.from_dir(dir)
	if s != null:
		select_snapshot(library.index_of_id(s.id))


# ------------------------------------------------------------------ misc

## Post-processing per style. Explore: HDR bloom and AgX tone mapping, which
## rolls bright, saturated colours off gracefully towards white instead of
## bleaching them (ACES turns the orange Sun yellow-white at the top), so
## active regions keep their colour and structure. The bloom mixes a little of
## a wide, soft blur into the picture (energy-conserving, like the scatter of
## light in an eye or a lens) rather than adding a halo on top. Science shows
## colour tables exactly (linear, no bloom). Glow is costly on standalone
## headsets, so Performance turns it down. The user's Picture settings scale
## exposure, glow and colour strength.
func _apply_environment() -> void:
	var explore := sun.style == SunSystem.Style.EXPLORE
	var powerful := sun.quality == SunSystem.Quality.POWERFUL
	var pic := sun.picture
	environment.glow_enabled = explore and pic.value("glow") > 0.0
	environment.glow_blend_mode = Environment.GLOW_BLEND_MODE_MIX
	environment.glow_mix = (0.14 if powerful else 0.09) * pic.value("glow")
	environment.glow_intensity = 1.0
	environment.glow_strength = 1.0
	environment.glow_bloom = 0.0
	environment.glow_hdr_threshold = 0.8
	environment.glow_hdr_scale = 2.0
	environment.glow_normalized = true
	for i in 7:
		environment.set_glow_level(i, [0.0, 0.25, 0.55, 0.9, 1.0, 0.8 if powerful else 0.0, 0.5 if powerful else 0.0][i])
	environment.tonemap_mode = Environment.TONE_MAPPER_AGX if explore else Environment.TONE_MAPPER_LINEAR
	environment.tonemap_agx_white = 10.0
	environment.tonemap_agx_contrast = 1.65
	environment.tonemap_exposure = pic.value("brightness") * (1.55 if explore else 1.0)
	# Colour strength only in Explore: Science shows its colour tables unchanged.
	# AgX desaturates towards white more than ACES; Explore gives a little back.
	environment.adjustment_enabled = explore
	environment.adjustment_saturation = pic.value("saturation") * (1.5 if explore else 1.0)
	_sky_mat.set_shader_parameter("brightness", pic.value("sky"))
	stars.set_brightness(pic.value("sky"))
	# In VR the render resolution is the one the OpenXR runtime asks for (set
	# it in the Meta Quest Link app / SteamVR). Scaling it here (scaling_3d_scale)
	# or foveated shading (VRS_XR) left a headset black over Quest Link in
	# Godot 4.7, so neither is used.
	get_viewport().msaa_3d = Viewport.MSAA_4X if powerful else Viewport.MSAA_2X
	view_changed.emit()


func set_style(s: SunSystem.Style) -> void:
	sun.set_style(s)


## The choice is remembered. On a standalone headset Performance also
## switches to the procedural sky (the star map is a 22 MB texture); on a
## PC the map stays, as it is much cheaper to draw than the procedural sky.
func set_quality(q: SunSystem.Quality) -> void:
	sun.set_quality(q)
	set_sky_map(_default_sky_map(q))
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS)
	cfg.set_value("app", "quality", int(q))
	cfg.save(SETTINGS)


## The quality chosen last time; on the first run, Performance on integrated
## graphics (thin laptops, handhelds), Powerful otherwise.
func _saved_quality() -> SunSystem.Quality:
	var cfg := ConfigFile.new()
	if cfg.load(SETTINGS) == OK and cfg.has_section_key("app", "quality"):
		return SunSystem.Quality.PERFORMANCE if int(cfg.get_value("app", "quality")) == SunSystem.Quality.PERFORMANCE else SunSystem.Quality.POWERFUL
	if RenderingServer.get_video_adapter_type() == RenderingDevice.DEVICE_TYPE_INTEGRATED_GPU:
		print("Integrated graphics: starting on Performance quality")
		return SunSystem.Quality.PERFORMANCE
	return SunSystem.Quality.POWERFUL


## The star map unless on Performance on a standalone headset (memory there
## is short; on a PC the map costs less GPU time than the procedural sky).
func _default_sky_map(q: SunSystem.Quality) -> bool:
	return q == SunSystem.Quality.POWERFUL or not OS.has_feature("mobile")


## The real star map or the procedural sky. The map is loaded only when shown
## and released when not.
func set_sky_map(on: bool) -> void:
	sky_map = on and ResourceLoader.exists(SKY_MAP)
	_sky_mat.set_shader_parameter("star_map", load(SKY_MAP) if sky_map else null)
	_sky_mat.set_shader_parameter("mode", 0 if sky_map else 1)
	view_changed.emit()


## The sky as a big sphere seen from inside, following the camera (see sky.gdshader
## for why not an environment sky). Drawn first, behind everything.
func _build_sky_dome() -> void:
	_sky_mat = ShaderMaterial.new()
	_sky_mat.shader = SKY_SHADER
	_sky_mat.render_priority = -100
	var sphere := SphereMesh.new()
	sphere.radius = SKY_DISTANCE
	sphere.height = SKY_DISTANCE * 2.0
	sphere.radial_segments = 64
	sphere.rings = 32
	sky_dome = MeshInstance3D.new()
	sky_dome.name = "SkyDome"
	sky_dome.mesh = sphere
	sky_dome.material_override = _sky_mat
	sky_dome.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	sky_dome.top_level = true
	sky_dome.custom_aabb = AABB(Vector3.ONE * -1e5, Vector3.ONE * 2e5)
	add_child(sky_dome)


func reset_sun() -> void:
	if in_vr():
		sun.transform = SUN_HOME_XR.scaled_local(Vector3.ONE * XR_METRES_PER_RSUN)
	else:
		sun.transform = SUN_HOME.scaled_local(Vector3.ONE * sun.metres_per_rsun)


## True with the VR rig (headset, or one of the debugging modes).
func in_vr() -> bool:
	return rig != null and rig.name == "XRRig"


## Turn the Sun smoothly so that a Carrington direction faces the viewer
## (e.g. the filled-in polar cap, which is never visible from Earth's side).
## Unless `centre`, a direction that is already in view is left alone.
func turn_sun_to(carrington_dir: Vector3, centre := false) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null or carrington_dir == Vector3.ZERO:
		return
	# Aim with the shown snapshot's final orientation: a snapshot change is still
	# rotating the Orientation node towards it for a moment.
	var orient := Basis(SunSystem.orientation_for(sun.snapshot)) if sun.snapshot != null else sun.orientation_node.basis
	var from := (sun.global_basis * orient * sun.carrington.basis * carrington_dir).normalized()
	var to := (cam.global_position - sun.global_position).normalized()
	if from.dot(to) > (0.9999 if centre else 0.7):
		return                          # already in view
	var turn := Quaternion(cam.global_basis.y, PI) if from.dot(to) < -0.999 else Quaternion(from, to)
	var start := sun.global_transform
	if _sun_turn != null:
		_sun_turn.kill()
	_sun_turn = create_tween().set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_sun_turn.tween_method(func(f: float) -> void:
		sun.global_transform = Transform3D(Basis(Quaternion.IDENTITY.slerp(turn, f)) * start.basis, start.origin),
		0.0, 1.0, 1.2)

var _sun_turn: Tween


## Called by rigs with the current pointer ray so the panel can show data
## values under the pointer.
func update_hover(origin: Vector3, direction: Vector3) -> Dictionary:
	var hit := sun.pick(origin, direction)
	hover_changed.emit(sun.probe(hit))
	return hit


func _save_screenshot() -> void:
	var img := get_viewport().get_texture().get_image()
	if get_viewport().use_xr and XRServer.primary_interface != null and XRServer.primary_interface.get_view_count() == 2:
		# Multiview: the viewport texture is an array, one layer per eye. Save
		# left | right side by side (cross your eyes the other way round: this
		# is the parallel-viewing layout).
		var rid := RenderingServer.viewport_get_texture(get_viewport().get_viewport_rid())
		var left := RenderingServer.texture_2d_layer_get(rid, 0)
		var right := RenderingServer.texture_2d_layer_get(rid, 1)
		if left != null and right != null:
			img = Image.create_empty(left.get_width() * 2, left.get_height(), false, left.get_format())
			img.blit_rect(left, Rect2i(Vector2i.ZERO, left.get_size()), Vector2i.ZERO)
			img.blit_rect(right, Rect2i(Vector2i.ZERO, right.get_size()), Vector2i(left.get_width(), 0))
	var path: String = _args["screenshot"]
	img.save_png(path)
	print("Saved screenshot to ", path)
	get_tree().quit()
