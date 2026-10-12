// Photosphere / low corona: maps a Carrington plate-carree data texture onto
// the unit sphere and applies a scientific colour scale.
//
// The mesh lives in the Carrington frame (model space x -> lon 0, z -> north),
// so lon/lat come straight from the model-space position. No UVs needed, and
// therefore no seam or pole artefacts from the sphere tessellation.
shader_type spatial;
render_mode unshaded, cull_back;

// Single-channel float data, row 0 = north, column 0 = lon 0 (see python/sunpipe/grids.py).
uniform sampler2D data_tex : filter_linear, repeat_enable;
uniform sampler2D age_tex : filter_linear, repeat_enable;
uniform sampler2D colormap : source_color, filter_linear, repeat_disable;
uniform sampler2D age_colormap : source_color, filter_linear, repeat_disable;

uniform int scale_mode = 0;              // 0: log, 1: linear symmetric [-a, a], 2: linear
uniform vec2 display_range = vec2(10.0, 3000.0);
uniform float brightness = 1.0;
uniform vec3 nodata_color : source_color = vec3(0.06, 0.06, 0.07);

uniform bool show_age = false;           // tint by how old the data is
uniform float age_max_days = 27.0;
uniform bool show_graticule = false;
uniform float graticule_step_deg = 30.0;

varying vec3 carrington_pos;

void vertex() {
	carrington_pos = VERTEX;
}

float map_value(float v) {
	if (scale_mode == 0) {
		float lo = log(max(display_range.x, 1e-6));
		float hi = log(max(display_range.y, display_range.x * 1.0001));
		return (log(max(v, 1e-6)) - lo) / (hi - lo);
	} else if (scale_mode == 1) {
		return 0.5 + 0.5 * v / max(abs(display_range.y), 1e-6);
	}
	return (v - display_range.x) / max(display_range.y - display_range.x, 1e-6);
}

void fragment() {
	vec3 p = normalize(carrington_pos);
	float lon = atan(p.y, p.x);                      // -pi..pi
	float lat = asin(clamp(p.z, -1.0, 1.0));
	vec2 uv = vec2(fract(lon / TAU), clamp(0.5 - lat / PI, 0.0, 1.0));

	float v = texture(data_tex, uv).r;
	vec3 col;
	if (isnan(v) || isinf(v)) {
		col = nodata_color;
	} else {
		float t = clamp(map_value(v), 0.0, 1.0);
		col = texture(colormap, vec2(t, 0.5)).rgb * brightness;
		if (show_age) {
			float age = texture(age_tex, uv).r;
			if (!isnan(age)) {
				vec3 tint = texture(age_colormap, vec2(clamp(age / age_max_days, 0.0, 1.0), 0.5)).rgb;
				col = mix(col, tint * (0.35 + 0.65 * t), 0.65);
			}
		}
	}

	if (show_graticule) {
		float lon_deg = degrees(lon);
		float lat_deg = degrees(lat);
		vec2 g = vec2(lon_deg, lat_deg) / graticule_step_deg;
		vec2 d = abs(fract(g + 0.5) - 0.5) / fwidth(g);
		float line = 1.0 - clamp(min(d.x, d.y) - 0.5, 0.0, 1.0);
		col = mix(col, vec3(0.55, 0.85, 1.0), line * 0.45);
	}
	ALBEDO = col;
}
