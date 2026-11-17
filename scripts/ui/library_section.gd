extends RefCounted
## "Which moment am I looking at?": the parts of the control panel about the
## snapshot library and notable events.
##
##   event box        the card under the date ("Today: ... flare"); click it to
##                    turn the Sun to the event; offers to download the
##                    snapshot of the event's hour if the library has none
##   Snapshots        the library grouped into series (no gap longer than the
##                    playback gap): one card per series with dates, cadence,
##                    build mode, events and Play; the days of the series on
##                    screen as buttons
##   Notable events   every event in LayerInfo.EVENTS with Show / Download
##
## The ControlPanel creates it, hands it the boxes to fill and forwards a few
## notifications (snapshot shown, current snapshot changed, download progress).

const UiKit := preload("res://scripts/ui/ui_kit.gd")
## A snapshot this close to an event counts as "its" snapshot (no download offered).
const EVENT_SNAPSHOT_HOURS := 3.0

signal download_started                  ## the panel clears its technical log

var app: SunViewerApp

var _event: Dictionary = {}              # the event in the box
var _event_label: Label
var _event_hint: Label
var _event_get: Button                   # "Download the snapshot of ..."
var _event_box: PanelContainer
var _event_download := false             # the running download was started here
var _focus_after_show: Dictionary = {}   # event to turn to once its snapshot is shown

var _snapshots_box: VBoxContainer
var _events_box: VBoxContainer
var _series_open := {}                   # series key (id of its first snapshot) -> unfolded?
var _top_key := ""                       # key of the series whose card is on top
var _day_buttons := {}                   # snapshot index -> its day button
var _day_group := ButtonGroup.new()


func _init(app_: SunViewerApp) -> void:
	app = app_


# ------------------------------------------------------------------ event box

## The event card under the date banner, added to `parent` (hidden until an event is near).
func build_event_box(parent: Control) -> void:
	_event_box = UiKit.card(parent, Color(1.0, 0.55, 0.2, 0.14))
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 2)
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_event_box.add_child(v)
	_event_label = UiKit.label("", UiKit.FONT, UiKit.TEXT, true)
	v.add_child(_event_label)
	_event_hint = UiKit.label("Click to see where on the Sun  ›", UiKit.SMALL, UiKit.ACCENT)
	v.add_child(_event_hint)
	_event_get = UiKit.button(v, "", func(): _download_event(_event))
	_event_get.visible = false
	_event_box.visible = false
	_event_box.mouse_filter = Control.MOUSE_FILTER_STOP
	_event_box.gui_input.connect(_on_event_box_input)


## Show the event near snapshot `s`, if any.
func update_event_box(s: Snapshot) -> void:
	var events := LayerInfo.events_near(s.unix_time, 1.0)
	_event_box.visible = not events.is_empty()
	_event = events[0] if not events.is_empty() else {}
	if events.is_empty():
		return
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
	_turn_to(_event)


func _turn_to(e: Dictionary) -> void:
	var dir := app.sun.event_direction(e) if not e.is_empty() else Vector3.ZERO
	if dir == Vector3.ZERO:
		return
	if not app.sun.show_regions:
		app.sun.set_show_regions(true)
	app.turn_sun_to(dir, true)


func _update_event_get() -> void:
	var missing := not _event.is_empty() and _event_snapshot(_event) < 0
	_event_get.visible = missing
	if missing:
		var dt := Time.get_datetime_dict_from_unix_time(_event_build_unix(_event))
		_event_get.text = "Download the snapshot of %d %s, %02d:00 UT (about 1 minute)" % [
			dt["day"], UiKit.short_month(dt["month"]), dt["hour"]]
		_event_get.disabled = app.runner.is_running()


# ------------------------------------------------------------------ notifications from the panel

## A snapshot is on screen: finish a pending "turn to the event".
func on_snapshot_shown(s: Snapshot) -> void:
	if not _focus_after_show.is_empty() and not LayerInfo.events_near(s.unix_time, 1.0).is_empty():
		var e := _focus_after_show
		_focus_after_show = {}
		_turn_to(e)


