class_name SunViewerApp
extends Node3D
## Application glue: owns the snapshot library, time playback and the data
## pipeline, and picks the VR or desktop rig at startup.
##
## Command line (after `--`):
##   --desktop               never try OpenXR
##   --xr-rig                use the VR rig even without a headset (debugging)
##   --screenshot=<file>     save a frame once the first snapshot is shown, then quit
##   --snapshot=<id>         start at this snapshot (e.g. 20170906T1200)
## View options, handy for reproducible figures:
##   --layer=<key>           surface layer, e.g. euv_193 or br_surface
##   --source-surface        show the source surface (--hcs-only for just the current sheet)
##   --grid --age            Carrington grid / data-age tint
##   --seeds=lon,lat;...     trace field lines from these Carrington positions (deg)
##   --no-lines              hide the PFSS field lines
##   --style=science         Science style (default: explore)
##   --quality=performance   for standalone headsets / integrated GPUs (default: powerful)
##   --no-animate            no pulses / shimmer / flow
##   --no-corona --no-sheet  hide the corona glow / the current sheet
##   --synthetic             show regions filled by texture synthesis
##   --play                  start time playback
##   --frames=<n>            frames to wait before --screenshot (default 40)

signal current_changed(index: int)
signal playing_changed(playing: bool)
signal hover_changed(info: Dictionary)   ## SunSystem.probe() result, {} when not on the Sun
signal view_changed

const XR_RIG := preload("res://scripts/rigs/xr_rig.gd")
const DESKTOP_RIG := preload("res://scripts/rigs/desktop_rig.gd")

## Where the Sun sits in the room at start / on reset.
const SUN_HOME := Transform3D(Basis.IDENTITY, Vector3(0, 1.35, -1.6))

@onready var sun: SunSystem = $SunSystem
@onready var library: SnapshotLibrary = $SnapshotLibrary
@onready var runner: PipelineRunner = $PipelineRunner
@onready var environment: Environment = $WorldEnvironment.environment
@onready var floor_grid: MeshInstance3D = $Floor

var current_index := -1
var playing := false
var play_interval := 2.0:     ## seconds per snapshot during playback
	set(v):
		play_interval = v
		if sun != null:
			sun.transition_time = minf(1.5, v * 0.85)
var rig: Node3D

var _play_clock := 0.0
var _args := {}
var _screenshot_frames := -1


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		_args[kv[0]] = kv[1] if kv.size() > 1 else ""

	sun.transform = SUN_HOME.scaled_local(Vector3.ONE * sun.metres_per_rsun)
	library.snapshot_loaded.connect(_on_snapshot_loaded)
	library.snapshot_failed.connect(func(s, why): push_warning("Snapshot %s failed: %s" % [s.id, why]))
	library.library_changed.connect(_on_library_changed)
	runner.snapshot_built.connect(_on_snapshot_built)

	sun.transition_time = minf(1.5, play_interval * 0.85)
	sun.settings_changed.connect(_apply_environment)
	_apply_view_args()          # before the rig builds its panel, so the panel shows this state
	rig = _create_rig()
	add_child(rig)
	# The floor grid is a comfort aid in VR; on the desktop it only clutters.
	floor_grid.visible = rig.name == "XRRig"
	_apply_environment()
	if _args.has("play"):
		set_playing.call_deferred(true)

	if library.snapshots.is_empty():
		push_warning("No snapshots found. Build some via the Data tab or python/build_snapshot.py.")
	else:
		var start := library.index_of_id(_args.get("snapshot", ""))
		select_snapshot(start if start >= 0 else library.snapshots.size() - 1)


func _create_rig() -> Node3D:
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
	current_index = clampi(index, 0, library.snapshots.size() - 1)
	current_changed.emit(current_index)
	library.request(current_index)


func step(delta: int) -> void:
	select_snapshot(current_index + delta)


func set_playing(on: bool) -> void:
	playing = on and library.snapshots.size() > 1
	_play_clock = 0.0
	playing_changed.emit(playing)


func current_snapshot() -> Snapshot:
	return library.snapshots[current_index] if current_index >= 0 and current_index < library.snapshots.size() else null


func _process(delta: float) -> void:
	if playing:
		_play_clock += delta
		var next := (current_index + 1) % library.snapshots.size()
		# Only advance once the next frame is in memory, so playback never stalls on I/O.
		if _play_clock >= play_interval and library.is_ready(next):
			_play_clock = 0.0
			select_snapshot(next)
	if _screenshot_frames > 0:
		_screenshot_frames -= 1
		if _screenshot_frames == 0:
			_save_screenshot()


func _on_snapshot_loaded(s: Snapshot) -> void:
	if s != current_snapshot():
		return          # a prefetch finished; it will be used later
	sun.show_snapshot(s)
	library.prefetch((current_index + 1) % library.snapshots.size())
	if _args.has("screenshot") and _screenshot_frames < 0:
		_screenshot_frames = int(_args.get("frames", "40"))


func _apply_view_args() -> void:
	if _args.get("style", "") == "science":
		sun.set_style(SunSystem.Style.SCIENCE)
	if _args.get("quality", "") == "performance":
		sun.set_quality(SunSystem.Quality.PERFORMANCE)
	if _args.has("no-animate"):
		sun.set_animate(false)
	if _args.has("no-corona"):
		sun.set_corona(false)
	if _args.has("no-sheet"):
		sun.set_current_sheet(false)
	if _args.has("synthetic"):
		sun.set_show_synthetic(true)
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

## Post-processing per style: Explore glows (HDR bloom, filmic AgX tone
## mapping); Science shows colour tables exactly (linear, no bloom).
## Glow is costly on standalone headsets, so Performance turns it down.
func _apply_environment() -> void:
	var explore := sun.style == SunSystem.Style.EXPLORE
	var powerful := sun.quality == SunSystem.Quality.POWERFUL
	environment.glow_enabled = explore
	environment.glow_intensity = 0.7 if powerful else 0.5
	environment.glow_strength = 1.0
	environment.glow_bloom = 0.03
	environment.glow_hdr_threshold = 1.0
	environment.glow_blend_mode = Environment.GLOW_BLEND_MODE_SCREEN
	for i in 7:
		environment.set_glow_level(i, [0.0, 0.6, 1.0, 1.0, 0.8, 0.6 if powerful else 0.0, 0.0][i])
	environment.tonemap_mode = Environment.TONE_MAPPER_ACES if explore else Environment.TONE_MAPPER_LINEAR
	environment.tonemap_exposure = 1.0
	get_viewport().msaa_3d = Viewport.MSAA_4X if powerful else Viewport.MSAA_2X
	view_changed.emit()


func set_style(s: SunSystem.Style) -> void:
	sun.set_style(s)


func set_quality(q: SunSystem.Quality) -> void:
	sun.set_quality(q)


func reset_sun() -> void:
	sun.transform = SUN_HOME.scaled_local(Vector3.ONE * sun.metres_per_rsun)


## Called by rigs with the current pointer ray so the panel can show data
## values under the pointer.
func update_hover(origin: Vector3, direction: Vector3) -> Dictionary:
	var hit := sun.pick(origin, direction)
	hover_changed.emit(sun.probe(hit))
	return hit


func _save_screenshot() -> void:
	var img := get_viewport().get_texture().get_image()
	var path: String = _args["screenshot"]
	img.save_png(path)
	print("Saved screenshot to ", path)
	get_tree().quit()
