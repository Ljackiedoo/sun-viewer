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
const EVENT_SNAPSHOT_HOURS := 3.0 # a snapshot this close to an event counts as "its" snapshot
const MONTHS := ["January", "February", "March", "April", "May", "June", "July", "August",
	"September", "October", "November", "December"]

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
var _range_from: Label
var _range_to: Label
var _prepare_bar: ProgressBar
var _prepare_label: Label
var _series := false
var _series_box: VBoxContainer
var _every_hours := 24.0
var _summary: Label
var _quick: CheckButton
var _hires: CheckButton
var _log_toggle: CheckButton
var _corona_toggle: Control
var _clouds_toggle: Control
var _science_box: VBoxContainer
var _library_box: VBoxContainer     # Snapshots section: one card per series
var _series_open := {}              # series key -> unfolded?
var _day_buttons := {}              # snapshot index -> its day button
var _day_group := ButtonGroup.new()
var _library_top := ""             # key of the series whose card is on top
var _progress: ProgressBar
var _status: Label
var _log: RichTextLabel
var _build_button: Button
var _date := {}
var _updating := false
var _date_initialised := false
var _layer_group := ButtonGroup.new()
var _section_setters := {}    # title -> Callable(open: bool)
var _synthetic_note: Label
var _regions_check: CheckButton
var _event_hint: Label
var _event: Dictionary = {}   # the event in the box
var _event_get: Button        # "Download the snapshot of ..." in the event box
var _events_box: VBoxContainer
var _focus_after_show: Dictionary = {}   # event to turn to once its snapshot is shown
var _event_download := false  # the running download was started from an event
var _picture_sliders := {}    # PictureSettings key -> HSlider
var _picture_explore: VBoxContainer
var _picture_powerful: VBoxContainer
var _picture_science_note: Label


func setup(app_: SunViewerApp) -> void:
	app = app_
	custom_minimum_size = PANEL_SIZE
	size = PANEL_SIZE
	theme = _make_theme()
	_build()
	app.current_changed.connect(_on_current_changed)
	app.playing_changed.connect(func(p): _play_button.text = "❚❚  Pause" if p else "▶  Play")
	app.playback_changed.connect(_on_playback_changed)
	app.play_time_changed.connect(_on_play_time)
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
	_on_playback_changed()
	_update_summary()
	# --open-sections=Time,Get new data  --no-welcome  (screenshots / documentation)
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--open-sections="):
			for t in _section_setters:
				_section_setters[t].call(t in a.trim_prefix("--open-sections=").split(","))
		elif a == "--no-welcome":
			_welcome.visible = false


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
	var event_v := VBoxContainer.new()
	event_v.add_theme_constant_override("separation", 2)
	event_v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_event_box.add_child(event_v)
	_event_label = _label("", FONT, TEXT, true)
	event_v.add_child(_event_label)
	_event_hint = _label("Click to see where on the Sun  ›", SMALL, ACCENT)
	event_v.add_child(_event_hint)
	_event_get = _button(event_v, "", func(): _download_event(_event))
	_event_get.visible = false
	_event_box.visible = false
	_event_box.mouse_filter = Control.MOUSE_FILTER_STOP
	_event_box.gui_input.connect(_on_event_box_input)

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
	_library_box = _section(body, "Snapshots", true)
	_events_box = _section(body, "Notable events", false)
	_build_tools(_section(body, "More tools", false))
	_build_settings(_section(body, "Settings", false))
	_build_picture(_section(body, "Picture", false))
	_build_data(_section(body, "Get new data", false))

	# Fixed footer: legend + pointer read-out.
	outer.add_child(HSeparator.new())
	_build_legend(outer)
	_readout = _label("", FONT - 1, TEXT, true)
	_readout.custom_minimum_size.y = 96
	outer.add_child(_readout)


