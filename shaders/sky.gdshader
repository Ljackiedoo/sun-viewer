// The night sky behind the Sun, placed where it really is.
//
// Drawn on the inside of a huge sphere that follows the camera (main.gd,
// SkyDome), behind everything else, not as Godot's environment sky: an
// environment sky also makes Godot build reflection maps from it every
// frame it changes, which this viewer never uses and which failed on some
// AMD GPUs (and left the desktop view white).
//
// Every pixel of the background asks: which direction am I looking in? That
// direction (world space) is turned into celestial coordinates (ICRS:
// x towards right ascension 0h, z towards the north celestial pole) with
// `world_to_icrs`, which the app updates as the Sun turns, so the stars stay
// fixed relative to the Sun and the planets.
//
// Two ways to paint it:
//   mode 0  a real star map (NASA SVS Deep Star Maps 2020, from ESA Gaia and
//           other surveys), stored as an equirectangular image: one texel per
//           (right ascension, declination), like a world map of the sky
//   mode 1  procedural: random stars, a Milky Way band along the galactic plane
//           and four nearby galaxies at their real positions; no texture memory
//
// With `catalog_stars` the individual stars are drawn by stars.gdshader as
// crisp points (the ~26 000 brightest, at their real positions), and this
// shader only paints what lies behind them: the map with its point-like stars
// clipped down to their surroundings (what is left is the unresolved glow of
// the Milky Way), or the procedural sky without its random stars.
shader_type spatial;
render_mode unshaded, cull_front, fog_disabled, shadows_disabled;

#include "res://shaders/noise.gdshaderinc"

uniform mat3 world_to_icrs = mat3(1.0);
uniform int mode = 1;
uniform sampler2D star_map : source_color, filter_linear_mipmap_anisotropic, repeat_enable, hint_default_black;
uniform float brightness = 1.0;                 // the Picture slider "Stars and sky"
uniform float map_gain = 1.0;                   // linear light of the map's white
uniform vec3 base_color : source_color = vec3(0.004, 0.005, 0.01);
uniform bool catalog_stars = false;

// The galactic frame in ICRS (astropy): north galactic pole, galactic centre
// (in Sagittarius) and galactic longitude 90 deg (= pole x centre).
const vec3 GAL_POLE = vec3(-0.867666, -0.198076, 0.455984);
const vec3 GAL_CENTRE = vec3(-0.054876, -0.873437, -0.483835);
const vec3 GAL_L90 = vec3(0.494109, -0.444830, 0.746982);

// ---------------------------------------------------------------- real map

vec3 star_map_color(vec3 d) {
	// Direction -> (right ascension, declination) -> texture coordinates. The
	// map is centred on RA 0h with RA increasing to the left, north up.
	float ra = atan(d.y, d.x);                   // -PI..PI
	float dec = asin(clamp(d.z, -1.0, 1.0));     // -PI/2..PI/2
	vec2 uv = vec2(0.5 - ra / TAU, 0.5 - dec / PI);
	// The mip level comes from how fast uv changes between neighbouring pixels
	// (dFdx, dFdy). Where RA wraps around, uv.x jumps from 1 to 0 between two
	// pixels: the GPU would think the texture is extremely minified there and
	// pick the blurriest mip, drawing a thin seam down the sky. The real change
	// is the jump minus one whole turn, so take the derivative modulo 1.
	vec2 dx = dFdx(uv);
	vec2 dy = dFdy(uv);
	dx.x -= round(dx.x);
	dy.x -= round(dy.x);
	if (!catalog_stars) {
		return textureGrad(star_map, uv, dx, dy).rgb * map_gain;
	}
	// Star removal: a star is far brighter than the sky a few texels around
	// it, the Milky Way's glow is not. So clip each pixel to a little above
	// the average of its surroundings (a coarser mipmap); read one level
	// softer than the screen needs, so what remains is smooth.
	vec2 size = vec2(textureSize(star_map, 0));
	float lod = log2(max(max(length(dx * size), length(dy * size)), 1.0));
	vec3 fine = textureLod(star_map, uv, lod + 1.0).rgb;
	vec3 around = textureLod(star_map, uv, lod + 3.5).rgb;
	return min(fine, around * 1.35) * map_gain;
}

