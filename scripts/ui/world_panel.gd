class_name WorldPanel
extends Node3D
## A ControlPanel rendered into a SubViewport and shown on a quad in 3-D.
## Laser pointers call intersect() and then forward mouse events, so the
## regular Godot GUI works unchanged in VR.

const WIDTH_M := 0.5          ## physical width of the panel in metres

var viewport: SubViewport
var panel: ControlPanel
var _quad_size: Vector2
var _pressed := false
var _last_pixel := Vector2.ZERO


func _init(app: SunViewerApp) -> void:
	viewport = SubViewport.new()
	viewport.size = ControlPanel.PANEL_SIZE
	viewport.transparent_bg = true
	viewport.gui_embed_subwindows = true
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(viewport)
	panel = ControlPanel.new()
	viewport.add_child(panel)
	panel.setup(app)

	var px := Vector2(ControlPanel.PANEL_SIZE)
	_quad_size = Vector2(WIDTH_M, WIDTH_M * px.y / px.x)
	var quad := MeshInstance3D.new()
	var mesh := QuadMesh.new()
	mesh.size = _quad_size
	quad.mesh = mesh
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR
	mat.albedo_texture = viewport.get_texture()
	quad.material_override = mat
	add_child(quad)


## Ray test against the panel quad. Returns {} or {distance, world, pixel}.
func intersect(origin: Vector3, direction: Vector3) -> Dictionary:
	if not is_visible_in_tree():
		return {}
	var inv := global_transform.affine_inverse()
	var o := inv * origin
	var d := inv.basis * direction
	if absf(d.z) < 1e-6:
		return {}
	var t := -o.z / d.z
	if t < 0.0:
		return {}
	var p := o + d * t
	if absf(p.x) > _quad_size.x * 0.5 or absf(p.y) > _quad_size.y * 0.5:
		return {}
	var world := global_transform * p
	var pixel := Vector2((p.x / _quad_size.x + 0.5) * viewport.size.x,
			(0.5 - p.y / _quad_size.y) * viewport.size.y)
	return {"distance": origin.distance_to(world), "world": world, "pixel": pixel}


func pointer_move(pixel: Vector2) -> void:
	var ev := InputEventMouseMotion.new()
	ev.position = pixel
	ev.global_position = pixel
	ev.relative = pixel - _last_pixel
	ev.button_mask = MOUSE_BUTTON_MASK_LEFT if _pressed else 0
	_last_pixel = pixel
	viewport.push_input(ev)


func pointer_button(pixel: Vector2, pressed: bool) -> void:
	_pressed = pressed
	_send_button(pixel, MOUSE_BUTTON_LEFT, pressed)


## Positive amount scrolls up.
func pointer_scroll(pixel: Vector2, amount: float) -> void:
	var b := MOUSE_BUTTON_WHEEL_UP if amount > 0 else MOUSE_BUTTON_WHEEL_DOWN
	_send_button(pixel, b, true, absf(amount))
	_send_button(pixel, b, false, absf(amount))


func _send_button(pixel: Vector2, button: MouseButton, pressed: bool, factor := 1.0) -> void:
	var ev := InputEventMouseButton.new()
	ev.position = pixel
	ev.global_position = pixel
	ev.button_index = button
	ev.pressed = pressed
	ev.factor = factor
	ev.button_mask = MOUSE_BUTTON_MASK_LEFT if _pressed else 0
	viewport.push_input(ev)
