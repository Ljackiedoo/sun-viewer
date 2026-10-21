class_name ControlPanel
extends PanelContainer
## The viewer's control panel. Built in code so the same panel works as a 2-D
## overlay (desktop) and inside a SubViewport on a quad (VR).
##
## Written for people who have never seen solar data: every choice says what
## it shows in plain words (texts in LayerInfo), a legend explains the colours,
## and the pointer read-out describes what is under it. Rarely needed controls
## sit in collapsed sections. Science style switches the read-out to numbers.
##
## Deliberately avoids popups (OptionButton, SpinBox arrows, tooltips): they are
## awkward with a laser pointer. Choices are button rows, numbers are steppers.

const PANEL_SIZE := Vector2i(720, 1120)
const ACCENT := Color(1.0, 0.68, 0.3)
const TEXT := Color(0.93, 0.93, 0.95)
const MUTED := Color(0.62, 0.64, 0.7)
const FONT := 19
const SMALL := 15
const EARTH_FIELD_G := 0.5        # Earth's surface field, for comparisons

var app: SunViewerApp

var _date_label: Label
var _time_label: Label
var _event_box: PanelContainer
var _event_label: Label
var _welcome: PanelContainer
var _mode_buttons: Array[Button] = []
var _quality_buttons: Array[Button] = []
var _cards_box: VBoxContainer
var _about_title: Label
var _about_text: Label
var _about_source: Label
var _legend_bar: TextureRect
var _legend_lo: Label
var _legend_hi: Label
var _legend_title: Label
var _readout: Label
var _timeline: HSlider
var _play_button: Button
var _speed_label: Label
var _corona_toggle: Control
var _science_box: VBoxContainer
var _snapshot_list: ItemList
var _progress: ProgressBar
var _status: Label
var _log: RichTextLabel
var _build_button: Button
var _date := {}
var _updating := false
var _date_initialised := false
var _layer_group := ButtonGroup.new()


func setup(app_: SunViewerApp) -> void:
	app = app_
	custom_minimum_size = PANEL_SIZE
	size = PANEL_SIZE
	theme = _make_theme()
	_build()
	app.current_changed.connect(_on_current_changed)
	app.playing_changed.connect(func(p): _play_button.text = "❚❚  Pause" if p else "▶  Play")
	app.hover_changed.connect(_on_hover)
	app.view_changed.connect(_sync_view)
	app.library.library_changed.connect(_refresh_snapshot_list)
	app.sun.snapshot_shown.connect(_on_snapshot_shown)
	app.sun.settings_changed.connect(_sync_view)
	app.runner.started.connect(func(): _set_building(true))
	app.runner.finished.connect(_on_build_finished)
	app.runner.progress.connect(_on_build_progress)
	app.runner.log_line.connect(func(t): _log.append_text(t + "\n"))
	_refresh_snapshot_list()
	_sync_view()
	_on_hover({})


# ================================================================== layout

func _build() -> void:
	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", 12)
	add_child(outer)

	# Header: title + style switch.
	var head := HBoxContainer.new()
	outer.add_child(head)
	var title := _label("☀  The Sun, up close", 30, TEXT)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title)
	var set_s := func(i: int) -> void:
		app.set_style(i as SunSystem.Style)
	_mode_buttons = _segmented(head, ["Explore", "Science"], set_s)

	# Date banner.
	var date_box := VBoxContainer.new()
	date_box.add_theme_constant_override("separation", 0)
	outer.add_child(date_box)
	_date_label = _label("", 26, ACCENT)
	date_box.add_child(_date_label)
	_time_label = _label("", SMALL, MUTED)
	date_box.add_child(_time_label)
	_event_box = _card(outer, Color(1.0, 0.55, 0.2, 0.14))
	_event_label = _label("", FONT, TEXT, true)
	_event_box.add_child(_event_label)
	_event_box.visible = false

	# Scrolling body.
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	outer.add_child(scroll)
	var body := VBoxContainer.new()
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 10)
	scroll.add_child(body)

	_build_welcome(body)
	_build_layers(_section(body, "What you see", true))
	_build_field(_section(body, "Magnetic field", true))
	_build_time(_section(body, "Time", true))
	_build_tools(_section(body, "More tools", false))
	_build_settings(_section(body, "Settings", false))
	_build_data(_section(body, "Get new data", false))

	# Fixed footer: legend + pointer read-out.
	outer.add_child(HSeparator.new())
	_build_legend(outer)
	_readout = _label("", FONT - 1, TEXT, true)
	_readout.custom_minimum_size.y = 118
	outer.add_child(_readout)


