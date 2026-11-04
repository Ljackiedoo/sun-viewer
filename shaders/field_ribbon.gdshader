// Glowing field lines: each line is a strip of quads whose two vertex rows
// sit on the line itself; the vertex shader pushes them sideways, perpendicular
// to the line and to the view direction, so the ribbon always faces the camera
// (per eye in VR: the view direction is taken from the eye being drawn,
// EYE_OFFSET; in multiview MODELVIEW_MATRIX is the centre of the head for
// both eyes). Blending is additive, so
// overlapping lines add up to bright bundles and need no sorting.
//
// Mesh attributes (scripts/render/ribbon_mesh.gd):
//   VERTEX  point on the line (Carrington frame, R_sun)
//   NORMAL  line tangent
//   UV      x: -1 / +1 (side), y: arc length from the line's start, in R_sun,
//           measured along the magnetic field direction
//   UV2     x: field strength 0..1 (log scale), y: radial fade 0..1
//   COLOR   rgb: base colour, a: line intensity
//   CUSTOM0 x: end taper 0..1 (0 where the line meets the photosphere)
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, skip_vertex_transform, fog_disabled;

uniform float width = 0.012;            // half width at mean field strength, in R_sun
uniform float min_pixel_width = 1.2;    // never thinner than this on screen (anti-aliasing)
uniform float intensity = 1.0;
uniform float fade = 1.0;               // cross-fade between snapshots
uniform float core_sharpness = 18.0;
uniform float pulse_strength = 0.0;     // 0 = off
uniform float pulse_spacing = 0.45;     // R_sun between pulses
uniform float pulse_speed = 0.25;       // R_sun per second along B

varying vec2 v_uv;
varying vec4 v_color;
varying float v_strength;
varying float v_taper;


// A NaN or infinity in one pixel would be smeared over the whole screen by
// the bloom (some GPUs produce them where others do not): never output one.
vec3 safe_color(vec3 c) {
	return all(lessThan(abs(c), vec3(1e4))) ? c : vec3(0.0);
}

void vertex() {
	vec3 p = (MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec3 t = mat3(MODELVIEW_MATRIX) * NORMAL;
	float tl = length(t);
	t = tl > 1e-6 ? t / tl : vec3(0.0, 1.0, 0.0);    // duplicate points: avoid NaN
	vec3 side = cross(t, normalize(p - EYE_OFFSET));
	float sl = length(side);
	side = sl > 1e-4 ? side / sl : vec3(1.0, 0.0, 0.0);
	float metres_per_rsun = length(MODELVIEW_MATRIX[0].xyz);
	float taper = CUSTOM0.x;
	// Narrow (rather than twist) where the line points at the camera, and to
	// nothing at footpoints.
	float w = width * (0.55 + 0.9 * UV2.x) * metres_per_rsun * smoothstep(0.0, 0.3, sl) * sqrt(taper);
	// Keep at least ~min_pixel_width on screen: a pixel subtends about 2 * |z| / (P[1][1] * height).
	float px = 2.0 * abs(p.z) / (PROJECTION_MATRIX[1][1] * VIEWPORT_SIZE.y);
	w = max(w, px * min_pixel_width * taper);
	VERTEX = p + side * UV.x * w;
	v_uv = UV;
	v_color = COLOR;
	v_strength = UV2.x;
	v_taper = taper;
	v_color.a *= UV2.y;
}

void fragment() {
	float x = v_uv.x;
	float glow = exp(-x * x * 2.5);                 // soft halo across the ribbon
	float core = exp(-x * x * core_sharpness);      // hot centre
	float pulse = 0.0;
	if (pulse_strength > 0.0) {
		float ph = fract(v_uv.y / pulse_spacing - TIME * pulse_speed / pulse_spacing);
		pulse = pulse_strength * smoothstep(0.75, 1.0, ph) * (1.0 - smoothstep(0.98, 1.0, ph));
	}
	vec3 hot = mix(v_color.rgb, vec3(1.0, 0.92, 0.78), 0.2 + 0.45 * v_strength);
	vec3 col = v_color.rgb * glow * 0.35 + hot * core * (0.45 + 0.7 * v_strength);
	float near = smoothstep(0.12, 0.5, length(VERTEX));   // lines passing the eye fade instead of slicing it
	ALBEDO = safe_color(col * (1.0 + pulse) * intensity * fade * v_color.a * v_taper * near);
}
