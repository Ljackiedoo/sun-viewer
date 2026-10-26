class_name LayerInfo
extends RefCounted
## Plain-language descriptions of everything the viewer can show, for people
## who have never seen solar data. One place, so wording stays consistent
## between the panel, the legend and the pointer read-out.

## Surface layers: title, one-line subtitle, longer explanation, instrument
## line (small print), legend ends.
const LAYERS := {
	"sun": {
		"title": "Combined view",
		"subtitle": "Two ultraviolet images, coloured orange",
		"text": "Two of SDO's ultraviolet images laid over each other and coloured in warm tones, "
			+ "the way the Sun is often shown in films. The colours are chosen for the look; the "
			+ "pattern of bright and dark is real. The bright patches are active regions, where "
			+ "sunspots and flares come from.",
		"source": "SDO/AIA 304 Å and 171 Å, combined and recoloured",
		"legend": ["dim", "bright"],
	},
	"euv_171": {
		"title": "Coronal loops",
		"subtitle": "Gas at about 600 000 °C",
		"text": "Hot gas in the lower corona collects along magnetic field lines, so this image "
			+ "shows the shape of the field directly: arcs of glowing gas above sunspot groups. "
			+ "The light is extreme ultraviolet, which our eyes cannot see. The gold colour is "
			+ "the colour NASA uses for this channel.",
		"source": "SDO/AIA 171 Å (iron, Fe IX), extreme ultraviolet",
		"legend": ["faint", "bright"],
	},
	"euv_193": {
		"title": "Corona",
		"subtitle": "The outer atmosphere, about 1.5 million °C",
		"text": "The corona is far hotter than the visible surface (about 5 500 °C); why is "
			+ "still being researched. Dark areas are coronal holes: there the magnetic field "
			+ "reaches out into space, and gas escapes along it as the fast solar wind.",
		"source": "SDO/AIA 193 Å (iron, Fe XII), extreme ultraviolet",
		"legend": ["coronal hole", "bright"],
	},
	"euv_304": {
		"title": "Chromosphere",
		"subtitle": "Just above the surface, about 50 000 °C",
		"text": "A thin layer between the visible surface and the corona. Its grainy pattern "
			+ "follows the many small magnetic fields at the surface. Clouds of cooler gas held "
			+ "up by magnetic fields (prominences) also show up in this channel.",
		"source": "SDO/AIA 304 Å (helium, He II), extreme ultraviolet",
		"legend": ["faint", "bright"],
	},
	"br_surface": {
		"title": "Magnetic map",
		"subtitle": "The magnetic field at the surface",
		"text": "Measured by the GONG telescopes on Earth or, when their data are not available, "
			+ "by the HMI instrument on the SDO spacecraft. White: the field points "
			+ "out of the Sun; black: it points in. Every closed field line starts in a white "
			+ "area and ends in a black one. In sunspots the field is several thousand times "
			+ "stronger than Earth's.",
		"source": "NSO GONG synoptic magnetogram (radial field, gauss)",
		"legend": ["inward", "outward"],
	},
}

## Toggles and overlays.
const FEATURES := {
	"field_lines": ["Magnetic field lines",
		"Calculated from the magnetic map with a simple model of the corona (PFSS)."],
	"closed": ["Loops", "Field lines that leave the Sun and come back to it."],
	"open": ["Open field", "Field lines that reach out into space. The solar wind flows along them."],
	"current_sheet": ["Current sheet",
		"Where the Sun's magnetic field changes direction. In reality it reaches far beyond Earth's orbit."],
	"clouds": ["Bright clouds",
		"The hottest, brightest gas drawn as a layer floating just above the surface, casting shadows on it."],
	"corona": ["Glow around the Sun",
		"The faint outer corona, shaped by the magnetic field. From Earth it is only visible during a total eclipse."],
	"animate": ["Motion",
		"Light pulses run along the field lines from + to − and the surface flickers. This is decoration, not measured motion."],
	"earth": ["Direction to Earth", "We see the Sun from this side. Earth is 215 solar radii away."],
	"grid": ["Grid", "Lines every 30° of longitude and latitude, and the Sun's rotation axis."],
	"age": ["Age of the images",
		"Colours each area by how many days lie between its image and the date shown. We only see one side of the Sun at a time, so the far side comes from older or newer images."],
	"synthetic": ["Show filled-in areas",
		"No spacecraft saw these areas (usually around a pole). They were filled with texture from nearby, guided by the magnetic model."],
	"regions": ["Interesting regions",
		"Labels on the Sun: active regions (strong magnetic field, where flares start), coronal "
		+ "holes (where the fast solar wind escapes) and the day's event. Found automatically in "
		+ "each snapshot."],
	"source_surface": ["Source surface",
		"A sphere at 2.5 solar radii. Beyond it, the model assumes the field points straight out."],
}

## Notable events in the shipped period, shown when the timeline is nearby.
## "where": flare position as reported by NOAA, in degrees west of the central
## meridian (as seen from Earth) and latitude (Regions.event_position turns it
## into Carrington coordinates); "label": the short marker text on the Sun.
const EVENTS := [
	{"time": "2017-09-04T20:33:00", "label": "M5.5 flare", "where": Vector2(11, -10),
		"text": "A strong flare (class M5.5) goes off in the large active region near the centre."},
	{"time": "2017-09-06T11:53:00", "label": "X9.3 flare", "where": Vector2(34, -9),
		"text": "The largest flare of the 2008–2019 solar cycle (class X9.3) goes off in the region right of centre."},
	{"time": "2017-09-10T16:06:00", "label": "X8.2 flare", "where": Vector2(88, -8),
		"text": "Another very large flare (X8.2) goes off at the right edge as the region turns out of view."},
	{"time": "2019-07-02T19:24:00", "label": "Total eclipse",
		"text": "Total solar eclipse over Chile and Argentina. The Sun is close to the quiet minimum of its 11-year cycle."},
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
