class_name Snapshot
extends RefCounted
## One moment in time: surface maps, PFSS field lines and the B grid.
##
## Created cheaply from manifest.json (metadata only); `load_data()` reads the
## arrays (safe to call from a worker thread) and `create_textures()` uploads
## them to the GPU (call on the main thread).

const FORMAT_VERSION := 1

var dir: String
var manifest: Dictionary
var id: String
var time_string: String
var unix_time: float

# --- filled by load_data() -------------------------------------------------
var images: Dictionary = {}          ## layer name -> Image (FORMAT_RH, Carrington plate carree)
var age_images: Dictionary = {}      ## layer name -> Image (days before snapshot)
var synthetic_images: Dictionary = {} ## layer name -> Image (1 = filled by texture synthesis)
var lines: FieldLineSet
var grid: FieldGrid
var is_loaded := false
var load_error := ""

# --- filled by create_textures() ---------------------------------------------
var textures: Dictionary = {}        ## layer name -> ImageTexture
var age_textures: Dictionary = {}
var synthetic_textures: Dictionary = {}


static func from_dir(path: String) -> Snapshot:
	var text := FileAccess.get_file_as_string(path.path_join("manifest.json"))
	if text.is_empty():
		return null
	var parsed = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		push_warning("Snapshot: bad manifest in %s" % path)
		return null
	if int(parsed.get("format_version", 0)) != FORMAT_VERSION:
		push_warning("Snapshot: %s has format %s, expected %d" % [path, parsed.get("format_version"), FORMAT_VERSION])
		return null
	var s := Snapshot.new()
	s.dir = path
	s.manifest = parsed
	s.id = parsed["id"]
	s.time_string = parsed["time"]
	s.unix_time = Time.get_unix_time_from_datetime_string(s.time_string)
	return s


# ------------------------------------------------------------------ metadata

func layer_names() -> Array:
	return manifest["layers"].keys()


func layer_meta(layer: String) -> Dictionary:
	return manifest["layers"].get(layer, {})


func source_surface_radius() -> float:
	return float(manifest["pfss"]["source_surface_radius"])


## Carrington longitude of the sub-Earth point (deg) and solar B0 angle (deg).
func earth_view() -> Vector2:
	var obs: Dictionary = manifest["observer"]
	return Vector2(obs["carrington_longitude_deg"], obs["b0_deg"])


func label() -> String:
	return time_string.replace("T", " ").substr(0, 16) + " UT"


func summary() -> String:
	var fl: Dictionary = manifest["fieldlines"]
	return "%s\nCarrington rotation %.2f   L0 %.1f°   B0 %+.2f°\nPFSS rss = %.2f R☉   %d lines (%d open)\nMagnetogram: %s" % [
		label(), manifest["carrington_rotation"], earth_view().x, earth_view().y,
		source_surface_radius(), fl["count"], fl["open_count"], manifest["magnetogram"]["file"]]


# ------------------------------------------------------------------ loading

func load_data() -> void:
	images.clear()
	age_images.clear()
	synthetic_images.clear()
	for layer in layer_names():
		var meta := layer_meta(layer)
		var img := _load_image(meta["file"])
		if img == null:
			load_error = "missing " + str(meta["file"])
			return
		images[layer] = img
		if meta.has("age_file"):
			var age := _load_image(meta["age_file"])
			if age != null:
				age_images[layer] = age
		if meta.has("synthetic_file"):
			var syn := _load_image(meta["synthetic_file"])
			if syn != null:
				synthetic_images[layer] = syn
	lines = FieldLineSet.from_files(dir, manifest["fieldlines"])
	grid = FieldGrid.from_npy(Npy.load_file(dir.path_join(manifest["field_grid"]["file"])),
			source_surface_radius())
	if lines == null or grid == null:
		load_error = "could not read field lines / grid"
		return
	is_loaded = true


func create_textures() -> void:
	for layer in images:
		textures[layer] = ImageTexture.create_from_image(images[layer])
	for layer in age_images:
		age_textures[layer] = ImageTexture.create_from_image(age_images[layer])
	for layer in synthetic_images:
		synthetic_textures[layer] = ImageTexture.create_from_image(synthetic_images[layer])


func unload() -> void:
	images.clear()
	age_images.clear()
	synthetic_images.clear()
	textures.clear()
	age_textures.clear()
	synthetic_textures.clear()
	lines = null
	grid = null
	is_loaded = false


## Value of a layer at Carrington (lon, lat) in degrees; NAN where no data.
func sample_layer(layer: String, lon_deg: float, lat_deg: float, age := false) -> float:
	var img: Image = (age_images if age else images).get(layer)
	if img == null:
		return NAN
	var x := clampi(int(fposmod(lon_deg, 360.0) / 360.0 * img.get_width()), 0, img.get_width() - 1)
	var y := clampi(int((90.0 - lat_deg) / 180.0 * img.get_height()), 0, img.get_height() - 1)
	return img.get_pixel(x, y).r


## 1 where the layer was filled by texture synthesis, 0 where observed, NAN if unknown.
func sample_synthetic(layer: String, lon_deg: float, lat_deg: float) -> float:
	var img: Image = synthetic_images.get(layer)
	if img == null:
		return NAN
	var x := clampi(int(fposmod(lon_deg, 360.0) / 360.0 * img.get_width()), 0, img.get_width() - 1)
	var y := clampi(int((90.0 - lat_deg) / 180.0 * img.get_height()), 0, img.get_height() - 1)
	return img.get_pixel(x, y).r


func _load_image(file: String) -> Image:
	var npy := Npy.load_file(dir.path_join(file))
	return npy.to_image() if npy != null else null
