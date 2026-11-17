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
//
// Stereo (VR): everything that depends on where the viewer is uses the
// position of the eye being drawn (eye_position()), not the centre of the
// head. Both eyes are drawn in one pass (multiview); CAMERA_POSITION_WORLD is
// the same for both, so depth computed from it would be identical in the two
// images and read as flat paint on a ball.
//
// Textures are mipmapped and read with explicit derivatives (textureGrad):
// a head in VR never stops moving, and unfiltered minification sparkles.
shader_type spatial;
render_mode unshaded, cull_back;

// --- data (current and previous snapshot) ------------------------------------
// Single-channel float textures, row 0 = north, column 0 = lon 0.
uniform sampler2D data_tex : filter_linear_mipmap_anisotropic, repeat_enable;       // selected layer
uniform sampler2D data_prev : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D comp_tex : filter_linear_mipmap_anisotropic, repeat_enable;       // composite 2nd channel (171)
uniform sampler2D comp_prev : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D age_tex : filter_linear, repeat_enable;
uniform sampler2D synth_tex : filter_linear, repeat_enable;      // 1 = synthesised
uniform float blend = 1.0;                // 0 = previous snapshot, 1 = current

uniform int scale_mode = 0;               // 0 log, 1 linear symmetric [-a, a], 2 linear
uniform vec2 display_range = vec2(10.0, 3000.0);
uniform vec2 comp_range = vec2(10.0, 3000.0);
uniform bool use_composite = false;
uniform float comp_weight = 0.55;
// Third channel of the composite (193 A, ~1.5 million K): sets the colour
// temperature, from deep red over coronal holes to white-gold over active regions.
uniform sampler2D hot_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D hot_prev : filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec2 hot_range = vec2(10.0, 3000.0);
uniform bool use_hot = false;
uniform float heat_tint = 0.8;            // 0 = one palette for everything
// With all three channels: how much each makes the picture (304, 171, 193 A).
// 171 A carries the loops; 193 A the smooth corona and the dark coronal
// holes; 304 A, at this resolution mostly a grainy network, only a little.
uniform vec3 comp_weights = vec3(0.15, 0.6, 0.25);
uniform float explore_gamma = 0.62;       // < 1 lifts the middle of the scale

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
// Relief is lit from a direction fixed in the room (world space), so the
// shading stays put when the head turns or tilts: it reads as shape, not as
// a pattern painted on the glass. Tilted towards each surface point's own
// horizon, so the Sun as a whole is not shaded like a lit planet.
uniform vec3 light_world = vec3(-0.35, 1.0, 0.3);
uniform float limb_brightening = 0.6;
uniform vec3 rim_color : source_color = vec3(1.0, 0.55, 0.2);
uniform float rim_strength = 1.4;
// Multi-scale detail enhancement (after Morgan & Druckmueller 2014, "MGN",
// the processing behind many published SDO pictures): at each of several
// scales, the difference between a pixel and its surroundings, compressed
// with atan and added back. Fine loops, filaments and network stand out
// without the large-scale brightness being changed. 0 = off.
uniform float detail_gain = 0.0;
// Sharper sampling close up: bicubic (Catmull-Rom) where a texel covers
// more than a pixel, instead of the bilinear blur.
uniform bool sharp = true;
// The surface boils: the picture is read through a slowly churning,
// evolving turbulence (a few texels of displacement at two scales) and its
// bright parts flicker. The structure stays the data's, but it never stands
// still, the way gas at a million degrees does not. 0 = still.
uniform float boil = 0.0;                 // displacement, in texels
uniform float boil_rate = 0.25;           // how fast the turbulence evolves
uniform float flicker = 0.0;              // brightness flicker of bright structure
uniform float shimmer = 0.0;              // plasma detail amplitude: 0 = off
uniform float detail_scale = 40.0;        // plasma cells per radian (granulation-like scale)
uniform float detail_relief = 0.8;        // how strongly the plasma detail bumps the surface
uniform float boil_speed = 0.08;
// Depth (parallax occlusion mapping): brightness is read as height, bright on
// top, dark lanes deep. The surface is ray-marched per pixel, so deep regions
// slide behind higher ones as the view changes (real stereo depth in VR).
uniform int depth_steps = 0;              // 0 = off
uniform float depth_scale = 0.02;         // depth of the darkest lanes, in R_sun
uniform float depth_darkening = 0.25;     // deep regions are shaded darker
// Relief and depth follow broad shapes only (mip levels this much coarser
// than the picture): a glowing gas has domes and valleys, not the crumbly
// grain of rock that per-texel bumps give it.
uniform float shape_lod = 2.5;

