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
## The snapshot library, events and the event box live in LibrarySection;
## widgets and the theme in UiKit (no popups: awkward with a laser pointer).

const UiKit := preload("res://scripts/ui/ui_kit.gd")
const LibrarySection := preload("res://scripts/ui/library_section.gd")
const PANEL_SIZE := Vector2i(720, 1120)
const ACCENT := UiKit.ACCENT
const TEXT := UiKit.TEXT
const MUTED := UiKit.MUTED
const FONT := UiKit.FONT
const SMALL := UiKit.SMALL
const MONTHS := UiKit.MONTHS
const EARTH_FIELD_G := 0.5        # Earth's surface field, for comparisons

var app: SunViewerApp
var _library: LibrarySection   # Snapshots, Notable events, the event box

var _date_label: Label
var _time_label: Label
var _welcome: PanelContainer
var _mode_buttons: Array[Button] = []
var _quality_buttons: Array[Button] = []
var _cards_box: VBoxContainer
var _about_title: Label
var _about_text: Label
var _about_source: Label
var _about_look_for: Label
var _about_terms: VBoxContainer   # foldable "What is …?" rows of the chosen layer
var _about_terms_key := ""         # layer whose terms are shown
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
var _download_series := false            # Get new data: a series of days, not one moment
var _download_series_box: VBoxContainer  # its extra fields
var _every_hours := 24.0
var _summary: Label
var _quick: CheckButton
var _hires: CheckButton
var _log_toggle: CheckButton
var _corona_toggle: Control
var _clouds_toggle: Control
var _science_box: VBoxContainer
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
var _picture_sliders := {}    # PictureSettings key -> HSlider
var _picture_explore: VBoxContainer
var _picture_powerful: VBoxContainer
var _picture_science_note: Label
var _sky_buttons: Array[Button]


func setup(app_: SunViewerApp) -> void:
	app = app_
	custom_minimum_size = PANEL_SIZE
	size = PANEL_SIZE
	theme = UiKit.make_theme()
	_library = LibrarySection.new(app)
	_build()
	_library.download_started.connect(_log.clear)
	app.current_changed.connect(_on_current_changed)
	app.playing_changed.connect(func(p): _play_button.text = "❚❚  Pause" if p else "▶  Play")
	app.playback_changed.connect(_on_playback_changed)
	app.play_time_changed.connect(_on_play_time)
	app.hover_changed.connect(_on_hover)
	app.view_changed.connect(_sync_view)
	app.library.library_changed.connect(_on_library_changed)
	app.sun.snapshot_shown.connect(_on_snapshot_shown)
	app.sun.settings_changed.connect(_sync_view)
	app.runner.started.connect(func(): _set_building(true))
	app.runner.finished.connect(_on_build_finished)
	app.runner.progress.connect(_on_build_progress)
	app.runner.log_line.connect(func(t): _log.append_text(t + "\n"))
	_on_library_changed()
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
	var title := UiKit.label("☀  The Sun, up close", 30, TEXT)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title)
	var set_s := func(i: int) -> void:
		app.set_style(i as SunSystem.Style)
	_mode_buttons = UiKit.segmented(head, ["Explore", "Science"], set_s)

	# Date banner.
	var date_box := VBoxContainer.new()
	date_box.add_theme_constant_override("separation", 0)
	outer.add_child(date_box)
	_date_label = UiKit.label("", 26, ACCENT)
	date_box.add_child(_date_label)
	_time_label = UiKit.label("", SMALL, MUTED)
	date_box.add_child(_time_label)
	_library.build_event_box(outer)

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
	_library.build_sections(_section(body, "Snapshots", true), _section(body, "Notable events", false))
	_build_tools(_section(body, "More tools", false))
	_build_settings(_section(body, "Settings", false))
	_build_picture(_section(body, "Picture", false))
	_build_data(_section(body, "Get new data", false))

	# Fixed footer: legend + pointer read-out.
	outer.add_child(HSeparator.new())
	_build_legend(outer)
	_readout = UiKit.label("", FONT - 1, TEXT, true)
	_readout.custom_minimum_size.y = 96
	outer.add_child(_readout)


