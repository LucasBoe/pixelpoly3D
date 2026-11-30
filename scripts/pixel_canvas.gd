class_name PixelCanvas
extends Control
## Zoomable / pannable pixel image view with the shared paint tools:
## marquee selection (Q), pencil (B), clone stamp (C) and eyedropper (RMB).
## `target` names the image inside the editor: "tex" = object texture,
## "src" = source / reference texture.

const COL_BG := PixelTheme.CANVAS_BG
# paint tools (same order as the editor's PaintTool enum)
const TOOL_NONE := 0
const TOOL_MARQUEE := 1
const TOOL_PENCIL := 2
const TOOL_STAMP := 3
const TOOL_ERASER := 4
const TOOL_BUCKET := 5

static var _checker: ImageTexture

var ed: Node
var target := "tex"
var zoom := 0.0  # screen pixels per texel (0 = fit on next layout)
var origin := Vector2.ZERO  # local position of the image's top-left corner
var info_label: Label
var empty_hint := ""
# marquee selection as a per-texel mask (add with Shift, subtract with Option)
var sel_mask: Image = null  # FORMAT_L8, same size as the image; null = no selection
var _sel_bounds := Rect2i()
var _sel_segments := PackedVector2Array()  # outline segments (texel space, pairs)
var sel_rect: Rect2i:  # bounding box of the selection (compat helper)
	get:
		return _sel_bounds
	set(v):
		if v.has_area():
			select_rect(v, 0)
		else:
			clear_selection()
var _marquee_op := 0  # 0 replace, 1 add, 2 subtract
var _line_anchor := Vector2i.ZERO
var _has_anchor := false

var _panning := false
var _hovering := false
var _tool_active := false
var _last_texel := Vector2i.ZERO
var _marquee_start := Vector2i.ZERO


func _ready() -> void:
	clip_contents = true
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE
	mouse_exited.connect(func():
		_hovering = false
		queue_redraw())
	resized.connect(func():
		if zoom == 0.0:
			fit()
		else:
			_clamp_view())


# --- image access -----------------------------------------------------------

func get_image() -> Image:
	return ed.get_canvas_image(target)


func get_texture() -> Texture2D:
	return ed.get_canvas_texture(target)


func has_image() -> bool:
	return ed != null and get_image() != null


func tex_size() -> Vector2:
	var img := get_image()
	return Vector2(img.get_size()) if img != null else Vector2.ONE


func is_hovered() -> bool:
	return is_visible_in_tree() and get_global_rect().has_point(get_global_mouse_position())


# --- view -------------------------------------------------------------------

## Zoom at which the whole image fits (integer when >= 1 for crisp texels).
func fit_zoom() -> float:
	var ts := tex_size()
	var margin: float = 12.0 * ed.ui_scale
	var z := minf((size.x - margin) / ts.x, (size.y - margin) / ts.y)
	return floorf(z) if z >= 1.0 else z


## Closest zoom: at least ~4 texels must stay visible across the smaller side.
func max_zoom() -> float:
	return maxf(fit_zoom(), floorf(minf(size.x, size.y) / 4.0))


func fit() -> void:
	if size.x < 4.0 or size.y < 4.0 or not has_image():
		return
	zoom = fit_zoom()
	origin = ((size - tex_size() * zoom) * 0.5).floor()
	queue_redraw()


## Keeps the image in view: centered on axes where it is smaller than the view,
## otherwise no empty border may be panned into view.
func _clamp_view() -> void:
	if size.x < 4.0 or size.y < 4.0 or zoom <= 0.0 or not has_image():
		return
	zoom = clampf(zoom, fit_zoom(), max_zoom())
	var tsz := tex_size() * zoom
	for i in 2:
		if tsz[i] <= size[i]:
			origin[i] = floorf((size[i] - tsz[i]) * 0.5)
		else:
			origin[i] = clampf(origin[i], size[i] - tsz[i], 0.0)
	queue_redraw()


func _zoom_at(p: Vector2, zoom_in: bool) -> void:
	var uv := local_to_uv(p)
	var z := zoom
	if zoom_in:
		z = z * 2.0 if z < 1.0 else (z + 1.0 if z < 8.0 else roundf(z * 1.25))
	else:
		z = z * 0.5 if z <= 1.0 else (z - 1.0 if z <= 8.0 else roundf(z / 1.25))
	zoom = clampf(z, fit_zoom(), max_zoom())
	origin = (p - uv * tex_size() * zoom).round()
	_clamp_view()


func uv_to_local(uv: Vector2) -> Vector2:
	return origin + uv * tex_size() * zoom


