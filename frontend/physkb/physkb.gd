extends Node
## Physical keyboard support, autoloaded as "PhysKb".
## Based on the work of mboeckx (https://github.com/mboeckx/pico8-android-keyboard).
##
## Self-contained: it attaches an input node to the main scene at runtime and
## talks to PicoVideoStreamer only through its public methods (send_key /
## send_input). By default it does nothing unless Android reports a physical
## keyboard.
##
## Key flow: physkb_input.gd sees a key event before PicoVideoStreamer does and
## calls handle_key(). Returning true means "consumed" (we sent something else,
## or deliberately nothing); false lets the event continue unchanged.

const A = preload("res://physkb/physkb_actions.gd")
const InputNode = preload("res://physkb/physkb_input.gd")
const EditorScene = preload("res://physkb/physkb_editor.tscn")
const HelpScene = preload("res://physkb/physkb_help.tscn")
const ToastScene = preload("res://physkb/physkb_toast.tscn")

const SECTION := "physkb"
const ONCE_GUARD_MS := 300 # one-shot actions fire at most once per this interval
const TAP_MS := 400 # longest press that is a tap, and longest pause in a double tap
const KEYBOARD_CHECK_MS := 1000

const SC_LCTRL := 224
const SC_LSHIFT := 225
const SC_LALT := 226
const SDL_SHIFT := 0x0001
const SDL_CTRL := 0x0040
const SDL_ALT := 0x0100

# NavState bits reported by the shim (only meaningful on PICO-8 0.2.7).
const NAV_EDITOR := 0x01
const NAV_GAME := 0x02
const NAV_SPLORE := 0x08
const NAV_CONSOLE := 0x10
const NAV_SCREEN_MASK := 0x1B

enum Remap {AUTO, ALWAYS, OFF} # AUTO: when a physical keyboard is detected
enum GameKeys {AUTO, ALWAYS, OFF} # AUTO: in Splore and in game

signal changed

var remap_mode: int = Remap.AUTO
var game_keys_mode: int = GameKeys.AUTO
var show_help: bool = true # explain the keys when a keyboard is found
var bindings: Dictionary = {} # action id -> combo (0 = cleared); absent = default

var actions: Array = []

var _by_id: Dictionary = {}
var _game_lookup: Dictionary = {} # combo -> action
var _main_lookup: Dictionary = {} # combo -> action
var _blocked: Dictionary = {} # native combos of shortcuts that were moved/cleared
var _users: Dictionary = {} # combo -> [action ids]
var _active: Dictionary = {} # token -> state of an output being held
var _swallowed: Dictionary = {} # physical keys whose release must be eaten
var _lifted: int = 0 # modifiers the user holds that we released in PICO-8
var _forced: int = 0 # modifiers we pressed in PICO-8 that the user does not hold
var _last_fired: Dictionary = {} # action id -> msec, for one-shot actions
var _game_override = null
var _last_screen: int = -1
var _streamer: Node = null
var _toast: CanvasLayer = null
var _tap_key: int = KEY_NONE # key being tapped, see _track_tap()
var _tap_count: int = 0
var _tap_down_at: int = 0
var _tap_up_at: int = 0
var _has_keyboard: bool = false
var _keyboard_check_at: int = 0
var _help_shown: bool = false # once per session
var _announced: bool = false # the "on" message was shown since game keys were last off

func _ready() -> void:
	actions = A.build()
	for a in actions:
		_by_id[a.id] = a
	_load()
	_rebuild()

func _process(_delta: float) -> void:
	var s = PicoVideoStreamer.instance
	if not is_instance_valid(s):
		return
	if s != _streamer:
		_attach(s)
	var now := Time.get_ticks_msec()
	if now >= _keyboard_check_at:
		_keyboard_check_at = now + KEYBOARD_CHECK_MS
		var found: bool = Applinks.has_physical_keyboard()
		if found != _has_keyboard:
			_has_keyboard = found
			print("PhysKb: physical keyboard ", "detected" if found else "removed")
	if not is_active():
		return
	# Forget a manual game-keys toggle when PICO-8 moves to another screen.
	var current := screen()
	if current != _last_screen:
		_last_screen = current
		if _game_override != null:
			# Switched off by hand and now back on by itself: say so again.
			_announced = _announced and _game_override
			_game_override = null
	if not is_game_screen() or not game_keys_active() or not _streamer_has_input():
		return
	if show_help and not _help_shown:
		_help_shown = true
		_announced = true # the help says it all
		get_tree().root.add_child(HelpScene.instantiate())
	elif not _announced:
		_show_game_keys_state()

