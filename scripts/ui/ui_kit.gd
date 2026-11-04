extends RefCounted
## The panel's look and its small building blocks: colours, font sizes, the
## theme, and helpers that create one widget each (label, card, button row,
## slider, number stepper). Knows nothing about the Sun or the app, so the
## panel code that uses it reads as "what is on the panel", not "how a label
## is styled". Used as `const UiKit := preload("res://scripts/ui/ui_kit.gd")`.
##
## Deliberately no popups (OptionButton, SpinBox arrows, tooltips that matter):
## they are awkward with a VR laser pointer. Choices are button rows, numbers
## are steppers with big -/+ buttons.

const ACCENT := Color(1.0, 0.68, 0.3)
const TEXT := Color(0.93, 0.93, 0.95)
const MUTED := Color(0.62, 0.64, 0.7)
const FONT := 19
const SMALL := 15
const MONTHS := ["January", "February", "March", "April", "May", "June", "July", "August",
	"September", "October", "November", "December"]


## "Sep" for month 9.
static func short_month(month: int) -> String:
	return MONTHS[month - 1].substr(0, 3)


static func label(text: String, size_px: int, color: Color, wrap_text := false) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size_px)
	l.add_theme_color_override("font_color", color)
	if wrap_text:
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return l


## A rounded, tinted box added to `parent`; put content inside it.
static func card(parent: Control, bg: Color) -> PanelContainer:
	var p := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.set_corner_radius_all(12)
	sb.set_content_margin_all(12)
	p.add_theme_stylebox_override("panel", sb)
	parent.add_child(p)
	return p


static func button(parent: Control, text: String, on_press: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(64, 46)
	if on_press.is_valid():
		b.pressed.connect(on_press)
	parent.add_child(b)
	return b


## A switch with a one-line explanation below it.
static func toggle(parent: Control, title: String, explanation: String, on: bool, on_toggle: Callable,
		indent := false) -> Control:
	var m := MarginContainer.new()
	m.add_theme_constant_override("margin_left", 28 if indent else 0)
	parent.add_child(m)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", -4)
	m.add_child(v)
	var c := CheckButton.new()
	c.text = title
	c.button_pressed = on
	c.toggled.connect(on_toggle)
	v.add_child(c)
	var dm := MarginContainer.new()
	dm.add_theme_constant_override("margin_left", 4)
	dm.add_child(label(explanation, SMALL, MUTED, true))
	v.add_child(dm)
	return m


## A question (flat button) that unfolds its answer below it, e.g. "What is a
## coronal loop?". Folded at the start; no popup, so it works in VR too.
static func fold(parent: Control, question: String, answer: String) -> Control:
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 0)
	parent.add_child(v)
	var b := Button.new()
	b.flat = true
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.add_theme_font_size_override("font_size", FONT - 1)
	b.add_theme_color_override("font_color", ACCENT)
	b.add_theme_color_override("font_hover_color", ACCENT.lightened(0.3))
	v.add_child(b)
	var m := MarginContainer.new()
	m.add_theme_constant_override("margin_left", 22)
	m.add_theme_constant_override("margin_bottom", 4)
	m.add_child(label(answer, FONT - 1, TEXT, true))
	v.add_child(m)
	var set_open := func(o: bool) -> void:
		m.visible = o
		b.text = ("▾  " if o else "▸  ") + question
	set_open.call(false)
	b.pressed.connect(func(): set_open.call(not m.visible))
	return v


## A row of buttons of which exactly one is pressed (the first at the start).
static func segmented(parent: Control, labels: Array, on_select: Callable) -> Array[Button]:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 2)
	parent.add_child(row)
	var group := ButtonGroup.new()
	var out: Array[Button] = []
	for i in labels.size():
		var b := button(row, labels[i], func(): on_select.call(i))
		b.toggle_mode = true
		b.button_group = group
		b.button_pressed = i == 0
		out.append(b)
	return out


## A named slider in a row.
static func slider(parent: Control, text: String, lo: float, hi: float, value: float, step: float,
		on_change: Callable) -> HSlider:
	var row := HBoxContainer.new()
	parent.add_child(row)
	var l := label(text, FONT - 1, TEXT)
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


static func stepper(parent: Control, text: String, lo: int, hi: int, value: int) -> Stepper:
	var s := Stepper.new(text, lo, hi, value)
	parent.add_child(s)
	return s


static func make_theme() -> Theme:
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
