// Planet orbits as thin lines. The viewer stands inside the inner orbits,
// so a line can pass right in front of the eyes: fade lines that come
// close to the camera. In the fragment shader VERTEX is the position in view
// space (camera at the origin, unit metres), so its length is the distance.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled;

uniform float near_fade = 1.2;                   // metres: fully faded at a third of this

void fragment() {
	ALBEDO = COLOR.rgb;
	ALPHA = COLOR.a * smoothstep(near_fade / 3.0, near_fade, length(VERTEX));
}
