extends Node3D
## Moving plasma (Explore style, Powerful, with Motion on): the solar wind
## streaming out along open field lines and coronal rain falling down the
## bright active-region loops, as GPU particles that follow the snapshot's
## own PFSS lines (shaders/plasma_flow.gdshader moves them, plasma_dot.gdshader
## draws them).
##
## A child of SunSystem's Carrington node: paths and particles are in
## Carrington coordinates (R_sun), like the lines they follow.

const FLOW_SHADER := preload("res://shaders/plasma_flow.gdshader")
const DOT_SHADER := preload("res://shaders/plasma_dot.gdshader")
const POINTS := 64                          ## points per path (texture width)
const MAX_WIND_PATHS := 400
const MAX_RAIN_PATHS := 260
const WIND_OUTER := 5.0                     ## R_sun: the wind's paths continue radially to here
const RAIN_MIN_GLOW := 0.42                 ## loops dimmer than this (171 A at the footpoints) have no rain

var wind: GPUParticles3D
var rain: GPUParticles3D


func _init() -> void:
	name = "PlasmaFlow"
	wind = _system("Wind", 0, 5000, 14.0, Color(0.72, 0.83, 1.0), Color(0, 0, 0), 0.010, 0.5)
	rain = _system("Rain", 1, 2600, 8.0, Color(0, 0, 0), Color(1.0, 0.42, 0.18), 0.009, 1.6)


func _system(n: String, mode: int, amount: int, lifetime: float, ca: Color, cb: Color,
		dot_size: float, dot_intensity: float) -> GPUParticles3D:
	var p := GPUParticles3D.new()
	p.name = n
	p.amount = amount
	p.lifetime = lifetime
	p.preprocess = lifetime                 # start in a steady flow, not with an empty Sun
	p.local_coords = true
	p.explosiveness = 0.0
	p.randomness = 0.0
	p.fixed_fps = 0
	p.visibility_aabb = AABB(Vector3.ONE * -6.0, Vector3.ONE * 12.0)
	p.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var pm := ShaderMaterial.new()
	pm.shader = FLOW_SHADER
	pm.set_shader_parameter("mode", mode)
	pm.set_shader_parameter("color_a", ca)
	pm.set_shader_parameter("color_b", cb)
	p.process_material = pm
	var quad := QuadMesh.new()
	quad.size = Vector2.ONE
	var dm := ShaderMaterial.new()
	dm.shader = DOT_SHADER
	dm.render_priority = 2
	dm.set_shader_parameter("size", dot_size)
	dm.set_shader_parameter("intensity", dot_intensity)
	quad.material = dm
	p.draw_pass_1 = quad
	add_child(p)
	return p


## Build the paths for a snapshot's lines. `euv` (171 A image) and its display
## range pick the loops bright enough for rain.
func set_lines(lines: FieldLineSet, rss: float, euv: Image, euv_range: Vector2) -> void:
	var wind_paths: Array[PackedVector3Array] = []
	var wind_meta: Array[Vector2] = []
	var rain_paths: Array[PackedVector3Array] = []
	var rain_meta: Array[Vector2] = []
	if lines != null:
		var n := lines.line_count()
		# Spread the choice over all lines (they are stored in seeding order).
		var open_ids: Array[int] = []
		var loops: Array = []                 # [glow, id]
		for l in n:
			var a := lines.offsets[l]
			var b := lines.offsets[l + 1]
			if b - a < 4:
				continue
			if lines.polarity[l] != 0:
				open_ids.append(l)
			elif euv != null:
				var g := 0.5 * (RibbonMesh._euv_level(euv, euv_range, lines.points[a])
						+ RibbonMesh._euv_level(euv, euv_range, lines.points[b - 1]))
				if g >= RAIN_MIN_GLOW:
					loops.append([g, l])
		var step := maxi(1, ceili(float(open_ids.size()) / MAX_WIND_PATHS))
		for k in range(0, open_ids.size(), step):
			var path := _wind_path(lines, open_ids[k], rss)
			if not path.is_empty():
				wind_paths.append(path)
				wind_meta.append(Vector2(0.6, 0.0))
		loops.sort_custom(func(x, y): return x[0] > y[0])
		for k in mini(loops.size(), MAX_RAIN_PATHS):
			var res := _loop_path(lines, loops[k][1])
			if not res.is_empty():
				rain_paths.append(res[0])
				rain_meta.append(Vector2(clampf((loops[k][0] - RAIN_MIN_GLOW) / (1.0 - RAIN_MIN_GLOW), 0.0, 1.0), res[1]))
	_upload(wind, wind_paths, wind_meta)
	_upload(rain, rain_paths, rain_meta)


