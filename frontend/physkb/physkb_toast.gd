extends CanvasLayer
## Short message over the game, e.g. when the game keys are switched.

const SHOW_SECONDS := 2.0
const FADE_SECONDS := 0.4

var _tween: Tween

func show_message(text: String) -> void:
	var vp := get_viewport().get_visible_rect().size
	%Message.add_theme_font_size_override("font_size", int(max(12, min(vp.x, vp.y) * 0.03)))
	%Message.text = text
	%Panel.reset_size()
	%Panel.position = Vector2((vp.x - %Panel.size.x) / 2.0, vp.y * 0.06)
	%Panel.modulate.a = 1.0
	visible = true
	if _tween:
		_tween.kill()
	_tween = create_tween()
	_tween.tween_interval(SHOW_SECONDS)
	_tween.tween_property(%Panel, "modulate:a", 0.0, FADE_SECONDS)
	_tween.tween_callback(hide)
