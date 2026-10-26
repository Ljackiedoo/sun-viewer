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
uniform float contrast = 0.6;             // extra contrast of the colour scale (0 = data scale as is)
// Roll off the brightest values instead of letting the tone mapper flatten them
// to white: colour and structure survive in active regions. 0 = off.
uniform float highlight_detail = 0.8;
uniform float relief = 0.6;               // 0 = flat
uniform float limb_brightening = 0.6;
uniform vec3 rim_color : source_color = vec3(1.0, 0.55, 0.2);
uniform float rim_strength = 1.4;
uniform float shimmer = 0.0;              // plasma detail amplitude: 0 = off
uniform float detail_scale = 40.0;        // plasma cells per radian (granulation-like scale)
uniform float detail_relief = 0.8;        // how strongly the plasma detail bumps the surface
uniform float boil_speed = 0.08;
// Depth (parallax occlusion mapping): brightness is read as height, bright on
// top, dark lanes deep. The surface is ray-marched per pixel, so deep regions
// slide behind higher ones as the view changes (real stereo depth in VR).
uniform int depth_steps = 0;              // 0 = off
uniform float depth_scale = 0.02;         // depth of the darkest lanes, in R_sun
uniform float depth_darkening = 0.5;      // deep regions are shaded darker
// Clouds (sun_clouds.gdshader) float above the surface; their shadows fall here.
uniform float cloud_height = 0.015;       // R_sun above the surface
uniform float cloud_threshold = 0.42;
uniform float cloud_softness = 0.35;
uniform float cloud_shadow = 0.0;         // 0 = no shadows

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

// The top of the colour scale. Science: a hard clamp, so the colour table is
// exact. Explore: a soft shoulder above `k`, so data brighter than the display
// range (active-region cores) keeps its gradations instead of becoming one
// flat patch of the brightest colour.
float scale_top(float t) {
	if (!explore || highlight_detail <= 0.0) {
		return clamp(t, 0.0, 1.0);
	}
	float k = 1.0 - 0.25 * highlight_detail;
	t = max(t, 0.0);
	return t < k ? t : k + (1.0 - k) * (1.0 - exp(-(t - k) / (1.0 - k)));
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
	return scale_top(t);
}

// Brightness of the cloud source (171 A in the composite, else the layer itself), 0..1.
float cloud_level(vec2 uv) {
	if (!use_composite) {
		return level(uv);
	}
	float c = texture(comp_tex, uv).r;
	float cp = texture(comp_prev, uv).r;
	if (isnan(cp) || blend >= 0.999) cp = c;
	if (isnan(c)) return 0.0;
	return clamp(mix(map_value(cp, comp_range, 0), map_value(c, comp_range, 0), blend), 0.0, 1.0);
}

float cloud_density(vec2 uv) {
	return smoothstep(cloud_threshold, cloud_threshold + cloud_softness, cloud_level(uv));
}

vec2 lonlat_uv(vec3 p) {
	float lon = atan(p.y, p.x);
	float lat = asin(clamp(p.z, -1.0, 1.0));
	return vec2(fract(lon / TAU), clamp(0.5 - lat / PI, 0.0, 1.0));
}

// 3-D gradient (Perlin-style) noise, smooth enough to differentiate for normals.
vec3 hash33(vec3 p) {
	p = vec3(dot(p, vec3(127.1, 311.7, 74.7)), dot(p, vec3(269.5, 183.3, 246.1)), dot(p, vec3(113.5, 271.9, 124.6)));
	return -1.0 + 2.0 * fract(sin(p) * 43758.5453123);
}

float gnoise(vec3 x) {
	vec3 i = floor(x);
	vec3 f = fract(x);
	vec3 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	return mix(mix(mix(dot(hash33(i), f), dot(hash33(i + vec3(1, 0, 0)), f - vec3(1, 0, 0)), u.x),
	               mix(dot(hash33(i + vec3(0, 1, 0)), f - vec3(0, 1, 0)), dot(hash33(i + vec3(1, 1, 0)), f - vec3(1, 1, 0)), u.x), u.y),
	           mix(mix(dot(hash33(i + vec3(0, 0, 1)), f - vec3(0, 0, 1)), dot(hash33(i + vec3(1, 0, 1)), f - vec3(1, 0, 1)), u.x),
	               mix(dot(hash33(i + vec3(0, 1, 1)), f - vec3(0, 1, 1)), dot(hash33(i + vec3(1, 1, 1)), f - vec3(1, 1, 1)), u.x), u.y), u.z);
}

