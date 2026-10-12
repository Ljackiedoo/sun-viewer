class_name Npy
extends RefCounted
## Minimal reader for NumPy .npy files (format v1/v2, little endian, C order).
##
## The pipeline writes every array as .npy so the same files can be opened in
## Python for analysis. Supported dtypes: f2, f4, i1, i4.

var dtype: String = ""          ## numpy descr without byte-order char, e.g. "f4"
var shape: Array[int] = []
var data: PackedByteArray       ## raw little-endian payload


static func load_file(path: String) -> Npy:
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.is_empty():
		push_error("Npy: cannot read %s (%s)" % [path, error_string(FileAccess.get_open_error())])
		return null
	var npy := parse(bytes)
	if npy == null:
		push_error("Npy: %s is not a supported .npy file" % path)
	return npy


static func parse(bytes: PackedByteArray) -> Npy:
	if bytes.size() < 12 or bytes[0] != 0x93 or bytes.slice(1, 6).get_string_from_ascii() != "NUMPY":
		return null
	var major := bytes[6]
	var header_start := 10 if major == 1 else 12
	var header_len := bytes.decode_u16(8) if major == 1 else bytes.decode_u32(8)
	var header := bytes.slice(header_start, header_start + header_len).get_string_from_ascii()

	var descr := RegEx.create_from_string("'descr':\\s*'([<>|=])(\\w+)'").search(header)
	var shape_m := RegEx.create_from_string("'shape':\\s*\\(([^)]*)\\)").search(header)
	if descr == null or shape_m == null or header.contains("'fortran_order': True"):
		return null
	if descr.get_string(1) == ">":
		return null

	var npy := Npy.new()
	npy.dtype = descr.get_string(2)
	for part in shape_m.get_string(1).split(",", false):
		if not part.strip_edges().is_empty():
			npy.shape.append(int(part))
	npy.data = bytes.slice(header_start + header_len)
	if npy.data.size() != npy.count() * npy.item_size():
		return null
	return npy


func count() -> int:
	var n := 1
	for s in shape:
		n *= s
	return n


func item_size() -> int:
	return int(dtype.substr(1))


## Values as 32-bit floats (converts f2 / i1 / i4).
func to_float32() -> PackedFloat32Array:
	match dtype:
		"f4":
			return data.to_float32_array()
		"f2":
			var out := PackedFloat32Array()
			out.resize(count())
			for i in out.size():
				out[i] = data.decode_half(i * 2)
			return out
		"i4":
			var ints := data.to_int32_array()
			var out := PackedFloat32Array()
			out.resize(ints.size())
			for i in ints.size():
				out[i] = ints[i]
			return out
		"i1":
			var out := PackedFloat32Array()
			out.resize(count())
			for i in out.size():
				out[i] = data.decode_s8(i)
			return out
	push_error("Npy: unsupported dtype %s" % dtype)
	return PackedFloat32Array()


func to_int32() -> PackedInt32Array:
	match dtype:
		"i4":
			return data.to_int32_array()
		"i1":
			var out := PackedInt32Array()
			out.resize(count())
			for i in out.size():
				out[i] = data.decode_s8(i)
			return out
	push_error("Npy: to_int32 unsupported for dtype %s" % dtype)
	return PackedInt32Array()


## 2-D float16 array -> single-channel float Image (no copy/convert of the data).
## Row 0 of the array becomes the top row of the image.
func to_image() -> Image:
	if shape.size() != 2:
		push_error("Npy: to_image needs a 2-D array, got %s" % [shape])
		return null
	match dtype:
		"f2":
			return Image.create_from_data(shape[1], shape[0], false, Image.FORMAT_RH, data)
		"f4":
			return Image.create_from_data(shape[1], shape[0], false, Image.FORMAT_RF, data)
	push_error("Npy: to_image unsupported for dtype %s" % dtype)
	return null
