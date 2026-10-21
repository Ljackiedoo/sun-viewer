// Cloud layer floating just above the surface (Explore style).
//
// The brightest, hottest structures (171 A in the combined view) are drawn on
// a separate sphere slightly above the surface, as soft semi-transparent
// clouds. Because they really sit higher, they move against the surface below
// when the view changes and cover it, which reads as depth (in stereo in VR),
// and the surface shader darkens the ground under them (their shadows).
// Wispy edges come from slowly drifting, domain-warped noise.
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_back, fog_disabled;

uniform sampler2D cloud_tex : filter_linear, repeat_enable;     // current snapshot
uniform sampler2D cloud_prev : filter_linear, repeat_enable;    // previous snapshot (cross-fade)
uniform float blend = 1.0;
uniform vec2 cloud_range = vec2(10.0, 3000.0);                  // log display range of the source
uniform float threshold = 0.42;                                 // brightness where clouds begin
uniform float softness = 0.35;
uniform float opacity = 0.7;
uniform float intensity = 1.3;
uniform float drift = 0.02;                                     // 0 = static
uniform sampler2D palette : source_color, filter_linear, repeat_disable;

varying vec3 carrington_pos;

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

float level(sampler2D tex, vec2 uv) {
	float v = texture(tex, uv).r;
	if (isnan(v)) return 0.0;
	float lo = log(max(cloud_range.x, 1e-6));
	float hi = log(max(cloud_range.y, cloud_range.x * 1.0001));
	return clamp((log(max(v, 1e-6)) - lo) / (hi - lo), 0.0, 1.0);
}

void vertex() {
	carrington_pos = VERTEX;
}

void fragment() {
	vec3 p = normalize(carrington_pos);
	vec2 uv = vec2(fract(atan(p.y, p.x) / TAU), clamp(0.5 - asin(clamp(p.z, -1.0, 1.0)) / PI, 0.0, 1.0));
	float a = level(cloud_tex, uv);
	float b = blend >= 0.999 ? a : level(cloud_prev, uv);
	float t = mix(b, a, blend);
	float tt = TIME * drift;
	vec3 q = p * 60.0;
	q += 1.5 * vec3(gnoise(q * 0.4 + vec3(0.0, 0.0, tt)), gnoise(q * 0.4 + vec3(4.1, 2.3, tt)), gnoise(q * 0.4 + vec3(1.7, 6.9, tt)));
	float wisp = 0.5 + 0.5 * gnoise(q) + 0.25 * gnoise(q * 2.3 - vec3(tt * 2.0));
	float density = smoothstep(threshold, threshold + softness, t) * clamp(0.55 + 0.7 * wisp, 0.0, 1.2);
	// Seen at a grazing angle the layer is thicker: a little more opaque.
	float graze = 1.0 - abs(dot(normalize(NORMAL), normalize(VIEW)));
	float alpha = clamp(density * opacity * (1.0 + 0.6 * graze), 0.0, 1.0);
	vec3 col = texture(palette, vec2(0.55 + 0.3 * t, 0.5)).rgb;
	col *= intensity * (0.7 + 1.0 * pow(t, 3.0));
	ALBEDO = col;
	ALPHA = alpha;
}
