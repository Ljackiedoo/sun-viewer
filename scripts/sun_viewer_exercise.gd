extends Node3D
## Workbook C4: keyboard toggles on the root node.
## 1 = closed lines, 2 = open lines, 3 = source surface, 4 = next surface map.

@export var field_lines: MeshInstance3D
@export var source_surface: MeshInstance3D
@export var sun: MeshInstance3D
@export var surface_maps: Array[Texture2D] = []

var _map_index := 0

func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	match event.physical_keycode:
		KEY_1:
			field_lines.show_closed = not field_lines.show_closed
			field_lines.rebuild()
		KEY_2:
			field_lines.show_open = not field_lines.show_open
			field_lines.rebuild()
		KEY_3:
			source_surface.visible = not source_surface.visible
		KEY_4:
			if surface_maps.is_empty():
				return
			_map_index = (_map_index + 1) % surface_maps.size()
			(sun.material_override as ShaderMaterial).set_shader_parameter("surface_map", surface_maps[_map_index])
