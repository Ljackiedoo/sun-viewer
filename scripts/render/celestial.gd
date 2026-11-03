extends Node3D
## The sky's frame around the Sun: the planets, their orbits, and names for
## a few things in the night sky. SunSystem turns this node so that its local
## axes are ICRS (x towards right ascension 0h, z towards the north celestial
## pole) and the sky shader uses the same rotation, so stars, planets and the
## Sun agree. Local unit: R_sun (it inherits SunSystem's scale).
##
## Directions are real (Ephemeris, for the snapshot's date). Distances and
## sizes are not: Neptune is 6 500 solar radii from the Sun and Earth would be
## a grain a few millimetres wide 64 m away in this room. Distances are
## squeezed logarithmically (each doubling of the distance adds the same few
## solar radii) and planets are drawn far larger, big ones still bigger.

const Ephemeris := preload("res://scripts/render/ephemeris.gd")
const PLANET_SHADER := preload("res://shaders/planet.gdshader")
const RING_SHADER := preload("res://shaders/planet_ring.gdshader")
const ORBIT_SHADER := preload("res://shaders/orbit.gdshader")
const R_JUPITER_KM := 69911.0
const LIGHT_MINUTES_PER_AU := 8.3168
const SKY_LABEL_DISTANCE := 600.0           ## R_sun: far enough to look like part of the sky

## name: [radius (km), colours a and b, look (planet.gdshader: 0 rocky, 1 banded, 2 Earth),
## number of bands, rotation pole (RA, Dec in degrees, IAU)]
const PLANETS := {
	"Mercury": [2439.7, Color(0.55, 0.53, 0.5), Color(0.36, 0.34, 0.32), 0, 0.0, Vector2(281.01, 61.41)],
	"Venus": [6051.8, Color(0.93, 0.86, 0.68), Color(0.84, 0.74, 0.55), 1, 2.0, Vector2(272.76, 67.16)],
	"Earth": [6371.0, Color(0.10, 0.25, 0.60), Color(0.30, 0.42, 0.22), 2, 0.0, Vector2(0.0, 90.0)],
	"Mars": [3389.5, Color(0.80, 0.44, 0.26), Color(0.50, 0.27, 0.17), 0, 0.0, Vector2(317.68, 52.89)],
	"Jupiter": [69911.0, Color(0.90, 0.84, 0.74), Color(0.68, 0.50, 0.36), 1, 9.0, Vector2(268.06, 64.50)],
	"Saturn": [58232.0, Color(0.93, 0.86, 0.67), Color(0.78, 0.68, 0.48), 1, 6.0, Vector2(40.59, 83.54)],
	"Uranus": [25362.0, Color(0.70, 0.88, 0.92), Color(0.60, 0.80, 0.86), 1, 3.0, Vector2(257.31, -15.18)],
	"Neptune": [24622.0, Color(0.33, 0.50, 0.92), Color(0.24, 0.37, 0.78), 1, 4.0, Vector2(299.36, 43.46)],
}

## [name, distance, RA, Dec (degrees)]
const SKY_NAMES := [
	["Centre of the Milky Way", "26 000 light years", 266.405, -28.936],
	["Andromeda Galaxy", "2.5 million light years", 10.685, 41.269],
	["Triangulum Galaxy", "2.7 million light years", 23.462, 30.660],
	["Large Magellanic Cloud", "160 000 light years", 80.894, -69.756],
	["Small Magellanic Cloud", "200 000 light years", 13.187, -72.829],
]

var planets: Node3D
var sky_names: Node3D
var _bodies := {}                           # name -> {node, material, label}
var _orbits: MeshInstance3D
var _orbit_time := INF
var time := INF                            ## unix time the planets are shown at


## Builds everything. `metres_per_rsun` sizes the labels.
func setup(metres_per_rsun: float) -> void:
	planets = Node3D.new()
	planets.name = "Planets"
	add_child(planets)
	for p in PLANETS:
		_add_planet(p, metres_per_rsun)
	var orbit_mat := ShaderMaterial.new()
	orbit_mat.shader = ORBIT_SHADER
	_orbits = MeshInstance3D.new()
	_orbits.name = "Orbits"
	_orbits.material_override = orbit_mat
	_orbits.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	planets.add_child(_orbits)
	sky_names = Node3D.new()
	sky_names.name = "SkyNames"
	add_child(sky_names)
	for n in SKY_NAMES:
		var l := _label("%s\n%s" % [n[0], n[1]], metres_per_rsun, Color(0.75, 0.8, 1.0, 0.75))
		l.position = Ephemeris.radec(n[2], n[3]) * SKY_LABEL_DISTANCE
		sky_names.add_child(l)


