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


## How the snapshot was built: "data_saver", "standard" or "extra_sharp".
## Newer manifests say so ("build"); older ones are recognised by their
## settings (extra sharp: hires; data saver: far-side images only every 6 days).
func mode() -> String:
	if manifest.has("build"):
		return str(manifest["build"].get("mode", "standard"))
	var euv: Dictionary = manifest.get("euv", {})
	if euv.get("hires", false):
		return "extra_sharp"
	if float(euv.get("fill_cadence_days", 2.0)) >= 6.0:
		return "data_saver"
	return "standard"


const MODE_NAMES := {"data_saver": "Data saver", "standard": "Standard", "extra_sharp": "Extra sharp"}


func mode_name() -> String:
	return MODE_NAMES.get(mode(), "Standard")


## Downloaded through the viewer (user://), not shipped with it.
func is_downloaded() -> bool:
	return dir.begins_with("user://") or dir.begins_with(OS.get_user_data_dir())


func summary() -> String:
	var fl: Dictionary = manifest["fieldlines"]
	return "%s\nCarrington rotation %.2f   L0 %.1f°   B0 %+.2f°\nPFSS rss = %.2f R☉   %d lines (%d open)\nMagnetogram: %s" % [
		label(), manifest["carrington_rotation"], earth_view().x, earth_view().y,
		source_surface_radius(), fl["count"], fl["open_count"], manifest["magnetogram"]["file"]]


# ------------------------------------------------------------------ loading

## Reads what every view needs: the layer images, field lines and B grid.
## Safe on a worker thread. Data-age and synthetic masks are read lazily
## (see age_image / synthetic_image) and GPU textures are created on first
## use (texture()), so a playback range of dozens of snapshots fits in memory.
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
		# Mipmaps: the surface shader filters the layers by distance (in VR the
		# head never keeps still, and unfiltered minification sparkles). On the
		# worker thread, so it costs the main thread nothing.
		img.generate_mipmaps()
		images[layer] = img
	lines = FieldLineSet.from_files(dir, manifest["fieldlines"])
	grid = FieldGrid.from_npy(Npy.load_file(dir.path_join(manifest["field_grid"]["file"])),
			source_surface_radius())
	if lines == null or grid == null:
		load_error = "could not read field lines / grid"
		return
	is_loaded = true


## Upload the given layers to the GPU now (e.g. before playback), so showing
## them later costs nothing. Main thread.
func create_textures(layers: Array = []) -> void:
	for layer in layers:
		texture(layer)


## Rough memory this snapshot needs while prepared for playback (MB): its
## surface images in RAM, two of them on the GPU, plus lines, grid and meshes.
func memory_estimate_mb() -> float:
	var size: Array = manifest.get("euv", {}).get("texture_size", [2048, 1024])
	var layer_mb := float(size[0]) * float(size[1]) * 2.0 * 4.0 / 3.0 / 1.0e6   # with mipmaps
	return 3.0 * layer_mb + 2.0 * layer_mb + 15.0


func has_layer(layer: String) -> bool:
	return images.has(layer)


## GPU texture of a layer, created on first use. Null if the layer is missing.
func texture(layer: String) -> Texture2D:
	if not textures.has(layer) and images.has(layer):
		textures[layer] = ImageTexture.create_from_image(images[layer])
	return textures.get(layer)


func age_texture(layer: String) -> Texture2D:
	if not age_textures.has(layer) and age_image(layer) != null:
		age_textures[layer] = ImageTexture.create_from_image(age_images[layer])
	return age_textures.get(layer)


func synthetic_texture(layer: String) -> Texture2D:
	if not synthetic_textures.has(layer) and synthetic_image(layer) != null:
		synthetic_textures[layer] = ImageTexture.create_from_image(synthetic_images[layer])
	return synthetic_textures.get(layer)


## Data-age image of a layer, read from disk on first use (null if none).
func age_image(layer: String) -> Image:
	if not age_images.has(layer):
		var f: String = layer_meta(layer).get("age_file", "")
		age_images[layer] = _load_image(f) if not f.is_empty() and is_loaded else null
	return age_images[layer]


func synthetic_image(layer: String) -> Image:
	if not synthetic_images.has(layer):
		var f: String = layer_meta(layer).get("synthetic_file", "")
		synthetic_images[layer] = _load_image(f) if not f.is_empty() and is_loaded else null
	return synthetic_images[layer]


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
	return _sample(age_image(layer) if age else images.get(layer), lon_deg, lat_deg)


## 1 where the layer was filled by texture synthesis, 0 where observed, NAN if unknown.
func sample_synthetic(layer: String, lon_deg: float, lat_deg: float) -> float:
	return _sample(synthetic_image(layer), lon_deg, lat_deg)


static func _sample(img: Image, lon_deg: float, lat_deg: float) -> float:
	if img == null:
		return NAN
	var x := clampi(int(fposmod(lon_deg, 360.0) / 360.0 * img.get_width()), 0, img.get_width() - 1)
	var y := clampi(int((90.0 - lat_deg) / 180.0 * img.get_height()), 0, img.get_height() - 1)
	return img.get_pixel(x, y).r


func _load_image(file: String) -> Image:
	var npy := Npy.load_file(dir.path_join(file))
	return npy.to_image() if npy != null else null
