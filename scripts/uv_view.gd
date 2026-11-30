class_name UVView
extends PixelCanvas
## UV editor: the object texture (PixelCanvas with paint tools) plus the UVs of
## the active object. In edit mode, UV corners / edges / faces can be selected
## (click, Shift = toggle, drag on empty space = box), dragged (texel snapping)
## and transformed with G/R/S while hovered. Shadows show where the UVs of fully
## selected faces should be for the current geometry (U applies).

const COL_UV := Color(1, 1, 1, 0.3)
const COL_SEL := Color(1.0, 0.85, 0.15)
const COL_FACE_FILL := Color(1.0, 0.85, 0.15, 0.25)
const COL_SHADOW := Color(0, 0, 0, 0.45)
const COL_SHADOW_EDGE := Color(1, 1, 1, 0.55)
const COL_OFF := Color(1.0, 0.3, 0.35, 0.9)
const PICK_PX := 10.0
const SEL_VERT := 0
const SEL_EDGE := 1
const SEL_FACE := 2

var _press_pos := Vector2.ZERO
var _pressed := false
var _drag_pending := false
var _dragging := false
var _boxing := false
var _drag_orig := {}  # Vector2i(face, corner) -> uv

# modal transform (G / R / S while hovering the UV editor)
var uv_tf := ""  # "", "grab", "rotate", "scale"
var _tf_orig := {}
var _tf_start := Vector2.ZERO
var _tf_pivot := Vector2.ZERO  # local pixels
var _tf_axis := -1  # 0 = U, 1 = V
var _tf_angle := 0.0
var _tf_prev := 0.0


## Returns true if the key was consumed.
func handle_key(e: InputEventKey) -> bool:
	if uv_tf != "":
		match e.keycode:
			KEY_ESCAPE:
				tf_cancel()
			KEY_ENTER, KEY_KP_ENTER:
				tf_confirm()
			KEY_X:
				_tf_axis = -1 if _tf_axis == 0 else 0
			KEY_Y:
				_tf_axis = -1 if _tf_axis == 1 else 1
		return true  # swallow everything else while transforming
	match e.keycode:
		KEY_G:
			_tf_begin("grab")
		KEY_R:
			_tf_begin("rotate")
		KEY_S:
			_tf_begin("scale")
		_:
			return false
	return true


func _tf_begin(kind: String) -> void:
	if zoom <= 0.0:
		fit()
	if zoom <= 0.0:
		return
	if _dragging or ed.uv_selected_corners().is_empty():
		ed._flash("UV: select something in edit mode first")
		return
	_tf_orig = ed.uv_begin_edit()
	var c := Vector2.ZERO
	for key in _tf_orig:
		c += _tf_orig[key]
	_tf_pivot = uv_to_local(c / maxf(1.0, _tf_orig.size()))
	_tf_start = get_local_mouse_position()
	_tf_axis = -1
	_tf_angle = 0.0
	_tf_prev = (_tf_start - _tf_pivot).angle()
	uv_tf = kind
	_tf_update()


func tf_confirm() -> void:
	uv_tf = ""
	ed.uv_end_edit()
	ed._update_status()
	queue_redraw()


func tf_cancel() -> void:
	uv_tf = ""
	ed.uv_cancel_edit(_tf_orig)
	ed._update_status()
	queue_redraw()


func _process(_delta: float) -> void:
	if uv_tf != "":
		_tf_update()