## Distance from the Sun in the room (R_sun) for a real distance in AU:
## Mercury ~5, Earth ~8.7, Neptune ~21.5.
static func room_distance(au: float) -> float:
	return 3.5 + 2.6 * log(au / 0.25) / log(2.0)


## Radius in the room (R_sun): Jupiter 0.22, Earth 0.085, Mercury 0.057.
static func room_radius(km: float) -> float:
	return 0.22 * pow(km / R_JUPITER_KM, 0.4)


## Real position (ICRS, AU) -> position in the room: same direction, squeezed distance.
static func room_position(icrs_au: Vector3) -> Vector3:
	var au := icrs_au.length()
	return icrs_au / au * room_distance(au)


## Moves the planets to where they are at `unix_time`.
func set_time(unix_time: float) -> void:
	if unix_time == time:
		return
	time = unix_time
	for p in _bodies:
		var b: Dictionary = _bodies[p]
		var real := Ephemeris.planet_icrs(p, unix_time)
		var node: Node3D = b["node"]
		node.position = room_position(real)
		# The Sun as seen from the planet, in the planet's own coordinates: the
		# shader lights the planet from there.
		var sun_local := node.transform.affine_inverse() * Vector3.ZERO
		for m in b["materials"]:
			m.set_shader_parameter("sun_local", sun_local)
		var label: Label3D = b["label"]
		label.position = node.position
		var minutes := real.length() * LIGHT_MINUTES_PER_AU
		label.text = "%s\n%s" % [p, ("%d light-minutes" % roundi(minutes)) if minutes < 90.0
			else ("%.1f light-hours" % (minutes / 60.0))]
	# Orbits change slowly (their shape over centuries): redraw now and then.
	if absf(unix_time - _orbit_time) > 365.0 * 86400.0:
		_orbit_time = unix_time
		var lines: Array[PackedVector3Array] = []
		for p in PLANETS:
			var pts := Ephemeris.orbit_icrs(p, unix_time, 256)
			for i in pts.size():
				pts[i] = room_position(pts[i])
			lines.append(pts)
		_orbits.mesh = FieldLineMesh.build_simple(lines, Color(0.55, 0.65, 0.9, 0.2))


func _add_planet(p: String, metres_per_rsun: float) -> void:
	var info: Array = PLANETS[p]
	var r := room_radius(info[0])
	var node := MeshInstance3D.new()
	node.name = p
	var sphere := SphereMesh.new()
	sphere.radius = r
	sphere.height = 2.0 * r
	node.mesh = sphere
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# SphereMesh's poles are on its y axis: point that along the planet's rotation pole.
	var pole := Ephemeris.radec(info[5].x, info[5].y)
	var x := pole.cross(Vector3(0, 0, 1) if absf(pole.z) < 0.9 else Vector3(1, 0, 0)).normalized()
	node.basis = Basis(x, pole, x.cross(pole))
	var mat := ShaderMaterial.new()
	mat.shader = PLANET_SHADER
	mat.set_shader_parameter("color_a", info[1])
	mat.set_shader_parameter("color_b", info[2])
	mat.set_shader_parameter("look", info[3])
	mat.set_shader_parameter("bands", info[4])
	mat.set_shader_parameter("seed", float(_bodies.size()) * 17.3)
	node.material_override = mat
	planets.add_child(node)
	var materials := [mat]
	if p == "Saturn":
		var ring := MeshInstance3D.new()
		ring.name = "Rings"
		var plane := PlaneMesh.new()            # in the planet's equator (its xz plane)
		plane.size = Vector2.ONE * 2.0 * r * 2.3
		ring.mesh = plane
		ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var ring_mat := ShaderMaterial.new()
		ring_mat.shader = RING_SHADER
		ring_mat.set_shader_parameter("planet_radius", r)
		ring.material_override = ring_mat
		node.add_child(ring)
		materials.append(ring_mat)
	var label := _label(p, metres_per_rsun, Color(0.85, 0.88, 1.0, 0.8))
	label.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	label.offset = Vector2(0, 14)                               # just above the planet
	planets.add_child(label)
	_bodies[p] = {"node": node, "materials": materials, "label": label}


## A name that faces the viewer and keeps its size on screen at any distance
## (fixed_size: as if it were 1 m away).
func _label(text: String, metres_per_rsun: float, color: Color) -> Label3D:
	var l := Label3D.new()
	l.text = text
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.fixed_size = true
	l.pixel_size = 0.0007 / metres_per_rsun
	l.font_size = 30
	l.outline_size = 6
	l.modulate = color
	return l
