class_name CurrentSheetMesh
extends RefCounted
## The heliospheric current sheet as a 3-D surface: the Br = 0 contour of the
## PFSS source surface (marching squares on the br_source texture), extended
## radially from r = rss to `r_out`.
##
## Radial extension is a simplification: beyond the source surface the sheet
## is carried by the solar wind and wound into a Parker spiral, but within
## ~10 R_sun the winding is under a degree per R_sun, so radial is a fair picture.
##
## Attributes: UV.x along the contour (R_sun), UV.y radial fraction 0..1.
## Safe to run on a worker thread (arrays only).


static func build_arrays(br_source: Image, rss: float, r_out: float) -> Array:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()
	if br_source == null:
		return [verts, normals, uvs, indices]
	var w := br_source.get_width()
	var h := br_source.get_height()
	var v := PackedFloat32Array()
	v.resize(w * h)
	for y in h:
		for x in w:
			v[y * w + x] = br_source.get_pixel(x, y).r
	var along := 0.0
	for y in h - 1:
		for x in w:
			var x1 := (x + 1) % w
			# Corners (counter-clockwise): 0 (x,y) 1 (x1,y) 2 (x1,y+1) 3 (x,y+1)
			var c := [v[y * w + x], v[y * w + x1], v[(y + 1) * w + x1], v[(y + 1) * w + x]]
			var pts: Array[Vector2] = []
			var corners := [Vector2(x, y), Vector2(x + 1, y), Vector2(x + 1, y + 1), Vector2(x, y + 1)]
			for e in 4:
				var a: float = c[e]
				var b: float = c[(e + 1) % 4]
				if (a < 0.0) != (b < 0.0):
					var f := a / (a - b)
					pts.append(corners[e].lerp(corners[(e + 1) % 4], f))
			# 2 crossings: one segment; 4 (saddle): pair them up in order.
			for k in range(0, pts.size() - 1, 2):
				var p0 := _to_unit(pts[k], w, h)
				var p1 := _to_unit(pts[k + 1], w, h)
				var seg := p0.distance_to(p1) * rss
				if seg < 1e-6:
					continue        # degenerate (contour through a corner): would give a NaN normal
				var n := (p1 - p0).cross(p0).normalized()
				var q := verts.size()
				for r: float in [rss, r_out]:
					var fy := (r - rss) / (r_out - rss)
					verts.append(p0 * r)
					verts.append(p1 * r)
					normals.append(n)
					normals.append(n)
					uvs.append(Vector2(along, fy))
					uvs.append(Vector2(along + seg, fy))
				along += seg
				for i in [q, q + 1, q + 3, q, q + 3, q + 2]:
					indices.append(i)
	return [verts, normals, uvs, indices]


## Texture pixel coordinates (pixel centres at +0.5) -> unit vector in the Carrington frame.
static func _to_unit(p: Vector2, w: int, h: int) -> Vector3:
	var lon := deg_to_rad((p.x + 0.5) / w * 360.0)
	var lat := deg_to_rad(90.0 - (p.y + 0.5) / h * 180.0)
	return Vector3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat))


static func mesh_from_arrays(arrays: Array) -> ArrayMesh:
	if arrays[0].is_empty():
		return null
	var surf := []
	surf.resize(Mesh.ARRAY_MAX)
	surf[Mesh.ARRAY_VERTEX] = arrays[0]
	surf[Mesh.ARRAY_NORMAL] = arrays[1]
	surf[Mesh.ARRAY_TEX_UV] = arrays[2]
	surf[Mesh.ARRAY_INDEX] = arrays[3]
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, surf)
	return mesh
