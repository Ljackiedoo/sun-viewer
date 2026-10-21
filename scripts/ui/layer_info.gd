class_name LayerInfo
extends RefCounted
## Plain-language descriptions of everything the viewer can show, for people
## who have never seen solar data. One place, so wording stays consistent
## between the panel, the legend and the pointer read-out.

## Surface layers: title, one-line subtitle, longer explanation, instrument
## line (small print), legend ends.
const LAYERS := {
	"sun": {
		"title": "The glowing Sun",
		"subtitle": "An artist's blend of two real views",
		"text": "Real images from NASA's Solar Dynamics Observatory, blended and coloured to show "
			+ "the Sun's hot outer layers at a glance. Bright patches are active regions: tangles "
			+ "of strong magnetic field where flares erupt.",
		"source": "SDO/AIA 304 Å + 171 Å, warm palette (presentation only)",
		"legend": ["quiet", "active"],
	},
	"euv_171": {
		"title": "Hot loops",
		"subtitle": "Gas at about 1 million °C",
		"text": "Magnetic field lines rising from the surface trap hot gas that glows in extreme "
			+ "ultraviolet light. Here you see those loops directly: the brightest ones sit above "
			+ "sunspots.",
		"source": "SDO/AIA 171 Å (Fe IX), extreme ultraviolet",
		"legend": ["faint", "bright"],
	},
	"euv_193": {
		"title": "The corona",
		"subtitle": "The outer atmosphere, about 1.5 million °C",
		"text": "The corona is hundreds of times hotter than the surface below it. Dark patches "
			+ "are coronal holes: there the magnetic field opens into space and the fast solar "
			+ "wind streams out towards the planets.",
		"source": "SDO/AIA 193 Å (Fe XII), extreme ultraviolet",
		"legend": ["coronal hole", "bright"],
	},
	"euv_304": {
		"title": "The chromosphere",
		"subtitle": "A thin layer just above the surface, about 50 000 °C",
		"text": "The chromosphere sits between the visible surface and the corona. Its mottled "
			+ "texture comes from countless small magnetic fields; prominences, clouds of cooler "
			+ "gas held up by magnetism, show up here too.",
		"source": "SDO/AIA 304 Å (He II), extreme ultraviolet",
		"legend": ["faint", "bright"],
	},
	"br_surface": {
		"title": "Magnetic map",
		"subtitle": "Where magnetic field leaves and enters the Sun",
		"text": "A map of the magnetic field at the visible surface. White areas: field pointing "
			+ "out of the Sun; black: pointing in. Every field line you see starts in a white "
			+ "area and ends in a black one, unless it is open to space.",
		"source": "NSO GONG synoptic magnetogram (radial field, gauss)",
		"legend": ["inwards", "outwards"],
	},
}

## Toggles and overlays.
const FEATURES := {
	"field_lines": ["Magnetic field lines",
		"Computed from the magnetic map with a 'potential field' model."],
	"closed": ["Loops", "Field that leaves the Sun and comes back."],
	"open": ["Open field", "Field that reaches into space and carries the solar wind."],
	"current_sheet": ["Current sheet",
		"The surface where the Sun's field flips direction. It spirals out through the whole solar system."],
	"corona": ["Corona glow", "The faint outer atmosphere, shaped by the magnetic field."],
	"animate": ["Motion", "Light pulses run along the field lines from + to −; the current sheet flows outwards."],
	"earth": ["Direction to Earth", "We see the Sun from here; Earth is 215 solar radii away."],
	"grid": ["Longitude / latitude grid", "Lines every 30°, plus the Sun's rotation axis."],
	"age": ["How old is the picture?",
		"Colours each part by how many days the image is from this moment: the far side is always older."],
	"synthetic": ["Show filled-in areas",
		"No telescope has seen the far pole. Those areas were filled by texture synthesis, guided by the magnetic model."],
	"source_surface": ["Source surface",
		"The sphere at 2.5 solar radii where the model makes the field point straight outwards."],
}

## Notable events in the shipped period, shown when the timeline is nearby.
const EVENTS := [
	{"time": "2017-09-04T20:33:00", "text": "An M5.5 flare erupts from the big active region near the centre."},
	{"time": "2017-09-06T11:53:00", "text": "The strongest solar flare of the 2010s (X9.3) erupts from the region right of centre."},
	{"time": "2017-09-10T16:06:00", "text": "An X8.2 flare explodes at the right edge as the region rotates away."},
	{"time": "2019-07-02T19:24:00", "text": "Total solar eclipse over Chile and Argentina: a very quiet Sun near solar minimum."},
]


static func layer(key: String) -> Dictionary:
	return LAYERS.get(key, {"title": key, "subtitle": "", "text": "", "source": "", "legend": ["low", "high"]})


## Events within `window_days` of a unix time.
static func events_near(unix_time: float, window_days := 1.0) -> Array:
	var out := []
	for e in EVENTS:
		var t := Time.get_unix_time_from_datetime_string(e["time"])
		if absf(t - unix_time) <= window_days * 86400.0:
			out.append(e)
	return out
