// Moving plasma along the field lines (particles; plasma_flow.gd).
//
// Each particle rides one path stored in `paths`: a row of 64 points
// (Carrington frame, R_sun) resampled evenly along a field line. Plasma is
// tied to the magnetic field (it can only slide along it), so following the
// lines is what the real gas does:
//   mode 0  solar wind: out along open field from the surface, past the
//           source surface (where the path continues radially), speeding up
//           as it goes, as the real wind accelerates to ~400 km/s;
//   mode 1  coronal rain: cool, dense blobs that condense near the top of
//           hot active-region loops and slide down either leg, faster and
//           faster, to the surface.
// `meta` holds per path: x = brightness 0..1, y = where the loop's apex is
// along the path (0..1).
shader_type particles;
render_mode disable_velocity;

uniform sampler2D paths : filter_nearest;
uniform sampler2D meta : filter_nearest;
uniform int path_count = 0;
uniform int mode = 0;
uniform float speed = 1.0;
uniform vec3 color_a : source_color = vec3(0.75, 0.85, 1.0);
uniform vec3 color_b : source_color = vec3(1.0, 0.45, 0.2);

float hash(uint n) {
	n = (n << 13u) ^ n;
	n = n * (n * n * 15731u + 789221u) + 1376312589u;
	return float(n & 2147483647u) / 2147483647.0;
}

// Position at s (0..1) along path `row`.
vec3 along(int row, float s) {
	float x = clamp(s, 0.0, 1.0) * 63.0;
	int i = int(floor(x));
	int j = min(i + 1, 63);
	vec3 a = texelFetch(paths, ivec2(i, row), 0).xyz;
	vec3 b = texelFetch(paths, ivec2(j, row), 0).xyz;
	return mix(a, b, x - float(i));
}

void start() {
	// CUSTOM: x = path, y = position along it (0..1), z = direction (+1 / -1), w = speed factor.
	uint seed = NUMBER * 7919u + INDEX * 104729u + 17u;
	int row = path_count > 0 ? int(hash(seed) * float(path_count)) % path_count : 0;
	CUSTOM.x = float(row);
	CUSTOM.w = 0.7 + 0.6 * hash(seed + 3u);
	if (mode == 0) {
		CUSTOM.y = 0.0;
		CUSTOM.z = 1.0;
	} else {
		CUSTOM.y = texelFetch(meta, ivec2(0, row), 0).y + 0.04 * (hash(seed + 5u) - 0.5);
		CUSTOM.z = hash(seed + 7u) < 0.5 ? -1.0 : 1.0;
	}
	TRANSFORM = mat4(1.0);
	TRANSFORM[3].xyz = path_count > 0 ? along(row, CUSTOM.y) : vec3(0.0, 0.0, 1e4);
	COLOR = vec4(0.0);
}

void process() {
	if (path_count == 0) {
		COLOR = vec4(0.0);
	} else {
		int row = int(CUSTOM.x);
		vec4 m = texelFetch(meta, ivec2(0, row), 0);
		float s = CUSTOM.y;
		float fade = 1.0;
		if (mode == 0) {
			// Path length ~4 R_sun; the wind speeds up outwards.
			s += DELTA * speed * CUSTOM.w * (0.012 + 0.09 * s);
			fade = smoothstep(0.0, 0.06, s) * (1.0 - smoothstep(0.7, 1.0, s));
			COLOR = vec4(color_a * (0.35 + 0.65 * m.x), 1.0) * fade;
		} else {
			// Falling from the apex: speed grows with the distance fallen.
			float fallen = abs(s - m.y);
			s += CUSTOM.z * DELTA * speed * CUSTOM.w * (0.01 + 0.35 * fallen);
			float end = CUSTOM.z > 0.0 ? 1.0 : 0.0;
			float left = abs(end - s);
			fade = smoothstep(0.0, 0.05, fallen) * smoothstep(0.0, 0.04, left);
			if ((CUSTOM.z > 0.0 && s >= 1.0) || (CUSTOM.z < 0.0 && s <= 0.0)) {
				fade = 0.0;
			}
			COLOR = vec4(color_b * (0.5 + 0.8 * m.x), 1.0) * fade;
		}
		CUSTOM.y = clamp(s, 0.0, 1.0);
		TRANSFORM[3].xyz = along(row, CUSTOM.y);
	}
}
