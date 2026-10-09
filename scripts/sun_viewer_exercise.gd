extends Node3D
## Workbook C4: keyboard toggles on the root node.
## 1 = closed lines, 2 = open lines, 3 = source surface, 4 = next surface map.

@export var field_lines: MeshInstance3D
@export var source_surface: MeshInstance3D
@export var sun: MeshInstance3D
@export var surface_maps: Array[Texture2D] = []

func _unhandled_input(event: InputEvent) -> void:
	# TODO C4: react to key presses (InputEventKey, event.pressed and not event.echo),
	#          using match on event.physical_keycode. For 1/2 flip the flag on field_lines and call
	#          field_lines.rebuild(); for 3 toggle source_surface.visible; for 4 set the shader
	#          parameter "surface_map" of the Sun's ShaderMaterial to the next texture.
	pass