func _build_welcome(parent: Control) -> void:
	_welcome = _card(parent, Color(1, 1, 1, 0.05))
	var v := VBoxContainer.new()
	_welcome.add_child(v)
	v.add_child(_label("This is the Sun on the date shown above, built from real telescope images.",
		FONT, TEXT, true))
	v.add_child(_label("• Point at it to find out what you are looking at.\n"
		+ "• Hold the grip (right mouse button on a computer) to turn it.\n"
		+ "• Press Play to watch the days go by.", FONT - 1, MUTED, true))
	var ok := _button(v, "OK", func(): _welcome.visible = false)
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
	_clouds_toggle = _toggle(box, "clouds", sun.show_clouds, sun.set_clouds)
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

	var set_speed := func(v: float) -> void:
		app.set_play_rate(v)
		_update_speed_label()
	_slider(box, "Speed", 0.1, 4.0, app.play_rate, 0.05, set_speed)
	_speed_label = _label("", SMALL, MUTED)
	box.add_child(_speed_label)
	_update_speed_label()

	box.add_child(_label("Play these days", FONT, TEXT))
	_range_from = _range_row(box, "From", func(d): app.set_range(app.range_lo + d, _range_hi_index()))
	_range_to = _range_row(box, "To", func(d): app.set_range(app.range_lo, _range_hi_index() + d))
	var buttons := HBoxContainer.new()
	box.add_child(buttons)
	_button(buttons, "All snapshots", func(): app.set_range(0, app.library.snapshots.size() - 1))
	_button(buttons, "Prepare now", app.prepare_range)
	_prepare_bar = ProgressBar.new()
	_prepare_bar.custom_minimum_size.y = 18
	_prepare_bar.show_percentage = false
	box.add_child(_prepare_bar)
	_prepare_label = _label("", SMALL, MUTED, true)
	box.add_child(_prepare_label)


func _build_tools(box: VBoxContainer) -> void:
	var sun := app.sun
	_toggle(box, "earth", sun.earth_marker.visible, sun.set_earth_marker)
	_toggle(box, "grid", sun.graticule, sun.set_graticule)
	_toggle(box, "age", sun.show_age, func(on): sun.show_age = on)
	var show_filled := func(on: bool) -> void:
		sun.set_show_synthetic(on)
		var region := sun.synthetic_region()
		if on and not region.is_empty():
			app.turn_sun_to(region["centre"])     # the filled cap faces away from Earth: bring it into view
	_toggle(box, "synthetic", sun.show_synthetic, show_filled)
	_synthetic_note = _label("", SMALL, ACCENT, true)
	box.add_child(_synthetic_note)
	var regions := _toggle(box, "regions", sun.show_regions, sun.set_show_regions)
	_regions_check = regions.get_child(0).get_child(0)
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


## Sliders for how the picture looks (SunSystem.picture). Brightness works in
## both styles; the rest only in Explore, relief and depth only on Powerful.
func _build_picture(box: VBoxContainer) -> void:
	box.add_child(_label("Changes how the picture looks, not the data. Kept for next time.",
		SMALL, MUTED, true))
	_picture_slider(box, "brightness", "Brightness")
	_picture_slider(box, "lines", "Field lines")
	_picture_science_note = _label("Science style keeps its colour tables exact; switch to Explore "
		+ "for contrast, highlights, glow and more.", SMALL, MUTED, true)
	box.add_child(_picture_science_note)
	_picture_explore = VBoxContainer.new()
	box.add_child(_picture_explore)
	_picture_slider(_picture_explore, "contrast", "Contrast")
	_picture_slider(_picture_explore, "highlights", "Glowing highlights")
	_picture_slider(_picture_explore, "highlight_detail", "Detail in bright areas")
	_picture_explore.add_child(_label("Higher keeps colour and structure in the brightest regions "
		+ "instead of flat white.", SMALL, MUTED, true))
	_picture_slider(_picture_explore, "glow", "Glow")
	_picture_slider(_picture_explore, "saturation", "Colour strength")
	_picture_slider(_picture_explore, "clouds", "Clouds")
	_picture_slider(_picture_explore, "corona", "Glow around the Sun")
	_picture_powerful = VBoxContainer.new()
	_picture_explore.add_child(_picture_powerful)
	_picture_slider(_picture_powerful, "relief", "Surface relief")
	_picture_slider(_picture_powerful, "depth", "Depth")
	_button(box, "Reset picture", app.sun.reset_picture)


func _picture_slider(parent: Control, key: String, text: String) -> void:
	var r: Array = app.sun.picture.RANGES[key]
	_picture_sliders[key] = _slider(parent, text, r[1], r[2], app.sun.picture.value(key), 0.05,
		func(v: float) -> void: app.sun.set_picture(key, v))


