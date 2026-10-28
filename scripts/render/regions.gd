extends RefCounted
## "Interesting regions" of a snapshot, found automatically for the markers
## on the sphere (SunSystem.show_regions), plus the notable events of
## LayerInfo.EVENTS at their known positions.
##
##   active regions  clusters of strong surface field: the mean |Br| over
##                   5 x 5 degrees above ACTIVE_MIN_G (quiet Sun: ~5-20 G),
##                   strongest first, at least ACTIVE_SEPARATION_DEG apart
##   coronal holes   connected areas of open field (PFSS) covering at least
##                   HOLE_MIN_FRACTION of the sphere, marked at their centre
##
## Positions are Carrington (lon, lat) in degrees. find() is a pure function
## of the snapshot's images (~0.1 s, so SunSystem caches it per snapshot);
## add_markers() draws the result: a dot, a leader line and a label each.

const ACTIVE_MIN_G := 60.0
const ACTIVE_SEPARATION_DEG := 20.0
const MAX_ACTIVE := 4
## An event within this distance of an active region replaces its marker.
const EVENT_MERGE_DEG := 12.0
const HOLE_MIN_FRACTION := 0.004
## Mean synodic rotation of the Carrington frame (deg/day): moves an event's
## position from its own time to the snapshot's.
const CARRINGTON_RATE := 360.0 / 27.2753

enum Kind { ACTIVE, HOLE, EVENT }
## Marker colours per Kind: active region, coronal hole, event.
const COLORS := [Color(1.0, 0.86, 0.45), Color(0.45, 0.85, 1.0), Color(1.0, 0.45, 0.25)]


## [{kind, lon, lat, title, text}] for snapshot `s` (must be loaded).
static func find(s: Snapshot) -> Array:
	var active := _active_regions(s.images["br_surface"]) if s.images.has("br_surface") else []
	var out := []
	for e in LayerInfo.events_near(s.unix_time, 1.0):
		var p = event_position(s, e)
		if p == null:
			continue
		var text := _event_time(e)
		# The event happened in an active region: one marker for both.
		for a in active.duplicate():
			if unit(a["lon"], a["lat"]).dot(unit(p.x, p.y)) > cos(deg_to_rad(EVENT_MERGE_DEG)):
				active.erase(a)
				text = "In an active region, " + text
		out.append({"kind": Kind.EVENT, "lon": p.x, "lat": p.y, "title": e["label"], "text": text})
	out.append_array(active)
	if s.images.has("open_field"):
		out.append_array(_coronal_holes(s.images["open_field"]))
	return out


## Carrington (lon, lat) of an event with a "where" (Stonyhurst lon, lat:
## degrees west of the central meridian as seen from Earth), or null.
static func event_position(s: Snapshot, e: Dictionary):
	if not e.has("where"):
		return null
	var days := (Time.get_unix_time_from_datetime_string(e["time"]) - s.unix_time) / 86400.0
	var l0 := s.earth_view().x - CARRINGTON_RATE * days      # sub-Earth longitude at the event
	return Vector2(fposmod(l0 + e["where"].x, 360.0), e["where"].y)


## Markers for the regions found by find(), added to `parent` (a node in the
## Carrington frame). `line_mat`: material for the leader lines; `pixel_size`:
## label size per font pixel, in the parent's units.
static func add_markers(parent: Node3D, regions: Array, line_mat: Material, pixel_size: float) -> void:
	for r in regions:
		_add_marker(parent, r, line_mat, pixel_size)


## A dot just above the surface, a short radial leader and a label above it.
## The dot sits above the cloud layer; everything is hidden behind the Sun by
## the depth test.
static func _add_marker(parent: Node3D, r: Dictionary, line_mat: Material, pixel_size: float) -> void:
	var u := unit(r["lon"], r["lat"])
	var col: Color = COLORS[r["kind"]]
	var event: bool = r["kind"] == Kind.EVENT
	var dot := MeshInstance3D.new()
	var sphere := SphereMesh.new()
	sphere.radius = 0.022 if event else 0.014
	sphere.height = sphere.radius * 2.0
	sphere.radial_segments = 12
	sphere.rings = 6
	dot.mesh = sphere
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = col * 2.0                   # HDR: the dot glows a little
	dot.material_override = mat
	dot.position = u * 1.03
	dot.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(dot)
	var top := 1.24 if event else 1.18
	var lead: Array[PackedVector3Array] = [PackedVector3Array([u * 1.03, u * (top - 0.05)])]
	var line := MeshInstance3D.new()
	line.mesh = FieldLineMesh.build_simple(lead, col)
	line.material_override = line_mat
	parent.add_child(line)
	var label := Label3D.new()
	label.text = "%s\n%s" % [r["title"], r["text"]]
	label.position = u * top
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.font_size = 30 if event else 26
	label.outline_size = 6
	label.pixel_size = pixel_size
	label.modulate = col.lerp(Color.WHITE, 0.6)
	label.outline_modulate = Color(0, 0, 0, 0.7)
	label.render_priority = 4
	label.outline_render_priority = 3
	parent.add_child(label)
	# A dark box behind the text (same billboard, drawn just before it): an
	# infobox that stays readable over bright field lines.
	var font: Font = label.font if label.font != null else ThemeDB.fallback_font
	var size := font.get_multiline_string_size(label.text, HORIZONTAL_ALIGNMENT_CENTER, -1, label.font_size)
	var quad := QuadMesh.new()
	quad.size = (size + Vector2(28, 14)) * label.pixel_size
	var box := MeshInstance3D.new()
	box.mesh = quad
	var bm := StandardMaterial3D.new()
	bm.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	bm.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	bm.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
	bm.billboard_keep_scale = true          # like the Label3D: scale with the Sun
	bm.albedo_color = Color(0.03, 0.035, 0.05, 0.72)
	bm.render_priority = 2
	box.material_override = bm
	box.position = label.position
	box.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(box)