func local_to_uv(p: Vector2) -> Vector2:
	return (p - origin) / (tex_size() * zoom)


func texel_to_local(t: Vector2) -> Vector2:
	return origin + t * zoom


func texel_at(p: Vector2) -> Vector2i:
	var t := (p - origin) / zoom
	return Vector2i(floori(t.x), floori(t.y))


func _clamp_texel(t: Vector2i) -> Vector2i:
	var ts := Vector2i(tex_size())
	return Vector2i(clampi(t.x, 0, ts.x - 1), clampi(t.y, 0, ts.y - 1))


# --- selection mask ---------------------------------------------------------

func has_selection() -> bool:
	return sel_mask != null and _sel_bounds.has_area()


func is_selected(p: Vector2i) -> bool:
	if sel_mask == null:
		return false
	if p.x < 0 or p.y < 0 or p.x >= sel_mask.get_width() or p.y >= sel_mask.get_height():
		return false
	return sel_mask.get_pixelv(p).r > 0.5


func clear_selection() -> void:
	sel_mask = null
	_sel_bounds = Rect2i()
	_sel_segments = PackedVector2Array()
	queue_redraw()


## op: 0 = replace, 1 = add, 2 = subtract
func select_rect(r: Rect2i, op: int) -> void:
	var sz := Vector2i(tex_size())
	if sel_mask == null or sel_mask.get_size() != sz or op == 0:
		sel_mask = Image.create(sz.x, sz.y, false, Image.FORMAT_L8)
	r = r.intersection(Rect2i(Vector2i.ZERO, sz))
	if r.has_area():
		sel_mask.fill_rect(r, Color.BLACK if op == 2 else Color.WHITE)
	_rebuild_selection_cache()


## Image grew by `shift` (texture growth): keep the selection on the same pixels.
func shift_selection(shift: Vector2i, new_size: Vector2i) -> void:
	if sel_mask == null:
		return
	var m := Image.create(new_size.x, new_size.y, false, Image.FORMAT_L8)
	m.blit_rect(sel_mask, Rect2i(Vector2i.ZERO, sel_mask.get_size()), shift)
	sel_mask = m
	_rebuild_selection_cache()


func _rebuild_selection_cache() -> void:
	_sel_segments = PackedVector2Array()
	if sel_mask == null:
		_sel_bounds = Rect2i()
		return
	# bounds of the selected texels (L8 has no alpha, so no get_used_rect)
	var lo := Vector2i(1 << 30, 1 << 30)
	var hi := Vector2i(-1, -1)
	var data := sel_mask.get_data()
	var w := sel_mask.get_width()
	for i in data.size():
		if data[i] > 127:
			var p := Vector2i(i % w, i / w)
			lo = lo.min(p)
			hi = hi.max(p)
	var used := Rect2i(lo, hi - lo + Vector2i.ONE) if hi.x >= 0 else Rect2i()
	_sel_bounds = used
	if not used.has_area():
		sel_mask = null
		queue_redraw()
		return
	for y in range(used.position.y, used.end.y):
		for x in range(used.position.x, used.end.x):
			if not is_selected(Vector2i(x, y)):
				continue
			if not is_selected(Vector2i(x, y - 1)):
				_sel_segments.append_array([Vector2(x, y), Vector2(x + 1, y)])
			if not is_selected(Vector2i(x, y + 1)):
				_sel_segments.append_array([Vector2(x, y + 1), Vector2(x + 1, y + 1)])
			if not is_selected(Vector2i(x - 1, y)):
				_sel_segments.append_array([Vector2(x, y), Vector2(x, y + 1)])
			if not is_selected(Vector2i(x + 1, y)):
				_sel_segments.append_array([Vector2(x + 1, y), Vector2(x + 1, y + 1)])
	queue_redraw()


