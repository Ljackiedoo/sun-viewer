// The white-light corona, as a volume (Explore style).
//
// What an eclipse shows: sunlight scattered by free electrons around the Sun
// (the K-corona). It is optically thin, so what you see along a line of
// sight is the sum of the light of every electron on it. This shader marches
// along each view ray through a shell from the surface to r = `reach` and
// adds up an electron density built from the PFSS model:
//
//   n(r, direction) = Baumbach(r)                       measured radial profile
//                     * helmets(r, direction)           closed field near the Sun
//                     * streamer stalks(r, direction)   along the current sheet higher up
//                     * striations(direction)           fine radial structure, plumes
//
//   * Baumbach (1937): n ~ 0.036 r^-1.5 + 1.55 r^-6 + 2.99 r^-16, the classic
//     fit to eclipse measurements. Its huge range (a factor 1000 from 1 to
//     4 R_sun) is compressed for the screen with a power, the way eclipse
//     photographers use radial filters to show the outer corona.
//   * Closed field (open-field map = 0) holds dense plasma: helmet streamers.
//     Read from ever coarser mipmaps with height and thresholded ever
//     higher, closed regions narrow upwards into the cusp shape of helmets.
//   * Above that, the plasma gathers into thin stalks along the heliospheric
//     current sheet, where Br on the source surface is near zero; they
//     narrow further outwards.
//   * Coronal holes (open field) are dark, crossed by fine radial plumes.
//
// The structure depends only on the direction from the Sun's centre (and on
// height), so it is radial: streaks pointing away from the Sun. Each eye
// marches its own rays (EYE_OFFSET): the corona surrounds the Sun in depth,
// streamers in front of it and behind it really are in front and behind.
//
// Drawn on the inside of a sphere (cull_front). Where the ray hits the Sun,
// the surface hides the back of the shell through the depth test, so the
// corona does not haze over the disc.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_front, fog_disabled;

uniform sampler2D open_tex : filter_linear_mipmap, repeat_enable;     // +-1 open, 0 closed
uniform sampler2D br_ss_tex : filter_linear_mipmap, repeat_enable;    // Br on the source surface
uniform sampler2D fibre_tex : filter_linear_mipmap_anisotropic, repeat_enable;   // seamless noise (lon, lat)
uniform float br_ss_max = 1.0;
uniform float rss = 2.5;                  // source-surface radius, R_sun
uniform vec3 color_inner : source_color = vec3(1.0, 0.72, 0.42);
uniform vec3 color_outer : source_color = vec3(0.92, 0.95, 1.0);
uniform float intensity = 1.0;
uniform float fade = 1.0;
uniform float reach = 4.5;                // R_sun: the shell's outer radius
uniform int max_steps = 72;
uniform float ray_strength = 0.6;         // striations, 0 = smooth
uniform bool fine_rays = true;            // a second, finer layer of striations (off on Performance)
uniform float compress = 0.72;            // power on the emissivity: < 1 shows the outer corona
uniform float gain = 1.0;

varying vec3 model_pos;


// A NaN or infinity in one pixel would be smeared over the whole screen by
// the bloom (some GPUs produce them where others do not): never output one.
vec3 safe_color(vec3 c) {
	return all(lessThan(abs(c), vec3(1e4))) ? c : vec3(0.0);
}

vec2 lonlat_uv(vec3 p) {
	return vec2(fract(atan(p.y, p.x) / TAU), clamp(0.5 - asin(clamp(p.z, -1.0, 1.0)) / PI, 0.0, 1.0));
}

// Light scattered per unit volume: electron density times the sunlight
// reaching them, which falls off as 1/r^2.
float emissivity(float r) {
	return (0.036 * pow(r, -1.5) + 1.55 * pow(r, -6.0) + 2.99 * pow(r, -16.0)) / (r * r);
}

void vertex() {
	model_pos = VERTEX;
}

void fragment() {
	vec3 eye_world = (INV_VIEW_MATRIX * vec4(EYE_OFFSET, 1.0)).xyz;
	vec3 cam = (inverse(MODEL_MATRIX) * vec4(eye_world, 1.0)).xyz;
	vec3 d = normalize(model_pos - cam);
	float pixel_angle = length(fwidth(d));   // radians per pixel, before any discard

	// The part of the ray inside the shell (1 < r < reach), up to the Sun.
	float b = dot(cam, d);
	float c = dot(cam, cam) - reach * reach;
	float disc = b * b - c;
	if (disc <= 0.0) {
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
	// Closest approach to the centre: rays passing far out pick up little.
	float tc = clamp(-b, t0, t1);
	float b_min = length(cam + d * tc);
	float norm = pow(emissivity(1.0), compress);
	if (pow(emissivity(b_min), compress) / norm < 2e-4) {
		discard;
	}

	float br_w = 0.2 * max(br_ss_max, 1e-6);
	float fibre_w = float(textureSize(fibre_tex, 0).x);
	float jitter = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));
	vec3 acc = vec3(0.0);
	float t = t0;
	for (int i = 0; i < 128; i++) {
		if (i >= max_steps || t >= t1) {
			break;
		}
		float r0 = length(cam + d * t);
		// Steps grow with height: the light is concentrated low down.
		float dt = min(clamp(0.09 * (r0 - 0.97), 0.006, 0.3), t1 - t);
		vec3 q = cam + d * (t + dt * (0.3 + 0.4 * jitter));
		float r = length(q);
		vec3 dir = q / r;
		vec2 uv = lonlat_uv(dir);
		float hr = clamp((r - 1.0) / max(rss - 1.0, 0.1), 0.0, 1.5);   // 0 at the surface, 1 at rss

		// Helmets: closed field, narrowing with height.
		float closed = 1.0 - clamp(abs(textureLod(open_tex, uv, 0.5 + 2.8 * hr).r), 0.0, 1.0);
		float helmet = smoothstep(0.25 + 0.55 * hr, 0.6 + 0.38 * hr, closed);
		// Stalks: along the current sheet, narrowing outwards.
		float br = textureLod(br_ss_tex, uv, 1.5).r;
		float sheet = exp(-abs(br) / (br_w * mix(1.0, 0.35, smoothstep(1.0, 3.0, hr))));
		float near = 1.0 - smoothstep(0.55, 1.05, hr);
		float structure = mix(0.07 + 1.7 * helmet, 0.04 + 2.4 * sheet, 1.0 - near);
		// Striations: noise of the direction alone, constant along radii.
		if (ray_strength > 0.0) {
			// Mip level from the pixel's footprint on the sphere of directions,
			// so the fibres never get finer than a pixel (no shimmer).
			float texels = pixel_angle * t / r * fibre_w * 3.0 / TAU;
			float lod = log2(max(texels, 1.0));
			float f = textureLod(fibre_tex, uv * vec2(3.0, 1.5), lod).r;
			if (fine_rays) {
				f = 0.55 * f + 0.45 * textureLod(fibre_tex, uv * vec2(9.0, 4.5) + 0.37, lod + 1.58).r;
			}
			// Plumes in coronal holes (open field), finer fibres elsewhere.
			structure *= mix(1.0, 0.25 + 1.6 * f * f, ray_strength);
		}
		// Faded to nothing before the shell's edge, so the edge never shows.
		float dens = pow(emissivity(r), compress) / norm * structure * (1.0 - smoothstep(reach - 1.5, reach, r));
		vec3 col = mix(color_inner, color_outer, smoothstep(1.05, 2.0, r));
		acc += col * dens * dt;
		t += dt;
	}
	ALBEDO = safe_color(acc * gain * intensity * fade);
}