// --- overlays ----------------------------------------------------------------
uniform bool show_age = false;
uniform float age_max_days = 14.0;
uniform bool show_synthetic = false;
uniform bool show_graticule = false;
uniform float graticule_step_deg = 30.0;

varying vec3 carrington_pos;


// A NaN or infinity in one pixel would be smeared over the whole screen by
// the bloom (some GPUs produce them where others do not): never output one.
vec3 safe_color(vec3 c) {
	return all(lessThan(abs(c), vec3(1e4))) ? c : vec3(0.0);
}

void vertex() {
	carrington_pos = VERTEX;
}

// Normalise a raw data value to ~0..1 using the display range (0 = range.x, 1 = range.y).
//EUV spans 3 orders of magnitude, so log scale is the default. Linear symmetric is for
// magnetograms, where the range is [-a, a]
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

// Catmull-Rom (bicubic) filtering with 9 bilinear reads (the weights of
// neighbouring taps folded into the hardware's linear filter). Sharper than
// bilinear when a texel is bigger than a pixel, without the blockiness of
// nearest-neighbour.
float catmull_rom(sampler2D tex, vec2 uv) {
	vec2 size = vec2(textureSize(tex, 0));
	vec2 sp = uv * size;
	vec2 t1 = floor(sp - 0.5) + 0.5;
	vec2 f = sp - t1;
	vec2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
	vec2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
	vec2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
	vec2 w3 = f * f * (-0.5 + 0.5 * f);
	vec2 w12 = w1 + w2;
	vec2 p0 = (t1 - 1.0) / size;
	vec2 p3 = (t1 + 2.0) / size;
	vec2 p12 = (t1 + w2 / w12) / size;
	float r = 0.0;
	r += textureLod(tex, vec2(p0.x, p0.y), 0.0).r * w0.x * w0.y;
	r += textureLod(tex, vec2(p12.x, p0.y), 0.0).r * w12.x * w0.y;
	r += textureLod(tex, vec2(p3.x, p0.y), 0.0).r * w3.x * w0.y;
	r += textureLod(tex, vec2(p0.x, p12.y), 0.0).r * w0.x * w12.y;
	r += textureLod(tex, vec2(p12.x, p12.y), 0.0).r * w12.x * w12.y;
	r += textureLod(tex, vec2(p3.x, p12.y), 0.0).r * w3.x * w12.y;
	r += textureLod(tex, vec2(p0.x, p3.y), 0.0).r * w0.x * w3.y;
	r += textureLod(tex, vec2(p12.x, p3.y), 0.0).r * w12.x * w3.y;
	r += textureLod(tex, vec2(p3.x, p3.y), 0.0).r * w3.x * w3.y;
	return r;
}

// One texture read: `how` 0 = mip level from the derivatives `g`, 1 = the
// given mip level `lod`, 2 = bicubic.
float fetch(sampler2D tex, vec2 uv, vec4 g, float lod, int how) {
	if (how == 0) {
		return textureGrad(tex, uv, g.xy, g.zw).r;
	} else if (how == 1) {
		return textureLod(tex, uv, lod).r;
	}
	return catmull_rom(tex, uv);
}