// ---------------------------------------------------------------- procedural

float hash(vec3 p) {
	p = fract(p * 0.3183099 + vec3(0.1, 0.2, 0.3));
	p *= 17.0;
	return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

// One candidate star per cell of a 3-D grid laid over the direction; a cell
// holds a star with probability `probability`, at a random spot inside it.
// Brightness follows a steep power law, as for real stars: a few bright
// ones, many faint ones. A star smaller than a pixel would flicker as the
// view moves (it falls between pixel centres in one frame and on one in the
// next), so its light is spread over at least one pixel instead: fwidth(p)
// is how far p moves from one pixel to the next, here in cell units.
vec3 stars(vec3 d, float cells, float probability, float bright) {
	vec3 p = d * cells;
	float pixel = length(fwidth(p));             // before any branch: derivatives need all pixels
	vec3 cell = floor(p);
	float h = hash(cell);
	if (h >= probability) {
		return vec3(0.0);
	}
	vec3 star = cell + 0.2 + 0.6 * vec3(hash(cell + 1.7), hash(cell + 3.1), hash(cell + 5.3));
	float size = 0.05 + 0.08 * hash(cell + 7.7);
	float r = max(size, pixel);
	float intensity = bright * (0.03 + pow(hash(cell + 11.3), 5.0)) * (size * size) / (r * r);
	intensity *= smoothstep(r, 0.0, length(p - star));
	return mix(vec3(1.0, 0.82, 0.65), vec3(0.75, 0.85, 1.0), hash(cell + 9.1)) * intensity;
}

// Fractal noise: the same noise at four scales, each twice as fine and half
// as strong, added up. Gives structure at every size, like clouds or coasts.
float fbm(vec3 p) {
	float sum = 0.0;
	float amp = 0.5;
	for (int i = 0; i < 4; i++) {
		sum += amp * gnoise(p);
		p *= 2.03;
		amp *= 0.5;
	}
	return sum;
}

// Unit vector for right ascension / declination in degrees.
vec3 radec(float ra_deg, float dec_deg) {
	float ra = radians(ra_deg);
	float dec = radians(dec_deg);
	return vec3(cos(dec) * cos(ra), cos(dec) * sin(ra), sin(dec));
}

// A galaxy as a soft ellipse on the sky: `size` = visible extent (major,
// minor) in degrees, `pa` = position angle of the major axis, from north
// through east. Uses a small flat patch of sky (tangent plane) around it.
float galaxy(vec3 d, float ra_deg, float dec_deg, vec2 size, float pa_deg) {
	vec3 c = radec(ra_deg, dec_deg);
	if (dot(d, c) < 0.9) {
		return 0.0;                              // more than ~25 deg away
	}
	float ra = radians(ra_deg);
	vec3 east = vec3(-sin(ra), cos(ra), 0.0);
	vec3 north = cross(c, east);
	float pa = radians(pa_deg);
	vec3 major = north * cos(pa) + east * sin(pa);
	vec3 minor = cross(c, major);
	vec2 sigma = radians(size) * 0.25;           // the visible edge is about 2 sigma out
	vec2 q = vec2(dot(d, major), dot(d, minor)) / sigma;
	return exp(-0.5 * dot(q, q));
}

vec3 procedural_sky(vec3 d) {
	// Galactic latitude b (0 on the plane of the Milky Way) and longitude l
	// (0 towards the centre of the galaxy).
	float b = asin(clamp(dot(d, GAL_POLE), -1.0, 1.0));
	float l = atan(dot(d, GAL_L90), dot(d, GAL_CENTRE));
	float towards_centre = 0.5 + 0.5 * cos(l);
	// The disc: we sit inside it, so it wraps around the sky as a band,
	// wider and brighter towards the centre, with clouds of stars along it;
	// a bulge at the centre itself. Noise is the expensive part, so it is
	// only computed where it can show: the band within ~35 deg of the
	// galactic plane, dust within ~12 deg (on a standalone headset, this
	// halves the cost of the whole sky).
	float disc = 0.0;
	vec3 milky_way = vec3(0.0);
	if (abs(b) < 0.6) {
		float width = mix(0.08, 0.17, towards_centre) * (1.0 + 0.6 * fbm(d * 4.0));
		disc = exp(-pow(b / width, 2.0)) * mix(0.2, 1.0, towards_centre * towards_centre);
		disc *= clamp(0.45 + 1.4 * (0.5 + fbm(d * 9.0)), 0.0, 2.0);
		float bulge = exp(-(l * l / 0.06 + b * b / 0.018));
		// Dust near the plane blocks and reddens the light behind it. Ridged
		// noise (1 - |noise|) has sharp crests: thin, branching dark filaments.
		float dust = 0.0;
		if (abs(b) < 0.2) {
			float near_plane = exp(-pow((b + 0.03 * fbm(d * 3.0)) / 0.07, 2.0)) * mix(0.3, 1.0, towards_centre);
			float filaments = smoothstep(0.55, 0.9, 1.0 - abs(2.0 * fbm(d * 6.0 + 4.0)));
			float patches = smoothstep(0.0, 0.25, fbm(d * 8.0 + 9.0));
			dust = clamp(near_plane * (0.6 * filaments + 0.6 * patches), 0.0, 0.92);
		}
		vec3 light = vec3(0.92, 0.9, 0.86) * disc + vec3(1.0, 0.8, 0.58) * bulge * 1.6;
		milky_way = light * (1.0 - dust) * mix(vec3(1.0), vec3(1.0, 0.75, 0.55), dust) * 0.05;
	}

	// Andromeda (with its bright core), Triangulum, and the two Magellanic
	// Clouds, small galaxies that orbit ours, the Clouds with a clumpy texture.
	float m31 = galaxy(d, 10.685, 41.269, vec2(3.2, 1.0), 35.0) + 2.0 * galaxy(d, 10.685, 41.269, vec2(0.5, 0.25), 35.0);
	float m33 = galaxy(d, 23.462, 30.660, vec2(1.0, 0.6), 23.0);
	float lmc = galaxy(d, 80.894, -69.756, vec2(10.0, 8.0), 170.0);
	float smc = galaxy(d, 13.187, -72.829, vec2(5.0, 3.0), 45.0);
	if (lmc + smc > 0.001) {
		lmc *= 0.6 + 1.2 * (0.5 + fbm(d * 40.0));
		smc *= 0.6 + 1.2 * (0.5 + fbm(d * 50.0));
	}
	vec3 galaxies = vec3(0.85, 0.85, 1.0) * (0.03 * m31 + 0.012 * m33 + 0.04 * lmc + 0.03 * smc);

	// Bright stars everywhere; faint ones crowd into the band. With the
	// catalogue the real stars are drawn instead, plus a faint grain of
	// unresolved ones along the band.
	vec3 s = catalog_stars ? stars(d, 400.0, 0.4 * disc, 0.15)
			: stars(d, 150.0, 0.12, 1.6) + stars(d, 400.0, 0.06 + 0.4 * disc, 0.5);
	return milky_way + galaxies + s;
}

varying vec3 sky_dir;

void vertex() {
	// The dome is centred on the camera and not rotated: a vertex's position
	// is its direction from the eye.
	sky_dir = VERTEX;
}

void fragment() {
	vec3 d = normalize(world_to_icrs * normalize(sky_dir));
	vec3 c = mode == 0 ? star_map_color(d) : procedural_sky(d);
	vec3 col = base_color + c * brightness;
	// Never pass on a NaN or infinity: the bloom would smear it over the screen.
	ALBEDO = all(lessThan(abs(col), vec3(1e4))) ? col : base_color;
}