## False while a menu, editor or dialog is open.
func _streamer_has_input() -> bool:
	return _streamer.is_processing_unhandled_input() and not _streamer.input_blocked

## True when keys should be translated at all.
func is_active() -> bool:
	return _has_keyboard if remap_mode == Remap.AUTO else remap_mode == Remap.ALWAYS

func is_game_screen() -> bool:
	return (screen() & (NAV_GAME | NAV_SPLORE)) != 0

# ---------------------------------------------------------------- settings

func _load() -> void:
	remap_mode = PicoBootManager.get_setting(SECTION, "remap_mode", Remap.AUTO)
	game_keys_mode = PicoBootManager.get_setting(SECTION, "game_keys_mode", GameKeys.AUTO)
	show_help = PicoBootManager.get_setting(SECTION, "show_help", true)
	var b = PicoBootManager.get_setting(SECTION, "bindings", {})
	bindings = b if b is Dictionary else {}

func set_option(key: String, value) -> void:
	set(key, value)
	PicoBootManager.set_setting(SECTION, key, value)
	if key == "game_keys_mode":
		_game_override = null
	changed.emit()

func get_binding(id: String) -> int:
	if bindings.has(id):
		return int(bindings[id])
	return int(_by_id[id].def)

func is_default(id: String) -> bool:
	return get_binding(id) == int(_by_id[id].def)

func set_binding(id: String, combo: int) -> void:
	if combo == int(_by_id[id].def):
		bindings.erase(id)
	else:
		bindings[id] = combo
	_save_bindings()

func reset_all() -> void:
	bindings.clear()
	_save_bindings()

func _save_bindings() -> void:
	PicoBootManager.set_setting(SECTION, "bindings", bindings)
	_rebuild()
	changed.emit()

## Labels of the other actions bound to the same combination as `id`.
func conflicts(id: String) -> PackedStringArray:
	var out: PackedStringArray = []
	var c := get_binding(id)
	if c == 0:
		return out
	for other in _users.get(c, []):
		if other != id:
			out.append(_by_id[other].label)
	return out

func _rebuild() -> void:
	_game_lookup.clear()
	_main_lookup.clear()
	_blocked.clear()
	_users.clear()
	for a in actions:
		var c := get_binding(a.id)
		if c == 0:
			continue
		if not _users.has(c):
			_users[c] = []
		_users[c].append(a.id)
		# The on/off switch must also work while the game keys are off.
		var table := _game_lookup if a.group == A.G_GAME and a.kind != "host" else _main_lookup
		if not table.has(c):
			table[c] = []
		table[c].append(a)
	# A shortcut alone on PICO-8's own combination needs no translation at all.
	for c in _main_lookup.keys():
		var list: Array = _main_lookup[c]
		if list.size() == 1 and list[0].has("native") and c == int(list[0].native):
			_main_lookup.erase(c)
	for a in actions:
		if a.has("native") and get_binding(a.id) != int(a.native):
			_blocked[int(a.native)] = true

# ------------------------------------------------------------------- state

static func event_key(ev: InputEventKey) -> int:
	var k: int = ev.physical_keycode & KEY_CODE_MASK
	if k == KEY_NONE or k == KEY_UNKNOWN:
		k = ev.keycode & KEY_CODE_MASK
	return k

static func is_modifier_key(k: int) -> bool:
	return k == KEY_SHIFT or k == KEY_CTRL or k == KEY_ALT or k == KEY_META

func event_mods(ev: InputEventKey) -> int:
	var m := 0
	if ev.shift_pressed: m |= A.M_SHIFT
	if ev.ctrl_pressed: m |= A.M_CTRL
	if ev.alt_pressed: m |= A.M_ALT
	if ev.meta_pressed: m |= A.M_META
	return m | _virtual_mods()

func _virtual_mods() -> int:
	var m := 0
	if is_instance_valid(_streamer):
		if "Shift" in _streamer.held_keys: m |= A.M_SHIFT
		if "Ctrl" in _streamer.held_keys: m |= A.M_CTRL
		if "Alt" in _streamer.held_keys: m |= A.M_ALT
	return m

func screen() -> int:
	return _streamer.current_navstate & NAV_SCREEN_MASK if is_instance_valid(_streamer) else 0

func game_keys_active() -> bool:
	if _game_override != null:
		return _game_override
	match game_keys_mode:
		GameKeys.ALWAYS: return true
		GameKeys.OFF: return false
	return is_game_screen()

