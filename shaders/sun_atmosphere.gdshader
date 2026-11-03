// The glowing atmosphere above the surface (Explore style, ultraviolet layers).
//
// In extreme ultraviolet the corona is optically thin: every bit of hot gas
// along a line of sight adds its light and nothing blocks it. So instead of
// painting a texture on a slightly bigger sphere, this shader *integrates*
// light along each view ray through a shell between the surface (r = 1) and
// r = 1 + top, the way an EUV telescope sees it (a volume ray-march):
//
//   emission(point) = brightness of the image under the point
//                     * exp(-height / H) / H
//
// The scale height H grows with brightness: active regions (hot, dense,
// long loops) glow up to ~0.1 R_sun high, the quiet Sun stays low, coronal
// holes stay dark. Higher up the image is read from coarser mipmaps, so the
// glow spreads and softens with height like the real loops do.
//
// Why it matters in VR: each eye marches its own rays (EYE_OFFSET), so the
// glow really floats above the surface. Bright regions show a haze you can
// look *through* and *past*, and at the limb the atmosphere stands off the
// disc as a bright, structured rim, long before the corona takes over.
//
// The ray is marched with steps that shrink close to the surface, where the
// light is, so ~30 samples are enough even for grazing rays at the limb.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform sampler2D src_tex : filter_linear_mipmap, repeat_enable;    // current snapshot
uniform sampler2D src_prev : filter_linear_mipmap, repeat_enable;   // previous snapshot (cross-fade)
uniform float blend = 1.0;
uniform vec2 src_range = vec2(10.0, 3000.0);                        // display range of the source
uniform int scale_mode = 0;                                         // 0 log, 2 linear
uniform sampler2D palette : source_color, filter_linear, repeat_disable;
uniform vec2 palette_span = vec2(0.5, 0.45);                        // palette position: x + y * level

uniform float top = 0.3;                  // R_sun: shell from r = 1 to 1 + top
uniform float height_low = 0.018;         // scale height of faint regions, R_sun
uniform float height_high = 0.1;        // ... and of the brightest
uniform float threshold = 0.12;           // level where the glow begins
uniform float intensity = 0.35;
uniform float lod_rise = 18.0;            // mip levels per R_sun of height (glow softens upwards)
uniform int max_steps = 40;
uniform float swirl = 0.25;                // sideways drift of structure with height
uniform float drift = 0.0;                // animation speed of the swirl, 0 = static

varying vec3 model_pos;

#include "res://shaders/noise.gdshaderinc"

vec2 lonlat_uv(vec3 p) {
	return vec2(fract(atan(p.y, p.x) / TAU), clamp(0.5 - asin(clamp(p.z, -1.0, 1.0)) / PI, 0.0, 1.0));
}

float map_level(float v) {
	if (isnan(v)) {
		return 0.0;
	}
	if (scale_mode == 0) {
		float lo = log(max(src_range.x, 1e-6));
		float hi = log(max(src_range.y, src_range.x * 1.0001));
		return clamp((log(max(v, 1e-6)) - lo) / (hi - lo), 0.0, 1.0);
	}
	return clamp((v - src_range.x) / max(src_range.y - src_range.x, 1e-6), 0.0, 1.0);
}

float level_at(vec2 uv, float lod) {
	float a = map_level(textureLod(src_tex, uv, lod).r);
	if (blend >= 0.999) {
		return a;
	}
	return mix(map_level(textureLod(src_prev, uv, lod).r), a, blend);
}

void vertex() {
	model_pos = VERTEX;
}

void fragment() {
	// The eye being drawn, in the Sun's frame (R_sun).
	vec3 eye_world = (INV_VIEW_MATRIX * vec4(EYE_OFFSET, 1.0)).xyz;
	vec3 cam = (inverse(MODEL_MATRIX) * vec4(eye_world, 1.0)).xyz;
	vec3 d = normalize(model_pos - cam);
	float pixel_angle = length(fwidth(d));          // radians per pixel, before any branch

	// Where the ray is inside the shell: from the outer sphere to the far
	// side of the shell, or to the surface if it hits the Sun.
	float R = 1.0 + top;
	float b = dot(cam, d);
	float c = dot(cam, cam) - R * R;
	float disc = b * b - c;
	bool outside = c > 0.0;
	// Each ray once: through the front of the shell when seen from outside,
	// through its back from inside.
	if (disc <= 0.0 || outside != FRONT_FACING) {
		discard;
	}
	float sq = sqrt(disc);
	float t0 = max(-b - sq, 0.0);
	float t1 = -b + sq;
	float ds = b * b - (dot(cam, cam) - 1.0);
	if (ds > 0.0) {
		float ts = -b - sqrt(ds);
		if (ts > 0.0) {
			t1 = min(t1, ts);
		}
	}
	if (t1 <= t0) {
		discard;
	}

	float tex_w = float(textureSize(src_tex, 0).x);
	float tt = TIME * drift;
	// A little per-pixel jitter of the sample positions turns step banding into
	// fine noise, too faint to see once the steps are short.
	float jitter = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));
	// Structure leans and frays with height, so the glow is not a stack of
	// identical copies of the surface. The lean varies slowly across the Sun,
	// so it is computed once per ray (at its lowest point), not per sample.
	vec3 w = vec3(0.0);
	if (swirl > 0.0) {
		vec3 low_dir = normalize(cam + d * clamp(-b, t0, t1));
		w = vec3(gnoise(low_dir * 5.0 + vec3(0.0, 0.0, tt)), gnoise(low_dir * 5.0 + vec3(3.1, 7.2, tt)),
				gnoise(low_dir * 5.0 + vec3(5.4, 1.9, tt))) * swirl;
	}
	vec3 acc = vec3(0.0);
	float t = t0;
	for (int i = 0; i < 64; i++) {
		if (i >= max_steps || t >= t1) {
			break;
		}
		vec3 q0 = cam + d * t;
		float h0 = length(q0) - 1.0;
		// Short steps near the surface, long ones high up.
		float dt = min(clamp(0.22 * h0 + 0.004, 0.004, 0.05), t1 - t);
		vec3 q = cam + d * (t + dt * (0.25 + 0.5 * jitter));
		float r = length(q);
		float h = max(r - 1.0, 0.0);
		vec3 dir = q / r;
		vec3 dw = normalize(dir + w * h);
		// Mip level: the pixel's footprint at this distance, plus softening with height.
		float texels = pixel_angle * t * tex_w / TAU;
		float lod = log2(max(texels, 1.0)) + h * lod_rise;
		float v = level_at(lonlat_uv(dw), lod);
		float e = smoothstep(threshold, 1.0, v);
		if (e > 0.0) {
			float H = mix(height_low, height_high, v * v);
			// Bright regions weigh more, but not so much that they burn out.
			float dens = e * (0.35 + 0.65 * e) * exp(-h / H) / H;
			vec3 col = texture(palette, vec2(clamp(palette_span.x + palette_span.y * v, 0.0, 1.0), 0.5)).rgb;
			acc += col * dens * dt;
		}
		t += dt;
	}
	ALBEDO = acc * intensity;
}
