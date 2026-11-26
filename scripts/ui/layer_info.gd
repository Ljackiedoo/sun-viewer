class_name LayerInfo
extends RefCounted
## Plain-language descriptions of everything the viewer can show, for people
## who have never seen solar data. One place, so wording stays consistent
## between the panel, the legend and the pointer read-out.
##
## Writing rules: plain word first, technical term in brackets; every term
## explained where it is used (TERMS, shown as foldable "What is …?" rows);
## say what to look for; scale in familiar comparisons; numbers rounded.

## Shown at the top of "What you see": every layer text builds on it.
const PRIMER_TITLE := "The Sun's layers: what the views show"
const PRIMER := ("The Sun has no solid surface. What we call its surface, the photosphere, is the "
	+ "layer from which visible light escapes, at about 5 500 °C. Above it lies a thin layer, "
	+ "the chromosphere (about 2 000 km thick, at most about 20 000 °C). Then, in a narrow "
	+ "transition region, the temperature jumps to over a million degrees: the corona, which "
	+ "reaches millions of kilometres into space. Why the corona is so much hotter than the "
	+ "surface below it is still one of the big open questions about the Sun.\n\n"
	+ "Each view shows one of these layers. The hotter a gas is, the more electrons its atoms "
	+ "lose, and each kind of atom with each number of missing electrons gives off light at its "
	+ "own wavelengths. So a telescope tuned to one wavelength sees only gas of about one "
	+ "temperature: it works like a thermometer. This light is extreme ultraviolet, 20 to 40 "
	+ "times shorter in wavelength than visible light. Earth's atmosphere absorbs it, so it can "
	+ "only be observed from space.")

## Surface layers: title (plain word, term in brackets), subtitle (where /
## how hot), text (what you see and why), look_for (what to find on the Sun
## now), terms (keys of TERMS, shown as "What is …?"), source (small print),
## legend ends.
const LAYERS := {
	"sun": {
		"title": "Main view",
		"subtitle": "All three images in one picture",
		"text": "The three images below in one: the grainy lower atmosphere, the bright loops, and "
			+ "the hot corona, which tints quiet regions redder and active ones whiter. Together "
			+ "they show the Sun the way many NASA pictures do. The orange colours are chosen for "
			+ "the look; the pattern of bright and dark is real.",
		"look_for": "Bright arches over the grainy lower atmosphere: they gather above active "
			+ "regions, where flares start.",
		"terms": ["chromosphere", "loop", "active_region"],
		"source": "SDO/AIA 304 Å, 171 Å and 193 Å, combined",
		"legend": ["dim", "bright"],
	},
	"euv_304": {
		"title": "Lower atmosphere (chromosphere)",
		"subtitle": "Where the heating starts · about 50 000 °C",
		"text": "A thin layer right above the visible surface. Its net-like, grainy pattern "
			+ "outlines where small magnetic fields gather at the surface. This image shows "
			+ "helium at the top of the chromosphere, where it turns into the much hotter corona.",
		"look_for": "Long dark threads on the disc (filaments), and bright clouds hanging over the "
			+ "edge of the Sun (prominences): the same thing seen from above and from the side.",
		"terms": ["chromosphere", "filament", "views"],
		"source": "SDO/AIA 304 Å, helium that has lost one of its two electrons (He II)",
		"legend": ["faint", "bright"],
	},
	"euv_171": {
		"title": "Magnetic loops (coronal loops)",
		"subtitle": "In the corona · about 600 000 °C",
		"text": "The Sun's gas is electrically charged, so it can flow along magnetic field lines "
			+ "but hardly across them. The field lines fill with hot gas and light up, like iron "
			+ "filings showing the field of a magnet. That is why this view shows the shape of "
			+ "the Sun's magnetic field directly.",
		"look_for": "Bundles of bright arches above active regions. Compare them with the field "
			+ "lines the model draws.",
		"terms": ["loop", "active_region", "views"],
		"source": "SDO/AIA 171 Å, iron that has lost 8 electrons (Fe IX). The gold colour is the "
			+ "one NASA uses for this channel.",
		"legend": ["faint", "bright"],
	},
	"euv_193": {
		"title": "Hot outer atmosphere (corona)",
		"subtitle": "About 1.5 million °C · in flares far hotter",
		"text": "The corona is the Sun's outer atmosphere, far hotter than the surface. This view "
			+ "shows its hotter gas: bright above active regions, missing in large dark areas, "
			+ "the coronal holes. During flares it also shows gas at about 20 million °C.",
		"look_for": "Dark coronal holes, often near the poles, and the brightest spots above "
			+ "active regions, where flares go off.",
		"terms": ["corona", "coronal_hole", "flare", "views"],
		"source": "SDO/AIA 193 Å, iron that has lost 11 electrons (Fe XII); in flares also Fe XXIV",
		"legend": ["coronal hole", "bright"],
	},
	"br_surface": {
		"title": "Magnetic field at the surface",
		"subtitle": "White: field points out · black: field points in",
		"text": "A map of the magnetic field at the visible surface, measured from Earth (the GONG "
			+ "telescopes) or, when their data are not available, from the SDO spacecraft (HMI). "
			+ "Every magnetic loop starts in a white area and ends in a black one. All field "
			+ "lines in this viewer are calculated from this map.",
		"look_for": "Pairs of white and black patches: active regions, the feet of the loops "
			+ "in the other views.",
		"terms": ["magnetogram", "sunspot", "active_region"],
		"source": "NSO GONG or SDO/HMI synoptic magnetogram (radial field, gauss)",
		"legend": ["inward", "outward"],
	},
}