// One channel, ~0..1 (NO_DATA where there is none; data darker than the
// display range is slightly negative), cross-faded between snapshots.
const float NO_DATA = -1000.0;
float mapped(sampler2D cur, sampler2D prv, vec2 range, int mode, vec2 uv, vec4 g, float lod, int how) {
	float a = fetch(cur, uv, g, lod, how);
	if (isnan(a)) {
		return NO_DATA;
	}
	float t = map_value(a, range, mode);
	if (blend < 0.999) {
		float b = fetch(prv, uv, g, lod, how);
		if (!isnan(b)) {
			t = mix(map_value(b, range, mode), t, blend);
		}
	}
	return t;
}

// The channels at uv: x the layer (304 A in the composite), y 171 A, z 193 A
// (NO_DATA where a channel is not used or has no data).
vec3 channels(vec2 uv, vec4 g, float lod, int how) {
	vec3 c = vec3(mapped(data_tex, data_prev, display_range, scale_mode, uv, g, lod, how), NO_DATA, NO_DATA);
	if (use_composite) {
		c.y = mapped(comp_tex, comp_prev, comp_range, 0, uv, g, lod, how);
		if (use_hot) {
			c.z = mapped(hot_tex, hot_prev, hot_range, 0, uv, g, lod, how);
		}
	}
	return c;
}

// The displayed level from the channels: the layer, or 304 and 171 A mixed.
// -1 = no data (the callers' convention), else >= 0.
float combine(vec3 c) {
	if (c.x <= NO_DATA) {
		return -1.0;
	}
	float t = c.x;
	if (use_composite && c.y > NO_DATA) {
		if (use_hot && c.z > NO_DATA) {
			t = dot(c, comp_weights) / (comp_weights.x + comp_weights.y + comp_weights.z);
		} else {
			t = mix(t, c.y, comp_weight);
		}
	}
	return scale_top(t);
}

// Value in 0..1 at uv (NaN-aware), cross-faded between snapshots. `g` holds
// the uv derivatives (dx, dy) that pick the mipmap level.
float level(vec2 uv, vec4 g) {
	return combine(channels(uv, g, 0.0, 0));
}

// Unit-sphere position -> texture coordinates of the equirectangular data maps.
vec2 lonlat_uv(vec3 p) {
	float lon = atan(p.y, p.x); // -PI..PI
	float lat = asin(clamp(p.z, -1.0, 1.0)); // -PI/2..PI/2
	return vec2(fract(lon / TAU), clamp(0.5 - lat / PI, 0.0, 1.0)); // 0..1 in uv, 0 = north, 0.5 = equator, 1 = south
}

#include "res://shaders/noise.gdshaderinc"

// Boiling plasma cells: domain-warped turbulence, inverted so that bright
// cells are separated by dark lanes (like granulation). Returns ~0..1.
// `fp` is the size of a pixel on the unit sphere: octaves finer than about
// two pixels fade out instead of flickering.
float plasma(vec3 p, float t, float fp) {
	vec3 q = p * detail_scale;
	vec3 w = vec3(gnoise_quintic(q * 0.45 + vec3(0.0, 0.0, t)),
	              gnoise_quintic(q * 0.45 + vec3(5.2, 1.3, t)),
	              gnoise_quintic(q * 0.45 + vec3(2.1, 7.7, t))); //three independent noise fields for domain warping
	q += w * 1.6;
	//domain warping: the noise field is used to perturb the coordinates of itself, so that the cells are irregular and swirling instead of a regular grid. The three independent noise fields are used to perturb x, y and z separately.
	float f = 0.0;
	float amp = 0.55;
	float freq = detail_scale;
	for (int o = 0; o < 3; o++) {
		float keep = 1.0 - smoothstep(0.2, 0.45, freq * fp);
		f += amp * mix(0.35, abs(gnoise_quintic(q + vec3(0.0, 0.0, t * (1.0 + float(o))))), keep);
		q *= 2.07;
		freq *= 2.07;
		amp *= 0.5;
	}
	return clamp(1.0 - 1.7 * f, 0.0, 1.0);
}