# --- drawing ----------------------------------------------------------------

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), COL_BG)
	if not has_image() or zoom <= 0.0:
		if empty_hint != "":
			var f := get_theme_default_font()
			var fs := get_theme_default_font_size()
			draw_string(f, Vector2(8, size.y * 0.5), empty_hint, HORIZONTAL_ALIGNMENT_CENTER, size.x - 16, fs, Color(1, 1, 1, 0.5))
		return
	var s: float = ed.ui_scale
	var ts := tex_size()
	var r := Rect2(origin, ts * zoom)
	if _checker == null:
		_checker = PixelTheme.checker(8)
	draw_texture_rect(_checker, r, true)  # shows transparent texels
	draw_texture_rect(get_texture(), r, false)
	if zoom >= 8.0 * s:
		var gc := Color(0, 0, 0, 0.22)
		for x in range(1, int(ts.x)):
			draw_line(origin + Vector2(x * zoom, 0), origin + Vector2(x * zoom, r.size.y), gc, 1.0)
		for y in range(1, int(ts.y)):
			draw_line(origin + Vector2(0, y * zoom), origin + Vector2(r.size.x, y * zoom), gc, 1.0)
	draw_rect(r, Color.BLACK, false, s)

	_draw_overlay()

	# selection outline (alternating black / white segments = "marching" look)
	for i in range(0, _sel_segments.size(), 2):
		var a := texel_to_local(_sel_segments[i])
		var b := texel_to_local(_sel_segments[i + 1])
		var col := Color.WHITE if int(_sel_segments[i].x + _sel_segments[i].y) % 2 == 0 else Color.BLACK
		draw_line(a, b, col, s)
	if _tool_active and ed.paint_tool == TOOL_MARQUEE:
		var mr := _marquee_rect(texel_at(get_local_mouse_position()))
		var sr := Rect2(texel_to_local(mr.position), Vector2(mr.size) * zoom)
		var col := Color(1, 0.4, 0.5) if _marquee_op == 2 else Color.WHITE
		draw_rect(sr, Color.BLACK, false, 2.0 * s)
		var corners := [sr.position, Vector2(sr.end.x, sr.position.y), sr.end, Vector2(sr.position.x, sr.end.y)]
		for i in 4:
			draw_dashed_line(corners[i], corners[(i + 1) % 4], col, s, 4.0 * s)

	if _hovering:
		var t := texel_at(get_local_mouse_position())
		match ed.paint_tool:
			TOOL_PENCIL, TOOL_ERASER:
				for o in ed.brush_offsets():
					var pr := Rect2(texel_to_local(Vector2(t + o)), Vector2(zoom, zoom))
					if ed.paint_tool == TOOL_PENCIL:
						draw_rect(pr, ed.brush_color)
					else:
						draw_rect(pr, Color(1, 1, 1, 0.25))
				var pr0 := Rect2(texel_to_local(Vector2(t)), Vector2(zoom, zoom))
				draw_rect(pr0, Color.WHITE, false, s)
			TOOL_BUCKET:
				var pr := Rect2(texel_to_local(Vector2(t)), Vector2(zoom, zoom))
				draw_rect(pr, ed.brush_color)
				draw_rect(pr, Color.WHITE, false, s)
			TOOL_STAMP:
				if ed.stamp_tex != null:
					var ss: Vector2 = Vector2(ed.stamp_image.get_size())
					var tl := Vector2(t) - (ss * 0.5).floor()
					var pr := Rect2(texel_to_local(tl), ss * zoom)
					draw_texture_rect(ed.stamp_tex, pr, false, Color(1, 1, 1, 0.75))
					draw_rect(pr, Color.WHITE, false, s)


## Hook for subclasses (drawn above the image, below selection / tool preview).
func _draw_overlay() -> void:
	pass


# --- input ------------------------------------------------------------------

## Hooks for subclasses. Return true to consume the event.
func _pre_input(_event: InputEvent) -> bool:
	return false


func _canvas_button(_e: InputEventMouseButton) -> void:
	pass


func _canvas_motion(_e: InputEventMouseMotion) -> void:
	pass


func _gui_input(event: InputEvent) -> void:
	if _pre_input(event):
		accept_event()
		return
	if event is InputEventMouseButton:
		var e := event as InputEventMouseButton
		var painting: bool = ed.paint_tool not in [TOOL_NONE, TOOL_MARQUEE]
		if e.pressed and e.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
			if has_image():
				_zoom_at(e.position, e.button_index == MOUSE_BUTTON_WHEEL_UP)
		elif e.button_index == MOUSE_BUTTON_LEFT and e.alt_pressed and e.pressed and painting and has_image():
			_pick_color(texel_at(e.position))  # Option+click = eyedropper while painting
		elif e.button_index == MOUSE_BUTTON_MIDDLE or (e.button_index == MOUSE_BUTTON_LEFT and e.alt_pressed and e.pressed and ed.paint_tool != TOOL_MARQUEE):
			_panning = e.pressed
		elif e.button_index == MOUSE_BUTTON_LEFT and not e.pressed and _panning:
			_panning = false
		elif ed.paint_tool != TOOL_NONE and has_image():
			_tool_button(e)
		else:
			_canvas_button(e)
		accept_event()
		queue_redraw()
	elif event is InputEventMouseMotion:
		var e := event as InputEventMouseMotion
		_hovering = true
		if _panning:
			origin += e.relative
			_clamp_view()
		elif _tool_active:
			_tool_drag(texel_at(e.position))
		else:
			_canvas_motion(e)
		_update_info(e.position)
		accept_event()
		queue_redraw()
	elif event is InputEventPanGesture:
		origin -= (event as InputEventPanGesture).delta * 6.0 * ed.ui_scale
		_clamp_view()
		accept_event()
	elif event is InputEventMagnifyGesture:
		var e := event as InputEventMagnifyGesture
		if absf(e.factor - 1.0) > 0.02 and has_image():
			_zoom_at(e.position, e.factor > 1.0)
		accept_event()


