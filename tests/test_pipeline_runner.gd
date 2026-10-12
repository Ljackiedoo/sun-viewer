extends SceneTree
## Headless check that Godot can drive the Python pipeline and load the result.
##   godot --headless --path . -s tests/test_pipeline_runner.gd -- --time=2017-09-07T00:00

func _initialize() -> void:
	var t := "2017-09-07T00:00"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--time="):
			t = a.trim_prefix("--time=")
	var r := PipelineRunner.new()
	root.add_child(r)
	r.progress.connect(func(f, m): print("progress %.2f %s" % [f, m]))
	r.log_line.connect(func(line): print("log: ", line))
	r.snapshot_built.connect(_check_snapshot)
	r.finished.connect(func(ok):
		print("finished: ", ok)
		quit(0 if ok else 1))
	r.build(t, 1, 24, true)


func _check_snapshot(dir: String) -> void:
	var s := Snapshot.from_dir(dir)
	assert(s != null, "manifest unreadable")
	s.load_data()
	assert(s.is_loaded, s.load_error)
	print("loaded %s: %d lines, layers %s, grid %dx%dx%d" % [s.id, s.lines.line_count(), s.layer_names(),
			s.grid.n_rho, s.grid.n_s, s.grid.n_phi])
	# A traced line from the strongest region must start/end on a boundary.
	var line := s.grid.trace(Vector3(cos(deg_to_rad(120)), sin(deg_to_rad(120)), -0.15).normalized() * 1.01)
	print("seed line: %d points, ends at r = %.3f and %.3f" % [line.size(), line[0].length(), line[-1].length()])