func _update_synthetic_note() -> void:
	var sun := app.sun
	_synthetic_note.visible = sun.show_synthetic
	if not sun.show_synthetic:
		return
	var region := sun.synthetic_region()
	if region.is_empty():
		_synthetic_note.text = "Only the ultraviolet layers have filled-in areas."
	elif region["centre"] == Vector3.ZERO or region["fraction"] <= 0.0:
		_synthetic_note.text = "Nothing is filled in on this date: every part of the Sun was observed."
	else:
		var lat := rad_to_deg(asin(clampf(region["centre"].z, -1.0, 1.0)))
		var where := "around the south pole" if lat < -45.0 else ("around the north pole" if lat > 45.0 else "")
		_synthetic_note.text = "Filled in on this date: %.1f %% of the Sun%s, hatched in blue." % [
			100.0 * region["fraction"], (", " + where) if where != "" else ""]


func _build_data(box: VBoxContainer) -> void:
	box.add_child(_label("Fetch real data for any date since May 2010. The viewer downloads a "
		+ "magnetic map and SDO images and calculates the field lines.", SMALL, MUTED, true))
	var choose := func(i: int) -> void:
		_series = i == 1
		_series_box.visible = _series
		_update_summary()
	_segmented(box, ["One moment", "A series of days"], choose)

	box.add_child(_label("Date and time (UTC)", FONT, TEXT))
	_date["year"] = _stepper(box, "Year", 2010, 2030, 2017)
	_date["month"] = _stepper(box, "Month", 1, 12, 9)
	_date["day"] = _stepper(box, "Day", 1, 31, 6)
	_date["hour"] = _stepper(box, "Hour", 0, 23, 0)

	_series_box = VBoxContainer.new()
	_series_box.visible = false
	box.add_child(_series_box)
	_date["count"] = _stepper(_series_box, "How many", 2, 60, 8)
	_series_box.add_child(_label("One every", FONT - 1, TEXT))
	var every := [6.0, 12.0, 24.0, 48.0]
	var set_every := func(i: int) -> void:
		_every_hours = every[i]
		_update_summary()
	var seg := _segmented(_series_box, ["6 hours", "12 hours", "day", "2 days"], set_every)
	seg[2].button_pressed = true
	for st in _date.values():
		st.changed.connect(_update_summary)

	_quick = CheckButton.new()
	_quick.text = "Data saver (fewer images and field lines; faster)"
	_quick.toggled.connect(func(_on): _update_summary())
	box.add_child(_quick)
	_hires = CheckButton.new()
	_hires.text = "Extra sharp (4096 px; desktop computers only)"
	_hires.toggled.connect(func(_on): _update_summary())
	box.add_child(_hires)
	_summary = _label("", FONT - 1, ACCENT, true)
	box.add_child(_summary)

	var row := HBoxContainer.new()
	box.add_child(row)
	_build_button = _button(row, "Download", func(): _start_build(_quick.button_pressed))
	_build_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_button(row, "Cancel", app.runner.cancel)
	_progress = ProgressBar.new()
	_progress.max_value = 1.0
	_progress.custom_minimum_size.y = 26
	box.add_child(_progress)
	_status = _label("", SMALL, MUTED, true)
	box.add_child(_status)
	_log_toggle = CheckButton.new()
	_log_toggle.text = "Show technical log"
	box.add_child(_log_toggle)
	_log = RichTextLabel.new()
	_log.scroll_following = true
	_log.custom_minimum_size.y = 150
	_log.add_theme_font_size_override("normal_font_size", 13)
	_log.visible = false
	_log_toggle.toggled.connect(func(on): _log.visible = on)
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
	if not _focus_after_show.is_empty() and not LayerInfo.events_near(s.unix_time, 1.0).is_empty():
		var dir := app.sun.event_direction(_focus_after_show)
		_focus_after_show = {}
		if dir != Vector3.ZERO:
			if not app.sun.show_regions:
				app.sun.set_show_regions(true)
			app.turn_sun_to(dir, true)
	if not app.playing:
		_update_synthetic_note()          # reads the mask (~0.1 s): not during playback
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
	var s := app.current_snapshot()
	if key == "br_surface" and s != null and s.manifest.has("magnetogram"):
		# Which magnetogram this snapshot was built from (GONG, or HMI as fallback).
		_about_source.text = "Data: " + str(s.manifest["magnetogram"].get("source", info["source"]))
	_legend_title.text = info["title"] + "  (colour scale)"
	_legend_bar.texture = app.sun.palette_texture(key)
	_legend_lo.text = info["legend"][0]
	_legend_hi.text = info["legend"][1]


