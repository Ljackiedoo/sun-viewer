extends SceneTree
## Compares the interactive GDScript tracer (FieldGrid, coarse grid + RK4)
## with the field lines traced by sunkit-magex in Python, and times the
## expensive per-snapshot steps.
##   godot --headless --path . -s tests/test_tracer.gd -- --snapshot=res://data/snapshots/20170906T0000

func _initialize() -> void:
	var dir := "res://data/snapshots/20170906T0000"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--snapshot="):
			dir = a.trim_prefix("--snapshot=")
	var s := Snapshot.from_dir(dir)
	var t0 := Time.get_ticks_msec()
	s.load_data()
	print("load_data: %d ms (%d lines, %d points)" % [Time.get_ticks_msec() - t0, s.lines.line_count(), s.lines.points.size()])
	t0 = Time.get_ticks_msec()
	RibbonMesh.mesh_from_arrays(RibbonMesh.build_arrays(s.lines, FieldLineMesh.Options.new(), s.grid))
	print("ribbon mesh build: %d ms" % (Time.get_ticks_msec() - t0))

	# Re-trace every 10th Python line from its midpoint and measure how far the
	# Godot line strays from the Python one (Hausdorff-style, one-sided).
	var deviations: Array[float] = []
	var lengths_ok := 0
	var tested := 0
	t0 = Time.get_ticks_msec()
	for l in range(0, s.lines.line_count(), 10):
		var a := s.lines.offsets[l]
		var b := s.lines.offsets[l + 1]
		if b - a < 10:
			continue
		var py := s.lines.points.slice(a, b)
		var gd := s.grid.trace(py[py.size() >> 1])
		tested += 1
		var worst := 0.0
		for p in gd:
			worst = maxf(worst, _distance_to_polyline(p, py))
		deviations.append(worst)
		# Same topology: both open or both closed.
		var gd_open := absf(gd[0].length() - gd[-1].length()) > 0.1
		if gd_open == (s.lines.polarity[l] != 0):
			lengths_ok += 1
	var per_line := float(Time.get_ticks_msec() - t0) / maxi(tested, 1)
	deviations.sort()
	print("traced %d lines, %.1f ms per line" % [tested, per_line])
	print("max deviation from Python line (R_sun): median %.4f, 90th pct %.4f" % [
			deviations[deviations.size() >> 1], deviations[int(deviations.size() * 0.9)]])
	print("open/closed agreement: %d / %d" % [lengths_ok, tested])
	quit()


static func _distance_to_polyline(p: Vector3, line: PackedVector3Array) -> float:
	var best := INF
	for i in line.size() - 1:
		var q := Geometry3D.get_closest_point_to_segment(p, line[i], line[i + 1])
		best = minf(best, p.distance_to(q))
	return best