func _build_welcome(parent: Control) -> void:
	_welcome = UiKit.card(parent, Color(1, 1, 1, 0.05))
	var v := VBoxContainer.new()
	_welcome.add_child(v)
	v.add_child(UiKit.label("• Point at the Sun it to see more details.\n"
		+ "• Hold the trigger (right mouse button on a computer) to turn it.\n"
		+ "• Press Play to watch the days go by.", FONT - 1, MUTED, true))
	var ok := UiKit.button(v, "OK", func(): _welcome.visible = false)
	ok.size_flags_horizontal = Control.SIZE_SHRINK_END


## "What you see": a primer on the Sun's layers, one card per surface layer,
## and below them what the chosen layer shows, what to look for and its terms.
func _build_layers(box: VBoxContainer) -> void:
	UiKit.fold(box, LayerInfo.PRIMER_TITLE, LayerInfo.PRIMER)
	_cards_box = VBoxContainer.new()
	_cards_box.add_theme_constant_override("separation", 6)
	box.add_child(_cards_box)
	var about := UiKit.card(box, Color(1, 1, 1, 0.04))
	var v := VBoxContainer.new()
	about.add_child(v)
	_about_title = UiKit.label("", FONT, ACCENT, true)
	v.add_child(_about_title)
	_about_text = UiKit.label("", FONT - 1, TEXT, true)
	v.add_child(_about_text)
	_about_look_for = UiKit.label("", FONT - 1, TEXT, true)
	v.add_child(_about_look_for)
	_about_terms = VBoxContainer.new()
	_about_terms.add_theme_constant_override("separation", 0)
	v.add_child(_about_terms)
	_about_source = UiKit.label("", SMALL, MUTED, true)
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
	UiKit.slider(box, "How many lines", 0.1, 1.0, sun.line_options.density, 0.05, _option_setter("density"))
	_toggle(box, "current_sheet", sun.show_current_sheet, sun.set_current_sheet)
	_corona_toggle = _toggle(box, "corona", sun.show_corona, sun.set_corona)
	_clouds_toggle = _toggle(box, "clouds", sun.show_clouds, sun.set_clouds)
	_toggle(box, "animate", sun.animate, sun.set_animate)
	box.add_child(UiKit.label("Tip: point at the Sun and pull the trigger (or left-click) to draw "
		+ "the field line starting there.", SMALL, MUTED, true))