func _update_date(s: Snapshot) -> void:
	var dt := Time.get_datetime_dict_from_unix_time(int(s.unix_time))
	_date_label.text = "%d %s %d" % [dt["day"], MONTHS[dt["month"] - 1], dt["year"]]
	var n := app.library.snapshots.size()
	var where := "snapshot %d of %d" % [app.current_index + 1, n]
	for se in _library_series():
		if app.current_index >= se[0] and app.current_index <= se[1] and se[1] > se[0]:
			where = "day %d of %d in this series" % [app.current_index - se[0] + 1, se[1] - se[0] + 1]
	_time_label.text = "%02d:%02d UT  ·  %s  ·  %s" % [dt["hour"], dt["minute"], s.mode_name(), where]
	var events := LayerInfo.events_near(s.unix_time, 1.0)
	_event_box.visible = not events.is_empty()
	_event = events[0] if not events.is_empty() else {}
	if not events.is_empty():
		var e: Dictionary = events[0]
		_event_hint.visible = e.has("where")
		_update_event_get()
		_event_box.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if e.has("where") else Control.CURSOR_ARROW
		var et := Time.get_unix_time_from_datetime_string(e["time"])
		var when := "Today" if absf(et - s.unix_time) < 43200 else ("Tomorrow" if et > s.unix_time else "Yesterday")
		_event_label.text = "%s: %s" % [when, e["text"]]


## Clicking the event box turns the Sun so the event's place faces you and
## switches the region labels on, so the spot is marked.
func _on_event_box_input(ev: InputEvent) -> void:
	if not (ev is InputEventMouseButton and ev.pressed and ev.button_index == MOUSE_BUTTON_LEFT):
		return
	var dir := app.sun.event_direction(_event) if not _event.is_empty() else Vector3.ZERO
	if dir == Vector3.ZERO:
		return
	if not app.sun.show_regions:
		app.sun.set_show_regions(true)
	app.turn_sun_to(dir, true)


## Index of the library snapshot nearest an event if it is within `hours`, else -1.
func _event_snapshot(e: Dictionary, hours := EVENT_SNAPSHOT_HOURS) -> int:
	var t := Time.get_unix_time_from_datetime_string(e["time"])
	var i := app.library.nearest_index(t)
	if i >= 0 and absf(app.library.snapshots[i].unix_time - t) <= hours * 3600.0:
		return i
	return -1


## The event's time rounded to the full hour (unix seconds): the snapshot to build.
func _event_build_unix(e: Dictionary) -> int:
	return roundi(Time.get_unix_time_from_datetime_string(e["time"]) / 3600.0) * 3600


func _update_event_get() -> void:
	var missing := not _event.is_empty() and _event_snapshot(_event) < 0
	_event_get.visible = missing
	if missing:
		var dt := Time.get_datetime_dict_from_unix_time(_event_build_unix(_event))
		_event_get.text = "Download the snapshot of %d %s, %02d:00 UT (about 1 minute)" % [
			dt["day"], MONTHS[dt["month"] - 1].substr(0, 3), dt["hour"]]
		_event_get.disabled = app.runner.is_running()


## Build the snapshot at an event's time; when it is shown, turn to the event.
func _download_event(e: Dictionary) -> void:
	if e.is_empty() or app.runner.is_running():
		return
	_log.clear()
	_event_download = true
	_focus_after_show = e
	var start := Time.get_datetime_string_from_unix_time(_event_build_unix(e)).substr(0, 16)
	if app.runner.build(start, 1, 24.0, false, false) != OK:
		_event_download = false
		_focus_after_show = {}
	_update_event_get()
	_refresh_events()


