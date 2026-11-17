// Real stars as crisp points (scripts/render/star_field.gd builds the mesh).
//
// Every star is a tiny square (four vertices at the same direction, UV = the
// corner). The vertex shader puts the star far away in its true direction
// and spreads the corners out by a few *pixels*, whatever the distance or
// screen: a star is a point of light, so it has no size of its own, only a
// brightness. The fragment shader draws a soft dot (a Gaussian about one
// pixel wide): narrower would flicker as the head moves (the dot would fall
// between pixel centres), wider would look blurry. Bright stars get a
// slightly larger core and a faint halo, the way the eye sees them; bloom
// adds the rest.
//
// The stars sit at the same depth as the far sky (in front of nothing), so
// the Sun and the planets hide the ones behind them.
//
// Mesh attributes:
//   VERTEX  unit direction in ICRS (the node's basis turns ICRS into the room)
//   UV      corner, -1..1
//   COLOR   rgb: colour (linear), a: unused
//   UV2     x: apparent magnitude
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, skip_vertex_transform, fog_disabled;

uniform float distance = 1500.0;          // metres: far beyond everything else in the room
uniform float brightness = 1.0;           // the Picture slider "Stars and sky"
uniform float faintest = 7.5;             // magnitude drawn at `faint_level`
uniform float faint_level = 0.08;         // peak brightness of the faintest stars
uniform float contrast = 0.55;            // 1 = true flux ratios (Sirius 2500x a mag 7 star); less is kinder to a screen
uniform float core_px = 0.62;             // sigma of the dot, pixels

varying vec2 v_corner;
varying vec3 v_color;
varying float v_sigma;
varying float v_halo;


// A NaN or infinity in one pixel would be smeared over the whole screen by
// the bloom (some GPUs produce them where others do not): never output one.
vec3 safe_color(vec3 c) {
	return all(lessThan(abs(c), vec3(1e4))) ? c : vec3(0.0);
}

void vertex() {
	vec3 p = (MODELVIEW_MATRIX * vec4(VERTEX * distance, 1.0)).xyz;
	float mag = UV2.x;
	float px = 2.0 * abs(p.z) / (PROJECTION_MATRIX[1][1] * VIEWPORT_SIZE.y);   // view units per pixel
	float bright = max(0.0, 3.5 - mag);       // 0 for all but the ~300 brightest
	v_sigma = core_px * (1.0 + 0.16 * bright);
	v_halo = 0.06 * bright;
	float extent = mix(3.0 * v_sigma, 9.0, step(0.001, v_halo));   // pixels covered by the square
	VERTEX = p + vec3(UV * extent * px, 0.0);
	v_corner = UV * extent;
	float level = faint_level * pow(10.0, -0.4 * (mag - faintest) * contrast);
	v_color = COLOR.rgb * level * brightness;
}

void fragment() {
	float r2 = dot(v_corner, v_corner);       // squared distance from the star, pixels
	float core = exp(-0.5 * r2 / (v_sigma * v_sigma));
	float halo = v_halo * exp(-sqrt(r2) / 2.2) * (1.0 - smoothstep(6.0, 9.0, sqrt(r2)));
	ALBEDO = safe_color(v_color * (core + halo));
}
