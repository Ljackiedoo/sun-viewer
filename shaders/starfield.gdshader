// Procedural star field: one candidate star per cell of a 3-D grid on the
// view direction. Decorative only; kept faint so it never competes with data.
shader_type sky;

uniform float cells = 220.0;
uniform float probability = 0.12;
uniform float brightness = 0.55;
uniform vec3 base_color : source_color = vec3(0.004, 0.005, 0.01);

float hash(vec3 p) {
	p = fract(p * 0.3183099 + vec3(0.1, 0.2, 0.3));
	p *= 17.0;
	return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

void sky() {
	vec3 p = EYEDIR * cells;
	vec3 cell = floor(p);
	float h = hash(cell);
	vec3 col = base_color;
	if (h < probability) {
		vec3 star = cell + vec3(hash(cell + 1.7), hash(cell + 3.1), hash(cell + 5.3));
		float d = length(p - star);
		float size = 0.06 + 0.1 * hash(cell + 7.7);
		float intensity = brightness * smoothstep(size, 0.0, d) * (0.3 + 0.7 * h / probability);
		vec3 tint = mix(vec3(1.0, 0.85, 0.7), vec3(0.75, 0.85, 1.0), hash(cell + 9.1));
		col += tint * intensity;
	}
	COLOR = col;
}
