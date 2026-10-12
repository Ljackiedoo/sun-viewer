// Translucent source surface (r = rss) coloured by Br, with the polarity
// inversion line (the base of the heliospheric current sheet) drawn on top.
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never;

uniform sampler2D data_tex : filter_linear, repeat_enable;
uniform sampler2D colormap : source_color, filter_linear, repeat_disable;
uniform float br_max = 1.0;
uniform float opacity : hint_range(0.0, 1.0) = 0.25;
uniform bool hcs_only = false;
uniform vec3 hcs_color : source_color = vec3(1.0, 0.9, 0.3);

varying vec3 carrington_pos;

void vertex() {
	carrington_pos = VERTEX;
}

void fragment() {
	vec3 p = normalize(carrington_pos);
	float lon = atan(p.y, p.x);
	float lat = asin(clamp(p.z, -1.0, 1.0));
	vec2 uv = vec2(fract(lon / TAU), clamp(0.5 - lat / PI, 0.0, 1.0));
	float br = texture(data_tex, uv).r;

	float t = clamp(0.5 + 0.5 * br / max(br_max, 1e-6), 0.0, 1.0);
	vec3 col = texture(colormap, vec2(t, 0.5)).rgb;
	float a = hcs_only ? 0.0 : opacity * (0.3 + 0.7 * abs(2.0 * t - 1.0));

	// Zero contour of Br, ~1.5 px wide regardless of distance.
	float hcs = 1.0 - smoothstep(0.0, 1.5 * fwidth(br), abs(br));
	col = mix(col, hcs_color, hcs);
	a = max(a, hcs * 0.95);

	ALBEDO = col;
	ALPHA = a;
}