func _build_welcome(parent: Control) -> void:
	_welcome = _card(parent, Color(1, 1, 1, 0.05))
	var v := VBoxContainer.new()
	_welcome.add_child(v)
	v.add_child(_label("Welcome! This is our Sun, made from real telescope data.", FONT, TEXT, true))
	v.add_child(_label("• Point at the Sun to find out what you're looking at.\n"
		+ "• Grab it (grip / right mouse) to turn it around.\n"
		+ "• Press Play to watch it change day by day.", FONT - 1, MUTED, true))
	var ok := _button(v, "Got it", func(): _welcome.visible = false)
	ok.size_flags_horizontal = Control.SIZE_SHRINK_END


func _build_layers(box: VBoxContainer) -> void:
	_cards_box = VBoxContainer.new()
	_cards_box.add_theme_constant_override("separation", 6)
	box.add_child(_cards_box)
	var about := _card(box, Color(1, 1, 1, 0.04))
	var v := VBoxContainer.new()
	about.add_child(v)
	_about_title = _label("", FONT, ACCENT)
	v.add_child(_about_title)
	_about_text = _label("", FONT - 1, TEXT, true)
	v.add_child(_about_text)
	_about_source = _label("", SMALL, MUTED, true)
	v.add_child(_about_source)


func _build_field(box: VBoxContainer) -> void:
	var sun := app.sun
	var show_lines := func(on: bool) -> void:
		sun.field_lines.visible = on
		sun.field_lines_prev.visible = on and sun.field_lines_prev.mesh != null
	var show_open := func(on: bool) -> void:
		sun.line_options.show_open_positive = on
		sun.line_options.show_open_negative = on
		sun.rebuild_field_lines()
	_toggle(box, "field_lines", sun.field_lines.visible, show_lines)
	_toggle(box, "closed", sun.line_options.show_closed, _option_setter("show_closed"), true)
	_toggle(box, "open", sun.line_options.show_open_positive, show_open, true)
	_slider(box, "How many lines", 0.1, 1.0, sun.line_options.density, 0.05, _option_setter("density"))
	_toggle(box, "current_sheet", sun.show_current_sheet, sun.set_current_sheet)
	_corona_toggle = _toggle(box, "corona", sun.show_corona, sun.set_corona)
	_toggle(box, "animate", sun.animate, sun.set_animate)
	box.add_child(_label("Tip: point at the Sun and pull the trigger (or left-click) to draw "
		+ "the field line starting there.", SMALL, MUTED, true))


