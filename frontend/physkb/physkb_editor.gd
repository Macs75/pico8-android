extends CanvasLayer
class_name PhysKbEditor
## Keyboard settings screen (Options > Controls > Keyboard Mapping).
## The frame is physkb_editor.tscn; the rows are generated from the action list.

const A = preload("res://physkb/physkb_actions.gd")

const COL_ROW := Color(0.7, 0.7, 0.7)
const COL_HEADER := Color(0.9, 0.9, 0.9)
const COL_HINT := Color(0.5, 0.5, 0.5)
const COL_WARN := Color(1.0, 0.64, 0.0) # PICO-8 orange

var _font: int = 12
var _scale: float = 1.2
@onready var _list: VBoxContainer = %List
@onready var _scroll: ScrollContainer = %Scroll
@onready var _margin: MarginContainer = %Margin
@onready var _title: Label = %Title
@onready var _btn_close: Button = %BtnClose
@onready var _btn_reset: Button = %BtnReset
var _rows: Dictionary = {} # action id -> {bind, clear, warn, def}
var _collapsed: Dictionary = {A.G_CHARS: true, A.G_SHORTCUTS: true, A.G_APP: true}
var _capturing: String = ""

func _ready() -> void:
	_btn_close.pressed.connect(close)
	_btn_reset.pressed.connect(_on_reset_pressed)
	_rebuild()
	_btn_close.grab_focus()
	get_tree().root.size_changed.connect(_rebuild)
	PhysKb.changed.connect(_refresh)
	if PicoVideoStreamer.instance:
		PicoVideoStreamer.instance.set_input_blocked(true)

func _exit_tree() -> void:
	if is_instance_valid(PicoVideoStreamer.instance):
		PicoVideoStreamer.instance.set_input_blocked(false)

func close() -> void:
	queue_free()

# -------------------------------------------------------------------- list

func _rebuild() -> void:
	var vp := get_viewport().get_visible_rect().size
	_font = int(max(12, min(vp.x, vp.y) * 0.03))
	_scale = clamp(_font / 10.0, 1.2, 3.0)
	for side in ["margin_top", "margin_bottom"]:
		_margin.add_theme_constant_override(side, int(vp.y * 0.08))
	for side in ["margin_left", "margin_right"]:
		_margin.add_theme_constant_override(side, int(vp.x * 0.06))
	_title.add_theme_font_size_override("font_size", int(_font * 1.1))
	_btn_close.add_theme_font_size_override("font_size", _font)
	_btn_reset.add_theme_font_size_override("font_size", _font)

	var keep_scroll := _scroll.scroll_vertical
	_capturing = ""
	_rows.clear()
	for c in _list.get_children():
		_list.remove_child(c)
		c.queue_free()

	if not Applinks.has_physical_keyboard():
		_add_hint("No physical keyboard detected. If you have one, set Remap keys to Always.", COL_WARN)
	_add_select("Remap keys", "remap_mode", ["Auto", "Always", "Off"],
		"Auto: when a physical keyboard is detected. Applies to everything below")
	_add_select("Game keys", "game_keys_mode", ["Auto", "Always", "Off"],
		"Auto: in Splore and in game (needs PICO-8 0.2.7 to detect them)")
	_add_hint("Tap Fn or double-tap Shift to switch the game keys off and on, e.g. to type in the Splore search. Not every keyboard sends Fn.")
	_add_toggle("Show help", "show_help", "Explain the keys when a keyboard is connected")
	_add_hint("Tap a key box, then press the keys. ✖ clears it, ↺ restores the default.")

	for g in A.GROUPS:
		_add_group(g[0], g[1], g[2])

	_refresh()
	_scroll.set_deferred("scroll_vertical", keep_scroll)

