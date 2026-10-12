class_name ControlPanel
extends PanelContainer
## The viewer's control panel. Built in code so the same panel works as a 2-D
## overlay (desktop) and inside a SubViewport on a quad (VR).
##
## Deliberately avoids popups (OptionButton, SpinBox arrows, tooltips): they are
## awkward with a laser pointer. Choices are button rows, numbers are steppers.

const PANEL_SIZE := Vector2i(780, 1040)
const FONT_SIZE := 22

var app: SunViewerApp

var _layer_row: HBoxContainer
var _timeline: HSlider
var _time_label: Label
var _snapshot_list: ItemList
var _play_button: Button
var _readout: Label
var _progress: ProgressBar
var _status: Label
var _log: RichTextLabel
var _build_button: Button
var _date := {}             # stepper name -> Stepper
var _updating := false      # guards against feedback loops when syncing widgets
var _date_initialised := false


func setup(app_: SunViewerApp) -> void:
	app = app_
	custom_minimum_size = PANEL_SIZE
	size = PANEL_SIZE
	theme = _make_theme()
	_build()
	app.current_changed.connect(_on_current_changed)
	app.playing_changed.connect(func(p): _play_button.text = "❚❚ Pause" if p else "▶ Play")
	app.hover_changed.connect(func(t): _readout.text = t if not t.is_empty() else "Point at the Sun to read values.")
	app.library.library_changed.connect(_refresh_snapshot_list)
	app.sun.snapshot_shown.connect(_on_snapshot_shown)
	app.runner.started.connect(func(): _set_building(true))
	app.runner.finished.connect(_on_build_finished)
	app.runner.progress.connect(_on_build_progress)
	app.runner.log_line.connect(func(t): _log.append_text(t + "\n"))
	_refresh_snapshot_list()


# ------------------------------------------------------------------ layout

func _build() -> void:
	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 10)
	add_child(root)

	var title := Label.new()
	title.text = "☉  Sun Viewer: PFSS explorer"
	title.add_theme_font_size_override("font_size", 30)
	root.add_child(title)

	var tabs := TabContainer.new()
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(tabs)
	tabs.add_child(_build_view_tab())
	tabs.add_child(_build_lines_tab())
	tabs.add_child(_build_time_tab())
	tabs.add_child(_build_data_tab())

	_readout = Label.new()
	_readout.custom_minimum_size.y = 100
	_readout.text = "Point at the Sun to read values."
	_readout.add_theme_color_override("font_color", Color(0.75, 0.9, 1.0))
	root.add_child(_readout)


func _build_view_tab() -> Control:
	var box := _tab("View")
	_section(box, "Surface layer")
	_layer_row = HBoxContainer.new()
	box.add_child(_layer_row)

	_section(box, "Overlays")
	_check(box, "Show data age (EUV far side is older)", app.sun.show_age, func(on): app.sun.show_age = on)
	_check(box, "Carrington grid + rotation axis", app.sun.graticule, app.sun.set_graticule)
	_check(box, "Direction to Earth", app.sun.earth_marker.visible, app.sun.set_earth_marker)

	_section(box, "Source surface (r = rss)")
	var ss_on := _check(box, "Show source surface", app.sun.source_surface.visible, Callable())
	var hcs := _check(box, "Only the current sheet (Br = 0 line)", app.sun.source_hcs_only, Callable())
	var opacity := _slider(box, "Opacity", 0.0, 1.0, app.sun.source_opacity, 0.01, Callable())
	var apply_ss := func() -> void:
		app.sun.set_source_surface(ss_on.button_pressed, opacity.value, hcs.button_pressed)
	ss_on.toggled.connect(apply_ss.unbind(1))
	hcs.toggled.connect(apply_ss.unbind(1))
	opacity.value_changed.connect(apply_ss.unbind(1))

	_section(box, "Placement")
	var row := HBoxContainer.new()
	box.add_child(row)
	_button(row, "Reset Sun position", app.reset_sun)
	var hint := Label.new()
	hint.text = "VR: grip = grab / rotate, both grips = scale.\nDesktop: right-drag orbit, wheel zoom, middle-drag pan."
	hint.add_theme_color_override("font_color", Color(0.7, 0.7, 0.7))
	box.add_child(hint)
	return box.get_parent()