void fragment() {
	vec3 p = normalize(carrington_pos);
	float lon = atan(p.y, p.x);
	float lat = asin(clamp(p.z, -1.0, 1.0));
	vec2 uv = lonlat_uv(p);
	// uv derivatives for the mip level. Where longitude wraps, uv.x jumps from 1
	// to 0 between neighbouring pixels; the real change is that minus one turn.
	vec2 gdx = dFdx(uv);
	vec2 gdy = dFdy(uv);
	gdx.x -= round(gdx.x);
	gdy.x -= round(gdy.x);
	vec4 g = vec4(gdx, gdy);
	float t = level(uv, g);

	mat3 to_view = mat3(VIEW_MATRIX) * mat3(MODEL_MATRIX);   // model -> view space (directions only)
	vec3 n_geo = normalize(to_view * p);
	float mu = clamp(dot(n_geo, normalize(VIEW)), 0.0, 1.0);
	// The eye being drawn, in the Sun's (Carrington) frame.
	vec3 eye_world = (INV_VIEW_MATRIX * vec4(EYE_OFFSET, 1.0)).xyz;
	vec3 cam = (inverse(MODEL_MATRIX) * vec4(eye_world, 1.0)).xyz;

	// Local tangent frame on the sphere: east (towards increasing lon) and north.
	vec3 e_lon = vec3(-sin(lon), cos(lon), 0.0);
	vec3 e_lat = vec3(-sin(lat) * cos(lon), -sin(lat) * sin(lon), cos(lat));
	//adding depth
	float depth = 0.0;                    // 0 = top of the height field, 1 = deepest
	if (explore && depth_steps > 0 && t >= 0.0) {
		// Parallax occlusion mapping in the local tangent frame (east, north, up).
		// Each eye marches its own ray, so the two images differ the way they
		// would for a real sunken surface: stereo depth.
		vec3 v = normalize(cam - carrington_pos);
		float up = dot(v, p);
		// Less depth towards the limb, where grazing rays would shift too far.
		float scale = depth_scale * smoothstep(0.12, 0.6, up);
		vec2 shift = -vec2(dot(v, e_lon), dot(v, e_lat)) / max(up, 0.12) * scale;   // while ray sinks one unit of depth, it moves sideways by (sideways part / up)*depth. shift is sideways distance at full depth
		vec2 full = vec2(shift.x / (TAU * max(cos(lat), 0.15)), -shift.y / PI);    // converts distance in uv
		
		// Ray March: March from the top (depth 0) downwards in n equal steps until the ray
		// dips below the height field (map_d = how deep the surface is here).
		float n = float(depth_steps); // depth steps
		vec2 step_uv = full / n;
		vec2 cur = uv;
		float cur_d = 0.0;
		vec4 gs = g * exp2(shape_lod);        // a coarser height field
		float map_d = 1.0 - max(level(cur, gs), 0.0);
		float prev_map = map_d;
		float prev_d = 0.0;
		//fixed upper bound on the number of steps, so that the shader doesn't run forever if the ray never dips below the surface (e.g. looking straight down at a flat region)
		for (int i = 0; i < 48; i++) {
			if (i >= depth_steps || cur_d >= map_d) { // ray has gone below the surface
				break;
			}
			prev_map = map_d;
			prev_d = cur_d;
			cur += step_uv;
			cur_d += 1.0 / n;
			map_d = 1.0 - max(level(cur, gs), 0.0);
		}
		// Refine between the last two samples: linearly interpolate to where the ray
		// crossed the surface, then re-read the data there.
		float after = map_d - cur_d; // <= 0: ray below surface
		float before = prev_map - prev_d; // >= 0: ray above surface
		float w = clamp(after / (after - before + 1e-6), 0.0, 1.0);
		uv = mix(cur, cur - step_uv, w);
		uv = vec2(fract(uv.x), clamp(uv.y, 0.0, 1.0));
		depth = mix(cur_d, prev_d, w);
		t = level(uv, g);
	}

	// Explore: the picture's own level, sharper and with its fine structure
	// brought out (the relief and depth above keep using the plain level).
	float heat = 0.5;
	float t_show = t;
	if (explore && t >= 0.0) {
		vec2 tsz = vec2(textureSize(data_tex, 0));
		float texels = max(length(gdx * tsz), length(gdy * tsz));     // texels per pixel
		vec2 uv_b = uv;
		float tt = TIME * boil_rate;
		if (boil > 0.0) {
			// Two scales of turbulence (~1/25 and ~1/70 of a radian), each a pair
			// of noise fields evolving in time: the displacement is smooth, so
			// structures wobble and churn instead of jittering.
			vec3 q = p * 25.0;
			vec2 w = vec2(gnoise(q + vec3(0.0, 0.0, tt)), gnoise(q + vec3(7.1, 3.3, tt)));
			vec3 q2 = p * 70.0;
			w += 0.55 * vec2(gnoise(q2 + vec3(1.3, 0.0, tt * 1.8)), gnoise(q2 + vec3(2.7, 9.1, tt * 1.8)));
			uv_b = uv + w * boil / tsz * vec2(1.0 / max(cos(lat), 0.2), 1.0);
			uv_b.x = fract(uv_b.x);
		}
		vec3 ch = channels(uv_b, g, 0.0, (sharp && texels < 0.8) ? 2 : 0);
		t_show = combine(ch);
		if (detail_gain > 0.0 && t_show >= 0.0) {
			// Multi-scale detail: compare with ever coarser mipmaps (each twice as
			// wide), compress each difference with atan, add them up.
			float lod0 = log2(max(texels, 1.0));
			// The two finest scales are left alone (on a 2048-wide map they are
			// mostly network grain); only loop- and filament-sized structure.
			float d = 0.0;
			for (int k = 3; k <= 6; k++) {
				float around = combine(channels(uv_b, g, lod0 + float(k), 1));
				float w = k <= 4 ? 0.4 : 0.3;
				d += w * atan(5.0 * (t_show - around)) * 0.6366;   // 2/pi: -1..1
			}
			t_show = clamp(t_show + detail_gain * 0.22 * d, 0.0, 1.0);
		}
		if (use_hot && ch.z > NO_DATA) {
			heat = smoothstep(0.15, 0.95, ch.z);
		}
		// Tone curve: the display ranges come from the science colour tables,
		// where the quiet Sun sits at a quarter of the scale (deep red: a
		// dark, cooling-lava look). The Sun is a light source: lift the middle
		// with a gamma, so the quiet Sun glows orange and only coronal holes
		// and filaments stay dark. Local contrast comes from the detail
		// enhancement instead of from crushing the shadows.
		t = pow(max(t_show, 0.0), explore_gamma);
		if (flicker > 0.0) {
			// Bright structure flickers, faster at small scales.
			float fl = gnoise(p * 60.0 + vec3(0.0, 0.0, tt * 3.0)) + 0.5 * gnoise(p * 150.0 - vec3(0.0, tt * 5.0, 0.0));
			t = clamp(t * (1.0 + flicker * fl * smoothstep(0.3, 0.9, t)), 0.0, 1.0);
		}
	}

	vec3 col;
	if (t < 0.0) {
		col = nodata_color;
	} else if (!explore) { //if mode is science, just use the colour table, no shading or overlays
		col = texture(colormap, vec2(t, 0.5)).rgb;
	} else {
		// Relief from two height fields:
		//   * the data itself (large scale: active regions, loops, coronal holes),
		//   * animated plasma cells (small scale, purely decorative).
		// The data gradient is taken over at least one pixel's footprint (and one
		// texel), so far away it is smooth instead of noisy.
		vec2 tex_size = vec2(textureSize(data_tex, 0));
		vec2 duv = max(1.0 / tex_size, 0.5 * vec2(max(abs(gdx.x), abs(gdy.x)), max(abs(gdx.y), abs(gdy.y))))
				* exp2(shape_lod);
		vec4 gs = g * exp2(shape_lod);
		// Slope per radian (lon: one turn of uv.x is TAU, lat: uv.y spans PI).
		vec2 k = relief * 0.0736 / (2.0 * duv * vec2(TAU, PI));
		vec3 grad = vec3(0.0);
		if (relief > 0.0) {                   // 4 more reads of 2-4 textures: skipped on Performance
			float tx = level(uv + vec2(duv.x, 0.0), gs) - level(uv - vec2(duv.x, 0.0), gs);
			float ty = level(uv - vec2(0.0, duv.y), gs) - level(uv + vec2(0.0, duv.y), gs);
			grad = k.x * tx / max(cos(lat), 0.15) * e_lon + k.y * ty * e_lat;
		}
		float cells = 0.5;
		if (shimmer > 0.0) {
			float tt = TIME * boil_speed;
			float eps = 0.35 / detail_scale;
			float fp = length(fwidth(p));
			cells = plasma(p, tt, fp);
			float cx = plasma(normalize(p + e_lon * eps), tt, fp);
			float cy = plasma(normalize(p + e_lat * eps), tt, fp);
			grad += detail_relief * relief * ((cx - cells) * e_lon + (cy - cells) * e_lat) / (eps * detail_scale) * 0.6;
		}
		// Tilt the normal against the brightness gradient: bright = raised.
		vec3 n_bump = normalize(p - grad);
		// World-fixed light, brought into the Sun's frame and tilted to 45 degrees
		// above each point's horizon at most: only the bumps are shaded.
		vec3 lm = normalize(transpose(mat3(MODEL_MATRIX)) * light_world);
		vec3 l_loc = normalize(p + (lm - p * dot(lm, p)));
		float shade = clamp(1.0 + 1.1 * relief * (dot(n_bump, l_loc) - dot(p, l_loc)), 0.3, 1.8);
		shade *= 1.0 - depth_darkening * pow(depth, 1.5);          // deep lanes are darker

		// Plasma cells also modulate brightness, more on bright (active) areas.
		float s = clamp(t + shimmer * 4.0 * (cells - 0.5) * (0.3 + 0.7 * t), 0.0, 1.0);
		// Stronger contrast than the data scale: deep lanes dark, bright areas glowing.
		col = texture(colormap, vec2(clamp(mix(s, smoothstep(0.05, 0.97, s), contrast), 0.0, 1.0), 0.5)).rgb * shade;
		// Colour temperature from the hot channel: coronal holes and quiet Sun
		// redder, active regions towards white-gold.
		col *= mix(vec3(1.0), mix(vec3(1.0, 0.62, 0.5), vec3(1.0, 1.05, 1.15), heat), heat_tint);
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

	// --- overlays, drawn over the final colour ---
	if (show_age && t >= 0.0) {   // tint by how old the data at this pixel is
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
		float hatch = step(0.5, fract(dot(p, vec3(1.0, 1.0, 1.0)) * 30.0));   // diagonal stripes across the sphere
		vec3 mark = vec3(0.25, 0.85, 1.0);
		col = mix(col, mark * (explore ? 1.2 : 1.0), clamp(step(0.5, m) * (0.1 + 0.22 * hatch) + edge, 0.0, 1.0));
	}
	if (show_graticule) {
		vec2 g = vec2(degrees(lon), degrees(lat)) / graticule_step_deg;
		vec2 d = abs(fract(g + 0.5) - 0.5) / fwidth(g);   // distance to the nearest line, in pixels
		float line = 1.0 - clamp(min(d.x, d.y) - 0.5, 0.0, 1.0);
		col = mix(col, vec3(0.55, 0.85, 1.0), line * 0.45);
	}
	ALBEDO = safe_color(col);
}
