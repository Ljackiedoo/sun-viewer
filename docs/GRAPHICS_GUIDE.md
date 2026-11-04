# The graphics of the Sun Viewer: a guided tour through the code

This guide walks through the **rendering** side of the project: the shaders,
and the Godot scripts that feed them. For each piece it explains:

- **what the code does**, line by line where it matters,
- **which computer-graphics idea** it is an instance of,
- **where the same idea is used elsewhere** (games, film, VFX, maps, medical
  imaging, scientific visualisation),
- **Try it**: a small change to make yourself and what to look for.

It assumes you know vectors (dot product, cross product, normalising) and what
a matrix does to a vector. Everything else is introduced on the way. Read it
with the file open next to it. The data pipeline (Python) is described in
[HOW_IT_WORKS.md](HOW_IT_WORKS.md); here it only matters as "the textures and
meshes arrive ready-made".

**How to try things.** Edit a shader, then run the viewer, e.g.

```bash
godot --path . -- --desktop --snapshot=20170906T0000
```

or press F5 in the editor. Godot recompiles shaders on the fly, so with the
editor open you see shader edits within a second. `git diff` shows what you
changed, `git checkout -- shaders/` undoes it.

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
pixels. In Godot the steps are:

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

- A **mesh** is a list of vertices (positions plus extra attributes: normal,
  UV, colour, …) and triangles connecting them.
- A **material** is a shader plus the values of its **uniforms** (parameters
  that are the same for every vertex and pixel of one draw, e.g. a texture or
  `relief = 0.6`). GDScript sets them with
  `material.set_shader_parameter("relief", 0.6)`.
- The **vertex shader** (`vertex()`) runs once per vertex. Its job is to say
  where the vertex goes; it can also compute values to pass on.
- **Varyings** are values written by `vertex()` and read by `fragment()`. The
  GPU **interpolates** them across the triangle: a pixel halfway between two
  vertices gets the average of their values. This is the single most
  important mechanism to understand; many tricks here rely on it.
- The **fragment shader** (`fragment()`) runs once per pixel the triangle
  covers and decides its colour.

The CPU side is slow and runs once per change; the GPU side is massively
parallel and runs per vertex/pixel per frame. So the project's rule is: build
anything that can be built once on the CPU (meshes, textures), and keep only
what depends on the view in the shaders.

### A2. Godot's shader language in five minutes

Godot shaders are a slightly simplified GLSL. The first lines declare the kind
of shader and how its output is combined:

```glsl
shader_type spatial;                       // 3-D object (others: sky, canvas_item for 2-D)
render_mode unshaded, blend_add, depth_draw_never, cull_disabled;
```

| `render_mode` | Meaning | Used here for |
|---|---|---|
| `unshaded` | no lighting: `ALBEDO` is the final colour | everything (the Sun is a light source; we do our own shading) |
| `blend_mix` (default) | normal transparency: `new = src·α + old·(1−α)` | panel, source surface |
| `blend_add` | additive: `new = src + old` | glows, field lines, current sheet |
| `cull_back` / `cull_front` / `cull_disabled` | skip triangles facing away / towards / none | spheres seen from outside / the corona seen from inside / thin sheets |
| `depth_draw_never` | don't write to the depth buffer | transparent layers that must not hide each other |
| `skip_vertex_transform` | Godot doesn't transform `VERTEX`; you do it | field-line ribbons |
| `fog_disabled` | no fog | everything in space |

Built-in variables you'll see:

| Name | Where | What |
|---|---|---|
| `VERTEX` | vertex(): model space; fragment(): view space | position |
| `NORMAL` | both (fragment: view space) | surface normal |
| `UV`, `COLOR`, `CUSTOM0` | vertex attributes | whatever the mesh stored |
| `VIEW` | fragment() | unit vector from the pixel towards the camera (view space) |
| `MODEL_MATRIX`, `VIEW_MATRIX`, `PROJECTION_MATRIX`, `MODELVIEW_MATRIX` | both | the transforms of A3 |
| `CAMERA_POSITION_WORLD` | both | camera position in world space; in VR the centre of the head, the *same for both eyes* (E6) |
| `EYE_OFFSET`, `INV_VIEW_MATRIX` | both | the eye being drawn, relative to that centre (view space; zero on a monitor), and view → world. The eye in world space: `(INV_VIEW_MATRIX * vec4(EYE_OFFSET, 1.0)).xyz` |
| `TIME` | both | seconds since start (for animation) |
| `ALBEDO`, `ALPHA` | fragment() output | colour, opacity |

Useful functions: `mix(a, b, t)` = a + (b − a)·t (linear interpolation),
`smoothstep(e0, e1, x)` = 0 below e0, 1 above e1, an S-curve in between,
`fract(x)` = x − floor(x), `clamp`, `pow`, `dot`, `cross`, `normalize`,
`texture(sampler, uv)`, and `fwidth(x)` (how much x changes from one pixel to
the next, section B12).

### A3. Coordinate spaces, and the trick that makes this project simple

A vertex passes through several coordinate systems:

```
model space ──MODEL_MATRIX──► world space ──VIEW_MATRIX──► view space ──PROJECTION_MATRIX──► clip space → screen
(the mesh's own)              (the room)                  (camera at 0,          (perspective)
                                                           looking down −z)
```

`MODEL_MATRIX` is the product of all node transforms from the root down to the
mesh. For the Sun, that chain is (see `sun_system.gd → _ready`):

```
SunSystem      scale 0.3 (metres per solar radius), position and rotation set by the rig (grab, turn)
└ Orientation  rotation: the side that faced Earth on that date faces +Z
  └ Carrington rotation: swaps axes so solar north is Godot's "up"
    └ Surface  the sphere mesh, radius 1
```

The consequence: **in model space, a vertex of the Sun's mesh is a point in
Carrington coordinates**, the coordinate system the data is stored in. The
shader can turn `VERTEX` directly into longitude and latitude and look up the
data, without knowing anything about dates, the room or the user. When the date
changes, only the `Orientation` node turns; every shader stays the same. This
is a general design principle: **choose the model space in which your data is
simplest**, and let the transform hierarchy do the rest.

*Elsewhere:* the same hierarchy idea is how game engines attach a sword to a
hand bone, a moon to a planet, or a wheel to a car; and how robotics computes
where a gripper is (forward kinematics).

**Normals** transform differently from positions: no translation, and under
non-uniform scaling they need the inverse-transpose matrix. Here every
transform is rotation plus uniform scale, so `mat3(MODEL_MATRIX)` followed by
`normalize` is enough. You'll see `mat3(VIEW_MATRIX) * mat3(MODEL_MATRIX)` in
`sun_surface` for exactly this.

### A4. Textures are just 2-D arrays

A texture here is not a picture: it is a 2-D array of **measurements**
(brightness in DN/s, magnetic field in gauss), uploaded as a single-channel
float texture (`Image.FORMAT_RH`, 16-bit float). `texture(data_tex, uv).r`
returns the measured value at `uv`, with **bilinear filtering**: the GPU
interpolates between the four nearest texels for free.

The sampler declarations say how to read them:

```glsl
uniform sampler2D data_tex : filter_linear, repeat_enable;
uniform sampler2D colormap : source_color, filter_linear, repeat_disable;
```

- `filter_linear`: bilinear interpolation (vs. nearest texel).
- `repeat_enable`: u = 1.02 reads u = 0.02. Longitude wraps around the Sun, so
  the data textures repeat; a colour table must not (`repeat_disable` clamps).
- `source_color`: the texture holds **sRGB colours** (section A5); Godot
  converts them to linear values when sampling. Data textures don't have it:
  their numbers must arrive unchanged.

Missing data is stored as **NaN** and tested with `isnan()`. NaN is
contagious (every operation with NaN gives NaN), which once turned the whole
screen white (Part 2 of the course, chapter 14). Every NaN must be caught
before it reaches the output.

*Elsewhere:* height maps for terrain, signed-distance textures for fonts,
lookup tables in colour grading, medical volumes (CT, MRI) as 3-D textures,
weather maps, GIS rasters. Using the GPU's texture hardware as a fast
interpolating array is one of the most common tricks in graphics.

### A5. Colour: linear light, sRGB, HDR

Light adds linearly: two lamps give twice the photons. But screens and image
files store colours **non-linearly** (sRGB, roughly value^(1/2.2)) because our
eyes are more sensitive to dark differences. So: **do all maths in linear
light, convert to sRGB only for the screen**. Godot does the final conversion;
we must make sure inputs are linear (the `source_color` hint, and
`Color.srgb_to_linear()` for vertex colours in `ribbon_mesh.gd`).

Rendering happens in **HDR** (floating point): a pixel may be 5.0, "five times
brighter than white". At the end, **tone mapping** compresses [0, ∞) into the
screen's [0, 1], and **glow** spreads the brightest pixels into a halo. These
are set in `main.gd → _apply_environment` (section E3). The Sun's shaders
deliberately produce values above 1 in active regions so they glow.

*Elsewhere:* every modern game engine and film renderer works in linear HDR.
Photography uses the same idea (RAW files are linear; the "look" is a tone
curve).

---

## Part B. The surface: `sun_surface.gdshader`