## The current snapshot changed: highlight its day; if it is in another series,
## unfold that one and put it on top (a series you folded yourself stays folded).
func on_current_changed(index: int) -> void:
	if _day_buttons.has(index):
		_day_buttons[index].set_pressed_no_signal(true)
	var key := _series_key_of(index)
	if key != "" and key != _top_key:
		_series_open[key] = true
		refresh.call_deferred()


func on_build_progress(f: float) -> void:
	if _event_download:
		_event_get.text = "Downloading… %d %%" % roundi(100.0 * f)


func on_build_finished(ok: bool) -> void:
	var from_event := _event_download
	_event_download = false
	_update_event_get()
	_refresh_events()
	if from_event and not ok:
		_focus_after_show = {}
		_event_get.text = "Download failed; see Get new data → Show technical log"


## "day 4 of 8 in this series" (or "snapshot 4 of 10" outside a series), for the date banner.
func position_text(index: int) -> String:
	for se in series():
		if index >= se[0] and index <= se[1] and se[1] > se[0]:
			return "day %d of %d in this series" % [index - se[0] + 1, se[1] - se[0] + 1]
	return "snapshot %d of %d" % [index + 1, app.library.snapshots.size()]


# ------------------------------------------------------------------ events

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


## Build the snapshot at an event's time; when it is shown, turn to the event.
func _download_event(e: Dictionary) -> void:
	if e.is_empty() or app.runner.is_running():
		return
	download_started.emit()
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
		on_snapshot_shown(app.current_snapshot())
	else:
		app.select_snapshot(i)


## The "Notable events" section: every known event, with Show or Download.
func _refresh_events() -> void:
	if _events_box == null:
		return
	for c in _events_box.get_children():
		c.queue_free()
	_events_box.add_child(UiKit.label("Moments worth seeing. Show goes to the nearest snapshot and turns "
		+ "the Sun to the spot; Download fetches a snapshot at the moment itself (about 1 minute).",
		UiKit.SMALL, UiKit.MUTED, true))
	for e in LayerInfo.EVENTS:
		var row := HBoxContainer.new()
		_events_box.add_child(row)
		var dt := Time.get_datetime_dict_from_unix_time(int(Time.get_unix_time_from_datetime_string(e["time"])))
		var l := UiKit.label("%d %s %d  ·  %s" % [dt["day"], UiKit.short_month(dt["month"]), dt["year"], e["label"]],
			UiKit.FONT - 1, UiKit.TEXT)
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(l)
		if _event_snapshot(e, 24.0) >= 0:
			UiKit.button(row, "Show", func(): _show_event(e))
		if _event_snapshot(e) < 0:
			var b := UiKit.button(row, "Download", func(): _download_event(e))
			b.disabled = app.runner.is_running()


# ------------------------------------------------------------------ snapshots

## Fill the panel's "Snapshots" and "Notable events" sections.
func build_sections(snapshots_box: VBoxContainer, events_box: VBoxContainer) -> void:
	_snapshots_box = snapshots_box
	_events_box = events_box


## Rebuild both sections (the library or a fold changed). The series on screen
## comes first, then the others, newest first.
func refresh() -> void:
	_refresh_events()
	if _snapshots_box == null:
		return
	for c in _snapshots_box.get_children():
		c.queue_free()
	_day_buttons.clear()
	_day_group = ButtonGroup.new()
	var all := series()
	if all.is_empty():
		_snapshots_box.add_child(UiKit.label("No snapshots yet: get some under Get new data.",
			UiKit.SMALL, UiKit.MUTED, true))
		return
	_snapshots_box.add_child(UiKit.label("Grouped into series of days in a row. Pick a day, or play a "
		+ "whole series.", UiKit.SMALL, UiKit.MUTED, true))
	var current_key := _series_key_of(app.current_index)
	_top_key = current_key
	if current_key != "" and not _series_open.has(current_key):
		_series_open[current_key] = true
	var order := []
	for k in range(all.size() - 1, -1, -1):
		if app.current_index >= all[k][0] and app.current_index <= all[k][1]:
			order.push_front(all[k])
		else:
			order.append(all[k])
	for se in order:
		_add_series_card(se[0], se[1])
	on_current_changed(app.current_index)


