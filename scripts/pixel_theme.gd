class_name PixelTheme
extends RefCounted
## Pixel-art UI theme: hand-made 5x7 bitmap font and beveled nine-patch boxes,
## all generated in code and scaled by integer factors (crisp on HiDPI).

# dark mode: everything derives from #15001c (plus lighter variants)
const BASE := Color("15001c")
const OUTLINE := Color("07000a")
const FILL := Color("2a0a36")         # panels / buttons
const FILL_HOVER := Color("3a1149")
const LIGHT := Color("4a1a5c")        # bevel highlight
const SHADOW := Color("1c0524")       # bevel shadow
const FIELD := Color("0e0013")        # text fields, sunken areas
const ACCENT := Color("c4004a")       # pressed / active (icon pink family)
const ACCENT_LIGHT := Color("ff2f6e")
const ACCENT_DARK := Color("6e0030")
const TEXT := Color("eedcf5")
const TEXT_DIM := Color("8a6a99")
const TEXT_LIGHT := Color("ffffff")
const VIEWPORT_BG := BASE
const CANVAS_BG := Color("0f0014")

const FONT_SIZE := 8  # native bitmap size

# 5x8 glyphs, one hex byte per row (bit4 = leftmost pixel), row 7 = descender.
const GLYPHS := {
	" ": "0000000000000000", "!": "0404040404000400", "\"": "0A0A0A0000000000",
	"#": "0A0A1F0A1F0A0A00", "$": "040F140E051E0400", "%": "1819020408130300",
	"&": "0C12140815120D00", "'": "0404080000000000", "(": "0204080808040200",
	")": "0804020202040800", "*": "0004150E15040000", "+": "0004041F04040000",
	",": "000000000C040800", "-": "0000001F00000000", ".": "00000000000C0C00",
	"/": "0001020408100000", "0": "0E11131519110E00", "1": "040C040404040E00",
	"2": "0E11010204081F00", "3": "1F02040201110E00", "4": "02060A121F020200",
	"5": "1F101E0101110E00", "6": "0608101E11110E00", "7": "1F01020408080800",
	"8": "0E11110E11110E00", "9": "0E11110F01020C00", ":": "000C0C000C0C0000",
	";": "000C0C000C040800", "<": "0204081008040200", "=": "00001F001F000000",
	">": "0804020102040800", "?": "0E11010204000400", "@": "0E11010D15150E00",
	"A": "0E1111111F111100", "B": "1E11111E11111E00", "C": "0E11101010110E00",
	"D": "1C12111111121C00", "E": "1F10101E10101F00", "F": "1F10101E10101000",
	"G": "0E11101711110F00", "H": "1111111F11111100", "I": "0E04040404040E00",
	"J": "0702020202120C00", "K": "1112141814121100", "L": "1010101010101F00",
	"M": "111B151511111100", "N": "1111191513111100", "O": "0E11111111110E00",
	"P": "1E11111E10101000", "Q": "0E11111115120D00", "R": "1E11111E14121100",
	"S": "0F10100E01011E00", "T": "1F04040404040400", "U": "1111111111110E00",
	"V": "11111111110A0400", "W": "1111111515150A00", "X": "11110A040A111100",
	"Y": "1111110A04040400", "Z": "1F01020408101F00", "[": "0E08080808080E00",
	"\\": "0010080402010000", "]": "0E02020202020E00", "^": "040A110000000000",
	"_": "0000000000001F00", "`": "0804020000000000", "a": "00000E010F110F00",
	"b": "1010161911111E00", "c": "00000E1010110E00", "d": "01010D1311110F00",
	"e": "00000E111F100E00", "f": "0609081C08080800", "g": "00000F11110F010E",
	"h": "1010161911111100", "i": "04000C0404040E00", "j": "0200060202120C00",
	"k": "1010121418141200", "l": "0C04040404040E00", "m": "00001A1515111100",
	"n": "0000161911111100", "o": "00000E1111110E00", "p": "00001E11111E1010",
	"q": "00000F11110F0101", "r": "0000161910101000", "s": "00000E100E011E00",
	"t": "08081C0808090600", "u": "0000111111130D00", "v": "00001111110A0400",
	"w": "0000111115150A00", "x": "0000110A040A1100", "y": "00001111110F010E",
	"z": "00001F0204081F00", "{": "0204040804040200", "|": "0404040404040400",
	"}": "0804040204040800", "~": "0000081502000000", "·": "0000000400000000",
	"°": "0C12120C00000000", "Δ": "04040A0A11111F00", "÷": "0004001F00040000",
}


