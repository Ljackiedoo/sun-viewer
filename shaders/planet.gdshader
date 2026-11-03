// A planet: a sphere lit by the Sun, with a simple painted surface.
//
// Lighting is the oldest model in computer graphics, Lambert's cosine law: a
// surface facing the light gets all of it, one at an angle gets cos(angle) of
// it, and the far side none. The Sun's position comes in as `sun_local` in
// the planet's own coordinates, so normal and light direction are compared
// in the same space without any matrices. The surface pattern is noise
// (look 0: rocky), stripes along latitude bent by noise (1: gas giants and
// Venus's clouds) or oceans, land, ice and clouds (2: Earth). Decoration,
// not maps.
shader_type spatial;
render_mode unshaded, cull_back;

#include "res://shaders/noise.gdshaderinc"

uniform vec3 sun_local;
uniform vec3 color_a : source_color = vec3(0.5);
uniform vec3 color_b : source_color = vec3(0.3);
uniform int look = 0;
uniform float bands = 0.0;
uniform float seed = 0.0;

varying vec3 local_pos;
varying vec3 local_normal;

void vertex() {
	local_pos = VERTEX;
	local_normal = NORMAL;
}

vec3 surface(vec3 n) {
	float lat = n.y;                             // the sphere's pole is its y axis
	vec3 s = n + seed;
	if (look == 1) {
		float wobble = 0.35 * gnoise(s * vec3(3.0, 9.0, 3.0)) + 0.12 * gnoise(s * 14.0);
		float t = 0.5 + 0.5 * sin((asin(lat) * bands + wobble) * PI);
		return mix(color_a, color_b, t);
	}
	if (look == 2) {
		float land = smoothstep(0.08, 0.16, gnoise(s * 2.2) + 0.45 * gnoise(s * 5.0));
		vec3 c = mix(color_a, color_b, land);
		c = mix(c, vec3(0.9), smoothstep(0.82, 0.88, abs(lat)));               // ice caps
		float cloud = smoothstep(0.1, 0.5, gnoise(s * 4.0 + 7.0) + 0.5 * gnoise(s * 11.0));
		return mix(c, vec3(0.95), cloud * 0.7);
	}
	float n1 = gnoise(s * 5.0) + 0.5 * gnoise(s * 13.0);
	return mix(color_a, color_b, smoothstep(-0.4, 0.4, n1));
}

void fragment() {
	vec3 n = normalize(local_normal);
	vec3 to_sun = normalize(sun_local - local_pos);
	float lambert = max(dot(n, to_sun), 0.0);
	// A faint night side so planets do not vanish against the sky.
	ALBEDO = surface(n) * (1.1 * lambert + 0.03);
}