func _upload(p: GPUParticles3D, paths: Array[PackedVector3Array], meta: Array[Vector2]) -> void:
	var pm: ShaderMaterial = p.process_material
	pm.set_shader_parameter("path_count", paths.size())
	if paths.is_empty():
		return
	var img := Image.create_empty(POINTS, paths.size(), false, Image.FORMAT_RGBAF)
	var mimg := Image.create_empty(1, paths.size(), false, Image.FORMAT_RGBAF)
	for row in paths.size():
		for i in POINTS:
			var q: Vector3 = paths[row][i]
			img.set_pixel(i, row, Color(q.x, q.y, q.z, 1.0))
		mimg.set_pixel(0, row, Color(meta[row].x, meta[row].y, 0.0, 1.0))
	pm.set_shader_parameter("paths", ImageTexture.create_from_image(img))
	pm.set_shader_parameter("meta", ImageTexture.create_from_image(mimg))
	p.restart()


## An open line from its photospheric end outwards, continued radially from
## the source surface to WIND_OUTER, resampled to POINTS points.
func _wind_path(lines: FieldLineSet, l: int, rss: float) -> PackedVector3Array:
	var a := lines.offsets[l]
	var b := lines.offsets[l + 1]
	var pts := PackedVector3Array()
	var forward := lines.points[a].length() < lines.points[b - 1].length()
	for i in range(b - a):
		pts.append(lines.points[a + i] if forward else lines.points[b - 1 - i])
	var tip := pts[pts.size() - 1]
	if tip.length() < rss * 0.95:
		return PackedVector3Array()           # does not reach the source surface
	for k in range(1, 9):
		pts.append(tip.normalized() * lerpf(tip.length(), WIND_OUTER, k / 8.0))
	return _resample(pts)


## A closed loop resampled to POINTS points, and where its apex is (0..1).
func _loop_path(lines: FieldLineSet, l: int) -> Array:
	var a := lines.offsets[l]
	var b := lines.offsets[l + 1]
	var pts := lines.points.slice(a, b)
	var path := _resample(pts)
	var apex := 0
	for i in POINTS:
		if path[i].length() > path[apex].length():
			apex = i
	if path[apex].length() < 1.02:
		return []                             # too low to see anything fall
	return [path, float(apex) / (POINTS - 1)]


static func _resample(pts: PackedVector3Array) -> PackedVector3Array:
	var cum := PackedFloat32Array([0.0])
	for i in range(1, pts.size()):
		cum.append(cum[i - 1] + pts[i].distance_to(pts[i - 1]))
	var total := cum[cum.size() - 1]
	var out := PackedVector3Array()
	var j := 0
	for k in POINTS:
		var s := total * k / (POINTS - 1)
		while j < pts.size() - 2 and cum[j + 1] < s:
			j += 1
		var f := (s - cum[j]) / maxf(cum[j + 1] - cum[j], 1e-6)
		out.append(pts[j].lerp(pts[j + 1], clampf(f, 0.0, 1.0)))
	return out


func set_speed(v: float) -> void:
	for p in [wind, rain]:
		(p.process_material as ShaderMaterial).set_shader_parameter("speed", v)
