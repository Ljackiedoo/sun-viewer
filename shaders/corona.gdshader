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
//
// Stereo: the ray starts at the eye being drawn (EYE_OFFSET), so each eye
// finds its own closest approach. The glow then sits around the Sun in depth
// instead of looking painted on the far wall of the shell. The rays are noise
// on the 3-D direction of that closest point, so both eyes see the same rays.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_front, fog_disabled;

uniform sampler2D open_tex : filter_linear, repeat_enable;     // +-1 open, 0 closed
uniform sampler2D br_ss_tex : filter_linear, repeat_enable;    // Br on the source surface
uniform float br_ss_max = 1.0;
uniform vec3 color_inner : source_color = vec3(1.0, 0.62, 0.28);
uniform vec3 color_outer : source_color = vec3(1.0, 0.85, 0.65);
uniform float intensity = 1.0;
uniform float fade = 1.0;
uniform float ray_strength = 0.22;
uniform float ray_drift = 0.0;            // slow change of the rays over time, 0 = static
uniform bool fine_rays = true;            // second, finer octave of rays (off on Performance)
uniform float reach = 4.5;                // R_sun: the glow fades to nothing here

varying vec3 model_pos;

#include "res://shaders/noise.gdshaderinc"

vec2 lonlat_uv(vec3 p) {
	p = normalize(p);
	return vec2(fract(atan(p.y, p.x) / TAU), clamp(0.5 - asin(clamp(p.z, -1.0, 1.0)) / PI, 0.0, 1.0));
}

void vertex() {
	model_pos = VERTEX;
}

void fragment() {
	vec3 eye_world = (INV_VIEW_MATRIX * vec4(EYE_OFFSET, 1.0)).xyz;
	vec3 cam = (inverse(MODEL_MATRIX) * vec4(eye_world, 1.0)).xyz;
	vec3 d = normalize(model_pos - cam);
	float tc = -dot(cam, d);
	vec3 c = cam + d * max(tc, 0.0);           // closest point of the ray to the centre
	float b = length(c);
	if (b < 1.0) {
		// Inside the disc: the Sun hides what is behind it; only a thin glow in front.
		c = normalize(c + vec3(1e-4));
		b = 1.0;
	}
	// Radial falloff: a steep inner part plus a slow outer part (~ b^-2.5),
	// faded out towards `reach`. In VR you stand inside this shell, so it
	// covers every pixel of both eyes: rays that pass too far from the Sun to
	// pick up any light skip all the texture reads and noise below.
	float h = b - 1.0;
	float inner = exp(-h / 0.09);
	float outer = pow(b, -4.0) * (1.0 - smoothstep(reach - 1.2, reach, b));
	float base = (inner * 1.3 + outer * 0.35) * intensity * fade;
	if (base < 2e-4) {
		discard;
	}
	vec3 dir = normalize(c);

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

	// Radial rays: noise on the direction alone is constant along each radius,
	// i.e. streaks pointing away from the Sun; a little dependence on height
	// lets them fray outwards. Fine streaks fade out where they would be
	// thinner than a pixel.
	float tt = TIME * ray_drift;
	float fine = 1.0 - smoothstep(0.3, 0.6, 55.0 * length(fwidth(dir)));
	float rays = 0.5 + 0.7 * gnoise(dir * 22.0 + vec3(0.0, 0.0, h * 0.5 + tt));
	if (fine_rays && fine > 0.0) {
		rays += 0.25 * fine * gnoise(dir * 55.0 + vec3(h * 1.2, 0.0, tt * 1.7));
	}
	rays = clamp(rays, 0.0, 1.0);

	float near_structure = 0.55 + 0.45 * closedness;
	float far_structure = 0.3 + 0.7 * belt;
	float s = mix(near_structure, far_structure, smoothstep(0.15, 1.0, h));
	float light = base * s * (1.0 - ray_strength + ray_strength * 2.0 * rays);
	vec3 col = mix(color_inner, color_outer, smoothstep(0.0, 1.5, h));
	ALBEDO = col * light;
}