func _row_label(text: String, tip: String) -> Button:
	# Same flat, left-aligned label buttons the options menu rows use.
	var b := Button.new()
	b.text = text
	b.tooltip_text = tip
	b.flat = true
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.clip_text = true
	b.add_theme_font_size_override("font_size", _font)
	b.add_theme_color_override("font_color", COL_ROW)
	b.add_theme_color_override("font_focus_color", Color.WHITE)
	b.add_theme_color_override("font_hover_color", Color.WHITE)
	b.add_theme_color_override("font_pressed_color", Color(0.8, 0.8, 0.8))
	return b

func _wrap_scaled(ctrl: Control, width: float, factor: float) -> Control:
	# Options-menu trick: scale the widget inside a wrapper that reserves room.
	var wrapper := Control.new()
	var natural := ctrl.get_combined_minimum_size()
	var h: float = max(30.0, natural.y) * _scale
	wrapper.custom_minimum_size = Vector2(width * _scale, h)
	ctrl.scale = Vector2(factor, factor)
	ctrl.position.y = (h - natural.y * factor) / 2.0
	wrapper.add_child(ctrl)
	return wrapper

func _add_toggle(text: String, key: String, tip: String) -> void:
	var row := HBoxContainer.new()
	var label := _row_label(text, tip)
	var toggle := CheckButton.new()
	toggle.button_pressed = PhysKb.get(key)
	toggle.toggled.connect(func(on): PhysKb.set_option(key, on))
	label.pressed.connect(func(): toggle.button_pressed = not toggle.button_pressed)
	row.add_child(label)
	row.add_child(_wrap_scaled(toggle, 70.0, _scale))
	_list.add_child(row)

func _add_select(text: String, key: String, items: Array, tip: String) -> void:
	var row := HBoxContainer.new()
	var label := _row_label(text, tip)
	var opt := OptionButton.new()
	for it in items:
		opt.add_item(it)
	opt.select(PhysKb.get(key))
	opt.add_theme_font_size_override("font_size", int(_font * 0.5))
	opt.item_selected.connect(func(i): PhysKb.set_option(key, i))
	label.pressed.connect(func():
		opt.select((opt.selected + 1) % opt.item_count)
		PhysKb.set_option(key, opt.selected))
	row.add_child(label)
	row.add_child(_wrap_scaled(opt, 120.0, _scale * 0.6))
	_list.add_child(row)

func _add_hint(text: String, color: Color = COL_HINT) -> void:
	var l := Label.new()
	l.text = text
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", int(_font * 0.7))
	l.add_theme_color_override("font_color", color)
	_list.add_child(l)

func _add_group(id: String, title: String, hint: String) -> void:
	var collapsed: bool = _collapsed.get(id, false)
	var header := Button.new()
	header.flat = true
	header.alignment = HORIZONTAL_ALIGNMENT_LEFT
	header.text = ("▶️ " if collapsed else "🔽 ") + title
	header.add_theme_font_size_override("font_size", int(_font * 1.1))
	header.add_theme_color_override("font_color", COL_HEADER)
	header.add_theme_color_override("font_focus_color", Color.WHITE)
	header.add_theme_color_override("font_hover_color", Color.WHITE)
	_list.add_child(header)

	var body := MarginContainer.new()
	body.add_theme_constant_override("margin_left", int(15 * _scale))
	body.visible = not collapsed
	_list.add_child(body)
	header.pressed.connect(func():
		body.visible = not body.visible
		_collapsed[id] = not body.visible
		header.text = ("🔽 " if body.visible else "▶️ ") + title)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", int(_font * 0.3))
	body.add_child(box)
	if not hint.is_empty():
		var l := Label.new()
		l.text = hint
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.add_theme_font_size_override("font_size", int(_font * 0.7))
		l.add_theme_color_override("font_color", COL_HINT)
		box.add_child(l)
	for a in PhysKb.actions:
		if a.group == id:
			box.add_child(_make_row(a))

func _small_button(text: String, tip: String) -> Button:
	var b := UIUtils.create_pixel_button(text, int(_font * 0.8))
	b.tooltip_text = tip
	return b

