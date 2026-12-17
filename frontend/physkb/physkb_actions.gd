extends RefCounted
## Action table for the physical keyboard module.
##
## Every action is triggered by a physical key combination (rebindable,
## clearable). What an action *does* is fixed:
##   kind "key"  -> sends an SDL key (+ modifiers) to PICO-8
##   kind "char" -> types a character
##   kind "host" -> does something in the Android frontend
##
## A combo is stored as one int: (modifier bits << 24) | Godot Key value.

const M_SHIFT := 1
const M_CTRL := 2
const M_ALT := 4
const M_META := 8

const G_GAME := "game"
const G_KEYS := "keys"
const G_CHARS := "chars"
const G_SHORTCUTS := "shortcuts"
const G_APP := "app"

## [id, title, hint]
const GROUPS := [
	[G_GAME, "🎮 GAME KEYS", "Used in Splore and while a cart runs. Enter also opens the pause menu."],
	[G_KEYS, "⌨ MISSING KEYS", "Keys your keyboard may not have."],
	[G_CHARS, "🔣 CHARACTERS", "Type a character with a key combination."],
	[G_SHORTCUTS, "🛠 PICO-8 SHORTCUTS", "Move a shortcut, or clear it to disable it."],
	[G_APP, "📱 APP", ""],
]

## US layout: character -> [SDL key name, needs shift]
const CHAR_KEYS := {
	"[": ["BracketLeft", false], "]": ["BracketRight", false],
	"{": ["BracketLeft", true], "}": ["BracketRight", true],
	"(": ["9", true], ")": ["0", true],
	"<": ["Comma", true], ">": ["Period", true],
	"=": ["Equal", false], "+": ["Equal", true],
	"-": ["Minus", false], "_": ["Minus", true],
	"*": ["8", true], "/": ["Slash", false], "?": ["Slash", true],
	"\\": ["BackSlash", false], "|": ["BackSlash", true],
	"^": ["6", true], "~": ["QuoteLeft", true], "`": ["QuoteLeft", false],
	"#": ["3", true], "%": ["5", true], "&": ["7", true],
	"\"": ["Apostrophe", true], "'": ["Apostrophe", false],
	":": ["Semicolon", true], ";": ["Semicolon", false],
	"!": ["1", true], "@": ["2", true], "$": ["4", true],
	",": ["Comma", false], ".": ["Period", false],
	"0": ["0", false], "1": ["1", false], "2": ["2", false], "3": ["3", false],
	"4": ["4", false], "5": ["5", false], "6": ["6", false], "7": ["7", false],
	"8": ["8", false], "9": ["9", false],
}

static func combo(mods: int, key: int) -> int:
	return (mods << 24) | (key & 0xFFFFFF)

static func combo_mods(c: int) -> int:
	return (c >> 24) & 0xF

static func combo_key(c: int) -> int:
	return c & 0xFFFFFF

static func combo_text(c: int) -> String:
	if c == 0:
		return "-"
	var parts: PackedStringArray = []
	var m := combo_mods(c)
	if m & M_CTRL: parts.append("Ctrl")
	if m & M_ALT: parts.append("Alt")
	if m & M_SHIFT: parts.append("Shift")
	if m & M_META: parts.append("Meta")
	var k := OS.get_keycode_string(combo_key(c))
	parts.append(k if not k.is_empty() else "Key%d" % combo_key(c))
	return "+".join(parts)

static func _key(id: String, group: String, label: String, sdl_key: String, mods: int, def: int) -> Dictionary:
	return {
		"id": id, "group": group, "label": label, "kind": "key",
		"key": sdl_key, "mods": mods, "def": def,
	}

## A PICO-8 shortcut. Its default binding is the combination PICO-8 itself
## listens for, so nothing changes until the user rebinds or clears it.
static func _shortcut(id: String, label: String, sdl_key: String, mods: int) -> Dictionary:
	var native := combo(mods, OS.find_keycode_from_string(sdl_key))
	var a := _key(id, G_SHORTCUTS, label, sdl_key, mods, native)
	a["native"] = native
	return a

static func _char(ch: String) -> Dictionary:
	return {
		"id": "ch_%d" % ch.unicode_at(0), "group": G_CHARS, "label": ch, "kind": "char",
		"ch": ch, "def": 0,
	}

static func _host(id: String, group: String, label: String, def: int) -> Dictionary:
	return {"id": id, "group": group, "label": label, "kind": "host", "def": def}

