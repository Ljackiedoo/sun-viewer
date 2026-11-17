// A thin glowing layer just above the surface (Explore style). Only visible
// towards the limb (where we look through it at a grazing angle), it gives
// the Sun a soft, flickering edge instead of a hard cut-out, like the
// chromosphere and its spicules seen at the solar limb.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_back, fog_disabled;

uniform vec3 color : source_color = vec3(1.0, 0.42, 0.12);
uniform float intensity = 1.6;
uniform bool animate = true;

varying vec3 model_pos;

#include "res://shaders/noise.gdshaderinc"


// A NaN or infinity in one pixel would be smeared over the whole screen by
// the bloom (some GPUs produce them where others do not): never output one.
vec3 safe_color(vec3 c) {
	return all(lessThan(abs(c), vec3(1e4))) ? c : vec3(0.0);
}

void vertex() {
	model_pos = VERTEX;
}

void fragment() {
	float mu = clamp(abs(dot(normalize(NORMAL), normalize(VIEW))), 0.0, 1.0);
	float grazing = pow(1.0 - mu, 3.0);
	float t = animate ? TIME * 0.4 : 0.0;
	vec3 p = normalize(model_pos);
	float n = 0.5 + 0.5 * gnoise(p * 160.0 + vec3(0.0, 0.0, t)) + 0.35 * gnoise(p * 420.0 - vec3(t * 1.7));
	ALBEDO = safe_color(color * intensity * grazing * clamp(n, 0.0, 1.5));
}