The largest shader, and most graphics ideas of the project in one file. Read it
from top to bottom with this section.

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
vec3 p = normalize(carrington_pos);           // back onto the unit sphere (B1a)
float lon = atan(p.y, p.x);                   // −π … π
float lat = asin(clamp(p.z, -1.0, 1.0));      // −π/2 … π/2
vec2 uv = vec2(fract(lon / TAU), clamp(0.5 - lat / PI, 0.0, 1.0));
```

- **`normalize`** (B1a): the sphere is made of flat triangles, so the
  interpolated position lies slightly *inside* the sphere between vertices.
  Normalising projects it back onto the true sphere. The texture lookup is
  then exact per pixel, however coarse the mesh. This is why the 192 × 96
  sphere still shows a perfectly round data map.
- **`atan(y, x)`** is the two-argument arctangent: the angle of the point
  (x, y), in all four quadrants.
- **`fract(lon / TAU)`** maps −π…π to 0…1 for the texture's u; `fract` handles
  the jump at ±π.
- **`0.5 − lat / PI`**: row 0 of the texture is the north pole (the data
  contract), so v grows southward.

**Why not use the mesh's UV coordinates?** A sphere mesh with UVs has a
**seam** where u jumps from 1 back to 0: the triangles crossing it would
interpolate u from 0.99 to 0.01 and smear the whole texture backwards across
one thin strip. Computing the coordinates per pixel avoids that completely.
The price: a few trigonometric functions per pixel, which modern GPUs do
quickly.

*Elsewhere:* the equirectangular projection (this longitude/latitude grid) is
how 360° photos, HDR environment maps and planet textures are stored; skybox
shaders do exactly this lookup with the view direction.

> **Try it.** Replace `vec3 p = normalize(carrington_pos);` by
> `vec3 p = carrington_pos;` and zoom in close to the limb. Barely visible at
> this mesh resolution; now also make the sphere coarse: in `sun_system.gd`,
> change `_sphere(1.0, 192, 96)` to `_sphere(1.0, 12, 6)` (in `_ready` and in
> `set_quality`). With the `normalize`, the data still sits correctly on the
> (now visibly faceted) silhouette; without it, it is warped across every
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

A **transfer function** maps a data value to 0…1 (where in the colour scale
it lands). EUV brightness spans three orders of magnitude, so it is mapped
**logarithmically**: equal steps in the scale are equal *ratios* of
brightness. The magnetic field is signed, so 0 gauss lands in the middle
(grey), outward field above, inward below. The `max(…, 1e-6)` guards keep
`log` away from 0 and negative values (NaN!).

The colour itself comes from a **colour map**, a 256 × 1 texture
(`colormap`): `texture(colormap, vec2(t, 0.5))` reads position t. Colour maps
are **lookup tables (LUTs)**: the shader does no colour maths at all, and
switching from the AIA gold to a grey scale is a matter of binding another
texture. The scientific tables come from sunpy/matplotlib
(`python/export_colormaps.py`); the warm Explore palette is a Godot
`GradientTexture1D` built in `sun_system.gd → _warm_palette`.

*Elsewhere:* "window/level" in CT and MRI viewers is exactly this (choose the
range, map it to grey); heat maps, elevation maps (green → brown → white),
thermal cameras, and colour grading LUTs in film (3-D LUTs: RGB in, RGB out).

> **Try it.** In `map_value`, change the log branch to return
> `sqrt((v - range.x) / (range.y - range.x))`. Active regions turn into white
> blobs and the quiet Sun into near-black: this is why the log scale is used.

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

Values above the display range would all be clamped to 1, i.e. one flat colour:
active-region cores lose all structure. Above `k`, the curve
`k + (1−k)(1 − e^(−(t−k)/(1−k)))` approaches 1 but never reaches it, and its
slope at `t = k` is exactly 1, so there is no visible kink where it starts.
Brighter data stays brighter, just compressed.

*Elsewhere:* this is the "shoulder" of a film tone curve, the "highlight
recovery" slider in photo editors, and a "soft-knee compressor" in audio
(above a threshold, loudness is compressed smoothly instead of clipping).
The same shape appears again in B11 (`highlight_detail` on colours).

### B4. `level`: cross-fading two snapshots

```glsl
float level(vec2 uv) {
	float a = texture(data_tex, uv).r;       // current snapshot
	float b = texture(data_prev, uv).r;      // previous snapshot
	if (isnan(b) || blend >= 0.999) b = a;
	if (isnan(a)) return -1.0;               // "no data" flag for the caller
	float t = mix(map_value(b, …), map_value(a, …), blend);
	…
```

During a date change or playback, the GDScript side animates the uniform
`blend` from 0 to 1 (`sun_system.gd → _process`, `show_blend`). The shader
mixes the two textures **after** mapping each to the colour scale, so the fade
is even in brightness. A missing value in the old texture falls back to the new
one, so data never fades to "no data". The composite view mixes a second
wavelength in the same way (`comp_weight`).

`level` is called many times per pixel (parallax: up to 20 times; relief: 4
more), so each call costs 2 to 4 texture reads. This is the main cost of the
surface shader.

*Elsewhere:* texture blending is how terrain mixes grass and rock, how games
cross-fade day and night skyboxes, and how morphing works in video.

### B5. The angle of view: `μ = N·V`

```glsl
mat3 to_view = mat3(VIEW_MATRIX) * mat3(MODEL_MATRIX);   // model → view, for directions
vec3 n_geo = normalize(to_view * p);                      // sphere normal, in view space
float mu = clamp(dot(n_geo, normalize(VIEW)), 0.0, 1.0);  // 1 = facing you, 0 = at the edge
```

For a sphere centred at the origin, the normal at point p *is* p. Turned into
view space and dotted with the direction to the camera (`VIEW`), it gives the
cosine of the angle between "straight out of the surface" and "towards the
viewer". The same μ is used by the pipeline to weight images (HOW_IT_WORKS
3.6); here it drives two view-dependent effects at the end (B11):

```glsl
col *= 1.0 + limb_brightening * pow(1.0 - mu, 2.0);   // brighter towards the edge
col += rim_color * rim_strength * pow(1.0 - mu, 5.0);  // glowing rim
```

`1 − μ` is 0 in the centre and 1 at the edge; raising it to a power controls
how close to the edge the effect lives (2: broad, 5: a thin rim).

*Elsewhere:* this is the **Fresnel / rim-lighting** pattern: rim light on game
characters, the glow of force fields and holograms, X-ray shaders, and the
Schlick approximation of Fresnel reflection (`(1 − cosθ)^5`!) in every
physically based renderer. Limb darkening of the visible Sun and stars is the
opposite sign of the same function.

### B6. A tangent frame on the sphere

```glsl
vec3 e_lon = vec3(-sin(lon), cos(lon), 0.0);                                // east
vec3 e_lat = vec3(-sin(lat) * cos(lon), -sin(lat) * sin(lon), cos(lat));   // north
```

These are the derivatives of the sphere's position with respect to longitude
and latitude, normalised: unit vectors pointing east and north along the
surface. Together with the normal p they form a **tangent frame** (east,
north, up): a local coordinate system lying flat on the surface at every
point. Both the relief (B8) and the parallax (B7) work in it.

*Elsewhere:* in normal mapping, every mesh vertex carries a **tangent** and
**bitangent** for the same purpose (the "TBN matrix"); tools like Blender
compute them from the UV layout. Here the frame is known analytically, so the
mesh needs no tangents.

### B7. Parallax occlusion mapping: depth in a flat surface

The relief shading (B8) only changes brightness. In VR you notice that the
surface is still flat: bright "hills" never hide the "valleys" behind them.
**Parallax occlusion mapping (POM)** fixes that without adding geometry: for
each pixel, follow the view ray *into* an imaginary height field below the
surface and use the texture coordinate where the ray hits it.

```glsl
vec3 eye_world = (INV_VIEW_MATRIX * vec4(EYE_OFFSET, 1.0)).xyz;   // the eye being drawn (E6)
vec3 cam = (inverse(MODEL_MATRIX) * vec4(eye_world, 1.0)).xyz;   // that eye in model space
if (explore && depth_steps > 0 && t >= 0.0) {
	vec3 v = normalize(cam - carrington_pos);                                    // towards the eye
	float up = dot(v, p);                                   // its component along the normal
	float scale = depth_scale * smoothstep(0.12, 0.6, up);  // less depth near the edge
	vec2 shift = -vec2(dot(v, e_lon), dot(v, e_lat)) / max(up, 0.12) * scale;
	vec2 full = vec2(shift.x / (TAU * max(cos(lat), 0.15)), -shift.y / PI);     // in texture units
```

1. The eye is brought into **model space** (inverse of `MODEL_MATRIX`), so
   the whole calculation happens in the Sun's own coordinates. It must be the
   eye being drawn, not `CAMERA_POSITION_WORLD`: in VR that is the centre of
   the head for both eyes, and both would march the same ray, get the same
   picture, and the depth would be invisible in stereo, the one place it is
   for. The loop reads the texture with `textureGrad` (explicit derivatives,
   B8): implicit derivatives inside a loop that different pixels leave at
   different times are undefined in GLSL and show up as sparkling pixels.
2. The view direction is split into its part **along the surface** (east,
   north) and its part **along the normal** (`up`).
3. While the ray sinks one unit of depth, it moves sideways by
   (sideways part / up part) × depth: `shift` is that sideways distance at
   full depth (`depth_scale`, 0.03 R☉). At grazing angles `up → 0` and the
   ray would travel very far, so `up` is limited and the depth fades out
   towards the edge.
4. `full` converts the distance into texture coordinates. One unit of
   longitude is shorter near the poles (by cos(lat)), hence the division.

Then the **ray march**:

```glsl
	vec2 step_uv = full / n;                      // n = depth_steps (20)
	vec2 cur = uv;
	float cur_d = 0.0;                            // depth of the ray
	float map_d = 1.0 - max(level(cur), 0.0);     // depth of the surface here (bright = high)
	…
	for (int i = 0; i < 48; i++) {
		if (i >= depth_steps || cur_d >= map_d) break;   // ray is below the surface: hit
		prev_map = map_d; prev_d = cur_d;
		cur += step_uv;                           // one step sideways …
		cur_d += 1.0 / n;                         // … and one step down
		map_d = 1.0 - max(level(cur), 0.0);
	}
```

The loop has a fixed upper bound (48) with an early `break`: shader compilers
handle fixed loops better than loops with a uniform as the bound.

Finally the **refinement**: the surface was crossed between the last two
samples. Assuming it is straight in between, the crossing point is where two
lines intersect:

```glsl
	float after = map_d - cur_d;               // ≤ 0: ray below the surface
	float before = prev_map - prev_d;          // > 0: ray still above it
	float w = clamp(after / (after - before + 1e-6), 0.0, 1.0);
	uv = mix(cur, cur - step_uv, w);           // texture coordinate of the hit
	depth = mix(cur_d, prev_d, w);             // how deep it is (for darkening, B10)
	t = level(uv);                             // the data value seen there
```

From here on, the shader shades the **hit point** instead of the original
point. Each eye in VR has its own camera position, so each eye gets its own
hit points: real stereo depth from a flat sphere.

Limitations worth knowing: the depth buffer still contains the smooth sphere
(objects never dip into the valleys); thin peaks between two samples can be
missed; and the cost is up to 20 `level()` calls per pixel, which is why it
only runs on *Powerful*.

*Elsewhere:* POM (Tatarchuk 2006) is standard in games for brick walls,
cobblestones and rocky ground. The core idea, **ray marching** (stepping along
a ray and testing a condition), is far more general: volumetric clouds and
smoke, signed-distance-field rendering (most of Shadertoy), screen-space
reflections and ambient occlusion all march rays through some field.

> **Try it.** Run with `--picture=depth:2.5` and look across the surface at a
> low angle; then set `depth_steps` to 4 in `sun_system.gd → _apply_depth`
> (`20 if (…) else 0` → `4 if …`). You'll see the "terraces" of too few steps.
> The course's exercise 17 builds this loop yourself on a flat patch.

### B8. Relief from data: finite differences and bump mapping

```glsl
vec2 tex_size = vec2(textureSize(data_tex, 0));
// One texel, or one pixel's footprint if that is bigger (far away).
vec2 duv = max(1.0 / tex_size, 0.5 * vec2(max(abs(gdx.x), abs(gdy.x)), max(abs(gdx.y), abs(gdy.y))));
vec2 k = relief * 0.0736 / (2.0 * duv * vec2(TAU, PI));         // slope per radian
float tx = level(uv + vec2(duv.x, 0.0), g) - level(uv - vec2(duv.x, 0.0), g);   // east − west
float ty = level(uv - vec2(0.0, duv.y), g) - level(uv + vec2(0.0, duv.y), g);   // north − south
vec3 grad = k.x * tx / max(cos(lat), 0.15) * e_lon + k.y * ty * e_lat;
…
vec3 n_bump = normalize(p - grad);
```

Treat brightness as height. Its slope is measured with **central differences**
(one texel on each side). The slope vector `grad` lies in the surface (east and
north components), and subtracting it from the normal tilts the normal away
from uphill. Shading with the tilted normal makes slopes facing the light
brighter: the eye reads shape. This is **bump mapping** (Blinn 1978): the
geometry stays smooth, only the normal used for lighting changes.

Details:

- The east-west difference is divided by `cos(lat)`: a texel spans less
  distance on the surface near the poles, so the same difference means a
  steeper slope there.
- Dividing by the step (`duv`, in radians via `TAU` and `PI`) makes `k·tx` a
  real slope, so the relief looks the same on 2048- and 4096-wide (extra
  sharp) textures and at any distance.
- **Mipmaps and the footprint.** The layer textures have mipmaps (half-size
  copies, generated when a snapshot loads), and `level` reads them with
  `textureGrad(tex, uv, g.xy, g.zw)`, where `g` holds the uv derivatives of
  the pixel (with the longitude wrap removed, as in C6). Far away, a pixel
  covers several texels: without mipmaps it would pick one of them at
  random, and the picture sparkles whenever the head moves, which in VR is
  always. Taking the slope over the pixel's footprint instead of one texel
  does the same for the relief.
- `max(cos(lat), 0.15)` avoids dividing by zero at the pole.

*Elsewhere:* game artists derive **normal maps** from height maps with exactly
this operation (Substance, Blender, Photoshop's "normal map" filter); terrain
renderers compute normals from height maps the same way; in image processing
the same differences are the Sobel operator (edge detection).

### B9. Procedural noise: the "boiling plasma"

*(Switched off by default since the detail enhancement of B13: real
structure, brought out, looks better than invented granulation. The code
stays, and `shimmer` turns it back on.)*

At the closest view, one texel covers several pixels and the data looks soft.
Small, animated detail is added from **noise**, generated on the fly (no
texture). The building blocks are in `shaders/noise.gdshaderinc`:

```glsl
vec3 hash33(vec3 p) {        // a pseudo-random gradient for an integer grid corner
	p = vec3(dot(p, vec3(127.1, 311.7, 74.7)), dot(p, …), dot(p, …));
	return -1.0 + 2.0 * fract(sin(p) * 43758.5453123);
}

float gnoise_quintic(vec3 x) {
	vec3 i = floor(x);                               // the grid cell
	vec3 f = fract(x);                               // position inside it, 0..1
	vec3 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);   // fade curve
	return mix(mix(mix(dot(hash33(i), f), dot(hash33(i + vec3(1,0,0)), f - vec3(1,0,0)), u.x),
	               …), …);                           // trilinear blend of 8 corners
}
```

**Gradient noise** (Perlin 1985): every grid corner gets a random gradient;
the noise at a point is the blend of "how far uphill along each corner's
gradient" over the 8 surrounding corners. The **fade curve**
6t⁵ − 15t⁴ + 10t³ makes the blend smooth (its first and second derivatives are
zero at the cell borders), so no grid structure is visible.

`plasma` in `sun_surface` layers it:

```glsl
float plasma(vec3 p, float t) {
	vec3 q = p * detail_scale;                                   // 40 cells per radian
	vec3 w = vec3(gnoise_quintic(q * 0.45 + vec3(0.0, 0.0, t)),   // three unrelated noises …
	              gnoise_quintic(q * 0.45 + vec3(5.2, 1.3, t)),
	              gnoise_quintic(q * 0.45 + vec3(2.1, 7.7, t)));
	q += w * 1.6;                                                // … displace the lookup: domain warping
	float f = 0.0;
	float amp = 0.55;
	for (int o = 0; o < 3; o++) {                                // 3 octaves
		f += amp * abs(gnoise_quintic(q + vec3(0.0, 0.0, t * (1.0 + float(o)))));
		q *= 2.07;                                               // twice the frequency …
		amp *= 0.5;                                              // … half the amplitude
	}
	return clamp(1.0 - 1.7 * f, 0.0, 1.0);                       // invert: bright cells, dark lanes
}
```

- **Octaves / fBm**: adding noise at doubling frequencies and halving
  amplitudes gives detail at every scale, like natural textures. 2.07 instead
  of 2 keeps the grids of different octaves from lining up.
- **Turbulence**: `abs(noise)` folds the negative half up, giving sharp
  creases where the noise crosses zero.
- **Domain warping** (Quilez): looking the pattern up at a position displaced
  by other noise swirls it like a fluid.
- **Inverting** turns the creases into dark lanes between bright cells, close
  to how solar granulation looks.
- **Animation**: time is the third coordinate of the noise (`+ vec3(0, 0, t)`),
  so the pattern evolves smoothly instead of sliding. Each octave runs at a
  different speed: small cells "boil" faster.

The noise also gets a slope (finite differences again, three `plasma` calls),
added to the relief normal, so the cells catch the light.

**Octaves fade out below two pixels.** Noise finer than a pixel cannot be
shown, only aliased: it turns into flicker as the view moves. `plasma` gets
`fp = length(fwidth(p))`, the size of one pixel on the sphere, and blends each
octave towards its average once its cells approach two pixels
(`smoothstep(0.2, 0.45, freq * fp)`). This is the procedural equivalent of a
mipmap.

*Elsewhere:* procedural noise is everywhere: clouds and fire in games, marble
and wood in film shaders (Perlin won a technical Oscar for it), terrain
generation (Minecraft, No Man's Sky), water surfaces, camera shake, organic
motion in animation. Inigo Quilez's articles and *The Book of Shaders* are the
best introductions.

> **Try it.** In `plasma`, set the warp `q += w * 1.6` to `q += w * 0.0`
> (rocky), then `* 4.0` (smeared). Or remove the `abs` (soft blobs instead of
> lanes). Run with the camera close: `--camera=25,-5,0.45`. Course exercise
> 16 builds all of these step by step.

### B10. Lighting by hand

```glsl
// light_world: a direction fixed in the room (up, a little left, towards you)
vec3 lm = normalize(transpose(mat3(MODEL_MATRIX)) * light_world);   // into the Sun's frame
vec3 l_loc = normalize(p + (lm - p * dot(lm, p)));    // tilted to at most 45° above this point's horizon
float shade = clamp(1.0 + 1.1 * relief * (dot(n_bump, l_loc) - dot(p, l_loc)), 0.3, 1.8);
shade *= 1.0 - depth_darkening * pow(depth, 1.5);     // deep places are darker
```

- **Lambert's law**: diffuse light ∝ cos(angle between normal and light) =
  `dot(n, l)`. Here only the *difference* between the bumped and the smooth
  normal counts (`dot(n_bump, l) − dot(p, l)`): slopes facing the light get
  brighter, slopes facing away darker, and the sphere as a whole is not
  shaded at all. A real light would leave half the Sun dark; the Sun makes
  its own light.
- **Where the light comes from.** The light is fixed **in the room**
  (`light_world`, world space). An earlier version fixed it to the camera.
  On a monitor that is fine, but in VR the camera is your head: tilt your
  head and the shading turned with it, which the brain reads as a pattern
  on the glass, not as shape. A light that stays put while you move is what
  real objects have. "From above" is also what the visual system assumes
  when it guesses shape from shading.
- `l_loc` brings the light down towards each point's horizon (its tangent
  part `lm − p·(lm·p)` added to the normal), so relief reads everywhere on
  the sphere, also on the side facing away from the light. Directly under
  the light the tangent part is zero and there is no relief, as under a real
  overhead lamp. `transpose` of a rotation matrix is its inverse; the scale
  in `MODEL_MATRIX` goes away in `normalize`.
- **Depth darkening** fakes **ambient occlusion**: the bottom of a valley
  receives less light from around it. `pow(depth, 1.5)` makes it subtle for
  shallow depths and strong for deep lanes.

*Elsewhere:* Lambert is the oldest lighting model in graphics and still the
diffuse part of physically based shading. Screen-space ambient occlusion
(SSAO) is in nearly every game. Lighting only the detail, not the base shape,
is what "detail normal maps" and cavity maps do.

### B11. Composing the final colour

```glsl
float s = clamp(t + shimmer * 4.0 * (cells - 0.5) * (0.3 + 0.7 * t), 0.0, 1.0);   // data + noise detail
col = texture(colormap, vec2(clamp(mix(s, smoothstep(0.05, 0.97, s), contrast), 0.0, 1.0), 0.5)).rgb * shade;
col *= 1.0 + hdr_gain * pow(s, 5.0);                      // HDR: the brightest regions far above 1
col *= 1.0 + limb_brightening * pow(1.0 - mu, 2.0);       // B5
… highlight roll-off …                                    // B3, on colours
col += rim_color * rim_strength * pow(1.0 - mu, 5.0);     // B5
```

- The noise detail is scaled by `(0.3 + 0.7·t)`: strong on bright regions,
  weak on dark ones, so coronal holes stay dark.
- **Contrast**: `smoothstep(0.05, 0.97, s)` is an S-curve (darker darks,
  brighter brights); `mix` with the original by `contrast` makes it adjustable.
- **HDR boost**: `pow(s, 5)` is nearly 0 for most of the Sun and rises steeply
  near s = 1. Only active regions are multiplied up (×2.3 at the default), so
  only they exceed 1 and bloom (E3).
- **Highlight roll-off**: the brightest channel above a knee (0.8) is
  compressed towards a ceiling with the same exponential shoulder as B3, and
  all three channels are scaled by the same factor, which keeps the hue (a
  per-channel clamp would shift orange towards yellow and white).

The order matters: shading multiplies the colour (a surface property), the
boosts multiply light, the rim *adds* light on top (it is an emission, not a
reflection).

### B12. Overlays drawn in the shader, and `fwidth`

```glsl
if (show_graticule) {
	vec2 g = vec2(degrees(lon), degrees(lat)) / graticule_step_deg;   // in grid units
	vec2 d = abs(fract(g + 0.5) - 0.5) / fwidth(g);                    // distance to nearest line, in pixels
	float line = 1.0 - clamp(min(d.x, d.y) - 0.5, 0.0, 1.0);           // 1 on a line, fading over 1 px
	col = mix(col, vec3(0.55, 0.85, 1.0), line * 0.45);
}
```

`abs(fract(g + 0.5) − 0.5)` is the distance to the nearest integer, i.e. to the
nearest grid line, in grid units. **`fwidth(g)`** is how much `g` changes from
one pixel to the next (the GPU computes this by comparing neighbouring pixels,
which it shades in 2 × 2 groups). Dividing by it converts the distance into
**pixels**, so the line is exactly ~1 pixel wide and smoothly anti-aliased at
any zoom level, close up or far away. The same trick:

- draws the floor grid in VR (`floor_grid.gdshader`, in world space),
- outlines the filled-in areas (`fwidth(m)` on the mask),
- draws the current-sheet line on the source surface (`fwidth(br)` on the
  magnetic field itself: a **contour line** of Br = 0, `source_surface.gdshader`).

The hatching of filled-in areas uses `fract(dot(p, vec3(1, 1, 1)) * 30.0)`:
stripes defined in 3-D space (planes perpendicular to (1, 1, 1)), because
stripes in longitude/latitude would converge at the poles, exactly where the
filled areas are.

*Elsewhere:* `fwidth`-based anti-aliasing is how editors draw infinite grids
(Blender, Unity), how wireframe shaders draw clean edges, how signed-distance
fonts stay sharp at every size, and how contour lines are drawn on terrain.

> **Try it.** Run with `--grid` and zoom in and out: the lines stay one pixel
> wide. Replace `/ fwidth(g)` by `* 200.0` and zoom again: lines become thick
> when close and break up (alias) when far.

---

### B13. A picture for the eye: three channels, a tone curve, detail at every scale

The Explore composite is not one image through one palette any more. Three
things make it look like the Sun and not like cooling lava:

**Three temperatures.** The snapshot has three EUV images, each showing gas
at a different temperature: 304 Å (~50 000 K, the chromosphere), 171 Å
(~600 000 K, loops) and 193 Å (~1.5 million K, the corona). `channels()`
reads all three, `combine()` mixes them (`comp_weights`, mostly 171 Å: at
2048 pixels around, 304 Å is mainly a grainy network that reads as noise),
and 193 Å also sets a **colour temperature**: `heat` tints coronal holes and
the quiet Sun redder, active regions towards white-gold.

**A tone curve.** The display ranges come from the science colour tables,
where the quiet Sun sits at a quarter of the scale: deep red, a dark,
crumbly look. The Sun is a light source, so Explore lifts the middle with a
gamma, `t = pow(t, 0.62)`: the quiet Sun glows orange and only coronal holes
and filaments stay dark. This is what a photographer's "curves" do.

**Detail at every scale** (multi-scale Gaussian normalisation, Morgan &
Druckmüller 2014, the processing behind many published SDO pictures):

```glsl
for (int k = 3; k <= 6; k++) {
	float around = combine(channels(uv, g, lod0 + float(k), 1));   // the surroundings, 2^k pixels wide
	d += w * atan(5.0 * (t_show - around)) * 0.6366;               // compressed difference
}
t_show = clamp(t_show + detail_gain * 0.22 * d, 0.0, 1.0);
```

Each mipmap is the image blurred to twice the width of the last, so
`level - mipmap k` is the structure of size ~2^k pixels (a *band-pass*).
`atan` compresses large differences so nothing clips, and adding the bands
back makes loops and filaments stand out without changing the large-scale
brightness. The two finest bands are skipped: on a map of this resolution
they are mostly grain.

**Sharper close up.** Where a texel is bigger than a pixel, the channels are
read with `catmull_rom()`: bicubic (Catmull–Rom) filtering with nine
bilinear reads (the hardware's linear filter does part of the weighting).
Bilinear filtering makes texels into soft blobs; bicubic keeps edges crisp
without the blocks of nearest-neighbour sampling.

**It boils.** With *Motion* on, the channels are read through a slowly
evolving turbulence (`boil`: two scales of gradient noise, a few texels of
displacement, the third noise coordinate is time) and bright structure
flickers (`flicker`). The structure stays the data's, but it never stands
still: what makes a ball of gas at a million degrees look alive rather than
printed. The atmosphere's lean drifts with time too.

**Relief and depth follow shape, not grain.** Bump mapping every texel made
the plasma look like crumbly rock: a glowing gas has domes and valleys, not
pebbles. The relief and the parallax depth read the height field
`shape_lod` = 2.5 mipmap levels coarser than the picture.

*Elsewhere:* multi-channel false-colour composites are how Hubble and JWST
pictures are made; local contrast enhancement is the "clarity" slider of
photo editors and the core of HDR photography; Catmull–Rom is the standard
bicubic of image resizing and video upscaling.

## Part C. Around the Sun: its layers, the sky and the planets

### C1. The glowing atmosphere: a volume ray march (`sun_atmosphere.gdshader`)

In extreme ultraviolet the hot gas above the surface is **optically thin**:
nothing in it blocks light, so a telescope sees the *sum* of the light of
every bit of gas along each line of sight. The shader does just that. It is
drawn on a sphere of radius 1.3 around the Sun; for each pixel it finds
where the view ray is inside the shell (`r` between 1 and 1.3, stopping at
the surface if it hits it) and adds up the light at points along it:

```glsl
vec3 q = cam + d * t;                       // a point on the ray (Sun's frame)
float h = length(q) - 1.0;                  // its height above the surface
float v = level_at(lonlat_uv(dw), lod);     // the 171 Å image under it (0..1)
float H = mix(height_low, height_high, v * v);   // bright regions reach higher
float dens = e * (0.35 + 0.65 * e) * exp(-h / H) / H;   // e: v above a threshold
acc += col * dens * dt;
```

- **Emission falls off exponentially with height**, like the density of a gas
  held by gravity (a *scale height* H). Dividing by H keeps the light summed
  straight up equal for any H, so H changes only *how high* a region glows,
  not how bright it is. Bright active regions (hot, dense, long loops) get
  H ≈ 0.1 R☉, the quiet Sun 0.02, coronal holes nothing.
- **Limb brightening comes for free.** A ray grazing the edge runs through the
  bright low layer for a long way, so the edge glows, and active regions at
  the edge stand off it as bright plumes: what real EUV images show.
- **Higher up, coarser mipmaps** (`lod` grows with `h`): the glow spreads and
  softens with height. A slowly varying noise vector (`w`, one per ray) leans
  the structure sideways with height, so the glow is not a stack of copies.
- **Steps shrink near the surface** (`dt ∝ h`): the light is where `h` is
  small, so about 30 samples are enough even for long grazing rays. A tiny
  per-pixel jitter of the sample positions turns the remaining banding into
  noise too faint to see.
- **Seen from outside or inside.** `cull_disabled` draws both sides of the
  shell; from outside only the front faces march (the ray starts at the
  shell), from inside only the back faces (it starts at the eye). That keeps
  the depth test working against things in front, like the controllers.

Why this matters in VR: each eye marches *its own* rays (from the eye
position, E6). The glow then really sits above the surface, between you and
it, and you see past it at the edge, with real stereo depth at a scale that
reaches several pixels of disparity: the parallax of a few millimetres of
surface relief (B7) is far below what the eyes can see from two metres
away, but a glow rising 5 to 15 cm is not.

*Elsewhere:* volume ray marching is how games draw clouds, fog and
explosions (Horizon Zero Dawn's clouds, Unreal's volumetric fog), and how
medical CT and MRI scans are rendered (direct volume rendering, "emission-
absorption" model; here only emission). Exponential atmospheres are the
basis of every sky and planet-atmosphere model.

**Prominences: light *and* shadow.** Filaments, the long dark threads on the
disc, are clouds of cool, dense gas held up in the hot corona by the magnetic
field. Seen at the limb against dark space, the same clouds glow red in
304 Å. They form above **polarity inversion lines**, where the surface field
changes sign between regions of opposite polarity. `prominence_mask()` finds
them in the magnetogram: smoothed (a coarse mipmap), the field's zero line is
where `|B| / |∇B|` (the distance to it, in texels) is small, and only where
the field changes steeply across it. On that line the shader stands a thin
vertical sheet of threaded gas (noise of the position on the surface, so the
threads are vertical) whose height varies along it.

The sheet both glows and **absorbs**:

```glsl
acc_p += trans * prom_color * pd * dt;     // its own light, dimmed by what is in front
trans *= exp(-prom_absorb * pd * dt);      // Beer-Lambert: light from behind is blocked
…
ALBEDO = acc * intensity + acc_p * prom_gain;
ALPHA = 1.0 - trans;                       // with blend_premul_alpha
```

With `render_mode blend_premul_alpha` the GPU computes `ALBEDO + (1 − ALPHA)
· background`: the light is added, the background dimmed by the
transmittance. On the disc the bright surface behind is dimmed more than the
sheet's own light adds: a dark filament. Off the limb there is only dark sky
behind: a bright red prominence. One model, both appearances, as in reality.

> **Try it.** Set `height_high` to `0.25`: active regions grow tall glowing
> domes. Set `threshold` to `0.6`: only the active regions glow. Set
> `prom_height` to `0.3` for giant prominences.

### C2. Chromosphere: a glow that exists only at the edge

```glsl
render_mode unshaded, blend_add, …;
float mu = clamp(abs(dot(normalize(NORMAL), normalize(VIEW))), 0.0, 1.0);
float grazing = pow(1.0 - mu, 3.0);
ALBEDO = color * intensity * grazing * clamp(n, 0.0, 1.5);   // n: fast, fine noise
```

A sphere slightly larger than the Sun, invisible when seen face-on, glowing
towards the edge: the same Fresnel pattern as B5, as its own layer, with
additive blending and flickering noise. It turns the hard silhouette into a
soft edge.

*Elsewhere:* atmosphere glows around planets in space games, energy shields,
ghost and hologram effects.

### C3. The corona: a volume of electrons (`corona.gdshader`)

What an eclipse shows is sunlight scattered by free electrons around the
Sun (the K-corona). Like the EUV atmosphere (C1) it is optically thin, so
the shader marches along each view ray, from the eye being drawn, through a
shell from the surface to 4.5 R☉ (stopping at the Sun), and adds up

```glsl
float emissivity(float r) {            // electrons (Baumbach 1937) × sunlight reaching them (1/r²)
	return (0.036 * pow(r, -1.5) + 1.55 * pow(r, -6.0) + 2.99 * pow(r, -16.0)) / (r * r);
}
…
float dens = pow(emissivity(r), compress) / norm * structure;
```

- **Baumbach's formula** is the classic fit to the electron density measured
  at eclipses. Times the sunlight that reaches the electrons (falling as
  1/r²), it drops a millionfold from the surface to 4 R☉; `pow(…, 0.72)`
  compresses that for the screen, the way eclipse photographers use radial
  filters to show the outer corona at all.
- **`structure`** comes from the PFSS model. Close to the Sun, *closed* field
  holds dense plasma: the open-field map read from ever coarser mipmaps with
  height and thresholded ever higher makes closed regions narrow upwards into
  the cusp of a **helmet streamer**. Higher up the plasma gathers into thin
  **stalks** along the current sheet (where Br on the source surface is near
  zero), narrowing outwards. Open field, the **coronal holes**, stays dark.
- **Striations and plumes**: a seamless noise texture in (longitude,
  latitude), so a function of direction only, constant along every radius:
  fine streaks pointing away from the Sun. Its mip level comes from the
  pixel's footprint, so the fibres never get finer than a pixel.
- Steps grow with height (`dt ∝ r − 1`): the light is concentrated low down.
  Rays passing too far from the Sun to pick up light are discarded before
  the loop (`b_min`, the closest approach), which matters because in VR you
  stand inside this shell and it covers every pixel.

The colour goes from warm gold near the Sun (where it blends into the EUV
glow) to pearly white further out. The shell is drawn from the inside
(`cull_front`); where the ray hits the Sun the surface hides the shell's
back through the depth test, so the corona does not haze over the disc.

*Elsewhere:* the same emission-only ray march renders nebulae and galaxies
in astronomy visualisation and the glow of explosions in film; height- and
direction-dependent density fields are how games build atmospheres and
volumetric clouds.

> **Try it.** Set `compress` to `0.5`: the outer corona reaches much further,
> like a long eclipse exposure. Set `ray_strength` to `0`: a smooth corona
> with only the large structures.

### C4. The current sheet: a mesh built on the CPU, shaded as a thin glowing layer

The surface itself is built in GDScript (`current_sheet_mesh.gd`), section D6.
The shader (`current_sheet.gdshader`):

```glsl
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled;
float y = clamp(UV.y, 0.0, 1.0);                       // 0 at r = 2.5, 1 at the outer edge
float a = smoothstep(0.0, 0.4, y) * pow(1.0 - y, 1.6);  // fade in, fade out
float facing = abs(dot(NORMAL / nl, VIEW));
float edge_on = 1.0 / max(facing, 0.18);                // seen edge-on: brighter
```

A thin emitting layer seen face-on shows little light; seen edge-on you look
through a long path of it (length ∝ 1/cos of the angle), so it looks brighter.
`1/|N·V|` is that path length, capped at 1/0.18 so it doesn't explode. No
lighting is needed: the edge-on brightening alone shows the sheet's shape.
`cull_disabled` because the sheet is seen from both sides.

The `clamp` on `UV.y` is the bug fix from chapter 14 of the course: `y` can
overshoot 1 by interpolation, and `pow` of a negative number is NaN.

*Elsewhere:* soap bubbles and thin films, light through curtains, aurora and
volumetric "slabs", the outline glow of holograms.

### C5. The source surface: a contour line in the fragment shader

`source_surface.gdshader` colours a sphere at r = 2.5 by the radial field and
draws the line where it is zero:

```glsl
float hcs = 1.0 - smoothstep(0.0, 1.5 * fwidth(br), abs(br));   // 1 within ~1.5 px of Br = 0
```

`abs(br)` is the distance to zero *in gauss*; `fwidth(br)` is how many gauss
one pixel spans; so this is "within 1.5 pixels of the zero line", the same
trick as the grid (B12), applied to data. A contour line of any data field in
three lines, sharp at every zoom.

*Elsewhere:* contour lines on topographic maps, isobars on weather maps,
iso-lines in scientific visualisation.

### C6. The night sky as a texture: from a direction to a pixel (`sky.gdshader`, star map)

A `sky` shader runs once for every background pixel that no object covers.
It gets one input, `EYEDIR`: the direction of that pixel's view ray in world
space. A sky has no position: whatever you paint for a direction is
infinitely far away, so it never moves when you walk around (no parallax),
like real stars.

```glsl
vec3 d = normalize(world_to_icrs * EYEDIR);     // world direction -> celestial coordinates
float ra = atan(d.y, d.x);                      // right ascension, -PI..PI
float dec = asin(clamp(d.z, -1.0, 1.0));        // declination, -PI/2..PI/2
vec2 uv = vec2(0.5 - ra / TAU, 0.5 - dec / PI); // -> position in the star map
```

- **A frame change by one matrix.** `world_to_icrs` is a rotation the CPU
  computes every frame (`SunSystem.sky_basis()`, set in `main.gd → _process`)
  and hands in as a `mat3` uniform. It is the inverse of the Celestial node's
  rotation, and for a rotation the inverse is just the transpose. So when you
  grab the Sun and turn it, the whole sky turns with it, and planets, Sun and
  stars always agree.
- **Equirectangular mapping.** The star map is stored like a world map:
  horizontal = right ascension, vertical = declination. Turning a direction
  into these two angles is the same `atan`/`asin` as the Sun's own surface
  lookup (B1). The map is 8192 × 4096: about 23 texels per degree, close to
  what current headsets can show (roughly 15–25 pixels per degree), so
  stars stay sharp without wasting memory. Near the poles one row of texels
  is squeezed into a tiny circle (the same stretching makes Greenland look
  huge on world maps), so the map has more detail than needed there.
- **The seam.** Textures come with **mipmaps**: copies shrunk to 1/2, 1/4,
  1/8, … of the size, so that a texture seen from far away is read from a
  small, pre-averaged copy instead of skipping over texels (which would
  shimmer). The GPU picks the mip level from how fast the texture coordinate changes between
  neighbouring pixels. It shades pixels in 2 × 2 blocks and gets that rate
  for free as the difference between them: `dFdx(uv)`, `dFdy(uv)`. Where
  right ascension wraps around, `uv.x` jumps from 1 to 0 between two
  neighbouring pixels. The GPU thinks the whole texture passes within one
  pixel, picks the smallest mip (one average grey) and draws a thin line
  down the sky. The fix: take the jump modulo one whole turn and pass the
  corrected derivatives yourself.

```glsl
vec2 dx = dFdx(uv);
vec2 dy = dFdy(uv);
dx.x -= round(dx.x);                            // a jump of ~1 is really ~0
dy.x -= round(dy.x);
return textureGrad(star_map, uv, dx, dy).rgb * map_gain;
```

- **Colour space.** `source_color` on the sampler tells Godot the image is
  stored in sRGB. The GPU converts every sample back to linear light before
  the shader sees it, and filtering happens in linear light too.
  `python/make_sky_texture.py` writes sRGB for the same reason screens
  use it: 8 bits per channel spread over brightness the way eyes see it,
  so the faint Milky Way gets most of the 256 levels instead of a handful.
- **Texture compression.** On import, Godot stores the map in a GPU
  format (BC1, 4 bits per pixel): 17 MB, 22 MB with mipmaps. Uncompressed
  it would be 130–180 MB. The GPU decodes BC1 blocks of 4 × 4 texels in
  hardware as it samples. Standalone headsets use other formats (ETC2/ASTC)
  for the same job. On Performance the procedural sky (C7) is used
  instead, so this memory is not needed there.
- **`filter_linear_mipmap_anisotropic`.** Where the map is stretched (near
  the poles, or seen at a slant), a pixel covers a long, thin patch of
  texels. Anisotropic filtering takes several samples along that patch
  instead of blurring it into a round one.
- **`AT_CUBEMAP_PASS`.** Godot can also render the sky into a cubemap (six
  square images around you) to light and reflect objects with it. This
  viewer takes neither ambient light nor reflections from the sky
  (`reflected_light_source = disabled` in `main.tscn`), so that pass is kept
  to one constant colour.

*Elsewhere:* every game skybox is a cubemap or an equirectangular "HDRI"
sampled by direction exactly like this, and the same images light the scene
in image-based lighting. Wrapped coordinates and their derivatives cause the
same seam on spheres, cylinders and wrapping UV islands; `textureGrad` with
fixed derivatives is the standard fix. Planetarium software (Stellarium,
Space Engine) draws its sky from similar star-catalogue maps.

> **Try it.** Replace the `textureGrad` line by `texture(star_map, uv).rgb * map_gain`
> and run `--snapshot=20170906T0000 --no-panel --camera=-163.4,0,40`. You are
> now looking at right ascension 0h behind the Sun. Look for a thin grey line
> running up and down through the stars.

**Stars from a catalogue, the map behind them.** At 23 texels per degree the
map is about as coarse as a headset's pixels: each star in it is a blob two
or three pixels wide that swims as the head moves. So the ~26 000 stars
brighter than magnitude 7.5 are drawn separately, from the HYG catalogue
(`assets/sky/stars.npy`, `python/make_star_catalog.py`), by `stars.gdshader`:
one tiny square per star whose corners the vertex shader pushes a fixed number
of **pixels** apart (`px = 2·|z| / (P[1][1] · height)`, as for the ribbons,
D2), with a Gaussian dot about one pixel wide. A star has no size, only a
brightness: `10^(−0.4·(mag − 7.5)·contrast)`, with `contrast` < 1 squeezing
the 2 500 : 1 range of real stars into what a screen can show. The map then
has to lose its own stars, or each one would be drawn twice:

```glsl
vec3 fine = textureLod(star_map, uv, lod + 1.0).rgb;     // a little softer than needed
vec3 around = textureLod(star_map, uv, lod + 3.5).rgb;   // the sky ~10 texels around
return min(fine, around * 1.35) * map_gain;              // clip point sources
```

A star is far brighter than its surroundings, the Milky Way's glow is not:
clipping each pixel to a little above a blurred copy removes the stars and
keeps the glow. It is a cheap cousin of the *median filter* astronomers use
to remove stars from images.

### C7. A sky from rules: jittered stars, fractal and ridged noise (`sky.gdshader`, procedural)

The Simple sky draws everything from a few rules, with no texture. It shows
how much a handful of noise functions can do.

**Stars: one per cell of a grid, maybe.**

```glsl
vec3 p = d * cells;                             // direction, scaled into a 3-D grid
float pixel = length(fwidth(p));                // how far p moves from one pixel to the next
vec3 cell = floor(p);
float h = hash(cell);                           // one random number per cell
if (h >= probability) return vec3(0.0);         // most cells are empty
vec3 star = cell + 0.2 + 0.6 * vec3(hash(cell + 1.7), …);   // a random spot inside the cell
float r = max(size, pixel);                     // never smaller than one pixel …
float intensity = bright * (0.03 + pow(hash(cell + 11.3), 5.0)) * (size * size) / (r * r);  // … same total light
intensity *= smoothstep(r, 0.0, length(p - star));
```

- **Jittered grid sampling.** Split space into cells, give each cell a
  random number, and put at most one star in some cells at a random spot.
  No texture, no seam, any resolution. Since `d` is now in celestial
  coordinates, these stars turn with the sky as well.
- **A power law for brightness.** `pow(hash, 5)` makes most values tiny
  and a few large: many faint stars, a few bright ones, as in the real sky.
  A uniform random brightness looks fake at once.
- **Anti-aliasing a dot smaller than a pixel.** A star of 0.05 cells may be
  far smaller than a pixel. Then it either hits a pixel centre or misses
  it, and in VR, where the head never stops moving, stars flicker. `fwidth(p)`
  (= |dFdx| + |dFdy|, C6) is the size of one pixel in grid units. The star is
  drawn at least that big, and its brightness is divided by the growth in
  area (`size² / r²`), so its total light stays the same. The derivative
  is taken **before** the `if`: neighbouring pixels in a 2 × 2 block must all
  run the same instructions for derivatives to exist.

**The Milky Way: a band in galactic coordinates.**

```glsl
float b = asin(dot(d, GAL_POLE));               // galactic latitude: 0 on the plane of the galaxy
float l = atan(dot(d, GAL_L90), dot(d, GAL_CENTRE));   // galactic longitude: 0 towards its centre
float width = mix(0.08, 0.17, towards_centre) * (1.0 + 0.6 * fbm(d * 4.0));
float disc = exp(-pow(b / width, 2.0)) * …;     // a soft band along b = 0
```

- **Coordinates are dot products.** With three perpendicular unit vectors
  (galactic pole, centre and longitude 90°, computed once with astropy), `dot`
  gives the direction's components in that frame. `asin` and `atan` turn them
  into latitude and longitude. We live inside a flat disc of stars, so it
  wraps around the sky as a band, wider and brighter towards the centre.
- **Fractal noise (fBm).** `fbm` adds the same gradient noise (B9) at four
  scales, each twice as fine and half as strong. The result has structure at
  every size, like clouds, coastlines or mountains. The factor 2.03 instead of
  2 keeps the grids of the different scales from lining up into visible
  patterns.
- **Ridged noise for dust.** `1.0 - abs(2.0 * fbm(…))` turns every place where
  the noise crosses zero into a sharp crest. Thresholded, the crests become
  thin, branching dark filaments: the dust lanes. Dust also reddens the light
  behind it (blue light is scattered away more), so where there is dust the
  colour is multiplied towards orange.
- **Galaxies as ellipses on a tangent plane.** `galaxy()` builds a little flat
  patch of sky around each galaxy: an east and a north vector, turned by the
  galaxy's position angle into major and minor axis. On it, a Gaussian blob
  is the galaxy: Andromeda (with a brighter core), Triangulum and the two
  Magellanic Clouds, at their real positions. A dot-product test skips the
  work for directions more than ~25° away.
- **Work only where it shows.** The noise is the expensive part (each `fbm`
  is four gradient-noise calls, each eight hashes). The band's noise runs
  only within ~35° of the galactic plane, the dust only within ~12°, the
  Clouds' texture only near them. A sky shader runs for nearly every pixel
  of both eyes, so on a standalone headset this matters.

*Elsewhere:* procedural skies in space games (Elite Dangerous, No Man's Sky)
work this way. fBm is the workhorse of procedural terrain, clouds and fire,
ridged noise of mountain ridges, marble veins and lightning, and jittered
grids place trees and rocks. `fwidth`-based anti-aliasing is used for any
thin procedural detail (C5, B12).

> **Try it.** In `stars`, replace `pow(hash(cell + 11.3), 5.0)` by
> `hash(cell + 11.3)` and run with `--sky=simple`. All stars become similar
> and the sky looks like noise rather than a night sky.

### C8. Planets: positions from orbital elements, light from the Sun (`ephemeris.gd`, `celestial.gd`, `planet.gdshader`)

**Where a planet is.** An orbit is an ellipse, described by six numbers
(size `a`, shape `e`, tilt `I`, where the tilt's hinge is (`Ω`), where the
closest point is (`ϖ`), and where the planet is now (`L`)). JPL publishes them
with their slow change per century. `_orbit_point` turns them into a
position:

```gdscript
var ecc := m + e * sin(m)                        # eccentric anomaly: Newton's method for
for i in 8:                                      # Kepler's equation  M = E - e sin E
	var d := (m - (ecc - e * sin(ecc))) / (1.0 - e * cos(ecc))
	ecc += d
var xp := a * (cos(ecc) - e)                     # position in the orbit's own plane
var yp := a * sqrt(1.0 - e * e) * sin(ecc)
# … three rotations (ω, I, Ω) into the ecliptic, one (23.44°) into the celestial equator
```

Kepler's equation has no closed-form solution, so it is solved by
**Newton's method**: guess, see how wrong the guess is, divide by the slope,
correct. It converges in 2–4 steps. The rest is a chain of rotations, each a
change of frame, as in A3. Checked against astropy's full JPL ephemeris, the
directions are within a few arcminutes.

**The frame chain.** The Celestial node's rotation is

```gdscript
Basis(orientation_for(s)) * CARRINGTON_AXES * Ephemeris.icrs_to_carrington(s.unix_time)
```

read right to left: celestial → Carrington (the IAU rotation of the Sun at
that moment), Carrington → Godot axes, then the same turn that faces the
Sun's Earth side to +Z. Between snapshots, both this rotation and the Sun's
are **slerped** (quaternions, E1). `tests/test_celestial.gd` multiplies Earth's
ephemeris position through the chain: it must come out along +Z, where the
Earth arrow points. It does, within 0.02°, for every snapshot. That is the
habit to keep: test a chain of transforms by sending one known thing through
it.

**A non-linear scale.** True to scale, Neptune would be 2 km away and Earth
a grain of 5 mm. `room_distance` keeps directions and squeezes distances
logarithmically (each doubling of the distance adds the same 2.6 solar
radii), the same trick as a logarithmic axis on a chart. The labels give the
true distance in light travel time, so the scale is honest about itself.

**Lighting from the Sun, in the planet's own coordinates.**

```glsl
void vertex() { local_pos = VERTEX; local_normal = NORMAL; }    // object space, untouched
void fragment() {
	vec3 to_sun = normalize(sun_local - local_pos);
	float lambert = max(dot(normalize(local_normal), to_sun), 0.0);
	ALBEDO = surface(n) * (1.1 * lambert + 0.03);
}
```

Lambert's law again (B10), but with a real light position instead of a
headlight. The trick is the space: the CPU computes once where the Sun is
in the planet's own coordinates (`node.transform.affine_inverse() * Vector3.ZERO`
in `celestial.gd`) and passes it as `sun_local`. Normal, position and light
are then all in the same space, and the shader needs no matrix at all. Any
space works for lighting as long as all vectors are in the same one. Pick
the one that makes the shader simplest.

**Labels that keep their size.** `Label3D.fixed_size` scales a label by its
distance from the camera, so a name 6 m away is as readable as one 1 m away.
The galaxies' names sit 600 solar radii out, so they don't shift against the
stars when you move your head.

*Elsewhere:* GPS satellites broadcast their own orbits as Keplerian elements
plus corrections, and your phone solves Kepler's equation to find them.
Satellite trackers, Kerbal Space Program and planetarium software do the
same. Object-space lighting is common for distant or simple objects;
`fixed_size` labels are the "billboard UI" of every game (names over
players, map markers).

> **Try it.** In `celestial.gd → room_distance`, return `au * 8.0` instead
> (a true linear scale, Earth still at 8 solar radii). Mercury and Venus
> crowd the Sun, and Neptune is 73 m away, outside any room.

### C9. Shapes cut out by the fragment shader: Saturn's rings and the orbits

**The rings are a square.** A `PlaneMesh` in Saturn's equator, two
triangles. The fragment shader decides what is ring:

```glsl
float r = length(local_pos.xz) / planet_radius;        // distance from Saturn's centre
float density = 0.25 * smoothstep(1.23, 1.26, r) * (1.0 - step(1.52, r))   // C ring: faint
	+ 0.9 * step(1.52, r) * (1.0 - step(1.95, r))                          // B ring: bright
	+ 0.6 * step(2.03, r) * (1.0 - smoothstep(2.25, 2.28, r));             // A ring (gap: Cassini division)
if (density < 0.01) discard;                            // not ring: no pixel at all
```

`discard` throws the pixel away (as if the triangle had a hole there), and
`ALPHA = density` makes the rest see-through. Writing `ALPHA` moves the
material into Godot's transparent pass (E2). `cull_disabled` shows the
square from both sides. The planet's shadow on the rings is one tiny ray
test: a ring point is in shadow if it lies on the far side of Saturn as seen
from the Sun (`dot(p, to_sun) < 0`) and closer than one radius to the line
through Saturn's centre towards the Sun.

**Orbit lines that step out of your way.** You stand inside the inner orbits,
so a line can pass right in front of your eyes. In a spatial fragment
shader, `VERTEX` is the position in view space (camera at the origin, unit
metres), so `length(VERTEX)` is the distance to the eye:

```glsl
ALPHA = COLOR.a * smoothstep(near_fade / 3.0, near_fade, length(VERTEX));
```

*Elsewhere:* cut-outs with `discard`/alpha are how games draw leaves, grass,
fences and hair on simple quads ("alpha testing"). Fading by camera distance
is built into Godot's standard material ("Proximity Fade" and "Distance
Fade"), so objects don't pop through the camera, and into many games' foliage.

> **Try it.** Set `near_fade` in `orbit.gdshader` to `0.0` and turn the
> camera so Mercury's orbit passes near it: the line cuts straight across
> the view.

---

## Part D. Field lines: from data to glowing ribbons

### D1. Why ribbons, and how the mesh is laid out (`ribbon_mesh.gd`)

GPU lines are 1 pixel wide at any distance: no thickness, no glow, aliasing
in VR. So each field line becomes a **ribbon**: a strip of triangles that the
vertex shader turns towards the camera. `RibbonMesh.build_arrays` writes, for
every point of every line, **two vertices at the same position**:

```gdscript
for side in [-1.0, 1.0]:
	verts.append(p)                                  # both on the line itself
	normals.append(t)                                # NORMAL holds the line's tangent!
	uvs.append(Vector2(side, s))                     # UV.x: which side; UV.y: arc length along B
	uv2s.append(Vector2(strength, fade))             # UV2: field strength, radial fade
	colors.append(c)
	custom.append_array(PackedFloat32Array([taper, 0.0, 0.0, 0.0]))   # CUSTOM0: footpoint taper
```

and connects consecutive pairs into two triangles each:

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

An **index buffer** lists triangles as vertex numbers, so each vertex is
stored once even though it belongs to several triangles.

Things to notice:

- **Vertex attributes are just slots**: `NORMAL` carries a tangent, `UV` a
  side flag and an arc length, `CUSTOM0` a taper. The shader decides what they
  mean. Packing your own data into attributes is a very common technique.
- The tangent uses **central differences**: `points[i+1] − points[i−1]`
  (smoother than one-sided).
- The **taper** goes from 0 at a footpoint to 1 over 0.06 R☉ of arc length
  (`smoothstep`), so lines grow out of the surface instead of ending in a cut.
- Palette colours are sRGB; `c.srgb_to_linear()` converts them, because the
  shader works in linear light (A5).
- `mesh.custom_aabb = AABB(…)`: Godot skips objects whose **bounding box** is
  outside the camera's view (**frustum culling**). It computes the box from
  the vertices, but the shader moves them sideways, so a hand-set box is given.
- The arrays are built on a **worker thread** (`SunSystem._build_task`), the
  `ArrayMesh` is created on the main thread, and cached per snapshot (building
  takes ~150 ms; one frame in VR is 14 ms).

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

- `skip_vertex_transform`: normally Godot does `MODELVIEW_MATRIX * VERTEX` for
  you. Here we need the view-space position to compute `side`, so we do it and
  output **view-space** `VERTEX` ourselves.
- In view space the camera sits at the origin, so `p` is also the direction
  from the camera to the point (`p − EYE_OFFSET` from the eye being drawn;
  on a monitor `EYE_OFFSET` is zero). `cross(t, p)` is perpendicular to both the
  line and the line of sight: pushing the two vertices along it opens the
  ribbon **flat towards the viewer**.
- In VR both eyes share `MODELVIEW_MATRIX` (that of the centre of the head,
  E6); subtracting `EYE_OFFSET` turns each eye's ribbon towards that eye.
- Both guards prevent `normalize(0) = NaN` (chapter 14 of the course).

Then the width:

```glsl
	float metres_per_rsun = length(MODELVIEW_MATRIX[0].xyz);   // scale hidden in the matrix
	float taper = CUSTOM0.x;
	float w = width * (0.55 + 0.9 * UV2.x) * metres_per_rsun * smoothstep(0.0, 0.3, sl) * sqrt(taper);
	float px = 2.0 * abs(p.z) / (PROJECTION_MATRIX[1][1] * VIEWPORT_SIZE.y);
	w = max(w, px * min_pixel_width * taper);
	VERTEX = p + side * UV.x * w;                              // UV.x = −1 or +1
```

- **Scale from a matrix**: the length of a matrix column is the scale along
  that axis. The ribbon width is defined in solar radii, so it is multiplied
  by the Sun's current scale (which changes when you pinch-zoom it in VR).
- **Width**: stronger field (`UV2.x`) = wider; narrower where the line points
  at the camera (`smoothstep(0, 0.3, sl)`, so it shrinks instead of twisting);
  zero at footpoints (`sqrt(taper)`).
- **Minimum pixel width**: in a perspective projection the visible height at
  depth z is `2|z|·tan(fov/2)`, and `PROJECTION_MATRIX[1][1]` = 1/tan(fov/2).
  So `px` is the size of one pixel at the ribbon's depth. Far away a ribbon
  would get thinner than a pixel and flicker; keeping it ≥ 1.2 px is
  **anti-aliasing by geometry**.

*Elsewhere:* camera-facing strips are how games draw **trails** (swords,
rockets), **laser beams**, **lightning**, **tyre marks**, thick lines in maps
and CAD, and **hair** (strands as camera-facing ribbons). Scientific
visualisation draws streamlines and particle paths the same way. "Billboards"
(sprites always facing the camera: particles, distant trees, the region labels
of this project) are the 0-dimensional version.

### D3. The fragment shader: a glowing profile, added to the scene

```glsl
float x = v_uv.x;                               // −1 … +1 across the ribbon (interpolated!)
float glow = exp(-x * x * 2.5);                 // wide, soft halo
float core = exp(-x * x * core_sharpness);      // narrow, hot core
…
vec3 col = v_color.rgb * glow * 0.35 + hot * core * (0.45 + 0.7 * v_strength);
ALBEDO = col * (1.0 + pulse) * intensity * fade * v_color.a * v_taper;
```

`UV.x` is −1 on one vertex and +1 on the other; interpolated, every pixel
knows where across the ribbon it is. Two **Gaussian profiles** give a soft
halo and a bright core: the classic look of a glowing line or neon tube.

**Additive blending** (`blend_add`): every ribbon adds its light to what's
behind. Where many lines overlap, they get brighter, like overlapping loops of
real optically thin plasma. And addition doesn't care about order, so 10 000
overlapping ribbons need no sorting (normal transparency would, and Godot sorts
per object, not per triangle).

**Pulses** travel along the field:

```glsl
float ph = fract(v_uv.y / pulse_spacing - TIME * pulse_speed / pulse_spacing);
pulse = pulse_strength * smoothstep(0.75, 1.0, ph) * (1.0 - smoothstep(0.98, 1.0, ph));
```

`UV.y` is the arc length measured *in the direction of B*; subtracting time
makes the repeating pattern (`fract`) move along the line. The two smoothsteps
shape a short pulse with a soft front and a sharp back. A "scrolling texture"
in one line, without a texture.

*Elsewhere:* additive blending is the standard for fire, sparks, magic,
explosions, light beams, UI glows. Scrolling coordinates make conveyor belts,
flowing water, energy along cables, and "marching ants" selections.

> **Try it.** Change `blend_add` to `blend_mix` and add `ALPHA = glow;` at the
> end of `fragment()`. Look at a dense bundle: ribbons now cover each other in
> an arbitrary order, and bundles no longer get brighter. Course exercise 15
> has a key to switch between both.

### D4. Plain lines where they suffice (`field_line_mesh.gd → build_simple`)

The rotation axis and the leaders of the region labels are plain GPU lines
(`PRIMITIVE_LINES`, two vertices per segment, vertex colours). One pixel is fine
for helpers that aren't the subject.

### D5. Tracing a line where you click: trilinear interpolation and RK4 (`field_grid.gd`)

When you click on the Sun, Godot traces a new field line itself, through a
coarse copy of the magnetic field (180 × 91 × 31 cells).

**Trilinear interpolation** (`sample`): find the cell containing the point and
its fractional position inside (`tp`, `ts`, `tr` in 0…1), then blend the
8 corner values with weights like `(1 − tr)·(1 − ts)·tp`. This is exactly what
the GPU's texture unit does for a 3-D texture with linear filtering, written
out by hand.

**Runge–Kutta 4** (`trace`): a field line follows the direction of B. Stepping
straight along the direction at the start of each step (Euler) drifts off
curved lines. RK4 samples the direction four times per step (start, two
midpoints, end) and averages them with weights 1, 2, 2, 1:

```gdscript
var k1 := _direction(p, sgn)
var k2 := _direction(p + k1 * (ds * 0.5), sgn)
var k3 := _direction(p + k2 * (ds * 0.5), sgn)
var k4 := _direction(p + k3 * ds, sgn)
var step := (k1 + 2.0 * k2 + 2.0 * k3 + k4) * (ds / 6.0)
```

Its error shrinks with the 4th power of the step size, so 1 % steps are
accurate enough (`tests/test_tracer.gd`: median deviation from the Python lines
0.013 R☉).

*Elsewhere:* advecting particles through a velocity field is how smoke, fire
and water are animated in VFX (Houdini, Blender), how flow is visualised
(streamlines, line integral convolution), and how particles follow wind in
games. RK4 is the workhorse of physics simulation.

### D6. Marching squares: a contour as geometry (`current_sheet_mesh.gd`)

C5 drew the Br = 0 line *in a shader*. To make the current sheet a 3-D
surface, the line is needed as **geometry**. Marching squares goes through
every 2 × 2 cell of the source-surface map:

- on each cell edge whose two corners have different signs, the line crosses
  at `f = a / (a − b)` (linear interpolation of where the value is 0),
- 2 crossings → a segment; 4 crossings (a "saddle") → two segments,
- segments of zero length are skipped (they would give a NaN normal).

Each segment is extruded from r = 2.5 to r = 4 into a quad, with a normal
(`cross` of the segment and the radial direction) for the edge-on brightening
of C4.

*Elsewhere:* marching squares draws contour lines on maps; its 3-D sibling
**marching cubes** (Lorensen & Cline 1987) builds surfaces from volume data:
organs from CT scans, metaballs, terrain in voxel games, fluid surfaces.

---

### D7. Moving plasma: particles that follow the field (`plasma_flow.gd`, `plasma_flow.gdshader`)

Plasma can only slide along the magnetic field, so the moving particles ride
the snapshot's own field lines. `plasma_flow.gd` resamples lines to 64 evenly
spaced points each and stores them as the rows of a float texture (`paths`):

- **solar wind**: open lines from the surface outwards, continued radially
  beyond the source surface to 5 R☉; the particles speed up as they go, like
  the real wind;
- **coronal rain**: the brightest closed loops (171 Å at the footpoints);
  blobs start at the loop's top and slide down either leg, faster and
  faster, glowing red like cool condensed plasma.

The particles run on the GPU (`GPUParticles3D` with a `shader_type particles`
shader): `start()` picks a path from a hash of the particle's number,
`process()` moves it along (`CUSTOM.y` is its position along the path) and
reads its position with two `texelFetch` and a `mix`. The CPU only builds the
texture once per snapshot. They are drawn as soft dots (`plasma_dot.gdshader`)
never smaller than ~1.6 pixels (smaller would flicker in VR), dimmed by the
same factor they are enlarged, so they keep their brightness.

*Elsewhere:* GPU particles driven by a texture of paths or a vector field
are how games draw sparks, smoke and magic effects and how flow
visualisation shows wind and ocean currents.

## Part E. The frame around everything

### E1. Transforms, animation and picking (`sun_system.gd`)

**Turning between dates.** `show_snapshot` remembers the old and new
orientation as **quaternions**, and `_process` interpolates them:

```gdscript
_blend = minf(_blend + step, 1.0)
var e := smoothstep(0.0, 1.0, _blend)                         # ease in, ease out
orientation_node.basis = Basis(_orient_from.slerp(_orient_to, e))
_set_blend(e)                                                 # the same e drives the texture cross-fade
```

- A **quaternion** is a compact representation of a rotation; **slerp**
  (spherical linear interpolation) turns between two of them along the
  shortest arc at constant angular speed. Interpolating rotation *matrices*
  entry by entry would shrink and skew the object in between.
- **`smoothstep` as easing**: starts slowly, ends slowly, the standard
  "ease-in-out" of animation.
- One parameter `e` drives rotation, texture fade and line fade together, so
  everything arrives at the same time.

**Picking** (`pick`): which point of the Sun is under the mouse or laser?

```gdscript
var inv := carrington.global_transform.affine_inverse()
var o := inv * origin                         # ray origin, in the Sun's frame
var d := (inv.basis * direction).normalized() # ray direction, in the Sun's frame
var b := o.dot(d)
var disc := b * b - (o.dot(o) - 1.0)          # ray-sphere intersection: |o + t·d|² = 1
if disc < 0.0:
	return {}                                 # miss
var t := -b - sqrt(disc)                      # nearer of the two intersections
```

Instead of transforming the sphere into the world, the **ray is transformed
into the sphere's frame**, where the sphere is just "radius 1 at the origin".
Solving |o + t·d|² = 1 is a quadratic equation: t² + 2bt + (|o|² − 1) = 0. The
hit point is then directly in Carrington coordinates, ready to look up data or
start a field line.

*Elsewhere:* ray-sphere (and ray-box, ray-triangle) intersection is the first
thing every ray tracer implements, and how editors, games and CAD programs know
what you clicked. Transforming the ray instead of the object is the standard
trick for instanced and transformed objects in ray tracers.

### E2. Transparency and drawing order

Godot draws in passes:

1. **Opaque** objects (the Sun's surface, the region dots), front to back.
   They write **depth** (distance per pixel), so anything behind them is
   discarded cheaply later. Forward+ first renders a **depth pre-pass**.
2. **Transparent** objects (everything with `blend_mix`/`blend_add` or
   `ALPHA`), sorted **back to front** per object, tested against the depth of
   the opaque pass but usually not writing it (`depth_draw_never`).

Blending formulas:

```
blend_mix:  colour = source · α + destination · (1 − α)     → order matters
blend_add:  colour = source + destination                   → order doesn't matter
```

Where the order between transparent layers must be fixed, `render_priority`
overrides the sorting (higher = drawn later): stars −2, corona −1,
atmosphere 0 (premultiplied alpha: it also darkens, C1), chromosphere and
source surface 1, field lines, plasma particles and label boxes 2, label
text 3–4.

A real bug from this project: thin field lines drawn in the **opaque** pass
came out dashed, because the depth pre-pass and the line's own depth test
disagreed on some pixels. Moving them into the transparent pass (the line
material uses alpha transparency, `sun_system.gd → _line_mat`) fixed it.

*Elsewhere:* sorting transparent objects is a classic unsolved problem of
real-time graphics (order-independent transparency is an active research
topic). Additive blending avoids it, which is one reason particle effects use
it so much.

### E3. Post-processing: glow and tone mapping (`main.gd → _apply_environment`)

```gdscript
environment.glow_blend_mode = Environment.GLOW_BLEND_MODE_MIX
environment.glow_mix = 0.14 * pic.value("glow")       # how much of the blur is mixed in
environment.glow_hdr_threshold = 0.8
for i in 7:
	environment.set_glow_level(i, [0.0, 0.25, 0.55, 0.9, 1.0, 0.8, 0.5][i])
environment.tonemap_mode = Environment.TONE_MAPPER_AGX if explore else Environment.TONE_MAPPER_LINEAR
environment.tonemap_agx_contrast = 1.65
environment.adjustment_saturation = pic.value("saturation") * 1.5
```

After all objects are drawn, Godot processes the whole HDR image:

- **Glow (bloom)**: take the pixels above the threshold, make smaller and
  smaller blurred copies (each level half the resolution: a **mip pyramid**),
  weight the levels (`set_glow_level`: which sizes of halo, here mostly
  wide), and *mix* a little of the result into the image. Mixing (rather
  than adding a halo on top) conserves energy, like the light scattered in
  an eye or a lens: bright things spread a wide soft glow, the picture does
  not just get brighter.
- **Tone mapping**: AgX (Troy Sobotka's display transform, now Blender's
  default) compresses highlights by moving very bright colours smoothly
  towards white along the way a film would, so an orange that gets brighter
  stays orange for longer. ACES, used before, turned the brightest active
  regions into white blobs. AgX desaturates more, so Explore gives some
  saturation back. *Linear* just clips at 1, which keeps the colour tables
  exact for Science style.
- **Exposure** multiplies everything before tone mapping (the *Brightness*
  slider), like a camera's exposure.

**One bad pixel can white out the screen.** The bloom blurs bright pixels
over large areas; a single NaN ("not a number", e.g. from `pow` of a
negative number or `normalize` of a zero vector) or infinity spreads through
every level of the blur and the whole picture turns white or black. GPUs
differ in where they produce such values, so it can happen on one machine
and never on another. Every glowing shader therefore ends with
`ALBEDO = safe_color(...)`, which replaces anything that is not a normal
number by black.

*Elsewhere:* every game since ~2005 uses bloom and tone mapping; the mip
pyramid is the same structure as image pyramids in computer vision and the
two-band blending of the pipeline.

### E4. A user interface rendered into a texture (`world_panel.gd`)

In VR there is no screen to put a 2-D panel on, so the panel is drawn into a
**render target** and shown on a quad in the room:

```gdscript
viewport = SubViewport.new()                         # an off-screen canvas
viewport.size = ControlPanel.PANEL_SIZE
viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
viewport.add_child(panel)                            # the normal 2-D panel draws into it
…
mat.albedo_texture = viewport.get_texture()          # … and the quad shows it as a texture
```

Interaction goes the other way: the controller's ray is intersected with the
quad (`intersect`: transform the ray into the quad's frame, where the quad is
the plane z = 0), the hit point is converted into panel **pixels**, and fake
mouse events are sent into the viewport (`pointer_move`, `pointer_button`). The
panel doesn't know it is in VR.

*Elsewhere:* render-to-texture makes in-game monitors and security cameras,
mirrors, portals (Portal), minimaps, and nearly every VR user interface.

### E5. Cameras: orbiting and an off-centre view (`desktop_rig.gd`)

The desktop camera **orbits** the Sun: its position is the Sun's position plus
a direction from two angles (`_yaw`, `_pitch`: spherical coordinates) times a
distance; `Basis.looking_at` points it at the Sun.

The panel covers the right part of the window, so the Sun would sit off-centre
in the visible part. `camera.h_offset` shifts the **projection window**
sideways (an off-axis projection) without turning the camera: the Sun moves to
the centre of the uncovered area, and nothing else changes.

*Elsewhere:* orbit cameras are in every 3-D editor and viewer; off-axis
projections are used for CAVE projection rooms, head-tracked displays, tiled
video walls, and the two eyes of a VR headset (each eye's projection is
off-centre).

### E6. VR specifics

- **Two views per frame, one pass.** Godot renders both eyes with
  **multiview**: each triangle is drawn once into a two-layer image, and the
  shader runs with a different projection per layer. `VIEW_MATRIX`,
  `MODELVIEW_MATRIX` and `CAMERA_POSITION_WORLD` are those of the centre of
  the head for both eyes; the difference is in `PROJECTION_MATRIX` and
  `EYE_OFFSET`. So anything a shader computes from "where the viewer is"
  must use the eye being drawn:

  ```glsl
  vec3 eye_world = (INV_VIEW_MATRIX * vec4(EYE_OFFSET, 1.0)).xyz;
  ```

  The parallax depth (B7), the atmosphere (C1), the corona (C3) and the
  ribbons' orientation (D2) all do. Using the centre gives both eyes the same
  per-pixel result: the depth they were written for disappears, and the brain
  reads a textured ball. (`VIEW`, the direction to the camera in the fragment
  shader, is already per eye.)
- **Checking stereo without a headset.** `--stereo` starts the VR rig on
  Godot's built-in MobileVR interface, which renders through the same
  multiview path, and `--screenshot` then saves left | right side by side
  (`--xr-origin=x,y,z` moves the viewer). Compare the two halves: features
  that should stand out must shift between them.
- **How much depth can the eyes see?** The angle between the two eyes' views
  of a point at distance *d* is about IPD/*d*, so a step in depth Δ*d* changes
  it by IPD·Δ*d*/*d*² (IPD ≈ 64 mm). A headset pixel is about 1/20°. At 2.6 m
  a depth step must be ~3 cm to shift by half a pixel. Millimetre-deep
  surface relief is invisible in stereo from there; it starts to show when
  you bring the Sun close. What gives depth from a distance is what really
  has depth: the field lines (metres), the atmosphere (5–15 cm) and the
  limb. Hence also the VR start: the Sun 3.6 m across, its surface 2.6 m
  away, its field lines arching over you.
- **A head never keeps still.** Anything that flickers when it moves by a
  fraction of a pixel (unfiltered textures, noise finer than a pixel, stars
  smaller than a pixel) shimmers all the time in VR. Hence mipmaps and
  `textureGrad` (B8), noise octaves that fade out below two pixels (B9, C3),
  and stars drawn as dots of a fixed pixel size (`stars.gdshader`). Lights
  are fixed in the room (B10), not to the head.
- **Frame budget.** 72–90 frames per second, i.e. 11–14 ms for both eyes,
  every frame, or the user feels sick. A Quest 2 over Link wants two images
  of about 1 800 × 1 900 pixels: 7 million pixels per frame, so on a weak GPU
  the cost is almost all *per pixel*. Hence the *Performance* quality: fewer
  field lines, no relief or parallax, 12 atmosphere samples, one octave of
  corona rays, less glow, a coarser sphere, 2× instead of 4× MSAA
  (multisample anti-aliasing). Shaders that cover the whole view get early
  exits: you stand inside the corona's shell, so rays that pass too far from
  the Sun to pick up light `discard` before any texture read. The number of
  pixels itself is set by the OpenXR runtime (Meta Quest Link app, SteamVR):
  lowering Godot's own `scaling_3d_scale` or turning on foveated shading
  (`VRS_XR`) left the headset black over Quest Link in Godot 4.7, and FSR
  upscaling breaks multiview rendering. The project
  also submits the depth buffer to the OpenXR runtime
  (`xr/openxr/submit_depth_buffer`), so its reprojection keeps the world
  steady when a frame is late, and turns on debanding: dark, smooth
  gradients (the glow, the sky) would otherwise show steps in 8-bit colour.

### E7. Where the time goes, and how to find out

Rough costs per frame, most expensive first:

1. the **surface fragment shader** on *Powerful*: per pixel up to 20 parallax
   steps × `level()` (2–4 texture reads each), plus relief (4 more `level`
   calls), plus 3 `plasma` calls (each 3 + 3 noise evaluations of 8 hashed
   corners). Its cost grows with the number of pixels the Sun covers: close up
   in VR it is the bottleneck.
2. **bloom** (several full-screen passes at decreasing resolution),
3. the **ribbons** (many thin overlapping triangles: "overdraw"),
4. everything else.

Godot's tools to check: *Debugger → Monitors* (frame time, draw calls),
*Debugger → Visual Profiler* (GPU time per pass), and the command-line option
`--stats` of this project (frames per second during playback).

> **Try it.** Run with `--stats --play`, then again with
> `--quality=performance`, and compare the frame rate. Then zoom in until the
> Sun fills the window and compare again: that's the fragment shader's share.

---

## Part F. Reading list

- **The Book of Shaders** (Gonzalez Vivo & Lowe), thebookofshaders.com:
  shaders from zero, noise, patterns; interactive.
- **Inigo Quilez, articles** (iquilezles.org/articles): noise, domain warping,
  ray marching, signed distance functions; the most cited source of shader
  tricks.
- **Godot docs: Shading language and Spatial shaders**
  (docs.godotengine.org): every built-in and render mode.
- **Real-Time Rendering**, 4th ed. (Akenine-Möller et al., 2018): the
  reference book; chapters on transforms, texturing (incl. bump and parallax
  mapping), transparency, tone mapping, billboards.
- **LearnOpenGL** (learnopengl.com): the pipeline, coordinate systems, normal
  mapping, parallax mapping, HDR, bloom, step by step with code.
- **Scratchapixel** (scratchapixel.com): ray-sphere intersection, rasterisation
  and the maths behind them.
- **GPU Gems** (free on NVIDIA's developer site): chapters on improved Perlin
  noise, per-pixel displacement mapping, atmospheric scattering.
- Papers behind specific parts: Blinn 1978 (bump mapping), Perlin 1985 and 2002
  (noise), Tatarchuk 2006 (parallax occlusion mapping), Lorensen & Cline 1987
  (marching cubes), Stalling et al. 1997 (illuminated field lines), Reinhard et
  al. 2002 (tone mapping).
- Part 2 of the course (`sun-viewer-self-guided/part2/`): chapters 14–18 and
  their exercises build several of these pieces yourself.