func _build_lines_tab() -> Control:
	var box := _tab("Field lines")
	var opt := app.sun.line_options

	_section(box, "Show")
	_check(box, "PFSS field lines", app.sun.field_lines.visible, func(on): app.sun.field_lines.visible = on)
	var grid := GridContainer.new()
	grid.columns = 3
	box.add_child(grid)
	_check(grid, "Closed", true, _option_setter("show_closed"))
	_check(grid, "Open (+)", true, _option_setter("show_open_positive"))
	_check(grid, "Open (−)", true, _option_setter("show_open_negative"))

	_section(box, "Seeded from")
	var grid2 := GridContainer.new()
	grid2.columns = 3
	box.add_child(grid2)
	var names := ["Uniform", "Flux-weighted", "Source surface"]
	for k in 3:
		_check(grid2, names[k], true, func(on: bool) -> void:
			opt.show_seed_kinds[k] = on
			app.sun.rebuild_field_lines())

	_slider(box, "Density", 0.05, 1.0, opt.density, 0.05, _option_setter("density"))

	_section(box, "Colour by")
	_choice(box, ["Polarity", "|B|", "Seed type"], 0, _option_setter("color_mode"))
	var legend := Label.new()
	legend.text = "white: closed    red: open, Br > 0    blue: open, Br < 0"
	legend.add_theme_color_override("font_color", Color(0.75, 0.75, 0.75))
	box.add_child(legend)

	_section(box, "Your field lines")
	var how := Label.new()
	how.text = "Point at the Sun and pull the trigger (desktop: left-click)\nto trace a field line from that spot. They follow the\nsame footpoint when you step through time."
	box.add_child(how)
	_button(box, "Clear my field lines", app.sun.clear_seeds)
	return box.get_parent()


func _build_time_tab() -> Control:
	var box := _tab("Time")
	_time_label = Label.new()
	_time_label.custom_minimum_size.y = 130
	box.add_child(_time_label)

	_timeline = HSlider.new()
	_timeline.step = 1
	_timeline.custom_minimum_size.y = 40
	_timeline.value_changed.connect(func(v): if not _updating: app.select_snapshot(int(v)))
	box.add_child(_timeline)

	var row := HBoxContainer.new()
	box.add_child(row)
	_button(row, "|◀", func(): app.select_snapshot(0))
	_button(row, "◀", func(): app.step(-1))
	_play_button = _button(row, "▶ Play", func(): app.set_playing(not app.playing))
	_button(row, "▶", func(): app.step(1))
	_button(row, "▶|", func(): app.select_snapshot(app.library.snapshots.size() - 1))
	_slider(box, "Seconds per step", 0.3, 5.0, app.play_interval, 0.1, func(v): app.play_interval = v)

	_section(box, "Available snapshots")
	_snapshot_list = ItemList.new()
	_snapshot_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_snapshot_list.custom_minimum_size.y = 300
	_snapshot_list.item_selected.connect(func(i): if not _updating: app.select_snapshot(i))
	box.add_child(_snapshot_list)
	return box.get_parent()


func _build_data_tab() -> Control:
	var box := _tab("Get data")
	var info := Label.new()
	info.text = "Downloads a GONG synoptic magnetogram and SDO/AIA images,\nsolves the PFSS model and traces field lines (Python).\nFirst snapshot ≈ 40 images ≈ 40 MB; later days reuse the cache."
	info.add_theme_color_override("font_color", Color(0.75, 0.75, 0.75))
	box.add_child(info)

	_section(box, "Start (UTC)")
	_date["year"] = _stepper(box, "Year", 2010, 2030, 2017)
	_date["month"] = _stepper(box, "Month", 1, 12, 9)
	_date["day"] = _stepper(box, "Day", 1, 31, 6)
	_date["hour"] = _stepper(box, "Hour", 0, 23, 0)
	_section(box, "Series")
	_date["count"] = _stepper(box, "Snapshots", 1, 60, 1)
	_date["step"] = _stepper(box, "Step (hours)", 1, 240, 24)
	var quick := _check(box, "Quick mode (fewer lines, faster)", false, Callable())

	var row := HBoxContainer.new()
	box.add_child(row)
	_build_button = _button(row, "Download && build", func(): _start_build(quick.button_pressed))
	_button(row, "Cancel", app.runner.cancel)
	_progress = ProgressBar.new()
	_progress.max_value = 1.0
	_progress.custom_minimum_size.y = 30
	box.add_child(_progress)
	_status = Label.new()
	box.add_child(_status)
	_log = RichTextLabel.new()
	_log.scroll_following = true
	_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_log.custom_minimum_size.y = 180
	_log.add_theme_font_size_override("normal_font_size", 15)
	box.add_child(_log)
	return box.get_parent()


# ------------------------------------------------------------------ behaviour

func _on_current_changed(index: int) -> void:
	_updating = true
	var n := app.library.snapshots.size()
	_timeline.max_value = maxi(n - 1, 0)
	_timeline.editable = n > 1
	_timeline.value = index
	if index >= 0 and index < _snapshot_list.item_count:
		_snapshot_list.select(index)
	var s := app.current_snapshot()
	_time_label.text = s.summary() if s != null else "No snapshot loaded."
	if s != null and not s.is_loaded:
		_time_label.text += "\n(loading…)"
	_updating = false


func _on_snapshot_shown(s: Snapshot) -> void:
	_time_label.text = s.summary()
	# Rebuild the layer buttons (the set of layers can differ between snapshots).
	for c in _layer_row.get_children():
		c.queue_free()
	var group := ButtonGroup.new()
	for entry in app.sun.surface_layers():
		var key: String = entry[0]
		var b := _button(_layer_row, entry[1], func(): app.sun.set_surface_layer(key))
		b.toggle_mode = true
		b.button_group = group
		b.button_pressed = key == app.sun.surface_layer
	# Default the download date to the first snapshot viewed (only once, so
	# playback doesn't overwrite what the user is typing).
	if not _date_initialised:
		_date_initialised = true
		var dt := Time.get_datetime_dict_from_unix_time(int(s.unix_time))
		for k in ["year", "month", "day", "hour"]:
			_date[k].set_value(dt[k])


