// Photosphere / low corona.
//
// The mesh lives in the Carrington frame (model space x -> lon 0, z -> north),
// so lon/lat come straight from the model-space position: no UVs, no seams.
//
// Two styles:
//   SCIENCE  one data layer through its scientific colour table, nothing added.
//   EXPLORE  either one layer or a two-channel composite through a warm palette,
//            in HDR (bright regions bloom), with relief shading from the
//            intensity gradient, limb brightening, a rim glow and an optional
//            animated shimmer. Purely presentational; the hover read-out still
//            reports the data values.
// Both cross-fade from the previous snapshot while `blend` goes 0 -> 1.
shader_type spatial;
render_mode unshaded, cull_back;

// --- data (current and previous snapshot) ------------------------------------
// Single-channel float textures, row 0 = north, column 0 = lon 0.
uniform sampler2D data_tex : filter_linear, repeat_enable;       // selected layer
uniform sampler2D data_prev : filter_linear, repeat_enable;
uniform sampler2D comp_tex : filter_linear, repeat_enable;       // composite 2nd channel (171)
uniform sampler2D comp_prev : filter_linear, repeat_enable;
uniform sampler2D age_tex : filter_linear, repeat_enable;
uniform sampler2D synth_tex : filter_linear, repeat_enable;      // 1 = synthesised
uniform float blend = 1.0;                // 0 = previous snapshot, 1 = current

uniform int scale_mode = 0;               // 0 log, 1 linear symmetric [-a, a], 2 linear
uniform vec2 display_range = vec2(10.0, 3000.0);
uniform vec2 comp_range = vec2(10.0, 3000.0);
uniform bool use_composite = false;
uniform float comp_weight = 0.45;

uniform sampler2D colormap : source_color, filter_linear, repeat_disable;
uniform sampler2D age_colormap : source_color, filter_linear, repeat_disable;
uniform vec3 nodata_color : source_color = vec3(0.06, 0.06, 0.07);

// --- style -----------------------------------------------------------------
uniform bool explore = false;
uniform float hdr_gain = 3.0;             // extra brightness of the brightest regions
uniform float relief = 0.6;               // 0 = flat
uniform float limb_brightening = 0.6;
uniform vec3 rim_color : source_color = vec3(1.0, 0.55, 0.2);
uniform float rim_strength = 1.4;
uniform float shimmer = 0.0;              // animated surface noise amplitude

// --- overlays ----------------------------------------------------------------
uniform bool show_age = false;
uniform float age_max_days = 14.0;
uniform bool show_synthetic = false;
uniform bool show_graticule = false;
uniform float graticule_step_deg = 30.0;

varying vec3 carrington_pos;

void vertex() {
	carrington_pos = VERTEX;
}

float map_value(float v, vec2 range, int mode) {
	if (mode == 0) {
		float lo = log(max(range.x, 1e-6));
		float hi = log(max(range.y, range.x * 1.0001));
		return (log(max(v, 1e-6)) - lo) / (hi - lo);
	} else if (mode == 1) {
		return 0.5 + 0.5 * v / max(abs(range.y), 1e-6);
	}
	return (v - range.x) / max(range.y - range.x, 1e-6);
}

// Value in 0..1 at uv (NaN-aware), cross-faded between snapshots.
float level(vec2 uv) {
	float a = texture(data_tex, uv).r;
	float b = texture(data_prev, uv).r;
	if (isnan(b) || blend >= 0.999) b = a;
	if (isnan(a)) return -1.0;
	float t = mix(map_value(b, display_range, scale_mode), map_value(a, display_range, scale_mode), blend);
	if (use_composite) {
		float c = texture(comp_tex, uv).r;
		float cp = texture(comp_prev, uv).r;
		if (isnan(cp) || blend >= 0.999) cp = c;
		if (!isnan(c)) {
			float tc = mix(map_value(cp, comp_range, 0), map_value(c, comp_range, 0), blend);
			t = mix(t, tc, comp_weight);
		}
	}
	return clamp(t, 0.0, 1.0);
}

vec2 lonlat_uv(vec3 p) {
	float lon = atan(p.y, p.x);
	float lat = asin(clamp(p.z, -1.0, 1.0));
	return vec2(fract(lon / TAU), clamp(0.5 - lat / PI, 0.0, 1.0));
}

