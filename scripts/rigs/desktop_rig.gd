extends Node3D
## Desktop fallback rig (no headset): orbit camera + 2-D panel overlay.
##
##   right-drag   orbit around the Sun        wheel          zoom
##   middle-drag  pan                         left-click     trace a field line
##   Space        play / pause                Left / Right   previous / next snapshot
##   Tab          hide / show the panel       R              reset view

var app: SunViewerApp
var camera: Camera3D
var panel: ControlPanel
var _layer: CanvasLayer

var _yaw := 0.0
var _pitch := deg_to_rad(10.0)
var _distance := 1.7
var _pan := Vector3.ZERO


func _init(app_: SunViewerApp) -> void:
	app = app_
	name = "DesktopRig"


func _ready() -> void:
	# --camera=yaw,pitch,distance (degrees, degrees, metres) for reproducible figures.
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--camera="):
			var v := a.trim_prefix("--camera=").split_floats(",")
			if v.size() == 3:
				_yaw = deg_to_rad(v[0])
				_pitch = deg_to_rad(v[1])
				_distance = v[2]
	camera = Camera3D.new()
	camera.near = 0.005
	camera.fov = 60
	add_child(camera)
	camera.make_current()

	_layer = CanvasLayer.new()
	add_child(_layer)
	panel = ControlPanel.new()
	_layer.add_child(panel)
	panel.setup(app)
	_place_panel()
	get_viewport().size_changed.connect(_place_panel)
	if "--no-panel" in OS.get_cmdline_user_args():
		panel.visible = false          # clean figures


func _place_panel() -> void:
	# Docked at the right edge, scaled down to fit small windows.
	var vp := get_viewport().get_visible_rect().size
	var s := minf(0.85, (vp.y - 20.0) / ControlPanel.PANEL_SIZE.y)
	panel.scale = Vector2.ONE * s
	panel.position = Vector2(vp.x - ControlPanel.PANEL_SIZE.x * s - 10.0, 10.0)


func _process(_delta: float) -> void:
	var target := app.sun.global_position + _pan
	var offset := Vector3(sin(_yaw) * cos(_pitch), sin(_pitch), cos(_yaw) * cos(_pitch)) * _distance
	camera.global_transform = Transform3D(Basis.looking_at(-offset), target + offset)
	# Shift the view so the Sun is centred in the part of the window not covered by the panel.
	var vp := get_viewport().get_visible_rect().size
	var covered := panel.get_global_rect().size.x / vp.x if panel.visible else 0.0
	camera.h_offset = _distance * tan(deg_to_rad(camera.fov) * 0.5) * (vp.x / vp.y) * covered
	var mouse := get_viewport().get_mouse_position()
	if not panel.get_global_rect().has_point(mouse) or not panel.visible:
		app.update_hover(camera.project_ray_origin(mouse), camera.project_ray_normal(mouse))


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		if event.button_mask & MOUSE_BUTTON_MASK_RIGHT:
			_yaw -= event.relative.x * 0.006
			_pitch = clampf(_pitch + event.relative.y * 0.006, -1.5, 1.5)
		elif event.button_mask & MOUSE_BUTTON_MASK_MIDDLE:
			var k := _distance * 0.0015
			_pan += (-camera.global_basis.x * event.relative.x + camera.global_basis.y * event.relative.y) * k
	elif event is InputEventMouseButton and event.pressed:
		match event.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				_distance = maxf(_distance * 0.9, 0.05)
			MOUSE_BUTTON_WHEEL_DOWN:
				_distance = minf(_distance * 1.1, 20.0)
			MOUSE_BUTTON_LEFT:
				var hit := app.sun.pick(camera.project_ray_origin(event.position),
						camera.project_ray_normal(event.position))
				if not hit.is_empty():
					app.sun.add_seed(hit["carrington"])
	elif event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_SPACE:
				app.set_playing(not app.playing)
			KEY_LEFT:
				app.step(-1)
			KEY_RIGHT:
				app.step(1)
			KEY_TAB:
				panel.visible = not panel.visible
			KEY_R:
				_yaw = 0.0
				_pitch = deg_to_rad(10.0)
				_distance = 1.7
				_pan = Vector3.ZERO
				app.reset_sun()
