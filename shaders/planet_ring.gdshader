// Saturn's rings on a flat square: the fragment shader keeps only the
// annulus and paints its rings by distance from the centre (C ring, the
// bright B ring, the dark Cassini division, the A ring), in planet radii.
shader_type spatial;
render_mode unshaded, cull_disabled, blend_mix, depth_draw_opaque;

uniform vec3 sun_local;
uniform float planet_radius = 1.0;

varying vec3 local_pos;

void vertex() {
	local_pos = VERTEX;
}

void fragment() {
	float r = length(local_pos.xz) / planet_radius;
	float density = 0.25 * smoothstep(1.23, 1.26, r) * (1.0 - step(1.52, r))       // C ring: faint
		+ 0.9 * step(1.52, r) * (1.0 - step(1.95, r))                              // B ring: bright
		+ 0.6 * step(2.03, r) * (1.0 - smoothstep(2.25, 2.28, r));                 // A ring
	density *= 0.85 + 0.15 * sin(r * 140.0);                                     // fine ringlets
	if (density < 0.01) {
		discard;
	}
	// The planet's shadow: points behind the planet as seen from the Sun.
	vec3 to_sun = normalize(sun_local);
	vec3 p = local_pos / planet_radius;
	float behind = dot(p, to_sun) < 0.0 && length(p - dot(p, to_sun) * to_sun) < 1.0 ? 0.15 : 1.0;
	float lit = 0.35 + 0.65 * sqrt(abs(to_sun.y));                               // sunlight grazing the ring plane
	ALBEDO = vec3(0.88, 0.80, 0.64) * lit * behind;
	ALPHA = density;
}
