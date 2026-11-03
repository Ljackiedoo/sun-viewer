extends RefCounted
## Where the planets are, and how the celestial sky sits relative to the Sun,
## for any date from 1800 to 2050. Small, closed-form, no data files.
##
## Celestial coordinates here are ICRS (practically J2000 equatorial):
## x towards right ascension 0h, z towards the north celestial pole, unit AU.
##
## Planets: JPL "Approximate Positions of the Planets", Table 1 (Keplerian
## elements and their rates, valid 1800-2050; errors of arcminutes), from
## https://ssd.jpl.nasa.gov/planets/approx_pos.html. "Earth" is the Earth-Moon
## barycentre (at most 4 700 km from Earth).
##
## The Sun's orientation: IAU (Archinal et al. 2011, the definition behind
## Carrington coordinates): north pole at RA 286.13 deg, Dec 63.87 deg; the
## prime meridian has turned W = 84.176 deg + 14.1844 deg/day * d since J2000.

const J2000_JD := 2451545.0
const UNIX_EPOCH_JD := 2440587.5
const OBLIQUITY_DEG := 23.43928           # of the J2000 ecliptic
const SUN_POLE_RA_DEG := 286.13
const SUN_POLE_DEC_DEG := 63.87
const SUN_W0_DEG := 84.176
const SUN_W_RATE_DEG := 14.1844000        # per day
const LIGHT_SECONDS_PER_AU := 499.004784

## name: [a (au), e, I, L, long. perihelion, long. node (deg)] and their rates per Julian century.
const ELEMENTS := {
	"Mercury": [[0.38709927, 0.20563593, 7.00497902, 252.25032350, 77.45779628, 48.33076593],
		[0.00000037, 0.00001906, -0.00594749, 149472.67411175, 0.16047689, -0.12534081]],
	"Venus": [[0.72333566, 0.00677672, 3.39467605, 181.97909950, 131.60246718, 76.67984255],
		[0.00000390, -0.00004107, -0.00078890, 58517.81538729, 0.00268329, -0.27769418]],
	"Earth": [[1.00000261, 0.01671123, -0.00001531, 100.46457166, 102.93768193, 0.0],
		[0.00000562, -0.00004392, -0.01294668, 35999.37244981, 0.32327364, 0.0]],
	"Mars": [[1.52371034, 0.09339410, 1.84969142, -4.55343205, -23.94362959, 49.55953891],
		[0.00001847, 0.00007882, -0.00813131, 19140.30268499, 0.44441088, -0.29257343]],
	"Jupiter": [[5.20288700, 0.04838624, 1.30439695, 34.39644051, 14.72847983, 100.47390909],
		[-0.00011607, -0.00013253, -0.00183714, 3034.74612775, 0.21252668, 0.20469106]],
	"Saturn": [[9.53667594, 0.05386179, 2.48599187, 49.95424423, 92.59887831, 113.66242448],
		[-0.00125060, -0.00050991, 0.00193609, 1222.49362201, -0.41897216, -0.28867794]],
	"Uranus": [[19.18916464, 0.04725744, 0.77263783, 313.23810451, 170.95427630, 74.01692503],
		[-0.00196176, -0.00004397, -0.00242939, 428.48202785, 0.40805281, 0.04240589]],
	"Neptune": [[30.06992276, 0.00859048, 1.77004347, -55.12002969, 44.96476227, 131.78422574],
		[0.00026291, 0.00005105, 0.00035372, 218.45945325, -0.32241464, -0.00508664]],
}


static func days_since_j2000(unix_time: float) -> float:
	return unix_time / 86400.0 + UNIX_EPOCH_JD - J2000_JD


## Heliocentric position of a planet in ICRS, in AU.
static func planet_icrs(name: String, unix_time: float) -> Vector3:
	var el := _elements(name, days_since_j2000(unix_time) / 36525.0)
	var mean_anomaly := wrapf(el[3] - el[4], -180.0, 180.0)
	return _orbit_point(el, mean_anomaly)