func _build_time(box: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	box.add_child(row)
	UiKit.button(row, "◀", func(): app.step(-1))
	_play_button = UiKit.button(row, "▶  Play", func(): app.set_playing(not app.playing))
	_play_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	UiKit.button(row, "▶", func(): app.step(1))
	_timeline = HSlider.new()
	_timeline.step = 1
	_timeline.custom_minimum_size.y = 40
	_timeline.value_changed.connect(func(v): if not _updating: app.select_snapshot(int(v)))
	box.add_child(_timeline)

	var set_speed := func(v: float) -> void:
		app.set_play_rate(v)
		_update_speed_label()
	UiKit.slider(box, "Speed", 0.1, 4.0, app.play_rate, 0.05, set_speed)
	_speed_label = UiKit.label("", SMALL, MUTED)
	box.add_child(_speed_label)
	_update_speed_label()

	box.add_child(UiKit.label("Play these days", FONT, TEXT))
	_range_from = _range_row(box, "From", func(d): app.set_range(app.range_lo + d, _range_hi_index()))
	_range_to = _range_row(box, "To", func(d): app.set_range(app.range_lo, _range_hi_index() + d))
	var buttons := HBoxContainer.new()
	box.add_child(buttons)
	UiKit.button(buttons, "All snapshots", func(): app.set_range(0, app.library.snapshots.size() - 1))
	UiKit.button(buttons, "Prepare now", app.prepare_range)
	_prepare_bar = ProgressBar.new()
	_prepare_bar.custom_minimum_size.y = 18
	_prepare_bar.show_percentage = false
	box.add_child(_prepare_bar)
	_prepare_label = UiKit.label("", SMALL, MUTED, true)
	box.add_child(_prepare_label)


func _build_tools(box: VBoxContainer) -> void:
	var sun := app.sun
	_toggle(box, "earth", sun.earth_marker.visible, sun.set_earth_marker)
	_toggle(box, "planets", sun.celestial.planets.visible, sun.set_planets)
	_toggle(box, "sky_names", sun.celestial.sky_names.visible, sun.set_sky_names)
	_toggle(box, "grid", sun.graticule, sun.set_graticule)
	_toggle(box, "age", sun.show_age, func(on): sun.show_age = on)
	var show_filled := func(on: bool) -> void:
		sun.set_show_synthetic(on)
		var region := sun.synthetic_region()
		if on and not region.is_empty():
			app.turn_sun_to(region["centre"])     # the filled cap faces away from Earth: bring it into view
	_toggle(box, "synthetic", sun.show_synthetic, show_filled)
	_synthetic_note = UiKit.label("", SMALL, ACCENT, true)
	box.add_child(_synthetic_note)
	var regions := _toggle(box, "regions", sun.show_regions, sun.set_show_regions)
	_regions_check = regions.get_child(0).get_child(0)
	var show_ss := func(on: bool) -> void:
		sun.set_source_surface(on, sun.source_opacity, sun.source_hcs_only)
	_toggle(box, "source_surface", sun.source_surface.visible, show_ss)
	var row := HBoxContainer.new()
	box.add_child(row)
	UiKit.button(row, "Clear my field lines", sun.clear_seeds)
	UiKit.button(row, "Reset position", app.reset_sun)


func _build_settings(box: VBoxContainer) -> void:
	box.add_child(UiKit.label("Graphics quality", FONT, TEXT))
	var set_q := func(i: int) -> void:
		app.set_quality(i as SunSystem.Quality)
	_quality_buttons = UiKit.segmented(box, ["Powerful", "Performance"], set_q)
	box.add_child(UiKit.label("Performance: fewer field lines, no relief or bloom; for standalone "
		+ "headsets and laptops.", SMALL, MUTED, true))
	box.add_child(UiKit.label("Night sky", FONT, TEXT))
	_sky_buttons = UiKit.segmented(box, ["Star map", "Simple"], func(i: int) -> void: app.set_sky_map(i == 0))
	box.add_child(UiKit.label(LayerInfo.SKY_CHOICE, SMALL, MUTED, true))
	_science_box = VBoxContainer.new()
	box.add_child(_science_box)
	_science_box.add_child(UiKit.label("Colour field lines by (Science style)", FONT, TEXT))
	UiKit.segmented(_science_box, ["Polarity", "|B|", "Seed type"], _option_setter("color_mode"))
	_science_box.add_child(UiKit.label("white: closed · red: open, outwards · blue: open, inwards",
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
	box.add_child(UiKit.label("Changes how the picture looks, not the data. Kept for next time.",
		SMALL, MUTED, true))
	_picture_slider(box, "brightness", "Brightness")
	_picture_slider(box, "lines", "Field lines")
	_picture_slider(box, "sky", "Stars and sky")
	_picture_slider(box, "sound", "Sound of the Sun")
	box.add_child(UiKit.label("Space is silent: the rumble is an artist's choice.", SMALL, MUTED, true))
	_picture_science_note = UiKit.label("Science style keeps its colour tables exact; switch to Explore "
		+ "for contrast, highlights, glow and more.", SMALL, MUTED, true)
	box.add_child(_picture_science_note)
	_picture_explore = VBoxContainer.new()
	box.add_child(_picture_explore)
	_picture_slider(_picture_explore, "contrast", "Contrast")
	_picture_slider(_picture_explore, "detail", "Fine detail")
	_picture_slider(_picture_explore, "highlights", "Glowing highlights")
	_picture_slider(_picture_explore, "highlight_detail", "Detail in bright areas")
	_picture_explore.add_child(UiKit.label("Higher keeps colour and structure in the brightest regions "
		+ "instead of flat white.", SMALL, MUTED, true))
	_picture_slider(_picture_explore, "glow", "Glow")
	_picture_slider(_picture_explore, "saturation", "Colour strength")
	_picture_slider(_picture_explore, "clouds", "Glowing atmosphere")
	_picture_slider(_picture_explore, "corona", "Glow around the Sun")
	_picture_powerful = VBoxContainer.new()
	_picture_explore.add_child(_picture_powerful)
	_picture_slider(_picture_powerful, "relief", "Surface relief")
	_picture_slider(_picture_powerful, "depth", "Depth")
	_picture_slider(_picture_powerful, "prominences", "Prominences")
	UiKit.button(box, "Reset picture", app.sun.reset_picture)


func _picture_slider(parent: Control, key: String, text: String) -> void:
	var r: Array = app.sun.picture.RANGES[key]
	_picture_sliders[key] = UiKit.slider(parent, text, r[1], r[2], app.sun.picture.value(key), 0.05,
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
	box.add_child(UiKit.label("Fetch real data for any date since May 2010. The viewer downloads a "
		+ "magnetic map and SDO images and calculates the field lines.", SMALL, MUTED, true))
	var choose := func(i: int) -> void:
		_download_series = i == 1
		_download_series_box.visible = _download_series
		_update_summary()
	UiKit.segmented(box, ["One moment", "A series of days"], choose)

	box.add_child(UiKit.label("Date and time (UTC)", FONT, TEXT))
	_date["year"] = UiKit.stepper(box, "Year", 2010, 2030, 2017)
	_date["month"] = UiKit.stepper(box, "Month", 1, 12, 9)
	_date["day"] = UiKit.stepper(box, "Day", 1, 31, 6)
	_date["hour"] = UiKit.stepper(box, "Hour", 0, 23, 0)

	_download_series_box = VBoxContainer.new()
	_download_series_box.visible = false
	box.add_child(_download_series_box)
	_date["count"] = UiKit.stepper(_download_series_box, "How many", 2, 60, 8)
	_download_series_box.add_child(UiKit.label("One every", FONT - 1, TEXT))
	var every := [6.0, 12.0, 24.0, 48.0]
	var set_every := func(i: int) -> void:
		_every_hours = every[i]
		_update_summary()
	var seg := UiKit.segmented(_download_series_box, ["6 hours", "12 hours", "day", "2 days"], set_every)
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
	_summary = UiKit.label("", FONT - 1, ACCENT, true)
	box.add_child(_summary)

	var row := HBoxContainer.new()
	box.add_child(row)
	_build_button = UiKit.button(row, "Download", func(): _start_build(_quick.button_pressed))
	_build_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	UiKit.button(row, "Cancel", app.runner.cancel)
	_progress = ProgressBar.new()
	_progress.max_value = 1.0
	_progress.custom_minimum_size.y = 26
	box.add_child(_progress)
	_status = UiKit.label("", SMALL, MUTED, true)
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
	_legend_title = UiKit.label("", SMALL, MUTED)
	v.add_child(_legend_title)
	_legend_bar = TextureRect.new()
	_legend_bar.custom_minimum_size = Vector2(0, 16)
	_legend_bar.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_legend_bar.stretch_mode = TextureRect.STRETCH_SCALE
	v.add_child(_legend_bar)
	var ends := HBoxContainer.new()
	v.add_child(ends)
	_legend_lo = UiKit.label("", SMALL, MUTED)
	_legend_lo.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ends.add_child(_legend_lo)
	_legend_hi = UiKit.label("", SMALL, MUTED)
	ends.add_child(_legend_hi)


# ================================================================== behaviour

func _on_snapshot_shown(s: Snapshot) -> void:
	_rebuild_cards()
	_update_date(s)
	_library.on_snapshot_shown(s)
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
	var t := UiKit.label(info["title"], FONT + 1, TEXT)
	t.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(t)
	var st := UiKit.label(info["subtitle"], SMALL, MUTED)
	st.mouse_filter = Control.MOUSE_FILTER_IGNORE
	col.add_child(st)
	_cards_box.add_child(b)


func _update_about() -> void:
	var key := app.sun.surface_layer
	var info := LayerInfo.layer(key)
	_about_title.text = "About this view: " + info["title"]
	_about_text.text = info["text"]
	_about_look_for.text = "Look for: " + info["look_for"]
	_about_look_for.visible = info["look_for"] != ""
	if _about_terms_key != key:                  # rebuilding would fold open answers again
		_about_terms_key = key
		for c in _about_terms.get_children():
			c.queue_free()
		for t in info["terms"]:
			UiKit.fold(_about_terms, LayerInfo.TERMS[t][0], LayerInfo.TERMS[t][1])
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
	_time_label.text = "%02d:%02d UT  ·  %s  ·  %s" % [dt["hour"], dt["minute"], s.mode_name(),
		_library.position_text(app.current_index)]
	_library.update_event_box(s)


func _on_library_changed() -> void:
	_library.refresh()
	_on_current_changed(app.current_index)


func _on_current_changed(index: int) -> void:
	_updating = true
	var n := app.library.snapshots.size()
	_timeline.max_value = maxi(n - 1, 0)
	_timeline.editable = n > 1
	_timeline.value = index
	_library.on_current_changed(index)
	var s := app.current_snapshot()
	if s != null:
		_update_date(s)
	_updating = false


func _sync_view() -> void:
	var explore := app.sun.style == SunSystem.Style.EXPLORE
	_mode_buttons[0].set_pressed_no_signal(explore)
	_mode_buttons[1].set_pressed_no_signal(not explore)
	_quality_buttons[0].set_pressed_no_signal(app.sun.quality == SunSystem.Quality.POWERFUL)
	_quality_buttons[1].set_pressed_no_signal(app.sun.quality == SunSystem.Quality.PERFORMANCE)
	_sky_buttons[0].set_pressed_no_signal(app.sky_map)
	_sky_buttons[1].set_pressed_no_signal(not app.sky_map)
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
	var l := UiKit.label(text, FONT - 1, TEXT)
	l.custom_minimum_size.x = 70
	row.add_child(l)
	UiKit.button(row, "◀", func(): step.call(-1))
	var d := UiKit.label("", FONT - 1, ACCENT)
	d.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	d.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	row.add_child(d)
	UiKit.button(row, "▶", func(): step.call(1))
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
	var n: int = _date["count"].value if _download_series else 1
	var minutes := ceili(n * (0.5 if _quick.button_pressed else 1.0) + (1.5 if _hires.button_pressed else 0.0))
	if not _download_series:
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
	var n: int = _date["count"].value if _download_series else 1
	app.runner.build(start, n, _every_hours, quick, _hires.button_pressed)


func _set_building(on: bool) -> void:
	_build_button.disabled = on
	if on:
		_progress.value = 0.0
		_status.text = "Starting…"


func _on_build_progress(f: float, msg: String) -> void:
	_progress.value = f
	_status.text = msg
	_library.on_build_progress(f)


func _on_build_finished(ok: bool) -> void:
	_set_building(false)
	_library.on_build_finished(ok)
	_status.text = "Done. The new snapshots are on the timeline." if ok else "Something went wrong; see the technical log."


# ================================================================== helpers

func _option_setter(property: String) -> Callable:
	return func(v) -> void:
		app.sun.line_options.set(property, v)
		app.sun.rebuild_field_lines()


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


## A switch with its title and one-line explanation from LayerInfo.FEATURES.
func _toggle(parent: Control, key: String, on: bool, on_toggle: Callable, indent := false) -> Control:
	var info: Array = LayerInfo.FEATURES[key]
	return UiKit.toggle(parent, info[0], info[1], on, on_toggle, indent)