func _marquee_rect(t: Vector2i) -> Rect2i:
	var a := _marquee_start
	var b := _clamp_texel(t)
	return Rect2i(Vector2i(mini(a.x, b.x), mini(a.y, b.y)), (a - b).abs() + Vector2i.ONE)


func _tool_button(e: InputEventMouseButton) -> void:
	var t := texel_at(e.position)
	if e.button_index == MOUSE_BUTTON_RIGHT and e.pressed:
		_pick_color(t)
		return
	if e.button_index != MOUSE_BUTTON_LEFT:
		return
	if e.pressed:
		match ed.paint_tool:
			TOOL_MARQUEE:
				_tool_active = true
				_marquee_start = _clamp_texel(t)
				_marquee_op = 1 if e.shift_pressed else (2 if e.alt_pressed else 0)
			TOOL_PENCIL, TOOL_ERASER:
				ed.paint_begin(target)
				if e.shift_pressed and _has_anchor:
					# Shift+click: straight line from the last point (any angle);
					# Shift+Ctrl/Cmd+click: snapped to 0° / 45° / 90°
					var to: Vector2i = ed.line_target(_line_anchor, t, e.ctrl_pressed or e.meta_pressed)
					var sh: Vector2i = ed.paint_line(target, _line_anchor, to, ed.paint_color())
					_line_anchor = to + sh
					ed.paint_end(target)
					return
				_tool_active = true
				_last_texel = t + ed.paint_line(target, t, t, ed.paint_color())
			TOOL_BUCKET:
				ed.paint_begin(target)
				ed.bucket_fill(target, t, ed.brush_color)
				ed.paint_end(target)
			TOOL_STAMP:
				if ed.stamp_image == null:
					ed._flash("Stamp: select an area with the marquee (S / Q) first")
					return
				_tool_active = true  # keeps stamping while the button is held
				var ss: Vector2i = ed.stamp_image.get_size()
				ed.paint_begin(target)
				_last_texel = t + ed.stamp_at(target, t - ss / 2)
	elif _tool_active:
		_tool_active = false
		match ed.paint_tool:
			TOOL_MARQUEE:
				var mr := _marquee_rect(t)
				if mr.size == Vector2i.ONE and _marquee_op == 0 and _clamp_texel(t) == _marquee_start:
					clear_selection()  # plain click clears the selection
				else:
					select_rect(mr, _marquee_op)
					if has_selection():
						ed.set_stamp_from(get_image(), self)
			TOOL_PENCIL, TOOL_ERASER:
				_line_anchor = _last_texel
				_has_anchor = true
				ed.paint_end(target)
			TOOL_STAMP:
				ed.paint_end(target)


func _pick_color(t: Vector2i) -> void:
	var ts := Vector2i(tex_size())
	if t.x >= 0 and t.y >= 0 and t.x < ts.x and t.y < ts.y and get_image().get_pixelv(t).a >= 0.5:
		ed.set_brush_color(get_image().get_pixelv(t))


func _tool_drag(t: Vector2i) -> void:
	match ed.paint_tool:
		TOOL_PENCIL, TOOL_ERASER:
			if t != _last_texel:
				_last_texel = t + ed.paint_line(target, _last_texel, t, ed.paint_color())
		TOOL_STAMP:
			if t != _last_texel and ed.stamp_image != null:
				var ss: Vector2i = ed.stamp_image.get_size()
				_last_texel = t + ed.stamp_at(target, t - ss / 2)


func _update_info(p: Vector2) -> void:
	if info_label == null or not has_image():
		return
	var t := texel_at(p)
	var ts := Vector2i(tex_size())
	if t.x >= 0 and t.y >= 0 and t.x < ts.x and t.y < ts.y:
		var c: Color = get_image().get_pixelv(t)
		var sel := "  sel %dx%d" % [_sel_bounds.size.x, _sel_bounds.size.y] if has_selection() else ""
		info_label.text = "%d,%d  #%s%s" % [t.x, t.y, c.to_html(false), sel]