func _tf_update() -> void:
	var m := get_local_mouse_position()
	var ts := tex_size()
	var snapping: bool = ed._snapping()
	var piv := local_to_uv(_tf_pivot) * ts  # pivot in texels
	var info := ""
	var d := Vector2.ZERO
	var ang := 0.0
	var f := Vector2.ONE
	match uv_tf:
		"grab":
			d = (m - _tf_start) / zoom
			if _tf_axis >= 0:
				d[1 - _tf_axis] = 0.0
			if snapping:
				d = d.round()
			info = "UV Grab  %.1f, %.1f px" % [d.x, d.y]
		"rotate":
			var a := (m - _tf_pivot).angle()
			_tf_angle += wrapf(a - _tf_prev, -PI, PI)
			_tf_prev = a
			ang = snappedf(_tf_angle, PI * 0.5) if snapping else _tf_angle
			info = "UV Rotate  %.0f°" % rad_to_deg(ang)
		"scale":
			var k := (m - _tf_pivot).length() / maxf((_tf_start - _tf_pivot).length(), 1.0)
			if snapping:
				k = maxf(snappedf(k, 0.5), 0.5)
			f = Vector2(k, k)
			if _tf_axis >= 0:
				f[1 - _tf_axis] = 1.0
			info = "UV Scale  %.2f" % k
	var kind := uv_tf
	ed.uv_apply(_tf_orig, func(uv: Vector2) -> Vector2:
		var p := uv * ts
		match kind:
			"grab":
				p += d
			"rotate":
				p = piv + (p - piv).rotated(ang)
				if snapping:
					p = p.round()
			"scale":
				p = piv + (p - piv) * f
				if snapping:
					p = p.round()
		return p / ts)
	var axis_txt: String = ["  along U", "  along V"][_tf_axis] if _tf_axis >= 0 else ""
	ed.status_label.text = "%s%s   ·   X/Y axis · Ctrl: snap · LMB/Enter confirm · RMB/Esc cancel" % [info, axis_txt]
	queue_redraw()


func _rounded_inset(pts: PackedVector2Array) -> PackedVector2Array:
	var c := Vector2.ZERO
	for p in pts:
		c += p
	c /= pts.size()
	var shortest := INF
	for i in pts.size():
		shortest = minf(shortest, pts[i].distance_to(pts[(i + 1) % pts.size()]))
	var poly := PackedVector2Array()
	for p in pts:
		var to_c := c - p
		poly.append(p + to_c.normalized() * minf(shortest * 0.12, to_c.length() * 0.5))
	# slightly rounded corners: a short quadratic Bezier arc at every corner
	var r := shortest * 0.18
	var out := PackedVector2Array()
	var n := poly.size()
	for i in n:
		var p := poly[i]
		var a := p + (poly[(i - 1 + n) % n] - p).normalized() * r
		var b := p + (poly[(i + 1) % n] - p).normalized() * r
		for t in [0.0, 0.25, 0.5, 0.75, 1.0]:
			out.append(a * (1.0 - t) * (1.0 - t) + p * 2.0 * (1.0 - t) * t + b * t * t)
	return out


func _area(p: PackedVector2Array) -> float:
	var a := 0.0
	for i in p.size():
		a += p[i].cross(p[(i + 1) % p.size()])
	return a * 0.5


# --- picking -----------------------------------------------------------------

## Corners at the same UV spot as `key` that belong to the same vertex
## ("sticky" selection: seams stay apart, shared corners move together).
func _sticky(key: Vector2i) -> Array:
	var d: EditMesh = ed.active.data
	var v := d.faces[key.x][key.y]
	var uv := d.uvs[key.x][key.y]
	var out := []
	for fi in d.faces.size():
		var f := d.faces[fi]
		for k in f.size():
			if f[k] == v and d.uvs[fi][k].distance_squared_to(uv) < 1e-10:
				out.append(Vector2i(fi, k))
	return out


