extends XROrigin3D
## VR rig (OpenXR, PC VR): two laser-pointer controllers.
##
##   trigger            click panel / trace a field line where you point at the Sun
##   grip (one hand)    grab the Sun: move and rotate it with your hand
##   grip (both hands)  scale + rotate the Sun by pulling hands apart
##   left stick         walk (head-relative)       right stick x: snap turn
##   right stick y      fly up / down (scroll when pointing at the panel)
##   left Y / menu      show / hide the panel (re-appears in front of you)
##
## Action names are those of Godot's default OpenXR action map.

const RAY_DEFAULT_LENGTH := 2.0
const MOVE_SPEED := 1.0           ## m/s
const SNAP_ANGLE := deg_to_rad(30.0)
const MIN_SCALE := 0.02           ## metres per R_sun
const MAX_SCALE := 6.0

var app: SunViewerApp
var camera: XRCamera3D
var panel: WorldPanel
var hands := {}                   # "left"/"right" -> Hand

var _grab_offset := Transform3D()         # one-hand grab: hand -> sun
var _two_hand_start := {}                 # two-hand grab reference state
var _snap_latched := false


class Hand:
	var side: String
	var controller: XRController3D
	var ray: MeshInstance3D
	var dot: MeshInstance3D
	var grip := false
	var trigger := false
	var panel_hit := {}
	var sun_hit := {}


func _init(app_: SunViewerApp) -> void:
	app = app_
	name = "XRRig"


func _ready() -> void:
	camera = XRCamera3D.new()
	camera.near = 0.02
	add_child(camera)
	if not get_viewport().use_xr:
		camera.position = Vector3(0, 1.6, 0)    # no tracking (debug run): stand at eye height
	for side in ["left", "right"]:
		hands[side] = _make_hand(side)
	panel = WorldPanel.new(app)
	add_child(panel)
	panel.position = Vector3(-0.5, 1.2, -0.55)
	panel.rotation = Vector3(deg_to_rad(-10), deg_to_rad(35), 0)
	for a in OS.get_cmdline_user_args():
		if a == "--no-panel":
			panel.visible = false          # clean figures
		elif a.begins_with("--xr-origin="):
			var v := a.trim_prefix("--xr-origin=").split_floats(",")
			if v.size() == 3:
				position = Vector3(v[0], v[1], v[2])   # debugging: stand somewhere else


func _make_hand(side: String) -> Hand:
	var h := Hand.new()
	h.side = side
	h.controller = XRController3D.new()
	h.controller.tracker = side + "_hand"
	h.controller.name = side.capitalize() + "Hand"
	add_child(h.controller)

	var body := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(0.03, 0.03, 0.1)
	body.mesh = box
	body.position = Vector3(0, 0, 0.03)
	body.material_override = _unshaded(Color(0.3, 0.32, 0.38))
	h.controller.add_child(body)

	h.ray = MeshInstance3D.new()
	var ray_mesh := BoxMesh.new()
	ray_mesh.size = Vector3(0.002, 0.002, 1.0)
	h.ray.mesh = ray_mesh
	h.ray.material_override = _unshaded(Color(1.0, 0.85, 0.4, 0.6), true)
	h.controller.add_child(h.ray)

	h.dot = MeshInstance3D.new()
	var s := SphereMesh.new()
	s.radius = 0.006
	s.height = 0.012
	h.dot.mesh = s
	h.dot.material_override = _unshaded(Color(1.0, 0.95, 0.5))
	h.dot.top_level = true
	h.controller.add_child(h.dot)

	h.controller.button_pressed.connect(_on_button.bind(h, true))
	h.controller.button_released.connect(_on_button.bind(h, false))
	return h


# ------------------------------------------------------------------ per frame

func _process(delta: float) -> void:
	for h: Hand in hands.values():
		_update_pointer(h)
	# Data read-out follows the right hand, or the left one if only it points at the Sun.
	var reader: Hand = hands["right"]
	if reader.sun_hit.is_empty() and not hands["left"].sun_hit.is_empty():
		reader = hands["left"]
	app.update_hover(reader.controller.global_position, -reader.controller.global_basis.z)
	_update_grab()
	_update_locomotion(delta)
	# The floor patch stays under the user's feet.
	var feet := camera.global_position
	app.floor_grid.global_position = Vector3(feet.x, global_position.y, feet.z)


func _update_pointer(h: Hand) -> void:
	var origin := h.controller.global_position
	var dir := -h.controller.global_basis.z
	h.panel_hit = panel.intersect(origin, dir)
	h.sun_hit = app.sun.pick(origin, dir)
	var length := RAY_DEFAULT_LENGTH
	var panel_first: bool = not h.panel_hit.is_empty() and \
			(h.sun_hit.is_empty() or h.panel_hit["distance"] < h.sun_hit["distance"])
	if panel_first:
		h.sun_hit = {}
		length = h.panel_hit["distance"]
		panel.pointer_move(h.panel_hit["pixel"])
	else:
		h.panel_hit = {}
		if not h.sun_hit.is_empty():
			length = h.sun_hit["distance"]
	h.ray.scale = Vector3(1, 1, length)
	h.ray.position = Vector3(0, 0, -length * 0.5)
	h.dot.visible = not (h.panel_hit.is_empty() and h.sun_hit.is_empty())
	h.dot.global_position = origin + dir * length