static func _sdl_mods(m: int) -> int:
	var r := 0
	if m & A.M_SHIFT: r |= SDL_SHIFT
	if m & A.M_CTRL: r |= SDL_CTRL
	if m & A.M_ALT: r |= SDL_ALT
	return r

# -------------------------------------------------------------- key events

func handle_key(ev: InputEventKey) -> bool:
	var key := event_key(ev)
	if key == KEY_NONE:
		return false
	# Modifier state always comes from the event itself, never from memory, so
	# a missed key-up can not leave a modifier "stuck".
	var held := event_mods(ev)
	_track_tap(ev, key)
	if key == KEY_UNKNOWN:
		return false
	if is_modifier_key(key):
		if key == KEY_CTRL: _lifted &= ~A.M_CTRL
		if key == KEY_SHIFT: _lifted &= ~A.M_SHIFT
		return false

	if not ev.pressed:
		if _active.has(key):
			_release(key, held)
			return true
		if _swallowed.erase(key):
			return true
		return false

	if _active.has(key) or _swallowed.has(key):
		if ev.echo:
			_repeat(key)
			return true
		# A new press without having seen the release: drop the stale state.
		_release(key, held)
		_swallowed.erase(key)

	if is_active():
		var combo := A.combo(held, key)
		var extra := 0
		var acts: Array = _resolve(combo)
		if acts.is_empty() and (held & A.M_SHIFT):
			# Let Shift ride along (e.g. Shift + an arrow binding selects text).
			acts = _resolve(combo & ~(A.M_SHIFT << 24)).filter(func(a): return a.kind == "key")
			extra = A.M_SHIFT
		if not acts.is_empty():
			_press(key, acts, extra, held)
			return true
		if _blocked.has(combo):
			_swallowed[key] = true
			return true

	_sync_mods(held)
	return false

## The game keys are switched, e.g. to type in the Splore search, by tapping Fn or
## by tapping Shift twice, with no other key in between.
## Godot has no code for Android's Fn (or Sym) key and reports KEY_UNKNOWN. Many
## keyboards never send Fn at all; Shift is on all of them, and unlike Ctrl there
## is no PICO-8 shortcut to hit by accident.
func _track_tap(ev: InputEventKey, key: int) -> void:
	if key != KEY_UNKNOWN and key != KEY_SHIFT:
		_tap_key = KEY_NONE
		return
	var now := Time.get_ticks_msec()
	if ev.pressed:
		if ev.echo:
			return
		if _tap_key != key or now - _tap_up_at > TAP_MS:
			_tap_count = 0
		_tap_key = key
		_tap_down_at = now
		return
	if _tap_key != key or now - _tap_down_at > TAP_MS:
		_tap_key = KEY_NONE
		return
	_tap_count += 1
	_tap_up_at = now
	if _tap_count < (1 if key == KEY_UNKNOWN else 2):
		return
	_tap_key = KEY_NONE
	if is_active() and _can_toggle():
		toggle_game_keys()

## Not in the editor or console, where game keys would only get in the way.
func _can_toggle() -> bool:
	match game_keys_mode:
		GameKeys.ALWAYS: return true
		GameKeys.OFF: return false
	# 0: the screen cannot be detected (PICO-8 older than 0.2.7)
	return is_game_screen() or screen() == 0

func toggle_game_keys() -> void:
	_game_override = not game_keys_active()
	_show_game_keys_state()

func _show_game_keys_state() -> void:
	var on := game_keys_active()
	_announced = _announced or on
	var text := "GAME KEYS " + ("ON" if on else "OFF")
	text += "\nTAP FN OR DOUBLE-TAP SHIFT\nTO SWITCH " + ("OFF" if on else "ON")
	if is_instance_valid(_toast):
		_toast.show_message(text)

## All actions bound to `combo` (a shared combination fires every one of them).
func _resolve(combo: int) -> Array:
	if game_keys_active() and _game_lookup.has(combo):
		return _game_lookup[combo]
	return _main_lookup.get(combo, [])

## Before a key goes to PICO-8 untranslated: make PICO-8's idea of Ctrl/Shift
## match what the user is really holding, undoing anything we changed.
func _sync_mods(held: int) -> void:
	var s := _streamer
	if not is_instance_valid(s):
		return
	for pair in [[A.M_CTRL, SC_LCTRL], [A.M_SHIFT, SC_LSHIFT]]:
		var bit: int = pair[0]
		if (_lifted & bit) and (held & bit):
			s.send_key(pair[1], true, false, _sdl_mods(held)) # still held: put it back
		elif (_forced & bit) and not (held & bit):
			s.send_key(pair[1], false, false, _sdl_mods(held)) # ours and stale: let go
	_lifted = 0
	_forced = 0