static func build() -> Array:
	var C := M_CTRL
	var A := M_ALT
	var S := M_SHIFT
	var list: Array = []

	# --- Game keys (only active in Splore / in game) ---
	list.append(_key("game_left", G_GAME, "Left", "Left", 0, combo(0, KEY_A)))
	list.append(_key("game_right", G_GAME, "Right", "Right", 0, combo(0, KEY_D)))
	list.append(_key("game_up", G_GAME, "Up", "Up", 0, combo(0, KEY_W)))
	list.append(_key("game_down", G_GAME, "Down", "Down", 0, combo(0, KEY_S)))
	list.append(_key("game_o", G_GAME, "O button", "Z", 0, combo(0, KEY_I)))
	list.append(_key("game_x", G_GAME, "X button", "X", 0, combo(0, KEY_O)))
	list.append(_key("game_pause", G_GAME, "Pause menu", "P", 0, combo(0, KEY_P)))
	list.append(_key("game_esc", G_GAME, "Esc / exit", "Escape", 0, 0))

	list.append(_host("toggle_game_keys", G_GAME, "Game keys on/off", 0))

	# --- Keys that small keyboards lack ---
	list.append(_key("esc", G_KEYS, "Esc", "Escape", 0, 0))
	list.append(_key("up", G_KEYS, "Arrow up", "Up", 0, 0))
	list.append(_key("down", G_KEYS, "Arrow down", "Down", 0, 0))
	list.append(_key("left", G_KEYS, "Arrow left", "Left", 0, 0))
	list.append(_key("right", G_KEYS, "Arrow right", "Right", 0, 0))
	list.append(_key("tab", G_KEYS, "Tab", "Tab", 0, 0))
	list.append(_key("enter", G_KEYS, "Enter", "Enter", 0, 0))
	list.append(_key("backspace", G_KEYS, "Backspace", "Backspace", 0, 0))
	list.append(_key("delete", G_KEYS, "Delete", "Delete", 0, 0))
	list.append(_key("home", G_KEYS, "Home", "Home", 0, 0))
	list.append(_key("end", G_KEYS, "End", "End", 0, 0))
	list.append(_key("pgup", G_KEYS, "Page up", "SDL_PAGEUP", 0, 0))
	list.append(_key("pgdn", G_KEYS, "Page down", "SDL_PAGEDOWN", 0, 0))

	# --- Characters ---
	for ch in ["[", "]", "{", "}", "(", ")", "<", ">", "=", "+", "-", "_", "*", "/",
			"\\", "|", "^", "~", "#", "%", "&", "\"", "'", ":", ";", "!", "?", "@", "$",
			",", ".", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9"]:
		list.append(_char(ch))

	# --- PICO-8 shortcuts ---
	list.append(_shortcut("sc_quit", "Quit PICO-8", "Q", C))
	list.append(_shortcut("sc_run", "Run cart", "R", C))
	list.append(_shortcut("sc_save", "Save", "S", C))
	list.append(_shortcut("sc_mute", "Mute", "M", C))
	list.append(_shortcut("sc_screenshot", "Screenshot", "F6", 0))
	list.append(_shortcut("sc_label", "Capture cart label", "F7", 0))
	list.append(_shortcut("sc_video", "Start video", "F8", 0))
	list.append(_shortcut("sc_gif", "Save GIF", "F9", 0))
	list.append(_shortcut("sc_cut", "Cut", "X", C))
	list.append(_shortcut("sc_copy", "Copy", "C", C))
	list.append(_shortcut("sc_paste", "Paste", "V", C))
	list.append(_shortcut("sc_undo", "Undo", "Z", C))
	list.append(_shortcut("sc_redo", "Redo", "Y", C))
	list.append(_shortcut("sc_select_all", "Select all", "A", C))
	list.append(_shortcut("sc_find", "Find", "F", C))
	list.append(_shortcut("sc_find_next", "Find next", "G", C))
	list.append(_shortcut("sc_goto", "Go to line", "L", C))
	list.append(_shortcut("sc_dup", "Duplicate line", "D", C))
	list.append(_shortcut("sc_comment", "Comment block", "B", C))
	list.append(_shortcut("sc_line_start", "Line start", "W", C))
	list.append(_shortcut("sc_line_end", "Line end", "E", C))
	list.append(_shortcut("sc_file_start", "Top of file", "Up", C))
	list.append(_shortcut("sc_file_end", "End of file", "Down", C))
	list.append(_shortcut("sc_word_left", "Previous word", "Left", C))
	list.append(_shortcut("sc_word_right", "Next word", "Right", C))
	list.append(_shortcut("sc_func_up", "Previous function", "Up", A))
	list.append(_shortcut("sc_func_down", "Next function", "Down", A))
	list.append(_shortcut("sc_editor_prev", "Previous editor", "Left", A))
	list.append(_shortcut("sc_editor_next", "Next editor", "Right", A))
	list.append(_shortcut("sc_tab_prev", "Previous code tab", "Tab", C | S))
	list.append(_shortcut("sc_tab_next", "Next code tab", "Tab", C))
	list.append(_shortcut("sc_puny", "Puny font / CPU meter", "P", C))

	# --- App ---
	list.append(_host("options_menu", G_APP, "Options menu", 0))
	return list