func _on_button(button: String, h: Hand, pressed: bool) -> void:
	match button:
		"trigger_click":
			h.trigger = pressed
			if not h.panel_hit.is_empty():
				panel.pointer_button(h.panel_hit["pixel"], pressed)
			elif pressed and not h.sun_hit.is_empty():
				app.sun.add_seed(h.sun_hit["carrington"])
				_buzz(h, 0.5, 0.06)
			elif not pressed:
				panel.pointer_button(Vector2(-1, -1), false)   # release outside the panel
		"grip_click":
			h.grip = pressed
			_begin_grab()
			if pressed:
				_buzz(h, 0.3, 0.04)
		"by_button", "menu_button":
			if pressed and h.side == "left":
				_toggle_panel()


# ------------------------------------------------------------------ grabbing

func _begin_grab() -> void:
	var l: Hand = hands["left"]
	var r: Hand = hands["right"]
	_two_hand_start = {}
	if l.grip and r.grip:
		_two_hand_start = {
			"l": l.controller.global_position, "r": r.controller.global_position,
			"sun": app.sun.global_transform,
		}
	elif l.grip or r.grip:
		var h: Hand = l if l.grip else r
		_grab_offset = h.controller.global_transform.affine_inverse() * app.sun.global_transform


func _update_grab() -> void:
	var l: Hand = hands["left"]
	var r: Hand = hands["right"]
	if not _two_hand_start.is_empty():
		var d0: Vector3 = _two_hand_start["r"] - _two_hand_start["l"]
		var d1 := r.controller.global_position - l.controller.global_position
		var mid0: Vector3 = (_two_hand_start["r"] + _two_hand_start["l"]) * 0.5
		var mid1 := (r.controller.global_position + l.controller.global_position) * 0.5
		var start: Transform3D = _two_hand_start["sun"]
		var s := d1.length() / maxf(d0.length(), 1e-3)
		var start_scale := start.basis.get_scale().x
		s = clampf(start_scale * s, MIN_SCALE, MAX_SCALE) / start_scale
		var rot := Quaternion(d0.normalized(), d1.normalized())
		var new_basis := (Basis(rot) * start.basis).scaled(Vector3.ONE * s)
		app.sun.global_transform = Transform3D(new_basis, mid1 + Basis(rot) * (start.origin - mid0) * s)
	elif l.grip or r.grip:
		var h: Hand = l if l.grip else r
		app.sun.global_transform = h.controller.global_transform * _grab_offset


# ------------------------------------------------------------------ locomotion

func _update_locomotion(delta: float) -> void:
	var l: Hand = hands["left"]
	var r: Hand = hands["right"]
	var move := l.controller.get_vector2("primary")
	if move.length() > 0.15:
		var fwd := -camera.global_basis.z
		fwd.y = 0
		var right := camera.global_basis.x
		right.y = 0
		position += (right.normalized() * move.x + fwd.normalized() * move.y) * MOVE_SPEED * delta

	var stick := r.controller.get_vector2("primary")
	if absf(stick.x) > 0.7 and not _snap_latched:
		_snap_latched = true
		_rotate_around_head(-signf(stick.x) * SNAP_ANGLE)
	elif absf(stick.x) < 0.3:
		_snap_latched = false
	if absf(stick.y) > 0.2:
		if not r.panel_hit.is_empty():
			panel.pointer_scroll(r.panel_hit["pixel"], stick.y * delta * 8.0)
		else:
			position.y += stick.y * MOVE_SPEED * delta


func _rotate_around_head(angle: float) -> void:
	var head := camera.global_position
	var t := global_transform
	t.origin -= head
	t = t.rotated(Vector3.UP, angle)
	t.origin += head
	global_transform = t


func _toggle_panel() -> void:
	panel.visible = not panel.visible
	if panel.visible:
		# Re-appear 0.6 m in front of the head, slightly below eye level, facing the user.
		var fwd := -camera.global_basis.z
		fwd.y = 0
		fwd = fwd.normalized()
		var pos := camera.global_position + fwd * 0.6 + Vector3(0, -0.2, 0)
		panel.global_transform = Transform3D(Basis.looking_at(fwd), pos)


## A short vibration: you feel the Sun when you grab it or trace a line.
func _buzz(h: Hand, amplitude: float, seconds: float) -> void:
	h.controller.trigger_haptic_pulse("haptic", 0.0, amplitude, seconds, 0.0)


static func _unshaded(color: Color, transparent := false) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = color
	if transparent:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	return m