func _pick(p: Vector2) -> Array:
	var d: EditMesh = ed.active.data
	var r: float = PICK_PX * ed.ui_scale
	match int(ed.sel_mode):
		SEL_VERT:
			var best := Vector2i(-1, -1)
			var bd := r
			for fi in d.faces.size():
				for k in d.faces[fi].size():
					var dist := uv_to_local(d.uvs[fi][k]).distance_to(p)
					if dist < bd:
						bd = dist
						best = Vector2i(fi, k)
			if best.x >= 0:
				return _sticky(best)
		SEL_EDGE:
			var best := Vector2i(-1, -1)
			var bd := r
			for fi in d.faces.size():
				var n := d.faces[fi].size()
				for k in n:
					var a := uv_to_local(d.uvs[fi][k])
					var b := uv_to_local(d.uvs[fi][(k + 1) % n])
					var dist := Geometry2D.get_closest_point_to_segment(p, a, b).distance_to(p)
					if dist < bd:
						bd = dist
						best = Vector2i(fi, k)
			if best.x >= 0:
				var n := d.faces[best.x].size()
				return _sticky(best) + _sticky(Vector2i(best.x, (best.y + 1) % n))
		SEL_FACE:
			var best := -1
			var best_area := INF
			for fi in d.faces.size():
				var poly := PackedVector2Array()
				for uv in d.uvs[fi]:
					poly.append(uv_to_local(uv))
				var area := absf(_area(poly))
				var hit := Geometry2D.is_point_in_polygon(p, poly) if area > 1.0 else poly[0].distance_to(p) < r
				if hit and area < best_area:
					best_area = area
					best = fi
			if best >= 0:
				var out := []
				for k in d.faces[best].size():
					out.append(Vector2i(best, k))
				return out
	return []


func _box(rect: Rect2) -> Array:
	var d: EditMesh = ed.active.data
	var out := []
	for fi in d.faces.size():
		var n := d.faces[fi].size()
		var inside := []
		for k in n:
			inside.append(rect.has_point(uv_to_local(d.uvs[fi][k])))
		match int(ed.sel_mode):
			SEL_VERT:
				for k in n:
					if inside[k]:
						out.append(Vector2i(fi, k))
			SEL_EDGE:
				for k in n:
					if inside[k] and inside[(k + 1) % n]:
						out.append(Vector2i(fi, k))
						out.append(Vector2i(fi, (k + 1) % n))
			SEL_FACE:
				if not inside.has(false):
					for k in n:
						out.append(Vector2i(fi, k))
	return out


# --- PixelCanvas hooks --------------------------------------------------------

func _draw_overlay() -> void:
	var s: float = ed.ui_scale
	var ts := tex_size()
	var o: MeshObject = ed.active
	if o == null:
		return
	var d := o.data
	var edit: bool = ed.mode == 1
	var corners := {}
	if edit:
		for key in ed.uv_selected_corners():
			corners[key] = true
	var full := {}
	for fi in ed.uv_selected_faces():
		full[fi] = true

	# shadows: where the UVs of fully selected faces should be for the geometry
	var off_count := 0
	for fi in full:
		var fit_uv := d.fitted_uvs(fi, ed.grid_size, ts)
		var cur := d.uvs[fi]
		var off := false
		for k in fit_uv.size():
			if fit_uv[k].distance_squared_to(cur[k]) > 1e-10:
				off = true
		if not off:
			continue
		off_count += 1
		var sp := PackedVector2Array()
		for uv in fit_uv:
			sp.append(uv_to_local(uv))
		if absf(_area(sp)) > 1.0:
			draw_colored_polygon(sp, COL_SHADOW)
		var outline := sp.duplicate()
		outline.append(sp[0])
		draw_polyline(outline, COL_SHADOW_EDGE, s)
		for k in fit_uv.size():
			var a := uv_to_local(cur[k])
			if a.distance_to(sp[k]) > 1.0:
				draw_line(a, sp[k], COL_OFF, s)
	if info_label != null and not _hovering:
		info_label.text = ("%d face(s) off mesh · U to match" % off_count) if off_count > 0 else "1 grid cell = 1 px · shadow = fitted (U)"

	# all faces (faint)
	for fi in d.faces.size():
		var pts := PackedVector2Array()
		for uv in d.uvs[fi]:
			pts.append(uv_to_local(uv))
		if absf(_area(pts)) < 0.5:
			var h := 2.0 * s
			draw_rect(Rect2(pts[0] - Vector2(h, h), Vector2(h, h) * 2.0), COL_UV, false, s)
			continue
		pts.append(pts[0])
		draw_polyline(pts, COL_UV, s)
	if not edit:
		return

	# selection in the style of the current mode
	match int(ed.sel_mode):
		SEL_FACE:
			# rounded, inset tiles (edge mode draws lines on the edges instead)
			for fi in full:
				var pts := PackedVector2Array()
				for uv in d.uvs[fi]:
					pts.append(uv_to_local(uv))
				if absf(_area(pts)) <= 1.0:
					continue
				var tile := _rounded_inset(pts)
				draw_colored_polygon(tile, COL_FACE_FILL)
				tile.append(tile[0])
				draw_polyline(tile, COL_SEL, 1.5 * s)
		SEL_EDGE:
			for fi in d.faces.size():
				var n := d.faces[fi].size()
				for k in n:
					if corners.has(Vector2i(fi, k)) and corners.has(Vector2i(fi, (k + 1) % n)):
						draw_line(uv_to_local(d.uvs[fi][k]), uv_to_local(d.uvs[fi][(k + 1) % n]), COL_SEL, 2.0 * s)
		SEL_VERT:
			var h := 2.5 * s
			for key in corners:
				draw_rect(Rect2(uv_to_local(d.uvs[key.x][key.y]) - Vector2(h, h), Vector2(h, h) * 2.0), COL_SEL)

	# locked axis of a running UV transform
	if uv_tf != "" and _tf_axis >= 0:
		var col := Color(0.93, 0.3, 0.33) if _tf_axis == 0 else Color(0.5, 0.82, 0.25)
		if _tf_axis == 0:
			draw_line(Vector2(0, _tf_pivot.y), Vector2(size.x, _tf_pivot.y), col, s)
		else:
			draw_line(Vector2(_tf_pivot.x, 0), Vector2(_tf_pivot.x, size.y), col, s)

	if _boxing:
		var r := Rect2(_press_pos, get_local_mouse_position() - _press_pos).abs()
		draw_rect(r, Color(1, 1, 1, 0.08))
		draw_rect(r, Color(1, 1, 1, 0.7), false, s)


