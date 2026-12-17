extends CanvasLayer
## Explains the keys when a physical keyboard is found (see PhysKb.show_help).

const A = preload("res://physkb/physkb_actions.gd")

func _ready() -> void:
	%KeysMove.text = _keys(["game_up", "game_left", "game_down", "game_right"])
	%KeysO.text = _keys(["game_o"])
	%KeysX.text = _keys(["game_x"])
	%KeysPause.text = _keys(["game_pause"])
	%DontShow.toggled.connect(_on_dont_show_toggled)
	_on_dont_show_toggled(false)
	%BtnOk.pressed.connect(close)
	%Dialog.cancel_callback = close
	_apply_size()
	get_tree().root.size_changed.connect(_apply_size)
	%BtnOk.grab_focus.call_deferred()
	if PicoVideoStreamer.instance:
		PicoVideoStreamer.instance.set_input_blocked(true)

func _exit_tree() -> void:
	if is_instance_valid(PicoVideoStreamer.instance):
		PicoVideoStreamer.instance.set_input_blocked(false)

func _on_dont_show_toggled(on: bool) -> void:
	%DontShow.text = ("[X]" if on else "[ ]") + " Don't show again"

func close() -> void:
	if %DontShow.button_pressed:
		PhysKb.set_option("show_help", false)
	queue_free()

func _keys(ids: Array) -> String:
	return " ".join(ids.map(func(id): return A.combo_text(PhysKb.get_binding(id))))

func _apply_size() -> void:
	var vp := get_viewport().get_visible_rect().size
	var font_size := int(max(12, min(vp.x, vp.y) * 0.03))
	for node in %Content.find_children("*", "Control", true, false):
		if node is Label or node is Button:
			node.add_theme_font_size_override("font_size", font_size)
	%Panel.custom_minimum_size.x = min(vp.x * 0.85, vp.y * 1.1)