func _build_time(box: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	box.add_child(row)
	_button(row, "◀", func(): app.step(-1))
	_play_button = _button(row, "▶  Play", func(): app.set_playing(not app.playing))
	_play_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_button(row, "▶", func(): app.step(1))
	_timeline = HSlider.new()
	_timeline.step = 1
	_timeline.custom_minimum_size.y = 40
	_timeline.value_changed.connect(func(v): if not _updating: app.select_snapshot(int(v)))
	box.add_child(_timeline)
	_speed_label = _label("", SMALL, MUTED)
	var set_speed := func(v: float) -> void:
		app.play_interval = v
		_update_speed_label()
	_slider(box, "Seconds per day", 0.6, 5.0, app.play_interval, 0.1, set_speed)
	box.add_child(_speed_label)
	_update_speed_label()


func _build_tools(box: VBoxContainer) -> void:
	var sun := app.sun
	_toggle(box, "earth", sun.earth_marker.visible, sun.set_earth_marker)
	_toggle(box, "grid", sun.graticule, sun.set_graticule)
	_toggle(box, "age", sun.show_age, func(on): sun.show_age = on)
	_toggle(box, "synthetic", sun.show_synthetic, sun.set_show_synthetic)
	var show_ss := func(on: bool) -> void:
		sun.set_source_surface(on, sun.source_opacity, sun.source_hcs_only)
	_toggle(box, "source_surface", sun.source_surface.visible, show_ss)
	var row := HBoxContainer.new()
	box.add_child(row)
	_button(row, "Clear my field lines", sun.clear_seeds)
	_button(row, "Reset position", app.reset_sun)


func _build_settings(box: VBoxContainer) -> void:
	box.add_child(_label("Graphics quality", FONT, TEXT))
	var set_q := func(i: int) -> void:
		app.set_quality(i as SunSystem.Quality)
	_quality_buttons = _segmented(box, ["Powerful", "Performance"], set_q)
	box.add_child(_label("Performance: fewer field lines, no relief or bloom; for standalone "
		+ "headsets and laptops.", SMALL, MUTED, true))
	_science_box = VBoxContainer.new()
	box.add_child(_science_box)
	_science_box.add_child(_label("Colour field lines by (Science style)", FONT, TEXT))
	_segmented(_science_box, ["Polarity", "|B|", "Seed type"], _option_setter("color_mode"))
	_science_box.add_child(_label("white: closed · red: open, outwards · blue: open, inwards",
		SMALL, MUTED, true))
	var grid := GridContainer.new()
	grid.columns = 3
	_science_box.add_child(grid)
	var names := ["Uniform seeds", "Flux-weighted", "Source surface"]
	for k in 3:
		var c := CheckButton.new()
		c.text = names[k]
		c.button_pressed = true
		c.toggled.connect(func(on: bool) -> void:
			app.sun.line_options.show_seed_kinds[k] = on
			app.sun.rebuild_field_lines())
		grid.add_child(c)
	box.add_child(_label("Snapshots", FONT, TEXT))
	_snapshot_list = ItemList.new()
	_snapshot_list.custom_minimum_size.y = 200
	_snapshot_list.item_selected.connect(func(i): if not _updating: app.select_snapshot(i))
	box.add_child(_snapshot_list)


func _build_data(box: VBoxContainer) -> void:
	box.add_child(_label("Downloads a magnetic map (NSO/GONG) and SDO images for any date "
		+ "since 2010, computes the field and adds the days to the timeline. Takes about "
		+ "a minute per day.", SMALL, MUTED, true))
	_date["year"] = _stepper(box, "Year", 2010, 2030, 2017)
	_date["month"] = _stepper(box, "Month", 1, 12, 9)
	_date["day"] = _stepper(box, "Day", 1, 31, 6)
	_date["hour"] = _stepper(box, "Hour (UTC)", 0, 23, 0)
	_date["count"] = _stepper(box, "Days", 1, 60, 1)
	_date["step"] = _stepper(box, "Hours apart", 1, 240, 24)
	var quick := CheckButton.new()
	quick.text = "Quick (fewer lines)"
	box.add_child(quick)
	var row := HBoxContainer.new()
	box.add_child(row)
	_build_button = _button(row, "Download && build", func(): _start_build(quick.button_pressed))
	_button(row, "Cancel", app.runner.cancel)
	_progress = ProgressBar.new()
	_progress.max_value = 1.0
	_progress.custom_minimum_size.y = 26
	box.add_child(_progress)
	_status = _label("", SMALL, MUTED, true)
	box.add_child(_status)
	_log = RichTextLabel.new()
	_log.scroll_following = true
	_log.custom_minimum_size.y = 150
	_log.add_theme_font_size_override("normal_font_size", 13)
	box.add_child(_log)


func _build_legend(parent: Control) -> void:
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 2)
	parent.add_child(v)
	_legend_title = _label("", SMALL, MUTED)
	v.add_child(_legend_title)
	_legend_bar = TextureRect.new()
	_legend_bar.custom_minimum_size = Vector2(0, 16)
	_legend_bar.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_legend_bar.stretch_mode = TextureRect.STRETCH_SCALE
	v.add_child(_legend_bar)
	var ends := HBoxContainer.new()
	v.add_child(ends)
	_legend_lo = _label("", SMALL, MUTED)
	_legend_lo.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ends.add_child(_legend_lo)
	_legend_hi = _label("", SMALL, MUTED)
	ends.add_child(_legend_hi)


# ================================================================== behaviour

func _on_snapshot_shown(s: Snapshot) -> void:
	_rebuild_cards()
	_update_date(s)
	if not _date_initialised:
		_date_initialised = true
		var dt := Time.get_datetime_dict_from_unix_time(int(s.unix_time))
		for k in ["year", "month", "day", "hour"]:
			_date[k].set_value(dt[k])


func _rebuild_cards() -> void:
	for c in _cards_box.get_children():
		c.queue_free()
	for key in app.sun.surface_layers():
		_layer_card(key)
	_update_about()


