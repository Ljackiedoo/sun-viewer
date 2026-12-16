# The graphics of the Sun Viewer: a guided tour through the code

This guide walks through the rendering side of the project: the shaders and
the Godot scripts that feed them. For each piece it explains what the code
does (line by line where it matters), which computer-graphics idea is behind
it, and where else that idea shows up, in games, film, maps or medical
imaging. Most sections end with a small *Try it*: a change to make yourself,
and what to look for.

You should know vectors (dot and cross product, normalising) and what a matrix
does to a vector; everything else is introduced along the way. Keep the shader
open next to the text. The Python pipeline is covered in
[HOW_IT_WORKS.md](HOW_IT_WORKS.md); here it only matters that the textures and
meshes arrive ready-made.

To try things, edit a shader and run the viewer, for example with

```bash
godot --path . -- --desktop --snapshot=20170906T0000
```

or press F5 in the editor, which recompiles shaders as you save them.
`git diff` shows what you changed and `git checkout -- shaders/` undoes it.

Contents

- [Part A. Foundations, as this project uses them](#part-a-foundations-as-this-project-uses-them)
- [Part B. The surface: `sun_surface.gdshader`](#part-b-the-surface-sun_surfacegdshader)
- [Part C. Around the Sun: its layers, the sky and the planets](#part-c-around-the-sun-its-layers-the-sky-and-the-planets)
- [Part D. Field lines: from data to glowing ribbons](#part-d-field-lines-from-data-to-glowing-ribbons)
- [Part E. The frame around everything](#part-e-the-frame-around-everything)
- [Part F. Reading list](#part-f-reading-list)

---

## Part A. Foundations, as this project uses them

### A1. What happens to a frame

Every frame (72 to 90 times a second in VR), the GPU turns triangles into
pixels:

```
CPU (GDScript)                          GPU
──────────────                          ───────────────────────────────────────────────────────────
scene tree: nodes with                   for every vertex:   vertex()     → position on screen
  transforms, meshes,          ──►      rasterisation:      which pixels each triangle covers
  materials (shader + uniforms)          for every pixel:    fragment()   → colour (+ alpha)
                                         blending / depth:   combine with what is already there
                                         post-processing:    glow (bloom), tone mapping
                                                                         → screen
```

A mesh is a list of vertices (a position plus extras like a normal, UV or
colour) and the triangles between them. A material is a shader plus the values
of its *uniforms*, parameters that stay the same for a whole draw, like a
texture or `relief = 0.6`; GDScript sets them with
`material.set_shader_parameter("relief", 0.6)`. The vertex shader runs once
per vertex and decides where it goes, and the fragment shader runs once per
covered pixel and decides its colour.

Values written in `vertex()` and read in `fragment()` are called *varyings*,
and the GPU interpolates them across the triangle: a pixel halfway between two
vertices gets the average of their values. That one mechanism is behind many
of the tricks in this project, so it's worth keeping in mind.

The CPU side is slow and only runs when something changes, while the GPU runs
per vertex and pixel, every frame, massively in parallel. So the rule here is:
build everything that can be built once on the CPU (meshes, textures), and
keep only what depends on the view in the shaders.

### A2. Godot's shader language in five minutes

Godot shaders are a slightly simplified GLSL. The first lines say what kind of
shader it is and how its output is combined with what's already on screen:

```glsl
shader_type spatial;                       // 3-D object (others: sky, particles, canvas_item for 2-D)
render_mode unshaded, blend_add, depth_draw_never, cull_disabled;
```

| `render_mode` | Meaning | Used here for |
|---|---|---|
| `unshaded` | no lighting: `ALBEDO` is the final colour | everything (the Sun is a light source; we do our own shading) |
| `blend_mix` (default) | normal transparency: `new = src·α + old·(1−α)` | panel, source surface |
| `blend_add` | additive: `new = src + old` | glows, field lines, current sheet |
| `cull_back` / `cull_front` / `cull_disabled` | skip triangles facing away / towards / none | spheres from outside / the corona and sky from inside / thin sheets |
| `depth_draw_never` | don't write to the depth buffer | transparent layers that mustn't hide each other |
| `skip_vertex_transform` | Godot doesn't transform `VERTEX`; you do it | field-line ribbons |
| `fog_disabled` | no fog | everything in space |

The built-in variables you'll meet most:

| Name | Where | What |
|---|---|---|
| `VERTEX` | vertex(): model space; fragment(): view space | position |
| `NORMAL` | both (fragment: view space) | surface normal |
| `UV`, `COLOR`, `CUSTOM0` | vertex attributes | whatever the mesh stored |
| `VIEW` | fragment() | unit vector from the pixel towards the camera (view space) |
| `MODEL_MATRIX`, `VIEW_MATRIX`, `PROJECTION_MATRIX`, `MODELVIEW_MATRIX` | both | the transforms of A3 |
| `CAMERA_POSITION_WORLD` | both | the camera in world space; in VR the centre of the head, the *same for both eyes* (E6) |
| `EYE_OFFSET`, `INV_VIEW_MATRIX` | both | the eye being drawn relative to that centre (zero on a monitor), and view → world. The eye in world space is `(INV_VIEW_MATRIX * vec4(EYE_OFFSET, 1.0)).xyz` |
| `TIME` | both | seconds since start |
| `ALBEDO`, `ALPHA` | fragment() output | colour, opacity |

A few functions come up everywhere: `mix(a, b, t)` (linear interpolation,
a + (b − a)·t), `smoothstep(e0, e1, x)` (0 below e0, 1 above e1, a smooth S in
between), `fract(x)` (x − floor(x)), `texture(sampler, uv)`, and `fwidth(x)`,
which tells you how much x changes from one pixel to the next (B12).

### A3. Coordinate spaces, and the trick that makes this project simple

A vertex passes through several coordinate systems on its way to the screen:

```
model space ──MODEL_MATRIX──► world space ──VIEW_MATRIX──► view space ──PROJECTION_MATRIX──► clip space → screen
(the mesh's own)              (the room)                  (camera at 0,          (perspective)
                                                           looking down −z)
```

`MODEL_MATRIX` is the product of all node transforms from the root down to the
mesh. For the Sun that chain is (see `sun_system.gd → _ready`):

```
SunSystem      scale: metres per solar radius (0.3 on the desktop, 1.8 in VR), moved and turned by the rig
└ Orientation  rotation: the side that faced Earth on that date faces +Z
  └ Carrington rotation: swaps axes so solar north is Godot's "up"
    └ Surface  the sphere mesh, radius 1
```

So in model space, a vertex of the Sun's mesh *is* a point in Carrington
coordinates, the system the data is stored in. The shader can turn `VERTEX`
straight into longitude and latitude and look up the data without knowing
anything about dates, the room or the user. When the date changes, only the
`Orientation` node turns, and every shader stays the same. The general lesson:
pick the model space in which your data is simplest, and let the transform
hierarchy do the rest.

*Elsewhere:* it's the same hierarchy that attaches a sword to a hand bone or a
moon to a planet in a game engine, and that robotics uses to work out where a
gripper is (forward kinematics).

Normals transform a little differently from positions: they ignore
translation, and under non-uniform scaling they need the inverse-transpose.
Here every transform is a rotation plus a uniform scale, so
`mat3(MODEL_MATRIX)` followed by `normalize` is enough; that's what
`mat3(VIEW_MATRIX) * mat3(MODEL_MATRIX)` in `sun_surface` is for.

### A4. Textures are just 2-D arrays

In this project a texture usually isn't a picture but a 2-D array of
measurements (brightness in DN/s, magnetic field in gauss), uploaded as a
single-channel 16-bit float texture (`Image.FORMAT_RH`). `texture(data_tex,
uv).r` returns the measured value at `uv`, and the GPU interpolates between
the nearest texels for free. The declarations say how to read them:

```glsl
uniform sampler2D data_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D colormap : source_color, filter_linear, repeat_disable;
```

`filter_linear_mipmap_anisotropic` means bilinear interpolation, plus mipmaps
(pre-shrunk copies, so a texture seen from far away doesn't sparkle) and
anisotropic filtering (several samples where the texture is seen at a slant).
`repeat_enable` makes u = 1.02 read u = 0.02: longitude wraps around the Sun,
so data textures repeat, but a colour table must not, so it is clamped.
`source_color` tells Godot the texture holds sRGB colours (A5) to be converted
to linear values when sampled; data textures leave it out, because their
numbers must arrive unchanged.

Missing data is stored as NaN and tested with `isnan()`. NaN spreads through
every calculation it touches, and a single NaN pixel once turned the whole
screen white (E3), so every NaN has to be caught before it reaches the output.

*Elsewhere:* height maps for terrain, distance fields for fonts, colour-grading
lookup tables, CT and MRI volumes as 3-D textures, weather and GIS maps. Using
the texture hardware as a fast interpolating array is one of the most common
tricks in graphics.

### A5. Colour: linear light, sRGB, HDR

Light adds up linearly: two lamps give twice the photons. Screens and image
files, though, store colour non-linearly (sRGB, roughly value^(1/2.2)),
because our eyes are more sensitive to differences in the dark. So all the
maths happens in linear light, and only the final image is converted to sRGB.
Godot does that last step; our job is to make sure the inputs are linear (the
`source_color` hint, and `Color.srgb_to_linear()` for the vertex colours in
`ribbon_mesh.gd`).

Rendering also happens in HDR: a pixel can be 5.0, five times brighter than
white. At the end, tone mapping squeezes [0, ∞) into the screen's [0, 1] and
glow spreads the brightest pixels into a halo (E3). The Sun's shaders produce
values above 1 in active regions on purpose, so that they glow.

*Elsewhere:* every modern game engine and film renderer works in linear HDR,
and so does photography (RAW files are linear; the "look" is a tone curve).

---

## Part B. The surface: `sun_surface.gdshader`

This is the largest shader, and it holds most of the project's graphics ideas
in one file. Read it from top to bottom alongside this part.

### B1. No UV coordinates: computing longitude/latitude per pixel

```glsl
varying vec3 carrington_pos;

void vertex() {
	carrington_pos = VERTEX;              // model space = Carrington coordinates (A3)
}
```

The vertex shader doesn't move anything (Godot transforms `VERTEX` itself
afterwards); it only passes the model-space position on. The GPU interpolates
it across each triangle, so in `fragment()` every pixel knows its own point on
the Sun:

```glsl
vec3 p = normalize(carrington_pos);           // back onto the unit sphere
float lon = atan(p.y, p.x);                   // −π … π
float lat = asin(clamp(p.z, -1.0, 1.0));      // −π/2 … π/2
vec2 uv = vec2(fract(lon / TAU), clamp(0.5 - lat / PI, 0.0, 1.0));
```

The sphere is made of flat triangles, so between vertices the interpolated
position lies slightly *inside* it; `normalize` pushes it back onto the true
sphere, which makes the lookup exact for every pixel however coarse the mesh
is. `atan(y, x)` is the two-argument arctangent, the angle of (x, y) in all four
quadrants, and `fract(lon / TAU)` maps it to 0…1 for the texture's u. Row 0 of
every map is the north pole, so v = 0.5 − lat/π grows southward.

Why not use the mesh's own UV coordinates? A UV-mapped sphere has a seam where
u jumps from 1 back to 0, and the triangles across it would interpolate u from
0.99 to 0.01, smearing the whole texture backwards across one thin strip.
Computing the coordinates per pixel avoids that entirely, for the price of a
few trigonometric functions, which GPUs handle easily.

*Elsewhere:* this longitude/latitude grid (the equirectangular projection) is
how 360° photos, HDR environment maps and planet textures are stored.

> **Try it.** Replace `vec3 p = normalize(carrington_pos);` with
> `vec3 p = carrington_pos;`, then make the sphere coarse (in `sun_system.gd`,
> `_sphere(1.0, 192, 96)` → `_sphere(1.0, 12, 6)`). With `normalize` the data
> still sits right on the faceted sphere; without it, it warps across every
> triangle.

### B2. From a measurement to a colour: transfer functions and colour maps

```glsl
float map_value(float v, vec2 range, int mode) {
	if (mode == 0) {                                    // logarithmic
		float lo = log(max(range.x, 1e-6));
		float hi = log(max(range.y, range.x * 1.0001));
		return (log(max(v, 1e-6)) - lo) / (hi - lo);
	} else if (mode == 1) {                             // symmetric: magnetic field ±a
		return 0.5 + 0.5 * v / max(abs(range.y), 1e-6);
	}
	return (v - range.x) / max(range.y - range.x, 1e-6);   // linear
}
```

A transfer function decides where a data value lands on the colour scale. EUV
brightness spans three orders of magnitude, so it is mapped logarithmically:
equal steps on the scale are equal *ratios* of brightness. The magnetic field
has a sign, so 0 gauss lands in the middle (grey). The `max(…, 1e-6)` guards
keep `log` away from zero and negative values, which would give NaN.

The colour itself comes from a colour map, a 256 × 1 texture read with
`texture(colormap, vec2(t, 0.5))`. Colour maps are lookup tables: the shader
does no colour maths at all, and switching from AIA gold to grey is just a
matter of binding another texture. The scientific tables come from
sunpy/matplotlib (`python/export_colormaps.py`); the warm Explore palette is
built in `sun_system.gd → _warm_palette`.

*Elsewhere:* the "window/level" control in CT and MRI viewers does exactly
this, and so do heat maps, elevation maps and the colour-grading LUTs used in
film.

> **Try it.** In `map_value`, make the log branch return
> `sqrt((v - range.x) / (range.y - range.x))`. Active regions turn into white
> blobs and the quiet Sun into near-black, which is why the log scale is used.

### B3. `scale_top`: a soft shoulder instead of clipping

```glsl
float scale_top(float t) {
	if (!explore || highlight_detail <= 0.0) {
		return clamp(t, 0.0, 1.0);                        // Science: exact, hard clamp
	}
	float k = 1.0 - 0.25 * highlight_detail;             // where the shoulder starts
	t = max(t, 0.0);
	return t < k ? t : k + (1.0 - k) * (1.0 - exp(-(t - k) / (1.0 - k)));
}
```

Clamping everything above the display range to 1 would turn active-region
cores into one flat colour. Above `k`, this curve approaches 1 without ever
reaching it, and its slope at `k` is exactly 1, so there is no visible kink
where it starts. Brighter data stays brighter, just compressed. The same
shoulder is used again on the final colour (B11).

*Elsewhere:* the "shoulder" of a film tone curve, the highlight-recovery
slider in photo editors, and a soft-knee compressor in audio.

### B4. Reading the data: channels, snapshots and `level`

The surface reads its data in a few small steps:

```glsl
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

float level(vec2 uv, vec4 g) {
	return combine(channels(uv, g, 0.0, 0));
}
```

`mapped` reads one channel and cross-fades it between two snapshots. During a
date change or playback, GDScript animates `blend` from 0 to 1
(`sun_system.gd → _process`, `show_blend`), and the two values are mixed
*after* mapping each to the colour scale, so the fade is even in brightness. If
the old snapshot has no data at a point, the new one is used, so nothing ever
fades to "no data". `channels` reads up to three wavelengths this way, and
`combine` mixes them into one level (B13). `fetch` picks how to read the
texture: by the pixel's footprint (`textureGrad`), at a given mipmap level, or
with bicubic filtering.

`level` is called a lot per pixel: up to 24 times for the parallax and 4 more
for the relief, each time reading two to six textures. That is most of the
surface shader's cost.

*Elsewhere:* the same blending mixes grass and rock on terrain and
cross-fades day and night skies in games.

### B5. The angle of view: `μ = N·V`

```glsl
mat3 to_view = mat3(VIEW_MATRIX) * mat3(MODEL_MATRIX);   // model → view, for directions
vec3 n_geo = normalize(to_view * p);                      // sphere normal, in view space
float mu = clamp(dot(n_geo, normalize(VIEW)), 0.0, 1.0);  // 1 = facing you, 0 = at the edge
```

For a sphere around the origin, the normal at a point p *is* p. Turned into
view space and dotted with the direction to the camera, it gives μ, the cosine
of the angle between "straight out of the surface" and "towards the viewer"
(the same μ the pipeline uses to weight images). It drives two effects at the
end (B11):

```glsl
col *= 1.0 + limb_brightening * pow(1.0 - mu, 2.0);   // brighter towards the edge
col += rim_color * rim_strength * pow(1.0 - mu, 5.0);  // glowing rim
```

`1 − μ` is 0 in the middle and 1 at the edge, and the power decides how close
to the edge the effect lives: 2 is broad, 5 a thin rim.

*Elsewhere:* this is the Fresnel or rim-light pattern behind rim lighting on
game characters, force fields and holograms, and the Schlick approximation
`(1 − cosθ)^5` in every physically based renderer.

### B6. A tangent frame on the sphere

```glsl
vec3 e_lon = vec3(-sin(lon), cos(lon), 0.0);                                // east
vec3 e_lat = vec3(-sin(lat) * cos(lon), -sin(lat) * sin(lon), cos(lat));   // north
```

These are unit vectors pointing east and north along the surface (the
derivatives of the position by longitude and latitude). Together with the
normal p they make a local coordinate system lying flat on the surface at
every point, which the parallax (B7) and relief (B8) both work in.

*Elsewhere:* normal mapping uses the same frame (the "TBN matrix"); there,
every vertex has to store its tangent, while here the frame is known exactly
for every point.

### B7. Parallax occlusion mapping: depth in a flat surface

Relief shading (B8) only changes brightness; in VR you still notice the
surface is flat, because bright "hills" never hide the "valleys" behind them.
Parallax occlusion mapping fixes that without adding geometry: for each pixel,
follow the view ray *into* an imaginary height field under the surface and use
the texture coordinate where it hits.

```glsl
vec3 eye_world = (INV_VIEW_MATRIX * vec4(EYE_OFFSET, 1.0)).xyz;   // the eye being drawn (E6)
vec3 cam = (inverse(MODEL_MATRIX) * vec4(eye_world, 1.0)).xyz;   // that eye in model space
if (explore && depth_steps > 0 && t >= 0.0) {
	vec3 v = normalize(cam - carrington_pos);              // towards the eye
	float up = dot(v, p);                                  // its part along the normal
	float scale = depth_scale * smoothstep(0.12, 0.6, up); // less depth near the edge
	vec2 shift = -vec2(dot(v, e_lon), dot(v, e_lat)) / max(up, 0.12) * scale;
	vec2 full = vec2(shift.x / (TAU * max(cos(lat), 0.15)), -shift.y / PI);     // in texture units
```

The eye is brought into the Sun's own coordinates, and it has to be the eye
that is being drawn: in VR, `CAMERA_POSITION_WORLD` is the centre of the head
for both eyes, so both would march the same ray, get the same picture, and the
depth would vanish in stereo, the one place it's meant for. The view direction
is split into a part along the surface and a part along the normal (`up`).
While the ray sinks one unit of depth, it moves sideways by (sideways / up), so
`shift` is that sideways distance at full depth. At grazing angles `up` goes
to zero and the ray would travel very far, so `up` is limited and the depth
fades out towards the edge. `full` converts it into texture coordinates,
remembering that a unit of longitude gets shorter towards the poles.

Then the ray march:

```glsl
	vec2 step_uv = full / n;                      // n = depth_steps (24)
	vec2 cur = uv;
	float cur_d = 0.0;                            // depth of the ray
	vec4 gs = g * exp2(shape_lod);                // a coarser height field (B13)
	float map_d = 1.0 - max(level(cur, gs), 0.0); // depth of the surface here (bright = high)
	…
	for (int i = 0; i < 48; i++) {
		if (i >= depth_steps || cur_d >= map_d) {  // the ray is below the surface: a hit
			break;
		}
		prev_map = map_d;
		prev_d = cur_d;
		cur += step_uv;                           // one step sideways …
		cur_d += 1.0 / n;                         // … and one step down
		map_d = 1.0 - max(level(cur, gs), 0.0);
	}
```

The loop has a fixed upper bound with an early `break`, which shader compilers
handle better than a loop bounded by a uniform. Inside it, the texture is read
with explicit derivatives (`gs`): implicit derivatives are undefined inside a
loop that neighbouring pixels leave at different times, and show up as
sparkling pixels. Finally, the crossing between the last two samples is
refined by assuming the surface is straight in between:

```glsl
	float after = map_d - cur_d;               // ≤ 0: ray below the surface
	float before = prev_map - prev_d;          // ≥ 0: ray still above it
	float w = clamp(after / (after - before + 1e-6), 0.0, 1.0);
	uv = mix(cur, cur - step_uv, w);           // texture coordinate of the hit
	depth = mix(cur_d, prev_d, w);             // how deep it is (for darkening, B10)
	t = level(uv, g);                          // the data value seen there
```

From here on, the shader shades the hit point instead of the original point.
Each eye has its own position, so each eye gets its own hit points: real
stereo depth from a smooth sphere. The limits are that the depth buffer still
holds the smooth sphere, thin peaks between two samples can be missed, and the
cost (up to 24 `level` calls per pixel) means it only runs on *Powerful*.

*Elsewhere:* POM (Tatarchuk 2006) is standard in games for brick walls and
cobblestones. The underlying idea, ray marching, also renders volumetric
clouds, signed-distance scenes (most of Shadertoy), screen-space reflections
and ambient occlusion.

> **Try it.** Run with `--picture=depth:2.5` and look across the surface at a
> low angle. Then set `depth_steps` to 4 in `sun_system.gd → _apply_depth` and
> look again: you'll see the "terraces" of too few steps.

### B8. Relief from data: finite differences and bump mapping

```glsl
vec2 tex_size = vec2(textureSize(data_tex, 0));
// One texel, or one pixel's footprint if that is bigger (far away), on the coarser shape level.
vec2 duv = max(1.0 / tex_size, 0.5 * vec2(max(abs(gdx.x), abs(gdy.x)), max(abs(gdx.y), abs(gdy.y))))
		* exp2(shape_lod);
vec2 k = relief * 0.0736 / (2.0 * duv * vec2(TAU, PI));         // slope per radian
float tx = level(uv + vec2(duv.x, 0.0), gs) - level(uv - vec2(duv.x, 0.0), gs);   // east − west
float ty = level(uv - vec2(0.0, duv.y), gs) - level(uv + vec2(0.0, duv.y), gs);   // north − south
vec3 grad = k.x * tx / max(cos(lat), 0.15) * e_lon + k.y * ty * e_lat;
…
vec3 n_bump = normalize(p - grad);
```

Treat brightness as height and measure its slope with central differences, one
step on each side. The slope vector lies in the surface, and subtracting it
from the normal tilts the normal away from uphill, so slopes facing the light
get brighter and the eye reads shape. This is bump mapping (Blinn 1978): the
geometry stays smooth, and only the normal used for lighting changes.

The east-west difference is divided by `cos(lat)`, because near the poles a
texel spans less surface, so the same difference means a steeper slope
(`max(…, 0.15)` avoids dividing by zero at the pole). Dividing by the step
makes `k·tx` a real slope, so the relief looks the same on 2048- and 4096-wide
maps and at any distance. The textures have mipmaps and are read with
`textureGrad`, using the pixel's own uv derivatives (with the longitude wrap
removed, like the star map in C6). Far away, a pixel covers many texels;
without mipmaps it would pick one at random and the picture would sparkle
whenever the head moves, which in VR is always. Taking the slope over the
pixel's footprint does the same for the relief.

*Elsewhere:* artists make normal maps from height maps with exactly this
operation, terrain renderers compute their normals this way, and in image
processing the same differences are the Sobel edge detector.

### B9. Procedural noise: the "boiling plasma"

This is switched off by default since the detail enhancement of B13 (real
structure, brought out, looks better than invented granulation), but the code
is still there and `shimmer` turns it back on. It's a good introduction to
noise anyway. The building blocks are in `shaders/noise.gdshaderinc`:

```glsl
vec3 hash33(vec3 p) {        // a pseudo-random gradient for a grid corner
	p = vec3(dot(p, vec3(127.1, 311.7, 74.7)), dot(p, …), dot(p, …));
	return -1.0 + 2.0 * fract(sin(p) * 43758.5453123);
}

float gnoise_quintic(vec3 x) {
	vec3 i = floor(x);                               // the grid cell
	vec3 f = fract(x);                               // position inside it, 0..1
	vec3 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);   // fade curve
	return mix(mix(mix(dot(hash33(i), f), dot(hash33(i + vec3(1,0,0)), f - vec3(1,0,0)), u.x),
	               …), …);                           // trilinear blend of the 8 corners
}
```

In gradient noise (Perlin 1985), every grid corner gets a random gradient, and
the noise at a point blends "how far uphill along each corner's gradient" over
the 8 surrounding corners. The fade curve 6t⁵ − 15t⁴ + 10t³ makes the blend
smooth enough that no grid shows. `plasma` in `sun_surface` layers it:

```glsl
float plasma(vec3 p, float t, float fp) {
	vec3 q = p * detail_scale;
	vec3 w = vec3(gnoise_quintic(q * 0.45 + vec3(0.0, 0.0, t)),   // three unrelated noises …
	              gnoise_quintic(q * 0.45 + vec3(5.2, 1.3, t)),
	              gnoise_quintic(q * 0.45 + vec3(2.1, 7.7, t)));
	q += w * 1.6;                                                // … displace the lookup: domain warping
	float f = 0.0;
	float amp = 0.55;
	float freq = detail_scale;
	for (int o = 0; o < 3; o++) {                                // 3 octaves
		float keep = 1.0 - smoothstep(0.2, 0.45, freq * fp);      // fade out below ~2 pixels
		f += amp * mix(0.35, abs(gnoise_quintic(q + vec3(0.0, 0.0, t * (1.0 + float(o))))), keep);
		q *= 2.07;                                               // twice the frequency …
		freq *= 2.07;
		amp *= 0.5;                                              // … half the amplitude
	}
	return clamp(1.0 - 1.7 * f, 0.0, 1.0);                       // invert: bright cells, dark lanes
}
```

Adding noise at doubling frequencies and halving amplitudes ("octaves", or
fBm) gives detail at every scale, like natural textures; using 2.07 instead of
2 keeps the octaves' grids from lining up. `abs(noise)` folds the negative half
up into sharp creases (turbulence), displacing the lookup with other noise
swirls the pattern like a fluid (domain warping), and inverting it turns the
creases into dark lanes between bright cells, roughly like solar granulation.
Time is the noise's third coordinate, so the pattern evolves instead of
sliding, and smaller octaves boil faster. Noise finer than a pixel can't be
shown, only aliased into flicker, so `fp` (the size of a pixel on the sphere)
fades each octave to its average once its cells approach two pixels, the
procedural equivalent of a mipmap.

*Elsewhere:* clouds and fire in games, marble and wood in film (Perlin won a
technical Oscar for it), terrain generation, water, camera shake. Inigo
Quilez's articles and *The Book of Shaders* are the best introductions.

> **Try it.** Set `shimmer` above 0, then change the warp `q += w * 1.6` to
> `* 0.0` (rocky) or `* 4.0` (smeared), or remove the `abs` (soft blobs instead
> of lanes). Look close up: `--camera=25,-5,0.45`.

### B10. Lighting by hand

```glsl
// light_world: a direction fixed in the room (up, a little left, towards you)
vec3 lm = normalize(transpose(mat3(MODEL_MATRIX)) * light_world);   // into the Sun's frame
vec3 l_loc = normalize(p + (lm - p * dot(lm, p)));    // tilted to at most 45° above this point's horizon
float shade = clamp(1.0 + 1.1 * relief * (dot(n_bump, l_loc) - dot(p, l_loc)), 0.3, 1.8);
shade *= 1.0 - depth_darkening * pow(depth, 1.5);     // deep places are darker
```

Lambert's law says diffuse light goes with the cosine between normal and
light, `dot(n, l)`. Here only the *difference* between the bumped and the
smooth normal counts, so slopes facing the light get brighter, slopes facing
away darker, and the sphere as a whole isn't shaded at all; a real light would
leave half the Sun dark, but the Sun makes its own light.

The light is fixed in the room. An earlier version fixed it to the camera,
which is fine on a monitor, but in VR the camera is your head: tilt it and the
shading turned with you, which the brain reads as a pattern on the glass
rather than as shape. `l_loc` brings the light down towards each point's
horizon, so the relief reads everywhere on the sphere (`transpose` of a
rotation is its inverse). The depth darkening is a cheap ambient occlusion:
the bottom of a valley gets less light from around it.

*Elsewhere:* Lambert is still the diffuse part of physically based shading,
screen-space ambient occlusion is in nearly every game, and lighting only the
detail is what detail normal maps and cavity maps do.

### B11. Composing the final colour

```glsl
float s = clamp(t + shimmer * 4.0 * (cells - 0.5) * (0.3 + 0.7 * t), 0.0, 1.0);   // data (+ noise if on)
col = texture(colormap, vec2(clamp(mix(s, smoothstep(0.05, 0.97, s), contrast), 0.0, 1.0), 0.5)).rgb * shade;
col *= mix(vec3(1.0), mix(vec3(1.0, 0.62, 0.5), vec3(1.0, 1.05, 1.15), heat), heat_tint);   // colour temperature
col *= 1.0 + hdr_gain * pow(s, 5.0);                      // HDR: the brightest regions far above 1
col *= 1.0 + limb_brightening * pow(1.0 - mu, 2.0);       // B5
… highlight roll-off …                                    // B3's shoulder, on the colour
col += rim_color * rim_strength * pow(1.0 - mu, 5.0);     // B5
```

`smoothstep(0.05, 0.97, s)` is an S-curve (darker darks, brighter brights),
and mixing it with the original by `contrast` makes it adjustable. The 193 Å
channel's `heat` tints quiet regions redder and active ones whiter (B13).
`pow(s, 5)` is close to 0 for most of the Sun and rises steeply near 1, so only
active regions are pushed above 1 and bloom (E3). The highlight roll-off
compresses the brightest channel above a knee with the same shoulder as B3 and
scales all three channels by the same factor, which keeps the hue; clamping
each channel separately would shift orange towards yellow and white.

The order matters: shading multiplies the colour (a surface property), the
boosts multiply the light, and the rim *adds* light on top, since it's
emission and not a reflection.

### B12. Overlays drawn in the shader, and `fwidth`

```glsl
if (show_graticule) {
	vec2 g = vec2(degrees(lon), degrees(lat)) / graticule_step_deg;   // in grid units
	vec2 d = abs(fract(g + 0.5) - 0.5) / fwidth(g);                    // distance to the nearest line, in pixels
	float line = 1.0 - clamp(min(d.x, d.y) - 0.5, 0.0, 1.0);           // 1 on a line, fading over 1 px
	col = mix(col, vec3(0.55, 0.85, 1.0), line * 0.45);
}
```

`abs(fract(g + 0.5) − 0.5)` is the distance to the nearest grid line, in grid
units. `fwidth(g)` is how much `g` changes from one pixel to the next (the GPU
works this out by comparing neighbouring pixels, which it shades in 2 × 2
groups), so dividing by it gives the distance in pixels. The line is then
about one pixel wide and smoothly anti-aliased at any zoom. The same trick
draws the VR floor grid, outlines the filled-in areas (`fwidth` of the mask),
and draws the current-sheet line on the source surface, as a contour of
Br = 0 (`source_surface.gdshader`). The hatching of filled-in areas uses
stripes in 3-D (`fract(dot(p, vec3(1, 1, 1)) * 30.0)`), because stripes in
longitude or latitude would converge at the poles, exactly where those areas
are.

*Elsewhere:* infinite editor grids (Blender, Unity), clean wireframes,
signed-distance fonts and contour lines on terrain all use `fwidth`.

> **Try it.** Run with `--grid` and zoom in and out: the lines stay one pixel
> wide. Replace `/ fwidth(g)` with `* 200.0`: now they get thick close up and
> break up far away.

### B13. A picture for the eye: three channels, a tone curve, detail at every scale

Three things make the Explore composite look like the Sun rather than like
cooling lava.

The first is temperature. The snapshot has three EUV images, each showing gas
at a different temperature: 304 Å (~50 000 K, the chromosphere), 171 Å
(~600 000 K, the loops) and 193 Å (~1.5 million K, the corona). `channels()`
reads all three and `combine()` mixes them with `comp_weights`, mostly 171 Å
(at this resolution, 304 Å is mainly a grainy network). 193 Å also sets the
colour temperature: `heat` tints coronal holes and quiet Sun redder and active
regions towards white-gold.

The second is a tone curve. The display ranges come from the science colour
tables, where the quiet Sun sits a quarter of the way up: deep red and
crumbly. The Sun is a light source, so Explore lifts the middle with a gamma,
`t = pow(t, 0.62)`, and the quiet Sun glows orange while only coronal holes and
filaments stay dark, like a photographer's "curves".

The third is detail at every scale, after the multi-scale Gaussian
normalisation of Morgan & Druckmüller (2014), the processing behind many
published SDO pictures:

```glsl
for (int k = 3; k <= 6; k++) {
	float around = combine(channels(uv_b, g, lod0 + float(k), 1));   // the surroundings, 2^k pixels wide
	float w = k <= 4 ? 0.4 : 0.3;
	d += w * atan(5.0 * (t_show - around)) * 0.6366;                 // compressed difference
}
t_show = clamp(t_show + detail_gain * 0.22 * d, 0.0, 1.0);
```

Each mipmap is the image blurred to twice the width of the previous one, so the
difference to mipmap *k* is the structure about 2^k pixels in size (a
band-pass). `atan` compresses large differences so nothing clips, and adding
the bands back makes loops and filaments stand out without changing the
overall brightness. The two finest bands are skipped, since at this resolution
they're mostly grain.

A few more touches: close up, where a texel is bigger than a pixel, the
channels are read with `catmull_rom()`, bicubic filtering in nine bilinear
reads, which keeps edges crisp where bilinear would turn texels into soft
blobs. With *Motion* on, the channels are read through a slowly evolving
turbulence (`boil`) and bright structure flickers (`flicker`), so the structure
stays the data's but never stands still. And the relief and parallax read a
height field 2.5 mipmap levels coarser than the picture (`shape_lod`), because
bump-mapping every texel made the glowing gas look like crumbly rock.

*Elsewhere:* Hubble and JWST pictures are multi-channel false-colour
composites, local contrast enhancement is the "clarity" slider of photo
editors, and Catmull–Rom is the standard bicubic of image resizing.

---

## Part C. Around the Sun: its layers, the sky and the planets

### C1. The glowing atmosphere: a volume ray march (`sun_atmosphere.gdshader`)

In extreme ultraviolet, the hot gas above the surface is *optically thin*:
nothing in it blocks light, so a telescope sees the sum of the light from all
the gas along each line of sight. The shader does exactly that. It's drawn on
a sphere of radius 1.3 around the Sun, and for each pixel it finds the stretch
of the view ray inside the shell (between r = 1 and 1.3, stopping at the
surface if it hits it) and adds up the light along it:

```glsl
vec3 q = cam + d * (t + dt * (0.25 + 0.5 * jitter));   // a point on the ray (Sun's frame)
float h = max(r - 1.0, 0.0);                           // its height above the surface
float H = mix(height_low, height_high, v * v);         // v: the 171 Å image below; bright regions reach higher
float dens = e * (0.35 + 0.65 * e) * exp(-h / H) / H;  // e: v above a threshold
acc += trans * col * dens * dt;                        // trans: what prominences in front let through
```

The emission falls off exponentially with height, like a gas held by gravity,
with a scale height H. Dividing by H keeps the total light of a column the
same for any H, so H only changes *how high* a region glows: about 0.1 R☉ for
bright active regions, 0.02 for the quiet Sun, and coronal holes don't glow at
all. Limb brightening comes for free, because a ray grazing the edge runs
through the bright low layer for a long way, so the edge glows and active
regions there stand off it as plumes, as in real EUV images.

A few details make it work. Higher up it reads coarser mipmaps, so the glow
spreads and softens with height, and a slowly varying noise vector leans the
structure sideways so it isn't a stack of copies. The steps get shorter near
the surface, where the light is, so about 30 samples are enough even for long
grazing rays, and a tiny per-pixel jitter turns the leftover banding into
invisible noise. The shell is drawn from both sides: from outside the ray
starts at the shell, from inside it starts at the eye, which keeps the depth
test working against things in front, like the controllers.

This is where VR depth really comes from. Each eye marches its own rays (E6),
so the glow sits above the surface, between you and it, and you can see past
it at the edge. A few millimetres of surface relief (B7) are far below what
your eyes can resolve from two metres away, but a glow rising 5 to 15 cm is
not.

*Elsewhere:* volume ray marching draws clouds, fog and explosions in games and
renders CT and MRI scans in medicine (direct volume rendering; here with
emission only). Exponential atmospheres are the basis of every sky model.

Prominences are the long dark threads you see on the disc (filaments): clouds
of cool, dense gas held up in the corona by the magnetic field. At the limb,
against dark space, the same clouds glow red in 304 Å. They form above
polarity inversion lines, where the surface field changes sign.
`prominence_mask()` finds those lines in the smoothed magnetogram, where
`|B| / |∇B|` (the distance to the zero line, in texels) is small and the field
changes steeply across it. On each line the shader stands a thin vertical
sheet of threaded gas, and the sheet both glows and absorbs:

```glsl
acc_p += trans * prom_color * pd * dt;     // its own light, dimmed by what is in front
trans *= exp(-prom_absorb * pd * dt);      // Beer-Lambert: light from behind is blocked
…
ALBEDO = safe_color(acc * intensity + acc_p * prom_gain);
ALPHA = 1.0 - trans;                       // with blend_premul_alpha
```

With `blend_premul_alpha` the GPU computes `ALBEDO + (1 − ALPHA) · background`:
the sheet's light is added and whatever is behind it is dimmed. On the disc,
the bright surface behind is dimmed more than the sheet adds, so you see a
dark filament; off the limb there's only dark sky behind, so you see a bright
red prominence. One model gives both appearances, just like on the real Sun.

> **Try it.** Set `height_high` to `0.25` for tall glowing domes over active
> regions, `threshold` to `0.6` so only active regions glow, or `prom_height`
> to `0.3` for giant prominences.

### C2. Chromosphere: a glow that exists only at the edge

```glsl
float mu = clamp(abs(dot(normalize(NORMAL), normalize(VIEW))), 0.0, 1.0);
float grazing = pow(1.0 - mu, 3.0);
ALBEDO = safe_color(color * intensity * grazing * clamp(n, 0.0, 1.5));   // n: fast, fine noise
```

A sphere slightly larger than the Sun that is invisible face-on and glows
towards the edge: the Fresnel pattern of B5 as a layer of its own, blended
additively with flickering noise. It softens the hard silhouette when the
atmosphere (C1) is switched off.

### C3. The corona: a volume of electrons (`corona.gdshader`)

What you see at an eclipse is sunlight scattered by free electrons around the
Sun. Like the EUV atmosphere it's optically thin, so this shader also marches
along each view ray from the eye, through a shell out to 4.5 R☉, and adds up

```glsl
float emissivity(float r) {            // electrons (Baumbach 1937) × sunlight reaching them (1/r²)
	return (0.036 * pow(r, -1.5) + 1.55 * pow(r, -6.0) + 2.99 * pow(r, -16.0)) / (r * r);
}
```

compressed with a power (`compress`, 0.72) and multiplied by a structure
factor. Baumbach's formula is the classic fit to electron densities measured
at eclipses. Times the sunlight reaching the electrons, it drops a millionfold
from the surface to 4 R☉, so it's compressed for the screen, the way eclipse
photographers use radial filters to show the outer corona at all.

The structure comes from the PFSS model. Close to the Sun, closed field holds
dense plasma: reading the open-field map from ever coarser mipmaps with height,
and thresholding it ever higher, makes closed regions narrow upwards into the
cusp of a helmet streamer. Further out the plasma gathers into thin stalks
along the current sheet, and open field, the coronal holes, stays dark. Fine
radial streaks come from a noise texture that depends only on the direction,
so it's constant along every radius, with its mip level chosen so the fibres
never get finer than a pixel.

The steps get longer with height, since the light is concentrated low down.
Rays that pass too far from the Sun to pick up any light are discarded before
the loop, which matters in VR, where you stand inside this shell and it
covers every pixel. The colour goes from warm gold near the Sun, where it
blends into the EUV glow, to pearly white further out. The shell is drawn from
inside (`cull_front`), and where a ray hits the Sun, the surface hides the
shell's back through the depth test, so the corona doesn't haze over the disc.

*Elsewhere:* the same emission-only ray march renders nebulae and galaxies in
astronomy visualisation and glowing explosions in film.

> **Try it.** Set `compress` to `0.5` and the outer corona reaches much
> further, like a long eclipse exposure. Set `ray_strength` to `0` for a
> smooth corona with only the large structures.

### C4. The current sheet: a mesh built on the CPU, shaded as a thin glowing layer

The surface itself is built in GDScript (`current_sheet_mesh.gd`, D6). The
shader is short:

```glsl
float y = clamp(UV.y, 0.0, 1.0);                         // 0 at the source surface, 1 at the outer edge
float a = smoothstep(0.0, 0.4, y) * pow(1.0 - y, 1.6);   // fade in, fade out
float facing = nl > 1e-4 ? abs(dot(NORMAL / nl, VIEW)) : 1.0;
float edge_on = 1.0 / max(facing, 0.18);                 // seen edge-on: brighter
```

A thin glowing layer seen face-on shows little light, but seen edge-on you
look through a long path of it, so it looks brighter. `1/|N·V|` is that path
length, capped so it doesn't blow up. That alone shows the sheet's shape, with
no lighting needed. The `clamp` on `UV.y` matters: interpolation can push `y`
slightly past 1, and `pow` of a negative number is NaN.

*Elsewhere:* soap bubbles, light through curtains, auroras.

### C5. The source surface: a contour line in the fragment shader

`source_surface.gdshader` colours a sphere at r = 2.5 by its radial field and
draws the line where that field is zero:

```glsl
float hcs = 1.0 - smoothstep(0.0, 1.5 * fwidth(br), abs(br));   // 1 within ~1.5 px of Br = 0
```

`abs(br)` is the distance to zero in gauss, and `fwidth(br)` is how many gauss
one pixel spans, so this means "within 1.5 pixels of the zero line": the grid
trick from B12 applied to data. It draws a sharp contour of any data field at
every zoom, in one line, the same way contour lines are drawn on maps.

### C6. The night sky: from a direction to a pixel (`sky.gdshader`)

The sky is drawn on the inside of a huge sphere that follows the camera
(`main.gd → _build_sky_dome`), drawn before everything else. Because the dome
is centred on the camera and never rotated, the position of a vertex *is* its
direction from the eye, and the vertex shader just passes it on:

```glsl
void vertex() {
	sky_dir = VERTEX;
}

void fragment() {
	vec3 d = normalize(world_to_icrs * normalize(sky_dir));   // world direction -> celestial coordinates
	vec3 c = mode == 0 ? star_map_color(d) : procedural_sky(d);
	…
}
```

Whatever you paint for a direction then behaves as if it were infinitely far
away: it never moves when you walk around, like real stars. (Godot also has a
dedicated environment sky, but that one makes Godot build reflection maps from
it whenever it changes, which this viewer never uses and which failed on some
AMD GPUs.)

`world_to_icrs` is a rotation the CPU computes every frame
(`SunSystem.sky_basis()`, set in `main.gd → _process`): the inverse of the
Celestial node's rotation, which for a rotation is just the transpose. So when
you grab the Sun and turn it, the whole sky turns with it, and planets, Sun
and stars always agree.

The star map is stored like a world map, with right ascension horizontally and
declination vertically, so turning a direction into the two angles is the same
`atan`/`asin` as on the Sun's surface (B1):

```glsl
float ra = atan(d.y, d.x);                      // right ascension
float dec = asin(clamp(d.z, -1.0, 1.0));        // declination
vec2 uv = vec2(0.5 - ra / TAU, 0.5 - dec / PI); // position in the star map
vec2 dx = dFdx(uv);
vec2 dy = dFdy(uv);
dx.x -= round(dx.x);                            // a jump of ~1 is really ~0
dy.x -= round(dy.x);
```

The last three lines fix a seam. The GPU picks a texture's mipmap level from
how fast the texture coordinate changes between neighbouring pixels (`dFdx`,
`dFdy`, which it gets for free because it shades pixels in 2 × 2 blocks).
Where right ascension wraps around, `uv.x` jumps from 1 to 0 between two
neighbours; the GPU then thinks the whole texture passes within one pixel,
picks the smallest mip (one average grey) and draws a thin line down the sky.
Taking the jump modulo one whole turn and passing the corrected derivatives
yourself (`textureGrad`) removes it. The surface shader does the same at
longitude 0.

The map is 8192 × 4096, about 23 texels per degree, close to what headsets
can show, and Godot stores it in a compressed GPU format (22 MB with mipmaps
instead of 130–180 MB). `source_color` makes the GPU convert the sRGB image to
linear light as it samples. sRGB is used for the file because it spreads its
256 levels the way eyes see brightness, so the faint Milky Way gets most of
them. Anisotropic filtering keeps the map sharp where it's stretched, near
the poles or seen at a slant.

At 23 texels per degree, though, each star in the map is a blob two or three
headset pixels wide that swims as your head moves. So the ~26 000 stars
brighter than magnitude 7.5 are drawn separately, from the HYG catalogue
(`assets/sky/stars.npy`), by `stars.gdshader`: one tiny square per star, whose
corners the vertex shader pushes a fixed number of *pixels* apart (the same
pixel-size formula as the ribbons, D2), with a Gaussian dot about a pixel
wide. A star has no size, only a brightness, `10^(−0.4·(mag − 7.5)·contrast)`,
where `contrast` below 1 squeezes the huge brightness range of real stars into
what a screen can show. The map then has to lose its own stars, or each would
be drawn twice:

```glsl
vec3 fine = textureLod(star_map, uv, lod + 1.0).rgb;     // a little softer than needed
vec3 around = textureLod(star_map, uv, lod + 3.5).rgb;   // the sky ~10 texels around
return min(fine, around * 1.35) * map_gain;              // clip point sources
```

A star is far brighter than its surroundings, but the Milky Way's glow isn't,
so clipping each pixel to a little above a blurred copy removes the stars and
keeps the glow, a cheap cousin of the median filter astronomers use to remove
stars from images.

*Elsewhere:* game skyboxes and the "HDRI" environment maps used to light 3-D
scenes are sampled by direction in exactly this way. The wrap-around seam
shows up on any wrapping texture, and fixed derivatives are the standard fix.

> **Try it.** In `star_map_color`, delete the two `-= round(…)` lines and run
> `--snapshot=20170906T0000 --no-panel --camera=-163.4,0,40`. You're now
> looking at right ascension 0h behind the Sun; look for a thin blurred line
> running up through the sky.

### C7. A sky from rules: jittered stars, fractal and ridged noise (procedural mode)

The procedural sky draws everything from a few rules and needs no texture,
which shows how much a handful of noise functions can do.

```glsl
vec3 p = d * cells;                             // direction, scaled into a 3-D grid
float pixel = length(fwidth(p));                // how far p moves from one pixel to the next
vec3 cell = floor(p);
float h = hash(cell);                           // one random number per cell
if (h >= probability) {
	return vec3(0.0);                           // most cells are empty
}
vec3 star = cell + 0.2 + 0.6 * vec3(hash(cell + 1.7), …);   // a random spot inside the cell
float r = max(size, pixel);                     // never smaller than one pixel …
float intensity = bright * (0.03 + pow(hash(cell + 11.3), 5.0)) * (size * size) / (r * r);  // … same total light
intensity *= smoothstep(r, 0.0, length(p - star));
```

The stars use jittered grid sampling: space is split into cells, each cell gets
a random number, and some cells hold one star at a random spot. There's no
texture, no seam and no resolution limit, and since `d` is in celestial
coordinates, the stars turn with the sky. `pow(hash, 5)` makes most values
tiny and a few large, so there are many faint stars and a few bright ones, as
in the real sky; uniformly random brightness looks fake at once. A star much
smaller than a pixel would either hit a pixel centre or miss it and flicker as
the head moves, so it's drawn at least one pixel wide (`fwidth(p)` is a
pixel's size in grid units) and dimmed by the growth in area, keeping its total
light. The derivative is taken *before* the `if`, because derivatives only
exist when all the pixels of a 2 × 2 block run the same instructions.

The Milky Way is a band in galactic coordinates:

```glsl
float b = asin(clamp(dot(d, GAL_POLE), -1.0, 1.0));     // galactic latitude: 0 on the plane of the galaxy
float l = atan(dot(d, GAL_L90), dot(d, GAL_CENTRE));    // galactic longitude: 0 towards its centre
float width = mix(0.08, 0.17, towards_centre) * (1.0 + 0.6 * fbm(d * 4.0));
disc = exp(-pow(b / width, 2.0)) * …;                   // a soft band along b = 0
```

With three perpendicular unit vectors (the galactic pole, the centre and
longitude 90°, computed once with astropy), dot products give the direction's
components in that frame, and `asin` and `atan` turn them into latitude and
longitude. We live inside a flat disc of stars, so it wraps around the sky as
a band, wider and brighter towards the centre. `fbm` adds gradient noise (B9)
at four scales for structure at every size, and ridged noise,
`1.0 - abs(2.0 * fbm(…))`, turns every zero crossing into a sharp crest; those
crests, thresholded, become the thin, branching dark dust lanes, which also
redden the light behind them. Andromeda, Triangulum and the two Magellanic
Clouds are drawn as soft ellipses at their real positions, on a small flat
patch of sky around each. The noise is the expensive part, so the band's noise
only runs within about 35° of the galactic plane and the dust within 12°.

*Elsewhere:* space games build procedural skies this way; fBm is the workhorse
of procedural terrain, clouds and fire, and ridged noise makes mountain ridges,
marble veins and lightning.

> **Try it.** In `stars`, replace `pow(hash(cell + 11.3), 5.0)` with
> `hash(cell + 11.3)` and run with `--sky=simple`: all stars look alike and the
> sky reads as noise instead of a night sky.

### C8. Planets: positions from orbital elements, light from the Sun (`ephemeris.gd`, `celestial.gd`, `planet.gdshader`)

An orbit is an ellipse described by six numbers (its size `a`, shape `e`, tilt
`I`, the tilt's hinge `Ω`, the closest point `ϖ`, and where the planet is now,
`L`), which JPL publishes together with their slow change per century.
`_orbit_point` turns them into a position:

```gdscript
var ecc := m + e * sin(m)                        # eccentric anomaly: Newton's method for
for i in 8:                                      # Kepler's equation  M = E - e sin E
	var d := (m - (ecc - e * sin(ecc))) / (1.0 - e * cos(ecc))
	ecc += d
var xp := a * (cos(ecc) - e)                     # position in the orbit's own plane
var yp := a * sqrt(1.0 - e * e) * sin(ecc)
# … three rotations (ω, I, Ω) into the ecliptic, one (23.44°) into the celestial equator
```

Kepler's equation has no closed-form solution, so it's solved with Newton's
method: guess, see how far off you are, divide by the slope, correct; it
converges in two to four steps. The rest is a chain of rotations, each a change
of frame as in A3. Compared with astropy's full JPL ephemeris, the directions
are right to within a few arcminutes.

The Celestial node's rotation is

```gdscript
Basis(orientation_for(s)) * CARRINGTON_AXES * Ephemeris.icrs_to_carrington(s.unix_time)
```

which, read from right to left, goes from celestial to Carrington coordinates
(the Sun's rotation at that moment), then to Godot's axes, then applies the
same turn that faces the Sun's Earth side to +Z. `tests/test_celestial.gd`
sends Earth's position through this chain and checks that it comes out along
+Z, where the Earth arrow points, which it does to within 0.02° for every
snapshot. Testing a chain of transforms by sending one known thing through it
is a habit worth keeping.

True to scale, Neptune would be 2 km away and Earth a grain of 5 mm, so
`room_distance` keeps the directions and squeezes the distances
logarithmically, like a logarithmic axis on a chart. The labels give the true
distance in light travel time, so the scale is honest about itself.

The planets are lit by the Sun in their own coordinates:

```glsl
void vertex() {
	local_pos = VERTEX;
	local_normal = NORMAL;
}
void fragment() {
	vec3 to_sun = normalize(sun_local - local_pos);
	float lambert = max(dot(normalize(local_normal), to_sun), 0.0);
	ALBEDO = surface(n) * (1.1 * lambert + 0.03);
}
```

It's Lambert's law again (B10), now with a real light position. The CPU works
out once where the Sun is in the planet's own coordinates
(`node.transform.affine_inverse() * Vector3.ZERO`) and passes it as
`sun_local`, so normal, position and light are all in the same space and the
shader needs no matrix at all. Any space works for lighting as long as
everything is in the same one, so pick the one that makes the shader simplest.
The planet labels use `Label3D.fixed_size`, which keeps them the same size on
screen at any distance; the galaxy names sit 600 solar radii out, so they
don't shift against the stars when you move your head.

*Elsewhere:* GPS satellites broadcast their orbits as Keplerian elements, and
your phone solves Kepler's equation to find them; satellite trackers, Kerbal
Space Program and planetarium software do the same.

> **Try it.** In `celestial.gd → room_distance`, return `au * 8.0` for a true
> linear scale (Earth still at 8 solar radii): Mercury and Venus crowd the Sun
> and Neptune ends up 73 m away.

### C9. Shapes cut out by the fragment shader: Saturn's rings and the orbits

Saturn's rings are a square, a `PlaneMesh` in Saturn's equator, and the
fragment shader decides what is ring:

```glsl
float r = length(local_pos.xz) / planet_radius;        // distance from Saturn's centre
float density = 0.25 * smoothstep(1.23, 1.26, r) * (1.0 - step(1.52, r))   // C ring: faint
	+ 0.9 * step(1.52, r) * (1.0 - step(1.95, r))                          // B ring: bright
	+ 0.6 * step(2.03, r) * (1.0 - smoothstep(2.25, 2.28, r));             // A ring (gap: Cassini division)
if (density < 0.01) {
	discard;                                            // not ring: no pixel at all
}
```

`discard` throws the pixel away, as if the triangle had a hole there, and
`ALPHA = density` makes the rest see-through (writing `ALPHA` moves the
material into the transparent pass, E2). Saturn's shadow on the rings is one
small ray test: a ring point is in shadow if it's on the far side of Saturn as
seen from the Sun and within one radius of the line from the Sun through
Saturn's centre.

You stand inside the inner orbits, so an orbit line can pass right in front of
your eyes. In a fragment shader, `VERTEX` is the position in view space
(camera at the origin, in metres), so `length(VERTEX)` is the distance to the
eye, and the orbit shader fades lines out close to it:

```glsl
ALPHA = COLOR.a * smoothstep(near_fade / 3.0, near_fade, length(VERTEX));
```

*Elsewhere:* games draw leaves, grass, fences and hair as cut-outs on simple
quads, and fading by camera distance is built into Godot's standard material
("Proximity Fade").

> **Try it.** Set `near_fade` in `orbit.gdshader` to `0.0` and turn the camera
> so Mercury's orbit passes near it: the line cuts straight across the view.

---

## Part D. Field lines: from data to glowing ribbons

### D1. Why ribbons, and how the mesh is laid out (`ribbon_mesh.gd`)

GPU lines are one pixel wide at any distance: no thickness, no glow, and they
alias badly in VR. So each field line becomes a ribbon, a strip of triangles
that the vertex shader turns towards the camera. `RibbonMesh.build_arrays`
writes two vertices at the same position for every point of every line:

```gdscript
for side in [-1.0, 1.0]:
	verts.append(p)                                  # both on the line itself
	normals.append(t)                                # NORMAL holds the line's tangent!
	uvs.append(Vector2(side, s))                     # UV.x: which side; UV.y: arc length along B
	uv2s.append(Vector2(strength, fade))             # UV2: field strength, radial fade
	colors.append(c)
	custom.append_array(PackedFloat32Array([taper, 0.0, 0.0, 0.0]))   # CUSTOM0: footpoint taper
```

and connects consecutive pairs into two triangles each, through an index
buffer, which lists triangles as vertex numbers so each vertex is stored only
once:

```gdscript
for k in range(b - a - 1):           # one quad per line segment
	var q := v0 + 2 * k              # q, q+1: this point's two vertices; q+2, q+3: the next point's
	indices.append(q)                # triangle 1: q, q+1, q+2
	indices.append(q + 1)
	indices.append(q + 2)
	indices.append(q + 1)            # triangle 2: q+1, q+3, q+2
	indices.append(q + 3)
	indices.append(q + 2)
```

Vertex attributes are really just slots: here `NORMAL` carries a tangent,
`UV` a side flag and an arc length, and `CUSTOM0` a taper, and the shader
decides what they mean. Packing your own data into attributes like this is a
very common technique. The tangent comes from central differences
(`points[i+1] − points[i−1]`), and the taper rises from 0 at a footpoint to 1
over 0.06 R☉, so lines grow out of the surface instead of ending in a cut. In
Explore, a loop glows as brightly as the 171 Å image is at its two footpoints,
since hot, dense loops sit in bright active regions. Palette colours are
converted from sRGB to linear (A5).

Godot skips objects whose bounding box is outside the view (frustum culling).
It computes that box from the vertices, but the shader moves them sideways
later, so `mesh.custom_aabb` sets a box by hand. The arrays are built on a
worker thread (`SunSystem._build_task`) and cached per snapshot, since
building them takes about 150 ms and a VR frame only has 14 ms.

### D2. The vertex shader: turning the ribbon towards you (`field_ribbon.gdshader`)

```glsl
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, skip_vertex_transform, fog_disabled;

void vertex() {
	vec3 p = (MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;   // the point, in view space
	vec3 t = mat3(MODELVIEW_MATRIX) * NORMAL;              // the tangent, in view space
	float tl = length(t);
	t = tl > 1e-6 ? t / tl : vec3(0.0, 1.0, 0.0);          // guard: two identical points
	vec3 side = cross(t, normalize(p - EYE_OFFSET));       // ⟂ to the line AND to the line of sight
	float sl = length(side);
	side = sl > 1e-4 ? side / sl : vec3(1.0, 0.0, 0.0);    // guard: line points at the camera
```

Normally Godot multiplies `VERTEX` by `MODELVIEW_MATRIX` for you, but here we
need the view-space position to compute `side`, so `skip_vertex_transform`
lets us do it ourselves. In view space the camera is at the origin, so `p` is
also the direction from the camera to the point (from the eye being drawn,
once `EYE_OFFSET` is subtracted; on a monitor it's zero). `cross(t, p)` is
perpendicular to both the line and the line of sight, so pushing the two
vertices along it opens the ribbon flat towards the viewer, and in VR towards
each eye separately. The two guards prevent `normalize(0)`, which would be NaN.

Then the width:

```glsl
	float metres_per_rsun = length(MODELVIEW_MATRIX[0].xyz);   // scale hidden in the matrix
	float taper = CUSTOM0.x;
	float w = width * (0.55 + 0.9 * UV2.x) * metres_per_rsun * smoothstep(0.0, 0.3, sl) * sqrt(taper);
	float px = 2.0 * abs(p.z) / (PROJECTION_MATRIX[1][1] * VIEWPORT_SIZE.y);
	w = max(w, px * min_pixel_width * taper);
	VERTEX = p + side * UV.x * w;                              // UV.x = −1 or +1
```

The length of a matrix column is the scale along that axis, so the ribbon
width (defined in solar radii) follows the Sun's current size, also when you
scale it in VR. Ribbons are wider where the field is stronger, narrower where
the line points at the camera (so they shrink instead of twisting), and zero
at the footpoints. `px` is the size of one pixel at the ribbon's depth: the
visible height at depth z is `2|z|·tan(fov/2)`, and `PROJECTION_MATRIX[1][1]`
is 1/tan(fov/2). Far away a ribbon would get thinner than a pixel and flicker,
so it's kept at least about one pixel wide (1.1 in Explore, 1.8 in Science),
which is anti-aliasing by geometry.

*Elsewhere:* camera-facing strips are how games draw sword and rocket trails,
laser beams, lightning and hair, and how scientific visualisation draws
streamlines. Billboards, sprites that always face the camera (like this
project's region labels), are the 0-dimensional version.

### D3. The fragment shader: a glowing profile, added to the scene

```glsl
float x = v_uv.x;                               // −1 … +1 across the ribbon (interpolated!)
float glow = exp(-x * x * 2.5);                 // wide, soft halo
float core = exp(-x * x * core_sharpness);      // narrow, hot core
vec3 hot = mix(v_color.rgb, vec3(1.0, 0.92, 0.78), 0.2 + 0.45 * v_strength);
vec3 col = v_color.rgb * glow * 0.35 + hot * core * (0.45 + 0.7 * v_strength);
float near = smoothstep(0.12, 0.5, length(VERTEX));   // lines passing the eye fade instead of slicing it
ALBEDO = safe_color(col * (1.0 + pulse) * intensity * fade * v_color.a * v_taper * near);
```

`UV.x` is −1 on one vertex and +1 on the other, so after interpolation every
pixel knows where across the ribbon it is. Two Gaussian profiles give a soft
halo and a bright core, the classic look of a glowing line or neon tube. In
VR, lines that pass right by your eye fade out instead of cutting through it.

With additive blending (`blend_add`), every ribbon adds its light to what's
behind it. Where many lines overlap they get brighter, like overlapping loops
of real glowing plasma, and since addition doesn't care about order, the
thousands of ribbons need no sorting (normal transparency would, and Godot
only sorts per object, not per triangle).

With *Motion* on, pulses travel along the field:

```glsl
float ph = fract(v_uv.y / pulse_spacing - TIME * pulse_speed / pulse_spacing);
pulse = pulse_strength * smoothstep(0.75, 1.0, ph) * (1.0 - smoothstep(0.98, 1.0, ph));
```

`UV.y` is the arc length measured in the direction of B, and subtracting time
makes the repeating pattern move along the line; the two smoothsteps shape a
short pulse with a soft front and a sharp back. That's a scrolling texture in
one line, without a texture.

*Elsewhere:* additive blending is standard for fire, sparks, magic and light
beams, and scrolling coordinates make conveyor belts, flowing water and
"marching ants" selections.

> **Try it.** Change `blend_add` to `blend_mix` and add `ALPHA = glow;` at the
> end of `fragment()`. In a dense bundle the ribbons now cover each other in a
> random order, and bundles no longer get brighter.

### D4. Plain lines where they suffice (`field_line_mesh.gd → build_simple`)

The rotation axis and the leaders of the region labels are plain GPU lines
(`PRIMITIVE_LINES`, two vertices per segment, vertex colours). One pixel is
fine for helpers that aren't the main subject.

### D5. Tracing a line where you click: trilinear interpolation and RK4 (`field_grid.gd`)

When you click on the Sun, Godot traces a new field line itself, through a
coarse copy of the magnetic field (180 × 91 × 31 cells). To get B at any
point, `sample` finds the cell around it and its position inside (0…1 along
each axis), then blends the 8 corner values with weights like
`(1 − tr)·(1 − ts)·tp`. This trilinear interpolation is exactly what the GPU's
texture unit does for a 3-D texture, written out by hand.

A field line follows the direction of B. Stepping straight along the
direction at the start of each step (Euler's method) drifts off curved lines,
so `trace` uses Runge–Kutta 4, which samples the direction four times per step
(start, two midpoints, end) and averages them with weights 1, 2, 2, 1:

```gdscript
var k1 := _direction(p, sgn)
var k2 := _direction(p + k1 * (ds * 0.5), sgn)
var k3 := _direction(p + k2 * (ds * 0.5), sgn)
var k4 := _direction(p + k3 * ds, sgn)
var step := (k1 + 2.0 * k2 + 2.0 * k3 + k4) * (ds / 6.0)
```

Its error shrinks with the fourth power of the step size, so small steps are
plenty accurate: `tests/test_tracer.gd` measures a median deviation of
0.013 R☉ from the Python lines.

*Elsewhere:* moving particles through a velocity field animates smoke, fire
and water in VFX and visualises wind and currents; RK4 is the workhorse of
physics simulation.

### D6. Marching squares: a contour as geometry (`current_sheet_mesh.gd`)

C5 drew the Br = 0 line in a shader, but to make the current sheet a 3-D
surface, the line is needed as geometry. Marching squares goes through every
2 × 2 cell of the source-surface map. On each cell edge whose corners have
different signs, the line crosses at `f = a / (a − b)` (where the linear
interpolation is zero); two crossings make a segment and four (a "saddle")
make two. Segments of zero length are skipped, since they'd give a NaN normal.
Each segment is then extruded from r = 2.5 to r = 4 into a quad, with a normal
for the edge-on brightening of C4.

*Elsewhere:* marching squares draws contour lines on maps, and its 3-D
sibling, marching cubes (Lorensen & Cline 1987), builds surfaces from volume
data: organs from CT scans, metaballs, voxel terrain.

### D7. Moving plasma: particles that follow the field (`plasma_flow.gd`, `plasma_flow.gdshader`)

Plasma can only slide along the magnetic field, so the moving particles ride
the snapshot's own field lines. `plasma_flow.gd` resamples lines to 64 evenly
spaced points and stores them as the rows of a float texture. The solar wind
flows out along open lines, continued radially past the source surface to
5 R☉ and speeding up as it goes, and coronal rain starts at the top of the
brightest closed loops and slides down either leg, faster and faster, glowing
red like cool condensed plasma.

The particles run entirely on the GPU (`GPUParticles3D` with a
`shader_type particles` shader): `start()` picks a path from a hash of the
particle's number, and `process()` moves it along and reads its position with
two `texelFetch` and a `mix`. The CPU only builds the texture once per
snapshot. They're drawn as soft dots (`plasma_dot.gdshader`) never smaller than
about 1.6 pixels, which would flicker in VR, and dimmed by the same factor they
are enlarged, so they keep their brightness.

*Elsewhere:* games draw sparks, smoke and magic effects with GPU particles
driven by textures or vector fields.

---

## Part E. The frame around everything

### E1. Transforms, animation and picking (`sun_system.gd`)

When you switch dates, `show_snapshot` remembers the old and new orientation
as quaternions, and `_process` turns between them:

```gdscript
_blend = minf(_blend + step, 1.0)
var e := smoothstep(0.0, 1.0, _blend)                         # ease in, ease out
orientation_node.basis = Basis(_orient_from.slerp(_orient_to, e))
_set_blend(e)                                                 # the same e drives the texture cross-fade
```

A quaternion is a compact way to store a rotation, and slerp (spherical linear
interpolation) turns from one to another along the shortest arc at a constant
speed; interpolating rotation *matrices* entry by entry would shrink and skew
the object halfway. `smoothstep` is the standard ease-in-out of animation, and
since one parameter drives the rotation, the texture fade and the line fade,
everything arrives at the same moment.

`pick` works out which point of the Sun is under the mouse or laser:

```gdscript
var inv := carrington.global_transform.affine_inverse()
var o := inv * origin                         # ray origin, in the Sun's frame
var d := (inv.basis * direction).normalized() # ray direction, in the Sun's frame
var b := o.dot(d)
var disc := b * b - (o.dot(o) - 1.0)          # ray-sphere intersection: |o + t·d|² = 1
if disc < 0.0:
	return {}                                 # miss
var t := -b - sqrt(disc)                      # the nearer of the two intersections
```

Instead of moving the sphere into the world, the ray is moved into the
sphere's frame, where the sphere is simply "radius 1 at the origin", and
|o + t·d|² = 1 becomes a quadratic equation in t. The hit point then comes out
directly in Carrington coordinates, ready to look up data or start a field
line.

*Elsewhere:* ray-sphere intersection is the first thing every ray tracer
implements, and how editors, games and CAD programs know what you clicked.
Transforming the ray instead of the object is the standard trick for moved and
instanced objects.

### E2. Transparency and drawing order

Godot draws in two passes. Opaque objects (the Sun's surface, the region dots)
go first, front to back, and write depth, so anything behind them can be
skipped cheaply later. Transparent objects (anything with `blend_mix`,
`blend_add` or `ALPHA`) come next, sorted back to front per object, tested
against the opaque depth but usually not writing their own
(`depth_draw_never`).

```
blend_mix:  colour = source · α + destination · (1 − α)     → order matters
blend_add:  colour = source + destination                   → order doesn't matter
```

Where the order between transparent layers has to be fixed, `render_priority`
overrides the sorting (higher is drawn later): the sky −100, stars −2, corona
−1, atmosphere 0 (premultiplied alpha, so it can also darken, C1),
chromosphere and source surface 1, field lines, particles and label boxes 2,
label text 3–4.

A real bug from this project: thin field lines drawn in the opaque pass came
out dashed, because Godot's depth pre-pass and the lines' own depth test
disagreed on some pixels. Moving them into the transparent pass (the line
material uses alpha transparency, `sun_system.gd → _line_mat`) fixed it.

*Elsewhere:* sorting transparent objects is a classic unsolved problem of
real-time graphics; additive blending sidesteps it, which is one reason
particle effects use it so much.

### E3. Post-processing: glow and tone mapping (`main.gd → _apply_environment`)

```gdscript
environment.glow_blend_mode = Environment.GLOW_BLEND_MODE_MIX
environment.glow_mix = (0.14 if powerful else 0.09) * pic.value("glow")   # how much of the blur is mixed in
environment.glow_hdr_threshold = 0.8
for i in 7:
	environment.set_glow_level(i, [0.0, 0.25, 0.55, 0.9, 1.0, 0.8 if powerful else 0.0, 0.5 if powerful else 0.0][i])
environment.tonemap_mode = Environment.TONE_MAPPER_AGX if explore else Environment.TONE_MAPPER_LINEAR
environment.tonemap_agx_contrast = 1.65
environment.tonemap_exposure = pic.value("brightness") * (1.55 if explore else 1.0)
```

After everything is drawn, Godot works on the whole HDR image. For the glow
(bloom), it takes the pixels above the threshold, makes smaller and smaller
blurred copies (each half the resolution of the last, a mip pyramid), weights
them (which halo sizes, here mostly wide ones; the widest are skipped on
Performance), and mixes a little of the result into the image. Mixing rather
than adding conserves energy, like light scattered in an eye or a lens: bright
things spread a wide soft glow instead of the whole picture getting brighter.

Tone mapping then squeezes the HDR values into the screen's range. AgX (the
display transform Blender now uses by default) rolls very bright colours
smoothly towards white the way film does, so a brightening orange stays orange
for longer; ACES, used before, turned the brightest active regions into white
blobs. Science uses the linear mapper instead, which just clips at 1 and keeps
the colour tables exact. Exposure (the *Brightness* slider) multiplies
everything before tone mapping, like a camera's exposure.

One bad pixel can white out the screen. The bloom spreads bright pixels over
large areas, so a single NaN (say from `pow` of a negative number or
`normalize` of a zero vector) or infinity spreads through every level of the
blur, and the whole picture turns white or black. GPUs differ in where they
produce such values, so it can happen on one machine and never on another,
which is exactly what happened on an AMD laptop. Every glowing shader now ends
with `ALBEDO = safe_color(...)`, which replaces anything that isn't a normal
number with black.

*Elsewhere:* every game since about 2005 uses bloom and tone mapping, and the
mip pyramid is the same structure as image pyramids in computer vision.

### E4. A user interface rendered into a texture (`world_panel.gd`)

In VR there is no screen to put a 2-D panel on, so the panel is drawn into an
off-screen render target and shown as a texture on a quad in the room:

```gdscript
viewport = SubViewport.new()                         # an off-screen canvas
viewport.size = ControlPanel.PANEL_SIZE
viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
viewport.add_child(panel)                            # the normal 2-D panel draws into it
…
mat.albedo_texture = viewport.get_texture()          # … and the quad shows it as a texture
```

Interaction goes the other way round: the controller's ray is intersected with
the quad (in the quad's own frame, where it is the plane z = 0), the hit point
is turned into panel pixels, and fake mouse events are sent into the viewport.
The panel never knows it's in VR.

*Elsewhere:* render-to-texture makes in-game monitors, mirrors, portals and
minimaps, and nearly every VR user interface.

### E5. Cameras: orbiting and an off-centre view (`desktop_rig.gd`)

The desktop camera orbits the Sun: its position is the Sun's position plus a
direction given by two angles (`_yaw`, `_pitch`) times a distance, and
`Basis.looking_at` points it at the Sun. The panel covers the right part of the
window, which would leave the Sun off-centre in the visible part, so
`camera.h_offset` shifts the projection window sideways (an off-axis
projection) without turning the camera.

*Elsewhere:* orbit cameras are in every 3-D editor; off-axis projections are
used for projection rooms, video walls and the two eyes of a VR headset, each
of which has an off-centre projection.

### E6. VR specifics

Godot renders both eyes in one pass with multiview: each triangle is drawn
once into a two-layer image, with a different projection per layer.
`VIEW_MATRIX`, `MODELVIEW_MATRIX` and `CAMERA_POSITION_WORLD` belong to the
centre of the head for both eyes; only `PROJECTION_MATRIX` and `EYE_OFFSET`
differ. So anything a shader computes from where the viewer is has to use the
eye being drawn:

```glsl
vec3 eye_world = (INV_VIEW_MATRIX * vec4(EYE_OFFSET, 1.0)).xyz;
```

The parallax depth (B7), the atmosphere (C1), the corona (C3) and the ribbons
(D2) all do this. With the centre of the head instead, both eyes get the same
per-pixel result, the depth disappears, and the brain sees a textured ball.
(`VIEW`, the direction to the camera in a fragment shader, is already per
eye.) To check stereo without a headset, `--stereo` runs the VR rig through
Godot's MobileVR interface, which uses the same multiview path, and
`--screenshot` saves both eyes side by side: features that should stand out
must shift between the two halves.

How much depth can the eyes actually see? The angle between the two eyes' views
of a point at distance *d* is about IPD/*d* (IPD ≈ 64 mm), so a depth step Δ*d*
changes it by IPD·Δ*d*/*d*². A headset pixel is about 1/20°, so at 2.6 m a
depth step has to be about 3 cm to shift by half a pixel. Millimetre-deep
surface relief is invisible in stereo from there; what gives depth at a
distance is what really has depth: the field lines (metres), the atmosphere
(5–15 cm) and the limb. That's also why VR starts with the Sun 3.6 m across
and its field lines arching over you.

A head never keeps still, so anything that flickers when it moves by a fraction
of a pixel (unfiltered textures, noise finer than a pixel, stars smaller than a
pixel) shimmers all the time in VR. Hence the mipmaps and `textureGrad` (B8),
noise octaves that fade out below two pixels (B9, C3), stars drawn at a fixed
pixel size, and lights fixed in the room instead of to the head (B10).

The frame budget is 72–90 frames per second, 11–14 ms for both eyes, every
frame, or people feel sick. A Quest 2 over Link wants two images of about
1 800 × 1 900 pixels, 7 million pixels per frame, so on a weak GPU nearly all
the cost is per pixel. *Performance* therefore uses fewer field lines, no
relief or parallax, 12 atmosphere samples, one octave of corona rays, less
glow, a coarser sphere and 2× instead of 4× MSAA. Shaders that cover the whole
view get early exits: you stand inside the corona's shell, so rays that pass
too far from the Sun are discarded before any texture read. The number of
pixels itself is set by the OpenXR runtime (Quest Link, SteamVR); lowering
Godot's own render scale or turning on foveated shading left the headset black
over Quest Link in Godot 4.7, and FSR upscaling breaks multiview. The project
also hands the depth buffer to the runtime (`xr/openxr/submit_depth_buffer`)
so its reprojection keeps the world steady when a frame is late, and turns on
debanding, because dark smooth gradients like the glow and the sky would
otherwise show steps in 8-bit colour.

### E7. Where the time goes, and how to find out

On a laptop with integrated graphics (Radeon 680M, 1920 × 1080), a frame takes
about 30 ms of GPU time on *Powerful* and 17 ms on *Performance*; the CPU needs
about half a millisecond. Roughly, from most to least expensive:

1. the surface fragment shader on *Powerful*: up to 24 parallax steps, each a
   `level()` call that reads two to six textures, plus four more calls for the
   relief. It grows with the number of pixels the Sun covers, so close up in
   VR it's the bottleneck;
2. the ray marches of the atmosphere and corona, which also cover many pixels;
3. bloom, several full-screen passes at decreasing resolution;
4. the ribbons, many thin overlapping triangles (overdraw);
5. everything else.

To check, use Godot's *Debugger → Monitors* (frame time, draw calls) and
*Debugger → Visual Profiler* (GPU time per pass), or this project's `--stats`
option, which prints the frame rate and the CPU and GPU time per frame every
second.

> **Try it.** Run with `--stats`, then with `--quality=performance`, and compare
> the GPU times. Then zoom in until the Sun fills the window and compare again:
> that's the surface shader's share.

---

## Part F. Reading list

- *The Book of Shaders* (Gonzalez Vivo & Lowe, thebookofshaders.com): shaders
  from zero, noise and patterns, interactive.
- Inigo Quilez's articles (iquilezles.org/articles): noise, domain warping,
  ray marching and signed distance functions; the most cited source of shader
  tricks.
- The Godot docs on the shading language and spatial shaders
  (docs.godotengine.org), for every built-in and render mode.
- *Real-Time Rendering*, 4th ed. (Akenine-Möller et al., 2018), the reference
  book: transforms, texturing (including bump and parallax mapping),
  transparency, tone mapping, billboards.
- LearnOpenGL (learnopengl.com): the pipeline, coordinate systems, normal and
  parallax mapping, HDR and bloom, step by step with code.
- Scratchapixel (scratchapixel.com): ray-sphere intersection, rasterisation and
  the maths behind them.
- *GPU Gems* (free on NVIDIA's developer site): improved Perlin noise, per-pixel
  displacement mapping, atmospheric scattering.
- The papers behind specific parts: Blinn 1978 (bump mapping), Perlin 1985 and
  2002 (noise), Tatarchuk 2006 (parallax occlusion mapping), Lorensen & Cline
  1987 (marching cubes), Stalling et al. 1997 (illuminated field lines), Morgan
  & Druckmüller 2014 (multi-scale detail enhancement).
- Part 2 of the course (`sun-viewer-self-guided/part2/`): chapters 14–18 and
  their exercises build several of these pieces yourself.