# ------------------------------------------------------------------ output

func _press(token, acts: Array, extra_mods: int, held: int) -> void:
	var s := _streamer
	if not is_instance_valid(s):
		return
	var states: Array = []
	for a in acts:
		if a.kind == "host":
			_host(a.id)
			continue
		# One-shot actions (Esc, shortcuts) ignore bouncing or auto-repeating keys.
		var once: bool = a.has("native") or a.get("key", "") == "Escape"
		var now := Time.get_ticks_msec()
		if once and now - int(_last_fired.get(a.id, -ONCE_GUARD_MS)) < ONCE_GUARD_MS:
			continue
		_last_fired[a.id] = now

		var sc := -1
		var mods := 0
		var flags := 0
		var text := 0
		if a.kind == "char":
			var info: Array = A.CHAR_KEYS.get(a.ch, [])
			if info.is_empty():
				continue
			sc = int(s.SDL_KEYMAP.get(info[0], -1))
			flags = SDL_SHIFT if info[1] else 0
			text = a.ch.unicode_at(0)
		else:
			sc = int(s.SDL_KEYMAP.get(a.key, -1))
			mods = int(a.mods) | extra_mods
			flags = _sdl_mods(mods)
		if sc < 0:
			continue

		# Make PICO-8 see exactly the output's modifiers: lift the ones the user
		# is holding for the combination, press the ones the output needs.
		var down := (held & ~_lifted) | _forced # what PICO-8 currently has down
		for pair in [[A.M_CTRL, SC_LCTRL], [A.M_SHIFT, SC_LSHIFT]]:
			var bit: int = pair[0]
			if (down & bit) and not (mods & bit):
				s.send_key(pair[1], false, false, flags)
				if held & bit: _lifted |= bit
				_forced &= ~bit
			elif (mods & bit) and not (down & bit):
				s.send_key(pair[1], true, false, flags)
				if held & bit: _lifted &= ~bit
				else: _forced |= bit
		if mods & A.M_ALT:
			s.send_key(SC_LALT, true, false, flags)

		s.send_key(sc, true, false, flags)
		if text:
			s.send_input(text)
		states.append({"sc": sc, "mods": mods, "flags": flags, "text": text, "once": once})

	if states.is_empty():
		_swallowed[token] = true
	else:
		_active[token] = states

func _repeat(token) -> void:
	var s := _streamer
	if not is_instance_valid(s) or not _active.has(token):
		return
	for st in _active[token]:
		if st.once or (st.mods & (A.M_CTRL | A.M_ALT)):
			continue
		s.send_key(st.sc, true, true, st.flags)
		if st.text:
			s.send_input(st.text)

func _release(token, held: int) -> void:
	_swallowed.erase(token)
	if not _active.has(token):
		return
	var states: Array = _active[token]
	_active.erase(token)
	var s := _streamer
	if not is_instance_valid(s):
		return
	var real := held & ~_lifted
	var forced := _forced
	_forced = 0
	# Modifiers we pressed for the output go up again right away. Modifiers we
	# lifted are only put back when the user next types with them still held
	# (see _sync_mods), so nothing is ever pressed on a guess.
	var tail: Array = []
	for st in states:
		if st.mods & A.M_ALT:
			tail.append(SC_LALT)
	for pair in [[A.M_CTRL, SC_LCTRL], [A.M_SHIFT, SC_LSHIFT]]:
		if forced & pair[0]:
			tail.append(pair[1])
	# The last packet must leave PICO-8 with the modifier flags that are true.
	var after := _sdl_mods(real & ~A.M_ALT)
	for i in states.size():
		var last: bool = tail.is_empty() and i == states.size() - 1
		s.send_key(states[i].sc, false, false, after if last else states[i].flags)
	for sc in tail:
		s.send_key(sc, false, false, after)

func _host(id: String) -> void:
	match id:
		"toggle_game_keys":
			if _can_toggle():
				toggle_game_keys()
		"options_menu":
			_streamer._toggle_options_menu()

# ------------------------------------------------------------------- nodes

func _attach(s: Node) -> void:
	_streamer = s
	_active.clear()
	_swallowed.clear()
	_lifted = 0
	_forced = 0

	var input_node := InputNode.new()
	input_node.name = "PhysKbInput"
	s.add_child(input_node)

	_toast = ToastScene.instantiate()
	s.add_child(_toast)

func open_editor() -> void:
	var root := get_tree().root
	if not root.has_node("PhysKbEditor"):
		root.add_child(EditorScene.instantiate())
