// Faint circular floor grid: gives the VR user a ground reference in "space".
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled;

uniform vec3 line_color : source_color = vec3(0.35, 0.5, 0.75);
uniform float spacing = 0.5;
uniform float radius = 4.0;

varying vec3 world_pos;

void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 g = world_pos.xz / spacing;
	vec2 d = abs(fract(g + 0.5) - 0.5) / fwidth(g);
	float line = 1.0 - clamp(min(d.x, d.y) - 0.5, 0.0, 1.0);
	float fade = 1.0 - smoothstep(radius * 0.4, radius, length(world_pos.xz));
	ALBEDO = line_color;
	ALPHA = line * fade * 0.35;
}