// Boiling plasma cells: domain-warped turbulence, inverted so that bright
// cells are separated by dark lanes (like granulation). Returns ~0..1.
float plasma(vec3 p, float t) {
	vec3 q = p * detail_scale;
	vec3 w = vec3(gnoise(q * 0.45 + vec3(0.0, 0.0, t)),
	              gnoise(q * 0.45 + vec3(5.2, 1.3, t)),
	              gnoise(q * 0.45 + vec3(2.1, 7.7, t)));
	q += w * 1.6;
	float f = 0.0;
	float amp = 0.55;
	for (int o = 0; o < 3; o++) {
		f += amp * abs(gnoise(q + vec3(0.0, 0.0, t * (1.0 + float(o)))));
		q *= 2.07;
		amp *= 0.5;
	}
	return clamp(1.0 - 1.7 * f, 0.0, 1.0);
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

	vec3 e_lon = vec3(-sin(lon), cos(lon), 0.0);
	vec3 e_lat = vec3(-sin(lat) * cos(lon), -sin(lat) * sin(lon), cos(lat));
	float depth = 0.0;                    // 0 = top of the height field, 1 = deepest
	if (explore && depth_steps > 0 && t >= 0.0) {
		// Parallax occlusion mapping in the local tangent frame (east, north, up).
		vec3 cam = (inverse(MODEL_MATRIX) * vec4(CAMERA_POSITION_WORLD, 1.0)).xyz;
		vec3 v = normalize(cam - carrington_pos);
		float up = dot(v, p);
		// Less depth towards the limb, where grazing rays would shift too far.
		float scale = depth_scale * smoothstep(0.12, 0.6, up);
		vec2 shift = -vec2(dot(v, e_lon), dot(v, e_lat)) / max(up, 0.12) * scale;   // R_sun at full depth
		vec2 full = vec2(shift.x / (TAU * max(cos(lat), 0.15)), -shift.y / PI);    // in uv
		float n = float(depth_steps);
		vec2 step_uv = full / n;
		vec2 cur = uv;
		float cur_d = 0.0;
		float map_d = 1.0 - max(level(cur), 0.0);
		float prev_map = map_d;
		float prev_d = 0.0;
		for (int i = 0; i < 48; i++) {
			if (i >= depth_steps || cur_d >= map_d) {
				break;
			}
			prev_map = map_d;
			prev_d = cur_d;
			cur += step_uv;
			cur_d += 1.0 / n;
			map_d = 1.0 - max(level(cur), 0.0);
		}
		// Refine between the last two samples.
		float after = map_d - cur_d;
		float before = prev_map - prev_d;
		float w = clamp(after / (after - before + 1e-6), 0.0, 1.0);
		uv = mix(cur, cur - step_uv, w);
		uv = vec2(fract(uv.x), clamp(uv.y, 0.0, 1.0));
		depth = mix(cur_d, prev_d, w);
		t = level(uv);
	}

	vec3 col;
	if (t < 0.0) {
		col = nodata_color;
	} else if (!explore) {
		col = texture(colormap, vec2(t, 0.5)).rgb;
	} else {
		// Relief from two height fields, shaded with a light fixed relative to the
		// viewer so structure reads as depth from anywhere:
		//   * the data itself (large scale: active regions, loops, coronal holes),
		//   * animated plasma cells (small scale, purely decorative).
		vec2 tex_size = vec2(textureSize(data_tex, 0));
		vec2 duv = 1.0 / tex_size;
		float k = relief * 6.0 * tex_size.x / 1024.0;
		float tx = level(uv + vec2(duv.x, 0.0)) - level(uv - vec2(duv.x, 0.0));
		float ty = level(uv - vec2(0.0, duv.y)) - level(uv + vec2(0.0, duv.y));
		vec3 grad = k * (tx / max(cos(lat), 0.15) * e_lon + ty * e_lat);
		float cells = 0.5;
		if (shimmer > 0.0) {
			float tt = TIME * boil_speed;
			float eps = 0.35 / detail_scale;
			cells = plasma(p, tt);
			float cx = plasma(normalize(p + e_lon * eps), tt);
			float cy = plasma(normalize(p + e_lat * eps), tt);
			grad += detail_relief * relief * ((cx - cells) * e_lon + (cy - cells) * e_lat) / (eps * detail_scale) * 0.6;
		}
		vec3 n_bump = normalize(p - grad);
		vec3 n_v = normalize(to_view * n_bump);
		vec3 light = normalize(vec3(-0.45, 0.55, 0.7));
		float shade = mix(1.0, 0.5 + 0.8 * max(dot(n_v, light), 0.0), clamp(relief, 0.0, 1.0));
		shade *= 1.0 - depth_darkening * pow(depth, 1.5);          // deep lanes are darker
		if (cloud_shadow > 0.0) {
			// Shadow of the cloud layer: look up the clouds towards the light.
			vec3 lm = normalize(transpose(to_view) * light);
			float lup = max(dot(lm, p), 0.25);
			vec2 ls = vec2(dot(lm, e_lon), dot(lm, e_lat)) / lup * cloud_height;
			vec2 suv = uv + vec2(ls.x / (TAU * max(cos(lat), 0.15)), -ls.y / PI);
			shade *= 1.0 - cloud_shadow * cloud_density(vec2(fract(suv.x), clamp(suv.y, 0.0, 1.0)));
		}

		// Plasma cells also modulate brightness, more on bright (active) areas.
		float s = clamp(t + shimmer * 4.0 * (cells - 0.5) * (0.3 + 0.7 * t), 0.0, 1.0);
		// Stronger contrast than the data scale: deep lanes dark, bright areas glowing.
		col = texture(colormap, vec2(clamp(mix(s, smoothstep(0.05, 0.97, s), contrast), 0.0, 1.0), 0.5)).rgb * shade;
		col *= 1.0 + hdr_gain * pow(s, 5.0);                       // active regions bloom
		col *= 1.0 + limb_brightening * pow(1.0 - mu, 2.0);         // EUV limb brightening
		if (highlight_detail > 0.0) {
			// Above `knee`, compress the brightest channel smoothly towards knee + room
			// and scale all channels alike, so the hue and the gradients are kept.
			float peak = max(col.r, max(col.g, col.b));
			float knee = 0.8;
			float room = 0.4 + 5.0 * (1.0 - highlight_detail) * (1.0 - highlight_detail);   // 1: peaks stop at 1.2
			if (peak > knee) {
				col *= (knee + room * (1.0 - exp(-(peak - knee) / room))) / peak;
			}
		}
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
