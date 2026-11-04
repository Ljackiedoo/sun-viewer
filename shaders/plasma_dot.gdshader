// How a plasma particle looks (draw pass of plasma_flow.gd): a soft glowing
// dot facing the viewer, never smaller than ~1.5 pixels (smaller would
// flicker in VR as the head moves). Additive: overlapping dots add up.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled, skip_vertex_transform;

uniform float size = 0.012;               // R_sun, diameter
uniform float min_pixels = 1.6;
uniform float intensity = 1.0;

varying vec2 corner;
varying vec4 tint;


// A NaN or infinity in one pixel would be smeared over the whole screen by
// the bloom (some GPUs produce them where others do not): never output one.
vec3 safe_color(vec3 c) {
	return all(lessThan(abs(c), vec3(1e4))) ? c : vec3(0.0);
}

void vertex() {
	// Centre of the particle in view space; the quad is spread out in view
	// space, so it always faces the eye.
	vec3 c = (MODELVIEW_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	float metres_per_rsun = length((MODEL_MATRIX * vec4(1.0, 0.0, 0.0, 0.0)).xyz);
	float px = 2.0 * abs(c.z) / (PROJECTION_MATRIX[1][1] * VIEWPORT_SIZE.y);
	float w = max(size * metres_per_rsun, px * min_pixels);
	// Dimmer when it had to be enlarged: the same light spread over more pixels.
	float dim = size * metres_per_rsun / w;
	VERTEX = c + vec3(VERTEX.xy * w, 0.0);
	corner = UV * 2.0 - 1.0;
	tint = COLOR * dim * dim;
}

void fragment() {
	float r2 = dot(corner, corner);
	float near = smoothstep(0.1, 0.4, length(VERTEX));
	ALBEDO = safe_color(tint.rgb * tint.a * exp(-r2 * 4.0) * intensity * near);
}