## Go to the snapshot nearest an event (within a day) and turn the Sun to the event.
func _show_event(e: Dictionary) -> void:
	var i := _event_snapshot(e, 24.0)
	if i < 0:
		return
	_focus_after_show = e
	if i == app.current_index and app.current_snapshot() != null and app.current_snapshot().is_loaded:
		_on_snapshot_shown(app.current_snapshot())
	else:
		app.select_snapshot(i)


## The "Notable events" list: every known event, with Show or Download.
func _refresh_events() -> void:
	if _events_box == null:
		return
	for c in _events_box.get_children():
		c.queue_free()
	_events_box.add_child(_label("Moments worth seeing. Show goes to the nearest snapshot and turns "
		+ "the Sun to the spot; Download fetches a snapshot at the moment itself (about 1 minute).",
		SMALL, MUTED, true))
	for e in LayerInfo.EVENTS:
		var row := HBoxContainer.new()
		_events_box.add_child(row)
		var dt := Time.get_datetime_dict_from_unix_time(int(Time.get_unix_time_from_datetime_string(e["time"])))
		var l := _label("%d %s %d  ·  %s" % [dt["day"], MONTHS[dt["month"] - 1].substr(0, 3), dt["year"], e["label"]],
			FONT - 1, TEXT)
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(l)
		if _event_snapshot(e, 24.0) >= 0:
			_button(row, "Show", func(): _show_event(e))
		if _event_snapshot(e) < 0:
			var b := _button(row, "Download", func(): _download_event(e))
			b.disabled = app.runner.is_running()


func _on_current_changed(index: int) -> void:
	_updating = true
	var n := app.library.snapshots.size()
	_timeline.max_value = maxi(n - 1, 0)
	_timeline.editable = n > 1
	_timeline.value = index
	if _day_buttons.has(index):
		_day_buttons[index].set_pressed_no_signal(true)
	var key := _series_key_of(index)
	if key != "" and (key != _library_top or not _series_open.get(key, false)):
		_series_open[key] = true          # unfold the series being shown and put it on top
		_refresh_snapshot_list.call_deferred()
	var s := app.current_snapshot()
	if s != null:
		_update_date(s)
	_updating = false


## The Snapshots section: the library grouped into series (snapshots with no
## gap longer than the playback gap), newest series first. Each series is a
## card with its dates, cadence, build mode, events and a Play button; its
## days are buttons, unfolded only for the series being looked at.
func _refresh_snapshot_list() -> void:
	_refresh_events()
	if _library_box == null:
		return
	for c in _library_box.get_children():
		c.queue_free()
	_day_buttons.clear()
	_day_group = ButtonGroup.new()
	var series := _library_series()
	if series.is_empty():
		_library_box.add_child(_label("No snapshots yet: get some under Get new data.", SMALL, MUTED, true))
		return
	_library_box.add_child(_label("Grouped into series of days in a row. Pick a day, or play a "
		+ "whole series.", SMALL, MUTED, true))
	var current_key := _series_key_of(app.current_index)
	_library_top = current_key
	if current_key != "" and not _series_open.has(current_key):
		_series_open[current_key] = true
	# The series on screen first, then the others, newest first.
	var order := []
	for k in range(series.size() - 1, -1, -1):
		var on_screen: bool = app.current_index >= series[k][0] and app.current_index <= series[k][1]
		if on_screen:
			order.push_front(series[k])
		else:
			order.append(series[k])
	for se in order:
		_add_series_card(se[0], se[1])
	_on_current_changed(app.current_index)


## [lo, hi] index pairs of the library's series, oldest first.
func _library_series() -> Array:
	var out := []
	var snaps := app.library.snapshots
	var gap := app.MAX_PLAY_GAP_DAYS * 86400.0
	var lo := 0
	for i in snaps.size():
		if i == snaps.size() - 1 or snaps[i + 1].unix_time - snaps[i].unix_time > gap:
			out.append([lo, i])
			lo = i + 1
	return out


func _series_key_of(index: int) -> String:
	for se in _library_series():
		if index >= se[0] and index <= se[1]:
			return app.library.snapshots[se[0]].id
	return ""