func _pre_input(event: InputEvent) -> bool:
	if event is InputEventMouseButton and uv_tf != "":
		var e := event as InputEventMouseButton
		if e.pressed and e.button_index == MOUSE_BUTTON_LEFT:
			tf_confirm()
		elif e.pressed and e.button_index == MOUSE_BUTTON_RIGHT:
			tf_cancel()
		return true
	return false


func _canvas_button(e: InputEventMouseButton) -> void:
	var edit: bool = ed.mode == 1 and ed.active != null
	if e.button_index == MOUSE_BUTTON_LEFT:
		if e.pressed:
			if not edit:
				return
			_pressed = true
			_press_pos = e.position
			var hit := _pick(e.position)
			if hit.is_empty():
				_boxing = true  # drag on empty space = box select
			elif e.shift_pressed:
				ed.uv_select(hit, "toggle")
				_pressed = false
			else:
				var sel := {}
				for key in ed.uv_selected_corners():
					sel[key] = true
				var all_in := true
				for key in hit:
					if not sel.has(key):
						all_in = false
				if not all_in:
					ed.uv_select(hit, "replace")
				_drag_pending = true  # click-drag moves the selection
		else:
			if _dragging:
				ed.uv_end_edit()
			elif _boxing:
				var r := Rect2(_press_pos, e.position - _press_pos).abs()
				if r.size.length() > 3.0:
					ed.uv_select(_box(r), "add" if e.shift_pressed else "replace")
				elif not e.shift_pressed:
					ed.uv_select([], "replace")
			_pressed = false
			_dragging = false
			_drag_pending = false
			_boxing = false
	elif e.button_index == MOUSE_BUTTON_RIGHT and e.pressed and _dragging:
		_dragging = false
		_drag_pending = false
		ed.uv_cancel_edit(_drag_orig)


func _canvas_motion(e: InputEventMouseMotion) -> void:
	if _drag_pending and e.position.distance_to(_press_pos) > 3.0:
		_drag_pending = false
		_dragging = true
		_drag_orig = ed.uv_begin_edit()
	if _dragging:
		var ts := tex_size()
		var delta := (e.position - _press_pos) / (ts * zoom)
		if ed._snapping():
			delta = (delta * ts).round() / ts
		ed.uv_apply_offset(_drag_orig, delta)