func _refresh_snapshot_list() -> void:
	_updating = true
	_snapshot_list.clear()
	for s in app.library.snapshots:
		_snapshot_list.add_item(s.label() + ("   (downloaded)" if s.dir.begins_with("user://") else ""))
	_updating = false
	_on_current_changed(app.current_index)


func _start_build(quick: bool) -> void:
	var d := {"year": _date["year"].value, "month": _date["month"].value,
			"day": _date["day"].value, "hour": _date["hour"].value, "minute": 0, "second": 0}
	# Normalise impossible dates such as 31 February.
	var t := Time.get_unix_time_from_datetime_dict(d)
	var start := Time.get_datetime_string_from_unix_time(t).substr(0, 16)
	_log.clear()
	app.runner.build(start, _date["count"].value, _date["step"].value, quick)


func _set_building(on: bool) -> void:
	_build_button.disabled = on
	if on:
		_progress.value = 0.0
		_status.text = "Starting Python…"


func _on_build_progress(f: float, msg: String) -> void:
	_progress.value = f
	_status.text = msg


func _on_build_finished(ok: bool) -> void:
	_set_building(false)
	_status.text = "Done: new snapshots are in the Time tab." if ok else "Finished with errors, see log."


# ------------------------------------------------------------------ widget helpers

## Callable that sets a field-line option and rebuilds the line mesh.
func _option_setter(property: String) -> Callable:
	return func(v) -> void:
		app.sun.line_options.set(property, v)
		app.sun.rebuild_field_lines()


func _tab(tab_name: String) -> VBoxContainer:
	var scroll := ScrollContainer.new()
	scroll.name = tab_name
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 8)
	scroll.add_child(box)
	return box


func _section(parent: Control, text: String) -> void:
	var l := Label.new()
	l.text = text
	l.add_theme_color_override("font_color", Color(1.0, 0.8, 0.4))
	parent.add_child(l)


func _button(parent: Control, text: String, on_press: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(70, 48)
	if on_press.is_valid():
		b.pressed.connect(on_press)
	parent.add_child(b)
	return b


func _check(parent: Control, text: String, on: bool, on_toggle: Callable) -> CheckButton:
	var c := CheckButton.new()
	c.text = text
	c.button_pressed = on
	if on_toggle.is_valid():
		c.toggled.connect(on_toggle)
	parent.add_child(c)
	return c


func _slider(parent: Control, text: String, lo: float, hi: float, value: float, step: float, on_change: Callable) -> HSlider:
	var row := HBoxContainer.new()
	parent.add_child(row)
	var l := Label.new()
	l.text = text
	l.custom_minimum_size.x = 220
	row.add_child(l)
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.value = value
	s.custom_minimum_size.y = 40
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if on_change.is_valid():
		s.value_changed.connect(on_change)
	row.add_child(s)
	return s


func _choice(parent: Control, labels: Array, selected: int, on_select: Callable) -> void:
	var row := HBoxContainer.new()
	parent.add_child(row)
	var group := ButtonGroup.new()
	for i in labels.size():
		var b := _button(row, labels[i], func(): on_select.call(i))
		b.toggle_mode = true
		b.button_group = group
		b.button_pressed = i == selected


func _stepper(parent: Control, text: String, lo: int, hi: int, value: int) -> Stepper:
	var s := Stepper.new(text, lo, hi, value)
	parent.add_child(s)
	return s


func _make_theme() -> Theme:
	var t := Theme.new()
	t.default_font_size = FONT_SIZE
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0.07, 0.08, 0.11, 0.96)
	bg.set_corner_radius_all(14)
	bg.set_content_margin_all(18)
	t.set_stylebox("panel", "PanelContainer", bg)
	return t


## Integer field with big −/+ buttons (usable with a VR laser pointer).
class Stepper extends HBoxContainer:
	var value: int
	var lo: int
	var hi: int
	var _label: Label

	func _init(text: String, lo_: int, hi_: int, v: int) -> void:
		lo = lo_
		hi = hi_
		var name_label := Label.new()
		name_label.text = text
		name_label.custom_minimum_size.x = 220
		add_child(name_label)
		for d in [-10, -1]:
			add_child(_make_button(d))
		_label = Label.new()
		_label.custom_minimum_size.x = 90
		_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		add_child(_label)
		for d in [1, 10]:
			add_child(_make_button(d))
		set_value(v)

	func set_value(v: int) -> void:
		value = clampi(v, lo, hi)
		_label.text = str(value)

	func _make_button(d: int) -> Button:
		var b := Button.new()
		b.text = ("%+d" % d) if absi(d) > 1 else ("+" if d > 0 else "−")
		b.custom_minimum_size = Vector2(60, 44)
		b.pressed.connect(func(): set_value(value + d))
		return b
