// The heliospheric current sheet: a thin, glowing, translucent surface.
// A thin emitting layer looks brighter where we see it edge-on (longer path
// through it), which gives the sheet its shape without lighting. Faint bands
// drift outwards: the solar wind flows along the sheet.
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;

uniform vec3 color : source_color = vec3(0.55, 0.78, 1.0);
uniform float intensity = 0.25;
uniform float fade = 1.0;
uniform float flow_speed = 0.12;     // radial fractions per second
uniform bool animate = true;


// A NaN or infinity in one pixel would be smeared over the whole screen by
// the bloom (some GPUs produce them where others do not): never output one.
vec3 safe_color(vec3 c) {
	return all(lessThan(abs(c), vec3(1e4))) ? c : vec3(0.0);
}

void fragment() {
	// Clamp: interpolation can overshoot 1 slightly, and pow() of a negative base is NaN
	// (which the bloom pass then smears over the whole screen).
	float y = clamp(UV.y, 0.0, 1.0);                  // 0 at the source surface, 1 at the outer edge
	float a = smoothstep(0.0, 0.4, y) * pow(1.0 - y, 1.6);   // soft inner edge
	float nl = length(NORMAL);
	float facing = nl > 1e-4 ? abs(dot(NORMAL / nl, VIEW)) : 1.0;
	float edge_on = 1.0 / max(facing, 0.18);
	float bands = 1.0;
	if (animate) {
		bands = 0.75 + 0.25 * sin((y * 18.0 - TIME * flow_speed * 18.0) + UV.x * 1.3);
	}
	// In VR the sheet can pass right through the viewer: fade it out close to
	// the eye instead of filling the view with one blurry slab.
	float near = smoothstep(0.3, 1.2, length(VERTEX));
	ALBEDO = safe_color(color * a * min(edge_on, 2.5) * 0.2 * bands * intensity * fade * near);
}