func _layer_card(key: String) -> void:
	var info := LayerInfo.layer(key)
	var b := Button.new()
	b.toggle_mode = true
	b.button_group = _layer_group
	b.button_pressed = key == app.sun.surface_layer
	b.custom_minimum_size = Vector2(0, 66)
	var choose := func() -> void:
		app.sun.set_surface_layer(key)
		_update_about()
	b.pressed.connect(choose)
	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	row.offset_left = 10
	row.offset_right = -10
	row.add_theme_constant_override("separation", 14)
	b.add_child(row)
	var sw := TextureRect.new()
	sw.texture = app.sun.palette_texture(key)
	sw.custom_minimum_size = Vector2(60, 0)
	sw.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	sw.stretch_mode = TextureRect.STRETCH_SCALE
	sw.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var pad := MarginContainer.new()
	pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for side in ["top", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, 16)
	pad.add_child(sw)
	row.add_child(pad)
	var col := VBoxContainer.new()
	col.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.alignment = BoxContainer.ALIGNMENT_CENTER
	col.add_theme_constant_override("separation", 0)
	row.add_child(col)
	var t := _label(info["title"], FONT + 1, TEXT)
	t.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(t)
	var st := _label(info["subtitle"], SMALL, MUTED)
	st.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(st)
	_cards_box.add_child(b)


func _update_about() -> void:
	var key := app.sun.surface_layer
	var info := LayerInfo.layer(key)
	_about_title.text = "About this view: " + info["title"]
	_about_text.text = info["text"]
	_about_source.text = "Data: " + info["source"]
	_legend_title.text = info["title"] + "  (colour scale)"
	_legend_bar.texture = app.sun.palette_texture(key)
	_legend_lo.text = info["legend"][0]
	_legend_hi.text = info["legend"][1]


func _update_date(s: Snapshot) -> void:
	var dt := Time.get_datetime_dict_from_unix_time(int(s.unix_time))
	var months := ["January", "February", "March", "April", "May", "June", "July", "August",
		"September", "October", "November", "December"]
	_date_label.text = "%d %s %d" % [dt["day"], months[dt["month"] - 1], dt["year"]]
	var n := app.library.snapshots.size()
	_time_label.text = "%02d:%02d UT  ·  snapshot %d of %d" % [dt["hour"], dt["minute"],
		app.current_index + 1, n]
	var events := LayerInfo.events_near(s.unix_time, 1.0)
	_event_box.visible = not events.is_empty()
	if not events.is_empty():
		var e: Dictionary = events[0]
		var et := Time.get_unix_time_from_datetime_string(e["time"])
		var when := "Today" if absf(et - s.unix_time) < 43200 else ("Tomorrow" if et > s.unix_time else "Yesterday")
		_event_label.text = "%s: %s" % [when, e["text"]]


func _on_current_changed(index: int) -> void:
	_updating = true
	var n := app.library.snapshots.size()
	_timeline.max_value = maxi(n - 1, 0)
	_timeline.editable = n > 1
	_timeline.value = index
	if index >= 0 and index < _snapshot_list.item_count:
		_snapshot_list.select(index)
	var s := app.current_snapshot()
	if s != null:
		_update_date(s)
	_updating = false


func _refresh_snapshot_list() -> void:
	_updating = true
	_snapshot_list.clear()
	for s in app.library.snapshots:
		_snapshot_list.add_item(s.label() + ("   (downloaded)" if s.dir.begins_with("user://") else ""))
	_updating = false
	_on_current_changed(app.current_index)


func _sync_view() -> void:
	var explore := app.sun.style == SunSystem.Style.EXPLORE
	_mode_buttons[0].set_pressed_no_signal(explore)
	_mode_buttons[1].set_pressed_no_signal(not explore)
	_quality_buttons[0].set_pressed_no_signal(app.sun.quality == SunSystem.Quality.POWERFUL)
	_quality_buttons[1].set_pressed_no_signal(app.sun.quality == SunSystem.Quality.PERFORMANCE)
	_corona_toggle.visible = explore
	_science_box.visible = not explore
	if _cards_box.get_child_count() != app.sun.surface_layers().size():
		_rebuild_cards()
	else:
		_update_about()


func _update_speed_label() -> void:
	_speed_label.text = "While playing, one day passes every %.1f s." % app.play_interval


