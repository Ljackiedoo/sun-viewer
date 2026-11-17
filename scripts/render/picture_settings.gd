extends RefCounted
## The user's picture adjustments (panel: Picture), kept between sessions in
## user://picture.cfg. Values are factors or levels around the defaults the
## viewer was tuned with; they change how the picture looks, never the data.
## Applied by SunViewerApp._apply_environment (post-processing) and
## SunSystem._apply_style / _apply_depth (shader parameters).

const PATH := "user://picture.cfg"

## key: [default, min, max]
const RANGES := {
	"brightness": [1.0, 0.4, 2.5],       # exposure before tone mapping (both styles)
	"contrast": [0.6, 0.0, 1.5],         # extra contrast of the surface colour scale
	"highlights": [1.3, 0.0, 4.0],       # HDR boost of the brightest regions (they glow)
	"highlight_detail": [0.8, 0.0, 1.0], # roll off the brightest values instead of clipping to white
	"glow": [1.0, 0.0, 2.0],             # bloom, as a factor on the quality's default
	"saturation": [1.0, 0.0, 1.6],       # colour strength
	"relief": [1.0, 0.0, 2.0],           # surface relief, factor (Powerful only)
	"detail": [0.25, 0.0, 2.5],           # multi-scale detail enhancement of the surface (Explore)
	"depth": [1.0, 0.0, 2.5],            # parallax depth, factor (Powerful only)
	"prominences": [1.0, 0.0, 2.5],      # glow of the prominences (Powerful)
	"clouds": [0.7, 0.0, 1.4],           # glowing atmosphere above the surface (key kept from the former cloud layer)
	"lines": [1.0, 0.0, 2.0],            # field-line brightness, factor (both styles)
	"corona": [1.0, 0.0, 2.0],           # corona and chromosphere glow around the Sun, factor
	"sky": [1.0, 0.0, 3.0],              # stars and Milky Way, factor (both styles)
	"sound": [0.7, 0.0, 1.5],            # volume of the Sun's (artistic) rumble
}

var values := {}


func _init() -> void:
	reset()


func reset() -> void:
	for k in RANGES:
		values[k] = RANGES[k][0]


func value(key: String) -> float:
	return values.get(key, RANGES[key][0])


func set_value(key: String, v: float) -> void:
	values[key] = clampf(v, RANGES[key][1], RANGES[key][2])


func load_file() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(PATH) != OK:
		return
	for k in RANGES:
		set_value(k, float(cfg.get_value("picture", k, RANGES[k][0])))


func save_file() -> void:
	var cfg := ConfigFile.new()
	for k in RANGES:
		cfg.set_value("picture", k, values[k])
	cfg.save(PATH)