func _make_row(a: Dictionary) -> Control:
	var wrap := VBoxContainer.new()
	wrap.add_theme_constant_override("separation", 0)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", int(_font * 0.4))
	wrap.add_child(row)

	var names := VBoxContainer.new()
	names.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	names.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	names.add_theme_constant_override("separation", 0)
	row.add_child(names)
	var name := Label.new()
	name.text = a.label
	name.clip_text = true
	name.add_theme_font_size_override("font_size", int(_font * 0.8))
	name.add_theme_color_override("font_color", COL_ROW)
	names.add_child(name)
	if a.has("native"):
		# What PICO-8 itself listens for, so a moved shortcut stays recognisable.
		var native := Label.new()
		native.text = "PICO-8: " + A.combo_text(a.native)
		native.clip_text = true
		native.add_theme_font_size_override("font_size", int(_font * 0.6))
		native.add_theme_color_override("font_color", COL_HINT)
		names.add_child(native)

	var refs := {}
	var def := _small_button("↺", "Back to the default")
	def.pressed.connect(func(): PhysKb.set_binding(a.id, int(a.def)))
	row.add_child(def)
	refs["def"] = def

	var bind := _small_button("-", "Tap, then press the key combination")
	bind.toggle_mode = true
	bind.custom_minimum_size.x = _font * 7.5
	bind.toggled.connect(_on_bind_toggled.bind(a.id))
	row.add_child(bind)
	refs["bind"] = bind

	var clear := _small_button("✖", "Clear this binding")
	clear.pressed.connect(func(): PhysKb.set_binding(a.id, 0))
	row.add_child(clear)
	refs["clear"] = clear

	var warn := Label.new()
	warn.visible = false
	warn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	warn.add_theme_font_size_override("font_size", int(_font * 0.7))
	warn.add_theme_color_override("font_color", COL_WARN)
	wrap.add_child(warn)
	refs["warn"] = warn

	_rows[a.id] = refs
	return wrap

## Updates every row from PhysKb's state (texts, conflict warnings).
func _refresh() -> void:
	for id in _rows:
		var r: Dictionary = _rows[id]
		var capturing: bool = (_capturing == id)
		r.bind.set_pressed_no_signal(capturing)
		r.bind.text = "press…" if capturing else A.combo_text(PhysKb.get_binding(id))
		r.def.visible = not PhysKb.is_default(id)
		r.clear.disabled = PhysKb.get_binding(id) == 0
		var others: PackedStringArray = PhysKb.conflicts(id)
		var clash := not others.is_empty()
		for col in ["font_color", "font_hover_color", "font_focus_color"]:
			if clash:
				r.bind.add_theme_color_override(col, COL_WARN)
			else:
				r.bind.remove_theme_color_override(col)
		r.warn.visible = clash
		if clash:
			r.warn.text = "⚠ also used by: " + ", ".join(others)

# ----------------------------------------------------------------- capture

func _on_bind_toggled(on: bool, id: String) -> void:
	_capturing = id if on else ""
	_refresh()

func _input(event: InputEvent) -> void:
	if _capturing.is_empty() or not (event is InputEventKey):
		return
	get_viewport().set_input_as_handled()
	var key := PhysKb.event_key(event)
	if key == KEY_BACK: # Android Back cancels
		_on_bind_toggled(false, _capturing)
		return
	if not event.pressed or event.echo or key == KEY_NONE or key == KEY_UNKNOWN or PhysKb.is_modifier_key(key):
		return
	var id := _capturing
	_capturing = ""
	PhysKb.set_binding(id, A.combo(PhysKb.event_mods(event), key))
	_refresh()

func _on_reset_pressed() -> void:
	if has_node("CustomConfirmDialog"):
		return
	var close_dialog := func():
		var d = get_node_or_null("CustomConfirmDialog")
		if d: d.queue_free()
	UIUtils.create_confirm_dialog(self, "Reset", "RESET ALL KEY BINDINGS?", "YES", "NO", false,
		func():
			close_dialog.call()
			PhysKb.reset_all(),
		close_dialog)