## Pointer read-out: plain language in Explore, numbers in Science.
func _on_hover(info: Dictionary) -> void:
	if info.is_empty():
		_readout.text = "Point at the Sun to see what's there."
		_readout.add_theme_color_override("font_color", MUTED)
		return
	_readout.add_theme_color_override("font_color", TEXT)
	var br: float = info["br"]
	var syn: float = info["synthetic"]
	var age: float = info["age"]
	var open_v: float = info["open"]
	if app.sun.style == SunSystem.Style.SCIENCE:
		var lines := ["Carrington lon %.1f°  lat %+.1f°" % [info["lon"], info["lat"]],
			"Br = %+.1f G   %s" % [br, "open field" if absf(open_v) > 0.5 else "closed field"]]
		var meta: Dictionary = app.current_snapshot().layer_meta(info["layer"]) if app.current_snapshot() else {}
		if meta.get("kind") == "euv":
			lines.append("%d Å: %.0f DN/s   (|Δt| %.1f d)%s" % [meta["wavelength_angstrom"], info["value"], age,
				"   SYNTHESISED" if syn > 0.5 else ""])
		_readout.text = "\n".join(lines)
		return
	var out := []
	out.append("Open magnetic field: the solar wind escapes into space here." if absf(open_v) > 0.5
		else "Magnetic loops: the field arches back down to the Sun.")
	if absf(br) < 2.0:
		out.append("Magnetic field: very weak at the surface here.")
	else:
		out.append("Magnetic field: %.0f gauss, pointing %s — about %s× Earth's." % [absf(br),
			"out" if br > 0 else "in", _round_nice(absf(br) / EARTH_FIELD_G)])
	if syn > 0.5:
		out.append("Never observed: filled in by texture synthesis.")
	elif not is_nan(age):
		out.append("Observed at this moment." if age < 0.75 else "Observed %.0f days away from this moment." % age)
	_readout.text = "\n".join(out)


static func _round_nice(x: float) -> String:
	if x < 10.0:
		return "%.0f" % x
	var p := pow(10.0, floor(log(x) / log(10.0)) - 1.0)
	return "%d" % int(round(x / p) * p)


func _start_build(quick: bool) -> void:
	var d := {"year": _date["year"].value, "month": _date["month"].value,
			"day": _date["day"].value, "hour": _date["hour"].value, "minute": 0, "second": 0}
	var t := Time.get_unix_time_from_datetime_dict(d)
	var start := Time.get_datetime_string_from_unix_time(t).substr(0, 16)
	_log.clear()
	app.runner.build(start, _date["count"].value, _date["step"].value, quick)


func _set_building(on: bool) -> void:
	_build_button.disabled = on
	if on:
		_progress.value = 0.0
		_status.text = "Starting…"


func _on_build_progress(f: float, msg: String) -> void:
	_progress.value = f
	_status.text = msg


func _on_build_finished(ok: bool) -> void:
	_set_building(false)
	_status.text = "Done: the new days are on the timeline." if ok else "Something went wrong, see the log."


# ================================================================== widget helpers

func _option_setter(property: String) -> Callable:
	return func(v) -> void:
		app.sun.line_options.set(property, v)
		app.sun.rebuild_field_lines()


func _label(text: String, size_px: int, color: Color, wrap := false) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size_px)
	l.add_theme_color_override("font_color", color)
	if wrap:
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return l


func _card(parent: Control, bg: Color) -> PanelContainer:
	var p := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.set_corner_radius_all(12)
	sb.set_content_margin_all(12)
	p.add_theme_stylebox_override("panel", sb)
	parent.add_child(p)
	return p


## Collapsible section; returns the body to fill.
func _section(parent: Control, title: String, open: bool) -> VBoxContainer:
	var header := Button.new()
	header.flat = true
	header.alignment = HORIZONTAL_ALIGNMENT_LEFT
	header.add_theme_font_size_override("font_size", 22)
	header.add_theme_color_override("font_color", ACCENT)
	header.add_theme_color_override("font_hover_color", ACCENT.lightened(0.3))
	header.add_theme_color_override("font_pressed_color", ACCENT)
	parent.add_child(header)
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 8)
	margin.add_theme_constant_override("margin_bottom", 6)
	parent.add_child(margin)
	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", 6)
	margin.add_child(body)
	var set_open := func(o: bool) -> void:
		margin.visible = o
		header.text = ("▾   " if o else "▸   ") + title
	set_open.call(open)
	header.pressed.connect(func(): set_open.call(not margin.visible))
	return body


## A switch with a one-line explanation from LayerInfo.FEATURES.
func _toggle(parent: Control, key: String, on: bool, on_toggle: Callable, indent := false) -> Control:
	var info: Array = LayerInfo.FEATURES[key]
	var m := MarginContainer.new()
	m.add_theme_constant_override("margin_left", 28 if indent else 0)
	parent.add_child(m)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", -4)
	m.add_child(v)
	var c := CheckButton.new()
	c.text = info[0]
	c.button_pressed = on
	c.toggled.connect(on_toggle)
	v.add_child(c)
	var d := _label(info[1], SMALL, MUTED, true)
	var dm := MarginContainer.new()
	dm.add_theme_constant_override("margin_left", 4)
	dm.add_child(d)
	v.add_child(dm)
	return m


