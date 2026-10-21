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

vec3 hash33(vec3 p) {
	p = vec3(dot(p, vec3(127.1, 311.7, 74.7)), dot(p, vec3(269.5, 183.3, 246.1)), dot(p, vec3(113.5, 271.9, 124.6)));
	return -1.0 + 2.0 * fract(sin(p) * 43758.5453123);
}

float gnoise(vec3 x) {
	vec3 i = floor(x);
	vec3 f = fract(x);
	vec3 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(dot(hash33(i), f), dot(hash33(i + vec3(1, 0, 0)), f - vec3(1, 0, 0)), u.x),
	               mix(dot(hash33(i + vec3(0, 1, 0)), f - vec3(0, 1, 0)), dot(hash33(i + vec3(1, 1, 0)), f - vec3(1, 1, 0)), u.x), u.y),
	           mix(mix(dot(hash33(i + vec3(0, 0, 1)), f - vec3(0, 0, 1)), dot(hash33(i + vec3(1, 0, 1)), f - vec3(1, 0, 1)), u.x),
	               mix(dot(hash33(i + vec3(0, 1, 1)), f - vec3(0, 1, 1)), dot(hash33(i + vec3(1, 1, 1)), f - vec3(1, 1, 1)), u.x), u.y), u.z);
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
	ALBEDO = color * intensity * grazing * clamp(n, 0.0, 1.5);
}
