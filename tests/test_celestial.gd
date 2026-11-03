extends SceneTree
## Checks that the sky, the planets and the Sun's data agree. For every
## snapshot (shipped and in the user's library), Earth's position from the
## ephemeris, carried through ICRS -> Carrington -> the room exactly as the
## Celestial node does it, must point along +Z, where the Earth arrow points
## (SunSystem.orientation_for, from the snapshot's sub-Earth point L0, B0).
##   godot --headless --path . -s tests/test_celestial.gd
## Planet positions themselves were compared with astropy (JPL DE440):
## within 7 arcminutes for 2010-2024.

const Ephemeris := preload("res://scripts/render/ephemeris.gd")
const SEARCH_DIRS := ["res://data/snapshots", "user://snapshots"]
const LIMIT_DEG := 0.1

func _initialize() -> void:
	var worst := 0.0
	var count := 0
	for root in SEARCH_DIRS:
		var d := DirAccess.open(root)
		if d == null:
			continue
		for name in d.get_directories():
			var s := Snapshot.from_dir(root.path_join(name))
			if s == null:
				continue
			var earth := Ephemeris.planet_icrs("Earth", s.unix_time).normalized()
			var room := Basis(SunSystem.celestial_orientation_for(s)) * earth
			var err := rad_to_deg(room.angle_to(Vector3(0, 0, 1)))
			worst = maxf(worst, err)
			count += 1
			if err > LIMIT_DEG:
				print("  %s: Earth is %.3f deg off the Earth arrow" % [s.id, err])
	print("%d snapshots, largest angle between Earth and the Earth arrow: %.4f deg -> %s"
		% [count, worst, "OK" if count > 0 and worst <= LIMIT_DEG else "FAIL"])
	quit(0 if count > 0 and worst <= LIMIT_DEG else 1)