## Short explanations of the terms the layer texts use: [question, answer].
const TERMS := {
	"chromosphere": ["What is the chromosphere?",
		"The thin layer between the visible surface and the corona, about 2 000 km thick. Its "
		+ "name means \"colour sphere\" in Greek: during a total eclipse it flashes red at the "
		+ "edge of the Moon for a few seconds."],
	"filament": ["What are filaments and prominences?",
		"Clouds of gas about 100 times cooler and denser than the corona around them, held up "
		+ "by magnetic fields, sometimes for weeks. Seen against the disc they look like dark "
		+ "threads (filaments); seen at the edge they glow (prominences). When one erupts, its "
		+ "gas can be thrown into space."],
	"loop": ["What is a coronal loop?",
		"An arch where the magnetic field leaves the surface in one spot and goes back in "
		+ "nearby, filled with glowing hot gas. Large loops are over 100 000 km high: about "
		+ "eight Earths stacked on top of each other."],
	"active_region": ["What is an active region?",
		"An area of strong, concentrated magnetic field, often with sunspots. Flares and "
		+ "eruptions start here. Active regions live for days to weeks, and there are many "
		+ "more of them near the maximum of the Sun's 11-year cycle."],
	"corona": ["What is the corona?",
		"The Sun's outer atmosphere: over a million degrees hot, but so thin that it is about a "
		+ "million times fainter than the surface. Without special telescopes (coronagraphs) "
		+ "it can only be seen during a total eclipse, as a pearly glow around the Moon. Its "
		+ "name means \"crown\"."],
	"coronal_hole": ["What is a coronal hole?",
		"An area where the magnetic field does not loop back but reaches out into space. Gas "
		+ "escapes along it as the fast solar wind (about 750 km/s; it reaches Earth in two to "
		+ "three days). With little hot gas left, the area looks dark."],
	"flare": ["What is a flare?",
		"A sudden release of magnetic energy that heats gas to tens of millions of degrees "
		+ "within minutes. Flares are classed by their X-ray brightness: A, B, C, M and X, "
		+ "each class ten times stronger than the one before."],
	"sunspot": ["What is a sunspot?",
		"A spot where a strong magnetic field blocks the heat flowing up from inside, so it is "
		+ "cooler (about 4 000 °C) and looks dark. Sunspots can be larger than Earth, and their "
		+ "field is several thousand times stronger than Earth's. (This map is smoothed, so it "
		+ "shows weaker values.)"],
	"magnetogram": ["How is the magnetic field measured?",
		"A magnetic field slightly splits the colours (spectral lines) of the light the gas "
		+ "gives off. Telescopes measure that splitting at every point of the visible side. "
		+ "The Sun turns once in about 27 days, so a map of the whole Sun is put together from "
		+ "several weeks of observations."],
	"views": ["Why does each view look so different?",
		"Each one shows gas of a different temperature, at a different height. A hotter gas "
		+ "makes its atoms lose more electrons, and each kind of atom then gives off light at "
		+ "its own wavelengths. A telescope tuned to one wavelength sees only that gas."],
}

## Toggles and overlays: [title, one-line explanation].
const FEATURES := {
	"field_lines": ["Magnetic field lines",
		"Calculated from the magnetic map with a simple model of the corona (PFSS), which assumes "
		+ "no electric currents flow there."],
	"closed": ["Loops", "Field lines that leave the Sun and come back to it."],
	"open": ["Open field", "Field lines that reach out into space. The solar wind flows along them."],
	"current_sheet": ["Current sheet",
		"Where the Sun's magnetic field changes direction. In reality it reaches far beyond Earth's orbit."],
	"clouds": ["Glowing atmosphere",
		"The hot gas above the surface, as an ultraviolet telescope sees it: the light of every "
		+ "bit of gas along the line of sight adds up. Built from the 171 Å image, it rises "
		+ "higher above bright active regions and stands off the edge of the Sun. How high it "
		+ "reaches is chosen for the look."],
	"corona": ["Glow around the Sun",
		"A picture of the faint outer corona, drawn from the magnetic model, not from images: "
		+ "brighter above loops, darker above coronal holes. The real one can be seen only during "
		+ "a total eclipse or with a coronagraph."],
	"animate": ["Motion",
		"Light pulses run along the field lines from + to − and the surface flickers. This is decoration, not measured motion."],
	"earth": ["Direction to Earth", "We see the Sun from this side. Earth is 215 solar radii away."],
	"planets": ["Planets",
		"The eight planets in the directions where they really were on this date, with their orbits. "
		+ "Distances and sizes are not to scale: true to scale, Earth would be a grain a few "
		+ "millimetres wide 64 m away, and Neptune 2 km away. Each label gives the true distance "
		+ "in light travel time."],
	"sky_names": ["Names in the sky",
		"Labels for the centre of our galaxy, the Milky Way, and for the nearest large galaxies. "
		+ "The stars and the Milky Way behind the Sun are where they really are on the sky."],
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

## Settings: the two night skies.
const SKY_CHOICE := ("Star map: a real map of the sky from ESA's Gaia and other surveys "
	+ "(NASA/Goddard Space Flight Center Scientific Visualization Studio). Simple: drawn by "
	+ "the graphics card from a few rules, needs no texture memory.")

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
	return LAYERS.get(key, {"title": key, "subtitle": "", "text": "", "look_for": "", "terms": [],
		"source": "", "legend": ["low", "high"]})


## Events within `window_days` of a unix time.
static func events_near(unix_time: float, window_days := 1.0) -> Array:
	var out := []
	for e in EVENTS:
		var t := Time.get_unix_time_from_datetime_string(e["time"])
		if absf(t - unix_time) <= window_days * 86400.0:
			out.append(e)
	return out