func _add_series_card(lo: int, hi: int) -> void:
	var snaps := app.library.snapshots
	var first: Snapshot = snaps[lo]
	var last: Snapshot = snaps[hi]
	var key := first.id
	var open: bool = _series_open.get(key, false)
	var card := _card(_library_box, Color(1, 1, 1, 0.045))
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 4)
	card.add_child(v)

	var head := HBoxContainer.new()
	v.add_child(head)
	var title := Button.new()
	title.flat = true
	title.alignment = HORIZONTAL_ALIGNMENT_LEFT
	title.text = ("▾  " if open else "▸  ") + _series_title(first, last)
	title.add_theme_font_size_override("font_size", FONT + 1)
	title.add_theme_color_override("font_color", ACCENT)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.pressed.connect(func() -> void:
		_series_open[key] = not open
		_refresh_snapshot_list.call_deferred())
	head.add_child(title)
	if hi > lo:
		_button(head, "▶  Play", func() -> void:
			app.set_range(lo, hi)
			app.set_playing(true))

	var n := hi - lo + 1
	var facts := ["%d snapshot%s" % [n, "" if n == 1 else "s"]]
	if n > 1:
		facts.append(_cadence(lo, hi))
	facts.append(_modes_summary(lo, hi))
	var downloaded := 0
	for i in range(lo, hi + 1):
		downloaded += 1 if snaps[i].is_downloaded() else 0
	if downloaded == n:
		facts.append("downloaded")
	elif downloaded > 0:
		facts.append("%d downloaded" % downloaded)
	v.add_child(_label("  ·  ".join(facts), SMALL, MUTED, true))

	var ev := []
	var starred := {}         # index of the snapshot closest to each event
	for e in LayerInfo.EVENTS:
		var t := Time.get_unix_time_from_datetime_string(e["time"])
		if t >= first.unix_time - 86400.0 and t <= last.unix_time + 86400.0:
			var dt := Time.get_datetime_dict_from_unix_time(int(t))
			ev.append("%s %d %s" % [e["label"], dt["day"], MONTHS[dt["month"] - 1].substr(0, 3)])
			var best := lo
			for i in range(lo, hi + 1):
				if absf(snaps[i].unix_time - t) < absf(snaps[best].unix_time - t):
					best = i
			starred[best] = true
	if not ev.is_empty():
		v.add_child(_label("★ " + "  ·  ".join(ev), SMALL, ACCENT, true))

	if not open:
		return
	var grid := GridContainer.new()
	grid.columns = 3
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	v.add_child(grid)
	for i in range(lo, hi + 1):
		var s: Snapshot = snaps[i]
		var dt := Time.get_datetime_dict_from_unix_time(int(s.unix_time))
		var star := "★ " if starred.has(i) else ""
		var b := Button.new()
		b.toggle_mode = true
		b.button_group = _day_group
		b.text = "%s%d %s · %02d:%02d\n%s" % [star, dt["day"], MONTHS[dt["month"] - 1].substr(0, 3),
			dt["hour"], dt["minute"], s.mode_name()]
		b.tooltip_text = "%s, %s%s" % [s.label(), s.mode_name(), ", downloaded" if s.is_downloaded() else ""]
		b.custom_minimum_size = Vector2(196, 58)
		b.add_theme_font_size_override("font_size", SMALL + 1)
		b.pressed.connect(func(): if not _updating: app.select_snapshot(i))
		grid.add_child(b)
		_day_buttons[i] = b


## "3 – 10 Sep 2017", "28 Aug – 3 Sep 2017", "30 Dec 2017 – 2 Jan 2018" or "2 Jul 2019, 18:00 UT".
func _series_title(first: Snapshot, last: Snapshot) -> String:
	var a := Time.get_datetime_dict_from_unix_time(int(first.unix_time))
	var b := Time.get_datetime_dict_from_unix_time(int(last.unix_time))
	var ma: String = MONTHS[a["month"] - 1].substr(0, 3)
	var mb: String = MONTHS[b["month"] - 1].substr(0, 3)
	if first == last:
		return "%d %s %d, %02d:%02d UT" % [a["day"], ma, a["year"], a["hour"], a["minute"]]
	if a["year"] != b["year"]:
		return "%d %s %d – %d %s %d" % [a["day"], ma, a["year"], b["day"], mb, b["year"]]
	if a["month"] != b["month"]:
		return "%d %s – %d %s %d" % [a["day"], ma, b["day"], mb, b["year"]]
	if a["day"] == b["day"]:
		return "%d %s %d, %02d:%02d – %02d:%02d UT" % [a["day"], ma, a["year"], a["hour"], a["minute"],
			b["hour"], b["minute"]]
	return "%d – %d %s %d" % [a["day"], b["day"], mb, b["year"]]


