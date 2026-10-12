shader_type spatial;
// Source surface (r = 2.5): a faint additive "glass" shell that only shows where it is seen edge-on.
// unshaded:          no lighting; the colour we write is the colour you see
// blend_add:         add our colour on top of what is behind, so it can only brighten (never hides the Sun or lines)
// depth_draw_never:  don't write depth, so the shell doesn't block anything drawn after it
// cull_disabled:     draw both front and back faces, so the far side of the shell glows too
render_mode unshaded, blend_add, depth_draw_never, cull_disabled;

uniform vec3 rim_color : source_color = vec3(0.4, 0.7, 1.0);
uniform float intensity : hint_range(0.0, 2.0) = 0.6;    // overall brightness of the glow
uniform float sharpness : hint_range(0.5, 8.0) = 3.0;    // higher = glow hugs the outline more tightly

void fragment() {
	// NORMAL and VIEW are both unit vectors in view space. |n . v| is 1 when we look straight
	// through the shell and 0 when we graze it edge-on; abs() makes back faces behave the same as front faces.
	float facing = abs(dot(normalize(NORMAL), normalize(VIEW)));
	float rim = pow(1.0 - facing, sharpness);
	ALBEDO = rim_color * rim * intensity;
}
