class_name RibbonMesh
extends RefCounted
## Builds camera-facing ribbon geometry for field lines (drawn by
## shaders/field_ribbon.gdshader). Pure function of (lines, options), safe to
## run on a worker thread: build_arrays() there, mesh_from_arrays() on the
## main thread.
##
## Per line the builder also works out:
##   * the field direction, so arc length (UV.y) increases along B and the
##     shader's pulses travel from + to - polarity,
##   * a strength value (log |B| -> 0..1) that widens and brightens the line,
##   * a radial fade so open field dissolves towards the source surface.

## Artistic palette (Explore mode): small, low loops are hot gold, large loops
## deeper orange, open field pale and faint.
const LOOP_HOT := Color(1.0, 0.72, 0.30)
const LOOP_LARGE := Color(1.0, 0.42, 0.12)
const OPEN_FIELD := Color(1.0, 0.80, 0.58)
## Lines narrow and fade to nothing over this arc length (R_sun) where they
## meet the photosphere, so footpoints dissolve into the surface instead of
## ending in a square cut.
const TAPER_LENGTH := 0.06


## `override` (alpha > 0) gives every line that colour, e.g. user-traced lines.
static func build_arrays(lines: FieldLineSet, opt: FieldLineMesh.Options, grid: FieldGrid,
		override := Color(0, 0, 0, 0)) -> Array:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	var custom := PackedFloat32Array()      # CUSTOM0: x = end taper 0..1
	if lines == null:
		return [verts, normals, uvs, uv2s, colors, indices, custom]
	var stride := maxi(1, int(round(1.0 / clampf(opt.density, 0.01, 1.0))))
	var log_lo := log(lines.bmag_range.x)
	var log_span := maxf(log(lines.bmag_range.y) - log_lo, 1e-6)
	var rss := grid.rss if grid != null else 2.5

	for l in range(0, lines.line_count(), stride):
		var pol := lines.polarity[l]
		if (pol == 0 and not opt.show_closed) or (pol > 0 and not opt.show_open_positive) \
				or (pol < 0 and not opt.show_open_negative):
			continue
		if not opt.show_seed_kinds[clampi(lines.seed_kind[l], 0, 2)]:
			continue
		var a := lines.offsets[l]
		var b := lines.offsets[l + 1]
		if b - a < 2:
			continue
		# Direction of B along the stored point order.
		var forward := true
		if grid != null:
			var mid := (a + b) / 2
			forward = grid.sample(lines.points[mid]).dot(lines.points[mid + 1] - lines.points[mid]) >= 0.0
		var apex := 0.0
		for i in range(a, b):
			apex = maxf(apex, lines.points[i].length())
		var base := override if override.a > 0.0 else _line_color(lines, l, opt.color_mode, apex, rss)

		# Arc length along the field.
		var total := 0.0
		for i in range(a, b - 1):
			total += lines.points[i].distance_to(lines.points[i + 1])
		var s := 0.0 if forward else total
		var from_start := 0.0
		var foot_start := lines.points[a].length() < 1.1
		var foot_end := lines.points[b - 1].length() < 1.1
		var v0 := verts.size()
		for i in range(a, b):
			var p := lines.points[i]
			# Central differences give a smoothly turning ribbon.
			var t := lines.points[mini(i + 1, b - 1)] - lines.points[maxi(i - 1, a)]
			var taper := 1.0
			if foot_start:
				taper = minf(taper, smoothstep(0.0, TAPER_LENGTH, from_start))
			if foot_end:
				taper = minf(taper, smoothstep(0.0, TAPER_LENGTH, total - from_start))
			var strength := clampf((log(maxf(lines.bmag[i], 1e-6)) - log_lo) / log_span, 0.0, 1.0)
			var fade := 1.0
			if pol != 0:
				fade = 1.0 - 0.97 * smoothstep(1.0, 1.0 + 0.55 * (rss - 1.0), p.length())
			var c := base
			if opt.color_mode == FieldLineMesh.ColorMode.FIELD_STRENGTH:
				c = Colormap.sample("inferno", strength * 0.9 + 0.1)
			# Palette colours are sRGB; the shader works in linear light.
			c = Color(c.srgb_to_linear(), c.a)
			for side in [-1.0, 1.0]:
				verts.append(p)
				normals.append(t)
				uvs.append(Vector2(side, s))
				uv2s.append(Vector2(strength, fade))
				colors.append(c)
				custom.append_array(PackedFloat32Array([taper, 0.0, 0.0, 0.0]))
			if i < b - 1:
				var step := p.distance_to(lines.points[i + 1])
				s += step if forward else -step
				from_start += step
		for k in range(b - a - 1):
			var q := v0 + 2 * k
			indices.append(q)
			indices.append(q + 1)
			indices.append(q + 2)
			indices.append(q + 1)
			indices.append(q + 3)
			indices.append(q + 2)
	return [verts, normals, uvs, uv2s, colors, indices, custom]


static func mesh_from_arrays(arrays: Array) -> ArrayMesh:
	if arrays[0].is_empty():
		return null
	var surf := []
	surf.resize(Mesh.ARRAY_MAX)
	surf[Mesh.ARRAY_VERTEX] = arrays[0]
	surf[Mesh.ARRAY_NORMAL] = arrays[1]
	surf[Mesh.ARRAY_TEX_UV] = arrays[2]
	surf[Mesh.ARRAY_TEX_UV2] = arrays[3]
	surf[Mesh.ARRAY_COLOR] = arrays[4]
	surf[Mesh.ARRAY_INDEX] = arrays[5]
	surf[Mesh.ARRAY_CUSTOM0] = arrays[6]
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, surf, [], {},
			Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT)
	# The vertex shader moves vertices sideways; keep culling from clipping them.
	mesh.custom_aabb = AABB(Vector3(-4, -4, -4), Vector3(8, 8, 8))
	return mesh


static func _line_color(lines: FieldLineSet, l: int, mode: int, apex: float, rss: float) -> Color:
	match mode:
		FieldLineMesh.ColorMode.ARTISTIC:
			if lines.polarity[l] != 0:
				return Color(OPEN_FIELD, 0.28)
			var big := clampf((apex - 1.0) / (0.6 * (rss - 1.0)), 0.0, 1.0)
			return Color(LOOP_HOT.lerp(LOOP_LARGE, big), 1.0)
		FieldLineMesh.ColorMode.SEED_KIND:
			return Color(FieldLineMesh.SEED_COLORS[clampi(lines.seed_kind[l], 0, 2)], 0.8)
		FieldLineMesh.ColorMode.FIELD_STRENGTH:
			return Color(1, 1, 1, 0.9)
		_:
			var pol := lines.polarity[l]
			var c: Color = FieldLineMesh.CLOSED_COLOR if pol == 0 else \
					(FieldLineMesh.OPEN_POSITIVE_COLOR if pol > 0 else FieldLineMesh.OPEN_NEGATIVE_COLOR)
			return Color(c, 0.8)