## Typical spacing of a series, in words.
func _cadence(lo: int, hi: int) -> String:
	var gaps := []
	for i in range(lo, hi):
		gaps.append(roundi((app.library.snapshots[i + 1].unix_time - app.library.snapshots[i].unix_time) / 3600.0))
	gaps.sort()
	var h: int = gaps[gaps.size() / 2]
	if h == 24:
		return "one per day"
	if h == 48:
		return "every 2 days"
	return ("every %d hours" % h) if h < 24 else ("every %.1f days" % (h / 24.0))


## "Standard", or e.g. "6 Standard, 2 Extra sharp" when the series is mixed.
func _modes_summary(lo: int, hi: int) -> String:
	var count := {}
	for i in range(lo, hi + 1):
		var m: String = app.library.snapshots[i].mode_name()
		count[m] = count.get(m, 0) + 1
	if count.size() == 1:
		return count.keys()[0]
	var parts := []
	for m in ["Data saver", "Standard", "Extra sharp"]:
		if count.has(m):
			parts.append("%d %s" % [count[m], m])
	return ", ".join(parts)


func _sync_view() -> void:
	var explore := app.sun.style == SunSystem.Style.EXPLORE
	_mode_buttons[0].set_pressed_no_signal(explore)
	_mode_buttons[1].set_pressed_no_signal(not explore)
	_quality_buttons[0].set_pressed_no_signal(app.sun.quality == SunSystem.Quality.POWERFUL)
	_quality_buttons[1].set_pressed_no_signal(app.sun.quality == SunSystem.Quality.PERFORMANCE)
	_corona_toggle.visible = explore
	_clouds_toggle.visible = explore
	_science_box.visible = not explore
	_picture_explore.visible = explore
	_picture_science_note.visible = not explore
	_regions_check.set_pressed_no_signal(app.sun.show_regions)
	_picture_powerful.visible = app.sun.quality == SunSystem.Quality.POWERFUL
	for key in _picture_sliders:
		_picture_sliders[key].set_value_no_signal(app.sun.picture.value(key))
	_update_synthetic_note()
	if _cards_box.get_child_count() != app.sun.surface_layers().size():
		_rebuild_cards()
	else:
		_update_about()


func _update_speed_label() -> void:
	var r := app.play_rate
	_speed_label.text = ("%.1f days per second" % r) if r >= 1.05 else (
		"1 day per second" if r > 0.95 else "1 day every %.1f seconds" % (1.0 / r))


func _range_hi_index() -> int:
	var n := app.library.snapshots.size()
	return n - 1 if app.range_hi < 0 else app.range_hi


## A "From / To" row: label, ◀, date, ▶. `step` gets -1 or +1.
func _range_row(parent: Control, text: String, step: Callable) -> Label:
	var row := HBoxContainer.new()
	parent.add_child(row)
	var l := _label(text, FONT - 1, TEXT)
	l.custom_minimum_size.x = 70
	row.add_child(l)
	_button(row, "◀", func(): step.call(-1))
	var d := _label("", FONT - 1, ACCENT)
	d.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	d.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	row.add_child(d)
	_button(row, "▶", func(): step.call(1))
	return d


func _on_playback_changed() -> void:
	var snaps := app.library.snapshots
	if snaps.is_empty():
		return
	var idx := app.range_indices()
	_range_from.text = _short_date(snaps[idx[0]])
	_range_to.text = _short_date(snaps[idx[-1]])
	var n := idx.size()
	_prepare_bar.max_value = maxi(app.prepare_total, 1)
	_prepare_bar.value = app.prepare_done
	_update_speed_label()
	if app.prepared:
		_prepare_label.text = "Ready: %d snapshots loaded, playback runs smoothly." % n
	elif app.preparing:
		_prepare_label.text = "Loading %d of %d…" % [app.prepare_done, app.prepare_total]
	else:
		var over := " (limited to %d at this quality setting)" % app.max_range_size() if app.range_indices().size() >= app.max_range_size() else ""
		_prepare_label.text = "%d snapshots%s. They are loaded into memory when you press Play (about %d MB)." % [
			n, over, int(app.range_memory_mb())]