static func build(p: int) -> Theme:
	var th := Theme.new()
	th.default_font = build_font()
	th.default_font_size = FONT_SIZE * p

	var pal := {"O": OUTLINE, "H": LIGHT, "F": FILL, "S": SHADOW}
	var bevel := [".OOO.", "OHHHO", "OHFSO", "OSSSO", ".OOO."]
	var normal := _box(bevel, pal, p, Vector2(5, 3))
	var hover := _box(bevel, {"O": OUTLINE, "H": FIELD, "F": FILL_HOVER, "S": SHADOW}, p, Vector2(5, 3))
	var pressed := _box(bevel, {"O": OUTLINE, "H": ACCENT_DARK, "F": ACCENT, "S": ACCENT_LIGHT}, p, Vector2(5, 3))
	var disabled := _box(bevel, {"O": SHADOW, "H": FILL, "F": FILL, "S": FILL}, p, Vector2(5, 3))
	for t in ["Button", "MenuButton", "OptionButton"]:
		th.set_stylebox("normal", t, normal)
		th.set_stylebox("hover", t, hover)
		th.set_stylebox("pressed", t, pressed)
		th.set_stylebox("hover_pressed", t, pressed)
		th.set_stylebox("disabled", t, disabled)
		th.set_stylebox("focus", t, StyleBoxEmpty.new())
		th.set_color("font_color", t, TEXT)
		th.set_color("font_hover_color", t, TEXT)
		th.set_color("font_focus_color", t, TEXT)
		th.set_color("font_pressed_color", t, TEXT_LIGHT)
		th.set_color("font_hover_pressed_color", t, TEXT_LIGHT)
		th.set_color("font_disabled_color", t, TEXT_DIM)

	var panel := _box(["OOOOO", "OHHHO", "OHFSO", "OSSSO", "OOOOO"], pal, p, Vector2(3, 3))
	th.set_stylebox("panel", "PanelContainer", panel)
	th.set_stylebox("panel", "Panel", panel)
	th.set_stylebox("panel", "PopupMenu", panel)
	th.set_stylebox("panel", "PopupPanel", panel)
	var hl := StyleBoxFlat.new()
	hl.bg_color = ACCENT
	th.set_stylebox("hover", "PopupMenu", hl)
	th.set_color("font_color", "PopupMenu", TEXT)
	th.set_color("font_hover_color", "PopupMenu", TEXT_LIGHT)
	th.set_constant("v_separation", "PopupMenu", 3 * p)
	th.set_constant("item_start_padding", "PopupMenu", 4 * p)
	th.set_constant("item_end_padding", "PopupMenu", 4 * p)

	var field := _box(["OOOOO", "OSSSO", "OSWHO", "OHHHO", "OOOOO"],
		{"O": OUTLINE, "S": SHADOW, "W": FIELD, "H": LIGHT}, p, Vector2(3, 2))
	th.set_stylebox("normal", "LineEdit", field)
	th.set_stylebox("focus", "LineEdit", StyleBoxEmpty.new())
	th.set_stylebox("read_only", "LineEdit", field)
	th.set_color("font_color", "LineEdit", TEXT)
	th.set_color("caret_color", "LineEdit", TEXT)
	th.set_color("selection_color", "LineEdit", ACCENT_LIGHT)
	th.set_constant("caret_width", "LineEdit", p)

	th.set_color("font_color", "Label", TEXT)

	var empty := StyleBoxEmpty.new()
	empty.content_margin_left = 2 * p
	empty.content_margin_right = 2 * p
	for s in ["normal", "hover", "pressed", "hover_pressed", "disabled", "focus"]:
		th.set_stylebox(s, "CheckBox", empty)
	for c in ["font_color", "font_hover_color", "font_pressed_color", "font_hover_pressed_color", "font_focus_color"]:
		th.set_color(c, "CheckBox", TEXT)
	th.set_constant("h_separation", "CheckBox", 2 * p)
	var box_pal := {"O": OUTLINE, "S": SHADOW, "W": FIELD, "X": ACCENT_LIGHT}
	var unchecked := _tex(["OOOOOOO", "OSSSSSO", "OSWWWWO", "OSWWWWO", "OSWWWWO", "OSWWWWO", "OOOOOOO"], box_pal, p)
	var checked := _tex(["OOOOOOO", "OSSSSSO", "OSWWWXO", "OSWWXWO", "OXWXWWO", "OSXWWWO", "OOOOOOO"], box_pal, p)
	th.set_icon("unchecked", "CheckBox", unchecked)
	th.set_icon("checked", "CheckBox", checked)
	th.set_icon("unchecked_disabled", "CheckBox", unchecked)
	th.set_icon("checked_disabled", "CheckBox", checked)

	var arrows := {"O": TEXT}
	th.set_icon("updown", "SpinBox", _tex(["..O..", ".OOO.", "OOOOO", ".....", "OOOOO", ".OOO.", "..O.."], arrows, p))
	var up := _tex(["..O..", ".OOO.", "OOOOO"], arrows, p)
	var down := _tex(["OOOOO", ".OOO.", "..O.."], arrows, p)
	for n in ["up", "up_hover", "up_pressed", "up_disabled"]:
		th.set_icon(n, "SpinBox", up)
	for n in ["down", "down_hover", "down_pressed", "down_disabled"]:
		th.set_icon(n, "SpinBox", down)

	var vsep := StyleBoxLine.new()
	vsep.color = SHADOW
	vsep.thickness = p
	vsep.vertical = true
	th.set_stylebox("separator", "VSeparator", vsep)
	th.set_constant("separation", "VSeparator", 4 * p)
	th.set_constant("separation", "HBoxContainer", 2 * p)
	th.set_constant("separation", "VBoxContainer", 0)
	return th