## [lo, hi] index pairs of the library's series, oldest first.
func series() -> Array:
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
	for se in series():
		if index >= se[0] and index <= se[1]:
			return app.library.snapshots[se[0]].id
	return ""


func _add_series_card(lo: int, hi: int) -> void:
	var snaps := app.library.snapshots
	var first: Snapshot = snaps[lo]
	var last: Snapshot = snaps[hi]
	var key := first.id
	var open: bool = _series_open.get(key, false)
	var card := UiKit.card(_snapshots_box, Color(1, 1, 1, 0.045))
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 4)
	card.add_child(v)

	# Title (click to fold / unfold) and Play.
	var head := HBoxContainer.new()
	v.add_child(head)
	var title := Button.new()
	title.flat = true
	title.alignment = HORIZONTAL_ALIGNMENT_LEFT
	title.text = ("▾  " if open else "▸  ") + _series_title(first, last)
	title.add_theme_font_size_override("font_size", UiKit.FONT + 1)
	title.add_theme_color_override("font_color", UiKit.ACCENT)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.pressed.connect(func() -> void:
		_series_open[key] = not open
		refresh.call_deferred())
	head.add_child(title)
	if hi > lo:
		UiKit.button(head, "▶  Play", func() -> void:
			app.set_range(lo, hi)
			app.set_playing(true))

	# "8 snapshots · one per day · Standard · downloaded"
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
	v.add_child(UiKit.label("  ·  ".join(facts), UiKit.SMALL, UiKit.MUTED, true))

	# Events in the series; the day closest to each gets a star.
	var ev := []
	var starred := {}
	for e in LayerInfo.EVENTS:
		var t := Time.get_unix_time_from_datetime_string(e["time"])
		if t >= first.unix_time - 86400.0 and t <= last.unix_time + 86400.0:
			var dt := Time.get_datetime_dict_from_unix_time(int(t))
			ev.append("%s %d %s" % [e["label"], dt["day"], UiKit.short_month(dt["month"])])
			var best := lo
			for i in range(lo, hi + 1):
				if absf(snaps[i].unix_time - t) < absf(snaps[best].unix_time - t):
					best = i
			starred[best] = true
	if not ev.is_empty():
		v.add_child(UiKit.label("★ " + "  ·  ".join(ev), UiKit.SMALL, UiKit.ACCENT, true))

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
		var b := Button.new()
		b.toggle_mode = true
		b.button_group = _day_group
		b.text = "%s%d %s · %02d:%02d\n%s" % ["★ " if starred.has(i) else "", dt["day"],
			UiKit.short_month(dt["month"]), dt["hour"], dt["minute"], s.mode_name()]
		b.tooltip_text = "%s, %s%s" % [s.label(), s.mode_name(), ", downloaded" if s.is_downloaded() else ""]
		b.custom_minimum_size = Vector2(196, 58)
		b.add_theme_font_size_override("font_size", UiKit.SMALL + 1)
		b.pressed.connect(func(): app.select_snapshot(i))
		grid.add_child(b)
		_day_buttons[i] = b


## "3 – 10 Sep 2017", "28 Aug – 3 Sep 2017", "30 Dec 2017 – 2 Jan 2018" or "2 Jul 2019, 18:00 UT".
func _series_title(first: Snapshot, last: Snapshot) -> String:
	var a := Time.get_datetime_dict_from_unix_time(int(first.unix_time))
	var b := Time.get_datetime_dict_from_unix_time(int(last.unix_time))
	var ma := UiKit.short_month(a["month"])
	var mb := UiKit.short_month(b["month"])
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
	var h: int = gaps[gaps.size() >> 1]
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