func _on_play_time(unix_time: float) -> void:
	var dt := Time.get_datetime_dict_from_unix_time(int(unix_time))
	_date_label.text = "%d %s %d" % [dt["day"], MONTHS[dt["month"] - 1], dt["year"]]
	_time_label.text = "%02d:%02d UT  ·  playing" % [dt["hour"], dt["minute"]]


func _short_date(s: Snapshot) -> String:
	var dt := Time.get_datetime_dict_from_unix_time(int(s.unix_time))
	return "%d %s %d, %02d:%02d" % [dt["day"], MONTHS[dt["month"] - 1].substr(0, 3), dt["year"], dt["hour"], dt["minute"]]


func _update_summary() -> void:
	if _summary == null:
		return
	var d := {"year": _date["year"].value, "month": _date["month"].value,
			"day": _date["day"].value, "hour": _date["hour"].value, "minute": 0, "second": 0}
	var t := Time.get_unix_time_from_datetime_dict(d)
	var first := Time.get_datetime_dict_from_unix_time(t)
	var n: int = _date["count"].value if _series else 1
	var minutes := ceili(n * (0.5 if _quick.button_pressed else 1.0) + (1.5 if _hires.button_pressed else 0.0))
	if not _series:
		_summary.text = "1 snapshot: %d %s %d, %02d:00 UT. Takes about %d minute%s." % [
			first["day"], MONTHS[first["month"] - 1], first["year"], first["hour"], minutes,
			"" if minutes == 1 else "s"]
		return
	var last := Time.get_datetime_dict_from_unix_time(t + int((n - 1) * _every_hours * 3600.0))
	var every: String = {6.0: "every 6 hours", 12.0: "every 12 hours", 24.0: "one per day", 48.0: "every 2 days"}[_every_hours]
	_summary.text = "%d snapshots from %d %s to %d %s %d, %s. Takes about %d minutes." % [
		n, first["day"], MONTHS[first["month"] - 1].substr(0, 3), last["day"],
		MONTHS[last["month"] - 1].substr(0, 3), last["year"], every, minutes]


func _on_hover(info: Dictionary) -> void:
	if info.is_empty():
		_readout.text = "Point at the Sun to see what is there."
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
	out.append("Open field: gas can escape along it into space as solar wind." if absf(open_v) > 0.5
		else "Closed field: the field lines here arch back down to the surface.")
	if absf(br) < 2.0:
		out.append("Magnetic field at the surface: very weak here.")
	else:
		out.append("Magnetic field: %.0f gauss, pointing %s (about %s times Earth's)." % [absf(br),
			"outward" if br > 0 else "inward", _round_nice(absf(br) / EARTH_FIELD_G)])
	if syn > 0.5:
		out.append("No spacecraft saw this area; it is filled in.")
	elif not is_nan(age):
		out.append("Image taken on this date." if age < 0.75 else "Image taken %.0f days from this date." % age)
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
	var n: int = _date["count"].value if _series else 1
	app.runner.build(start, n, _every_hours, quick, _hires.button_pressed)


func _set_building(on: bool) -> void:
	_build_button.disabled = on
	if on:
		_progress.value = 0.0
		_status.text = "Starting…"


func _on_build_progress(f: float, msg: String) -> void:
	_progress.value = f
	_status.text = msg
	if _event_download:
		_event_get.text = "Downloading… %d %%" % roundi(100.0 * f)


func _on_build_finished(ok: bool) -> void:
	_set_building(false)
	var from_event := _event_download
	_event_download = false
	_update_event_get()
	_refresh_events()
	if from_event and not ok:
		_focus_after_show = {}
		_event_get.text = "Download failed; see Get new data → Show technical log"
	_status.text = "Done. The new snapshots are on the timeline." if ok else "Something went wrong; see the technical log."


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
	_section_setters[title] = set_open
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
	signal changed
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
		changed.emit()

	func _make_button(d: int) -> Button:
		var b := Button.new()
		b.text = ("%+d" % d) if absi(d) > 1 else ("+" if d > 0 else "−")
		b.custom_minimum_size = Vector2(54, 40)
		b.pressed.connect(func(): set_value(value + d))
		return b