## Points around a planet's orbit (ICRS, AU), for drawing it.
static func orbit_icrs(name: String, unix_time: float, n := 128) -> PackedVector3Array:
	var el := _elements(name, days_since_j2000(unix_time) / 36525.0)
	var out := PackedVector3Array()
	for k in n + 1:
		out.append(_orbit_point(el, -180.0 + 360.0 * k / n))
	return out


## Rotation taking ICRS directions to Carrington coordinates (x: Carrington
## longitude 0 on the equator, z: the Sun's north pole) at `unix_time`.
static func icrs_to_carrington(unix_time: float) -> Basis:
	var ra := deg_to_rad(SUN_POLE_RA_DEG)
	var dec := deg_to_rad(SUN_POLE_DEC_DEG)
	var pole := Vector3(cos(dec) * cos(ra), cos(dec) * sin(ra), sin(dec))
	var node := Vector3(-sin(ra), cos(ra), 0.0)            # ascending node of the solar equator
	# Carrington longitudes are as seen from Earth: the light we see left the
	# Sun ~8.3 minutes earlier, when it had turned ~5 arcminutes less.
	var light_days := LIGHT_SECONDS_PER_AU * planet_icrs("Earth", unix_time).length() / 86400.0
	var w := deg_to_rad(SUN_W0_DEG + SUN_W_RATE_DEG * (days_since_j2000(unix_time) - light_days))
	var x := node * cos(w) + pole.cross(node) * sin(w)      # prime meridian
	var y := pole.cross(x)
	return Basis(x, y, pole).transposed()                  # rows x, y, pole: (v.x, v.y, v.pole)


## Unit vector for right ascension / declination in degrees (ICRS).
static func radec(ra_deg: float, dec_deg: float) -> Vector3:
	var ra := deg_to_rad(ra_deg)
	var dec := deg_to_rad(dec_deg)
	return Vector3(cos(dec) * cos(ra), cos(dec) * sin(ra), sin(dec))


static func _elements(name: String, centuries: float) -> Array:
	var base: Array = ELEMENTS[name][0]
	var rate: Array = ELEMENTS[name][1]
	var out := []
	for i in 6:
		out.append(base[i] + rate[i] * centuries)
	return out


## Position on the orbit for a mean anomaly (deg): Kepler's equation, then
## orbital plane -> J2000 ecliptic -> ICRS (equatorial).
static func _orbit_point(el: Array, mean_anomaly_deg: float) -> Vector3:
	var a: float = el[0]
	var e: float = el[1]
	var inc := deg_to_rad(el[2])
	var peri: float = el[4]
	var node := deg_to_rad(el[5])
	var omega := deg_to_rad(peri - el[5])                  # argument of perihelion
	var m := deg_to_rad(mean_anomaly_deg)
	var ecc := m + e * sin(m)                               # eccentric anomaly: Newton iteration
	for i in 8:
		var d := (m - (ecc - e * sin(ecc))) / (1.0 - e * cos(ecc))
		ecc += d
		if absf(d) < 1e-10:
			break
	var xp := a * (cos(ecc) - e)                            # in the orbital plane, x towards perihelion
	var yp := a * sqrt(1.0 - e * e) * sin(ecc)
	var co := cos(omega)
	var so := sin(omega)
	var cn := cos(node)
	var sn := sin(node)
	var ci := cos(inc)
	var si := sin(inc)
	var ecl := Vector3(
		(co * cn - so * sn * ci) * xp + (-so * cn - co * sn * ci) * yp,
		(co * sn + so * cn * ci) * xp + (-so * sn + co * cn * ci) * yp,
		(so * si) * xp + (co * si) * yp)
	var eps := deg_to_rad(OBLIQUITY_DEG)
	return Vector3(ecl.x, cos(eps) * ecl.y - sin(eps) * ecl.z, sin(eps) * ecl.y + cos(eps) * ecl.z)