static func unit(lon_deg: float, lat_deg: float) -> Vector3:
	var lon := deg_to_rad(lon_deg)
	var lat := deg_to_rad(lat_deg)
	return Vector3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat))


static func _event_time(e: Dictionary) -> String:
	var dt := Time.get_datetime_dict_from_unix_time(int(Time.get_unix_time_from_datetime_string(e["time"])))
	return "%d %s, %02d:%02d UT" % [dt["day"], ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug",
		"Sep", "Oct", "Nov", "Dec"][dt["month"] - 1], dt["hour"], dt["minute"]]


## 1-degree grid (180 x 360) of the mean of |values| of a texture-convention image.
static func _one_degree_abs(img: Image) -> PackedFloat32Array:
	var src := img.duplicate() as Image
	src.convert(Image.FORMAT_RF)
	var v := src.get_data().to_float32_array()
	var w := src.get_width()
	var h := src.get_height()
	var f := maxi(1, h / 180)
	var out := PackedFloat32Array()
	out.resize(180 * 360)
	for y in 180:
		for x in 360:
			var sum := 0.0
			for dy in f:
				for dx in f:
					var a := v[(y * f + dy) * w + x * f + dx]
					sum += absf(a) if not is_nan(a) else 0.0
			out[y * 360 + x] = sum / (f * f)
	return out


static func _active_regions(br: Image) -> Array:
	if br.get_height() < 180:
		return []
	var a := _one_degree_abs(br)
	# 5 x 5 box mean (longitude wraps).
	var tmp := PackedFloat32Array()
	tmp.resize(a.size())
	for y in 180:
		for x in 360:
			var s := 0.0
			for d in range(-2, 3):
				s += a[y * 360 + (x + d + 360) % 360]
			tmp[y * 360 + x] = s / 5.0
	var cand := []
	for y in 180:
		for x in 360:
			var s := 0.0
			var n := 0
			for d in range(-2, 3):
				var yy := y + d
				if yy >= 0 and yy < 180:
					s += tmp[yy * 360 + x]
					n += 1
			var m := s / n
			var lat := 89.5 - y
			if m > ACTIVE_MIN_G and absf(lat) <= 60.0:
				cand.append([m, x + 0.5, lat])
	cand.sort_custom(func(p, q): return p[0] > q[0])
	var picks := []
	var min_dot := cos(deg_to_rad(ACTIVE_SEPARATION_DEG))
	for c in cand:
		var u := unit(c[1], c[2])
		var free := true
		for p in picks:
			if u.dot(unit(p["lon"], p["lat"])) > min_dot:
				free = false
				break
		if free:
			picks.append({"kind": Kind.ACTIVE, "lon": c[1], "lat": c[2], "title": "Active region",
				"text": "Strong magnetic field, flares"})
			if picks.size() >= MAX_ACTIVE:
				break
	return picks


static func _coronal_holes(open_img: Image) -> Array:
	var src := open_img.duplicate() as Image
	src.convert(Image.FORMAT_RF)
	var v := src.get_data().to_float32_array()
	var w := src.get_width()
	var h := src.get_height()
	var lbl := PackedInt32Array()
	lbl.resize(w * h)
	var weight := PackedFloat32Array()
	weight.resize(h)
	var total := 0.0
	for y in h:
		weight[y] = cos(deg_to_rad(90.0 - (y + 0.5) / h * 180.0))
		total += weight[y] * w
	var out := []
	var next := 0
	for start in w * h:
		if lbl[start] != 0 or not absf(v[start]) > 0.5:
			continue
		# Flood fill one open-field area (8-neighbours, longitude wraps).
		next += 1
		lbl[start] = next
		var stack := [start]
		var area := 0.0
		var centre := Vector3.ZERO
		while not stack.is_empty():
			var i: int = stack.pop_back()
			var y := i / w
			var x := i % w
			area += weight[y]
			centre += unit((x + 0.5) / w * 360.0, 90.0 - (y + 0.5) / h * 180.0) * weight[y]
			for dy in [-1, 0, 1]:
				var yy: int = y + dy
				if yy < 0 or yy >= h:
					continue
				for dx in [-1, 0, 1]:
					var j: int = yy * w + (x + dx + w) % w
					if lbl[j] == 0 and absf(v[j]) > 0.5:
						lbl[j] = next
						stack.append(j)
		if area / total >= HOLE_MIN_FRACTION:
			centre = centre.normalized()
			var lat := rad_to_deg(asin(clampf(centre.z, -1.0, 1.0)))
			out.append({"kind": Kind.HOLE, "lon": fposmod(rad_to_deg(atan2(centre.y, centre.x)), 360.0),
				"lat": lat, "title": "Polar coronal hole" if absf(lat) > 60.0 else "Coronal hole",
				"text": "Fast solar wind escapes here"})
	return out