func _button(parent: Control, text: String, on_press: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(64, 46)
	if on_press.is_valid():
		b.pressed.connect(on_press)
	parent.add_child(b)
	return b


func _segmented(parent: Control, labels: Array, on_select: Callable) -> Array[Button]:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 2)
	parent.add_child(row)
	var group := ButtonGroup.new()
	var out: Array[Button] = []
	for i in labels.size():
		var b := _button(row, labels[i], func(): on_select.call(i))
		b.toggle_mode = true
		b.button_group = group
		b.button_pressed = i == 0
		out.append(b)
	return out


func _slider(parent: Control, text: String, lo: float, hi: float, value: float, step: float, on_change: Callable) -> HSlider:
	var row := HBoxContainer.new()
	parent.add_child(row)
	var l := _label(text, FONT - 1, TEXT)
	l.custom_minimum_size.x = 190
	row.add_child(l)
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.value = value
	s.custom_minimum_size.y = 36
	s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	s.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	if on_change.is_valid():
		s.value_changed.connect(on_change)
	row.add_child(s)
	return s


func _stepper(parent: Control, text: String, lo: int, hi: int, value: int) -> Stepper:
	var s := Stepper.new(text, lo, hi, value)
	parent.add_child(s)
	return s


func _make_theme() -> Theme:
	var t := Theme.new()
	t.default_font_size = FONT
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color(0.045, 0.05, 0.065, 0.93)
	bg.border_color = Color(ACCENT, 0.25)
	bg.set_border_width_all(1)
	bg.set_corner_radius_all(20)
	bg.set_content_margin_all(22)
	t.set_stylebox("panel", "PanelContainer", bg)
	t.set_color("font_color", "Label", TEXT)
	for state in ["normal", "hover", "pressed", "hover_pressed", "focus", "disabled"]:
		var sb := StyleBoxFlat.new()
		sb.set_corner_radius_all(10)
		sb.content_margin_left = 14
		sb.content_margin_right = 14
		sb.content_margin_top = 8
		sb.content_margin_bottom = 8
		match state:
			"normal", "disabled":
				sb.bg_color = Color(1, 1, 1, 0.05)
			"hover":
				sb.bg_color = Color(1, 1, 1, 0.11)
			"pressed", "hover_pressed":
				sb.bg_color = Color(ACCENT, 0.22)
				sb.border_color = Color(ACCENT, 0.8)
				sb.set_border_width_all(2)
			"focus":
				sb.bg_color = Color(0, 0, 0, 0)
		t.set_stylebox(state, "Button", sb)
	t.set_color("font_color", "Button", TEXT)
	t.set_color("font_pressed_color", "Button", Color(1, 0.9, 0.75))
	t.set_color("font_hover_color", "Button", Color.WHITE)
	t.set_color("font_color", "CheckButton", TEXT)
	t.set_color("font_pressed_color", "CheckButton", TEXT)
	t.set_color("font_hover_color", "CheckButton", Color.WHITE)
	t.set_color("font_hover_pressed_color", "CheckButton", Color.WHITE)
	var empty := StyleBoxEmpty.new()
	for state in ["normal", "hover", "pressed", "hover_pressed", "focus"]:
		t.set_stylebox(state, "CheckButton", empty)
	var grab := StyleBoxFlat.new()
	grab.bg_color = Color(ACCENT, 0.9)
	grab.set_corner_radius_all(4)
	grab.content_margin_top = 3
	grab.content_margin_bottom = 3
	t.set_stylebox("grabber_area", "HSlider", grab)
	t.set_stylebox("grabber_area_highlight", "HSlider", grab)
	var track := StyleBoxFlat.new()
	track.bg_color = Color(1, 1, 1, 0.12)
	track.set_corner_radius_all(4)
	track.content_margin_top = 3
	track.content_margin_bottom = 3
	t.set_stylebox("slider", "HSlider", track)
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
		name_label.custom_minimum_size.x = 170
		add_child(name_label)
		for d in [-10, -1]:
			add_child(_make_button(d))
		_label = Label.new()
		_label.custom_minimum_size.x = 80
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
		b.custom_minimum_size = Vector2(54, 40)
		b.pressed.connect(func(): set_value(value + d))
		return b