static func build_font() -> FontFile:
	var chars := GLYPHS.keys()
	var cols := 16
	var rows := ceili(chars.size() / float(cols))
	var cw := 6
	var ch := 9
	var img := Image.create(cols * cw, rows * ch, false, Image.FORMAT_RGBA8)
	img.fill(Color(1, 1, 1, 0))
	var font := FontFile.new()
	font.fixed_size = FONT_SIZE
	font.fixed_size_scale_mode = TextServer.FIXED_SIZE_SCALE_INTEGER_ONLY
	font.antialiasing = TextServer.FONT_ANTIALIASING_NONE
	font.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_DISABLED
	font.generate_mipmaps = false
	var sz := Vector2i(FONT_SIZE, 0)
	for i in chars.size():
		var c: String = chars[i]
		var code := c.unicode_at(0)
		var hexs: String = GLYPHS[c]
		var ox := (i % cols) * cw
		var oy := (i / cols) * ch
		for r in 8:
			var bits := hexs.substr(r * 2, 2).hex_to_int()
			for x in 5:
				if bits & (1 << (4 - x)):
					img.set_pixel(ox + x, oy + r, Color.WHITE)
		font.set_glyph_advance(0, FONT_SIZE, code, Vector2(6, 0))
		font.set_glyph_offset(0, sz, code, Vector2(0, -7))
		font.set_glyph_size(0, sz, code, Vector2(5, 8))
		font.set_glyph_uv_rect(0, sz, code, Rect2(ox, oy, 5, 8))
		font.set_glyph_texture_idx(0, sz, code, 0)
	font.set_texture_image(0, sz, 0, img)
	font.set_cache_ascent(0, FONT_SIZE, 8.0)
	font.set_cache_descent(0, FONT_SIZE, 2.0)
	return font


static func _tex(rows: Array, pal: Dictionary, p: int) -> ImageTexture:
	var h := rows.size()
	var w: int = rows[0].length()
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	for y in h:
		for x in w:
			img.set_pixel(x, y, pal.get(rows[y][x], Color(0, 0, 0, 0)))
	img.resize(w * p, h * p, Image.INTERPOLATE_NEAREST)
	return ImageTexture.create_from_image(img)


static func _box(rows: Array, pal: Dictionary, p: int, content: Vector2) -> StyleBoxTexture:
	var sb := StyleBoxTexture.new()
	sb.texture = _tex(rows, pal, p)
	sb.set_texture_margin_all(2 * p)
	sb.content_margin_left = content.x * p
	sb.content_margin_right = content.x * p
	sb.content_margin_top = content.y * p
	sb.content_margin_bottom = content.y * p
	return sb


