// Corona glow around the Sun, drawn on the inside of a large sphere (cull_front)
// in the Carrington frame. For every view ray we find its closest approach b to
// the Sun's centre (impact parameter, R_sun) and add light that falls off with
// b, shaped by the PFSS model:
//   * near the Sun: bright above closed field, dark above open field
//     (coronal holes), from the open-field map at the point under the ray,
//   * further out: a bright belt along the heliospheric current sheet
//     (|Br| small on the source surface), where streamers sit,
//   * fine radial rays from angular noise (artistic).
// The Sun's disc occludes the shell behind it through the depth test.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_front, fog_disabled;

uniform sampler2D open_tex : filter_linear, repeat_enable;     // +-1 open, 0 closed
uniform sampler2D br_ss_tex : filter_linear, repeat_enable;    // Br on the source surface
uniform float br_ss_max = 1.0;
uniform vec3 color_inner : source_color = vec3(1.0, 0.62, 0.28);
uniform vec3 color_outer : source_color = vec3(1.0, 0.85, 0.65);
uniform float intensity = 1.0;
uniform float fade = 1.0;
uniform float ray_strength = 0.35;

varying vec3 model_pos;

float hash2(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float noise2(vec2 x) {
	vec2 i = floor(x);
	vec2 f = fract(x);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash2(i), hash2(i + vec2(1, 0)), f.x), mix(hash2(i + vec2(0, 1)), hash2(i + vec2(1, 1)), f.x), f.y);
}

vec2 lonlat_uv(vec3 p) {
	p = normalize(p);
	return vec2(fract(atan(p.y, p.x) / TAU), clamp(0.5 - asin(clamp(p.z, -1.0, 1.0)) / PI, 0.0, 1.0));
}

void vertex() {
	model_pos = VERTEX;
}

void fragment() {
	vec3 cam = (inverse(MODEL_MATRIX) * vec4(CAMERA_POSITION_WORLD, 1.0)).xyz;
	vec3 d = normalize(model_pos - cam);
	float tc = -dot(cam, d);
	vec3 c = cam + d * max(tc, 0.0);           // closest point of the ray to the centre
	float b = length(c);
	if (b < 1.0) {
		// Inside the disc: the Sun hides what is behind it; only a thin glow in front.
		c = normalize(c + vec3(1e-4));
		b = 1.0;
	}
	vec3 dir = normalize(c);

	// Radial falloff: a steep inner part plus a slow outer part (~ b^-2.5).
	float h = b - 1.0;
	float inner = exp(-h / 0.09);
	float outer = pow(b, -4.0);

	// Structure from the PFSS model. The open-field map is coarse (1 deg), so
	// average a few taps around the direction for soft edges.
	vec3 ta = normalize(cross(dir, abs(dir.z) < 0.9 ? vec3(0, 0, 1) : vec3(1, 0, 0)));
	vec3 tb = cross(dir, ta);
	float open_v = 0.0;
	for (int i = 0; i < 6; i++) {
		float ang_i = float(i) * 1.0472;
		vec3 d_i = normalize(dir + 0.06 * (cos(ang_i) * ta + sin(ang_i) * tb));
		open_v += abs(texture(open_tex, lonlat_uv(d_i)).r) / 6.0;
	}
	float closedness = 1.0 - clamp(open_v, 0.0, 1.0);
	float br = texture(br_ss_tex, lonlat_uv(dir)).r;
	float belt = exp(-abs(br) / (0.18 * max(br_ss_max, 1e-6)));

	// Radial rays: noise in the angle around the line of sight, stretched along b.
	vec3 view_axis = normalize(-cam);
	vec3 u = normalize(cross(view_axis, abs(view_axis.z) < 0.9 ? vec3(0, 0, 1) : vec3(1, 0, 0)));
	vec3 v = cross(view_axis, u);
	float ang = atan(dot(dir, v), dot(dir, u));
	float rays = noise2(vec2(ang * 40.0, h * 1.2)) * 0.6 + noise2(vec2(ang * 110.0, h * 3.0)) * 0.4;

	float near_structure = 0.55 + 0.45 * closedness;
	float far_structure = 0.3 + 0.7 * belt;
	float s = mix(near_structure, far_structure, smoothstep(0.15, 1.0, h));
	float light = (inner * 1.3 + outer * 0.35) * s * (1.0 - ray_strength + ray_strength * 2.0 * rays);
	vec3 col = mix(color_inner, color_outer, smoothstep(0.0, 1.5, h));
	ALBEDO = col * light * intensity * fade;
}