float hash3(vec3 p) {
	p = fract(p * 0.3183099 + 0.1);
	p *= 17.0;
	return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

float noise3(vec3 x) {
	vec3 i = floor(x);
	vec3 f = fract(x);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(hash3(i), hash3(i + vec3(1, 0, 0)), f.x),
	               mix(hash3(i + vec3(0, 1, 0)), hash3(i + vec3(1, 1, 0)), f.x), f.y),
	           mix(mix(hash3(i + vec3(0, 0, 1)), hash3(i + vec3(1, 0, 1)), f.x),
	               mix(hash3(i + vec3(0, 1, 1)), hash3(i + vec3(1, 1, 1)), f.x), f.y), f.z);
}

void fragment() {
	vec3 p = normalize(carrington_pos);
	float lon = atan(p.y, p.x);
	float lat = asin(clamp(p.z, -1.0, 1.0));
	vec2 uv = lonlat_uv(p);
	float t = level(uv);

	mat3 to_view = mat3(VIEW_MATRIX) * mat3(MODEL_MATRIX);
	vec3 n_geo = normalize(to_view * p);
	float mu = clamp(dot(n_geo, normalize(VIEW)), 0.0, 1.0);

	vec3 col;
	if (t < 0.0) {
		col = nodata_color;
	} else if (!explore) {
		col = texture(colormap, vec2(t, 0.5)).rgb;
	} else {
		// Relief: treat the level as a height field and shade it with a light
		// fixed relative to the viewer, so structure reads as depth from anywhere.
		vec2 duv = vec2(1.0 / 1024.0, 1.0 / 512.0);
		float tx = level(uv + vec2(duv.x, 0.0)) - level(uv - vec2(duv.x, 0.0));
		float ty = level(uv - vec2(0.0, duv.y)) - level(uv + vec2(0.0, duv.y));
		vec3 e_lon = vec3(-sin(lon), cos(lon), 0.0);
		vec3 e_lat = vec3(-sin(lat) * cos(lon), -sin(lat) * sin(lon), cos(lat));
		float k = relief * 6.0;
		vec3 n_bump = normalize(p - k * (tx / max(cos(lat), 0.15) * e_lon + ty * e_lat));
		vec3 n_v = normalize(to_view * n_bump);
		vec3 light = normalize(vec3(-0.45, 0.55, 0.7));
		float shade = mix(1.0, 0.45 + 0.85 * max(dot(n_v, light), 0.0), clamp(relief, 0.0, 1.0));

		float s = t;
		if (shimmer > 0.0) {
			float n = noise3(p * 55.0 + vec3(0.0, 0.0, TIME * 0.35)) * 0.6
			        + noise3(p * 140.0 - vec3(TIME * 0.5)) * 0.4;
			s = clamp(s + shimmer * (n - 0.5) * (0.4 + s), 0.0, 1.0);
		}
		col = texture(colormap, vec2(s, 0.5)).rgb * shade;
		col *= 1.0 + hdr_gain * pow(s, 5.0);                       // active regions bloom
		col *= 1.0 + limb_brightening * pow(1.0 - mu, 2.0);         // EUV limb brightening
		col += rim_color * rim_strength * pow(1.0 - mu, 5.0);       // glowing edge
	}

	if (show_age && t >= 0.0) {
		float age = texture(age_tex, uv).r;
		if (!isnan(age)) {
			vec3 tint = texture(age_colormap, vec2(clamp(age / age_max_days, 0.0, 1.0), 0.5)).rgb;
			col = mix(col, tint * (0.35 + 0.65 * t), 0.65);
		}
	}
	if (show_synthetic) {
		// Hatching in 3-D (lon/lat stripes would converge at the poles) plus an outline.
		float m = texture(synth_tex, uv).r;
		float edge = 1.0 - smoothstep(0.0, 1.5 * fwidth(m), abs(m - 0.5));
		float hatch = step(0.5, fract(dot(p, vec3(1.0, 1.0, 1.0)) * 30.0));
		vec3 mark = vec3(0.25, 0.85, 1.0);
		col = mix(col, mark * (explore ? 1.2 : 1.0), clamp(step(0.5, m) * (0.1 + 0.22 * hatch) + edge, 0.0, 1.0));
	}
	if (show_graticule) {
		vec2 g = vec2(degrees(lon), degrees(lat)) / graticule_step_deg;
		vec2 d = abs(fract(g + 0.5) - 0.5) / fwidth(g);
		float line = 1.0 - clamp(min(d.x, d.y) - 0.5, 0.0, 1.0);
		col = mix(col, vec3(0.55, 0.85, 1.0), line * 0.45);
	}
	ALBEDO = col;
}