# 12x12 tool icons: X = outline, L = light, G = grey, . = transparent
const ICONS := {
	"select": [
		"X...........",
		"XX..........",
		"XLX.........",
		"XLLX........",
		"XLLLX.......",
		"XLLLLX......",
		"XLLLLLX.....",
		"XLLLLLLX....",
		"XLLLXXXXX...",
		"XLXXLX......",
		"XX..XLX.....",
		".....XX.....",
	],
	"move": [
		".....XX.....",
		"....XLLX....",
		"...XLLLLX...",
		"....XLLX....",
		".X...LL...X.",
		"XLXXXLLXXXLX",
		"XLLLLLLLLLLX",
		".X...LL...X.",
		"....XLLX....",
		"...XLLLLX...",
		"....XLLX....",
		".....XX.....",
	],
	"rotate": [
		"....XXXX.X..",
		"..XXLLLLXLX.",
		".XLLXXXXLLX.",
		".XLX...XLLLX",
		"XLX....XXXXX",
		"XLX.........",
		"XLX.........",
		"XLX......XX.",
		".XLX....XLX.",
		".XLLXXXXLLX.",
		"..XXLLLLXX..",
		"....XXXX....",
	],
	"scale": [
		"......XXXXXX",
		"......XLLLLX",
		"..........LX",
		"..........LX",
		"..........LX",
		"XXXXXX....LX",
		"XLLLLX.....X",
		"XLGGLX......",
		"XLGGLX......",
		"XLLLLX......",
		"XXXXXX......",
		"............",
	],
	"marquee": [
		"XX.XX.XX.XX.",
		"X..........X",
		"............",
		"X..........X",
		"X..........X",
		"............",
		"X..........X",
		"X..........X",
		"............",
		"X..........X",
		".XX.XX.XX.XX",
		"............",
	],
	"pencil": [
		".........XX.",
		"........XGGX",
		".......XLXGX",
		"......XLLLX.",
		".....XLLLX..",
		"....XLLLX...",
		"...XLLLX....",
		"..XLLLX.....",
		".XGLLX......",
		".XGGX.......",
		"XXXX........",
		"XX..........",
	],
	"eraser": [
		".......XXX..",
		"......XLLLX.",
		".....XLLLLLX",
		"....XLLLLLX.",
		"...XLLLLLX..",
		"..XXXLLLX...",
		".XGGGXLX....",
		"XGGGGGX.....",
		"XGGGGX......",
		".XXXX.......",
		"............",
		"..XXXXXXXX..",
	],
	"bucket": [
		"....XX......",
		"...XLLX.....",
		"..XLLLLX....",
		".XLLLLLLX...",
		"XLLLLLLLLX..",
		".XGLLLLLLX..",
		"..XGLLLLX.G.",
		"...XGLLX..G.",
		"....XGX..GGG",
		".....X...GGG",
		"..........G.",
		"............",
	],
	"stamp": [
		"....XXXX....",
		"...XLLLLX...",
		"...XLLLLX...",
		"....XLLX....",
		"....XLLX....",
		"..XXXLLXXX..",
		".XLLLLLLLLX.",
		".XLLLLLLLLX.",
		"XXXXXXXXXXXX",
		"XGGGGGGGGGGX",
		"XXXXXXXXXXXX",
		"............",
	],
}


const ICON_DIR := "res://icons"


## Tool icon: loaded from the editable sprite res://icons/<name>.png if present
## (any size, scaled by whole pixels), otherwise the built-in pattern.
static func icon(icon_name: String, p: int) -> ImageTexture:
	var path := ProjectSettings.globalize_path("%s/%s.png" % [ICON_DIR, icon_name])
	if FileAccess.file_exists(path):
		var img := Image.load_from_file(path)
		if img != null and not img.is_empty():
			img.convert(Image.FORMAT_RGBA8)
			img.resize(img.get_width() * p, img.get_height() * p, Image.INTERPOLATE_NEAREST)
			return ImageTexture.create_from_image(img)
	return _tex(ICONS[icon_name], {"X": TEXT, "L": ACCENT_LIGHT, "G": TEXT_DIM}, p)


## Writes the built-in icons as 1:1 PNG sprites (only missing files).
static func export_icon_sprites() -> void:
	var dir := ProjectSettings.globalize_path(ICON_DIR)
	DirAccess.make_dir_recursive_absolute(dir)
	if not FileAccess.file_exists(dir + "/.gdignore"):
		FileAccess.open(dir + "/.gdignore", FileAccess.WRITE).close()
	for n in ICONS:
		var path: String = dir + "/" + n + ".png"
		if not FileAccess.file_exists(path):
			_tex(ICONS[n], {"X": TEXT, "L": ACCENT_LIGHT, "G": TEXT_DIM}, 1).get_image().save_png(path)


## 2-cell checkerboard used behind images to show transparency.
static func checker(cell: int) -> ImageTexture:
	var img := Image.create(cell * 2, cell * 2, false, Image.FORMAT_RGBA8)
	img.fill(Color("1f0829"))
	img.fill_rect(Rect2i(0, 0, cell, cell), Color("2b1036"))
	img.fill_rect(Rect2i(cell, cell, cell, cell), Color("2b1036"))
	return ImageTexture.create_from_image(img)
