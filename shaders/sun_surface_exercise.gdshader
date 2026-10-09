shader_type spatial;
render_mode unshaded;
// Workbook A4/A5: paint a plate carree map onto the Sun.
// Work through the TODOs in order; the placeholder line keeps the shader valid meanwhile.

uniform sampler2D surface_map : source_color, filter_linear, repeat_enable;
uniform bool show_grid = true;

varying vec3 obj_pos;   // passes the object-space position from vertex() to fragment()

void vertex() {
	// TODO 1: store this vertex's object-space position (VERTEX) in obj_pos.
}

void fragment() {
	vec3 g = normalize(obj_pos);      // unit vector from the Sun's centre to this point

	// TODO 2: convert g from Godot axes to Carrington axes (workbook section A5).
	vec3 c = g;

	// TODO 3: longitude in [0, 2*PI) and latitude in [-PI/2, PI/2] from c.
	//         atan(y, x) gives an angle in (-PI, PI]; asin gives latitude.
	float lon = 0.0;
	float lat = 0.0;

	// TODO 4: map (lon, lat) to texture coordinates uv in [0,1]^2 (u: longitude, v: 0 at the
	//         north pole) and sample the texture: vec3 col = texture(surface_map, uv).rgb;
	vec3 col = vec3(0.5 + 0.5 * c.y);   // placeholder: brightness varies along one axis

	// TODO 5: if show_grid, brighten pixels within ~0.4 deg of every 30-degree meridian and parallel.

	ALBEDO = col;
}
