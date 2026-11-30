extends Node3D
## PixelPoly3D – main editor controller (modes, selection, transforms, snapping, undo, UI).

enum Mode { OBJECT, EDIT }
enum SelMode { VERT, EDGE, FACE }
enum Tf { NONE, GRAB, ROTATE, SCALE }

const COL_SEL := Color(1.0, 0.85, 0.15)      # edit-mode selection (yellow)
const COL_OBJ := Color(1.0, 0.55, 0.1)       # selected objects (orange)
const COL_ACTIVE := Color(1.0, 0.72, 0.35)
const COL_WIRE := Color(0.05, 0.05, 0.05)
const COL_OUTLINE := Color(0.03, 0.0, 0.05, 0.9)     # dark rim under wire / dots
const COL_WIRE_EDGE := Color(0.93, 0.88, 1.0, 0.95)  # edge mode: bright edges
const COL_WIRE_DIM := Color(0.85, 0.8, 0.95, 0.5)    # vertex / face mode: subtle edges
const COL_VERT := Color(0.96, 0.93, 1.0)             # unselected vertex / face dots
const COL_FACE_SEL := Color(1.0, 0.85, 0.15, 0.32)
const PICK_RADIUS := 12.0
const DRAG_THRESHOLD := 5.0
const ROT_SNAP := PI / 12.0  # 15°
const SCALE_SNAP := 0.1
const MAX_UNDO := 100
const AXIS_NAMES := ["X", "Y", "Z"]
const AXES := [Vector3.RIGHT, Vector3.UP, Vector3.BACK]

const OVERLAY_SHADER := """
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_mix, shadows_disabled{DEPTH};
uniform float point_size = 6.0;
uniform float persp_bias = 0.002;
uniform float ortho_bias = 0.02;
void vertex() {
	vec4 v = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	if (PROJECTION_MATRIX[3][3] < 0.5) { v.xyz *= (1.0 - persp_bias); } else { v.z += ortho_bias; }
	POSITION = PROJECTION_MATRIX * v;
	{POINT}
}
void fragment() { ALBEDO = COLOR.rgb; ALPHA = COLOR.a; }
"""

const LINE_SHADER := """
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_mix, shadows_disabled{DEPTH};
uniform float line_width = 3.0;
uniform float persp_bias = 0.002;
uniform float ortho_bias = 0.02;
// VERTEX = this endpoint, (UV.x, UV.y, UV2.x) = other endpoint, UV2.y = side (+1/-1)
void vertex() {
	bool persp = PROJECTION_MATRIX[3][3] < 0.5;
	vec4 va = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	vec4 vb = MODELVIEW_MATRIX * vec4(UV.x, UV.y, UV2.x, 1.0);
	if (persp) { va.xyz *= (1.0 - persp_bias); vb.xyz *= (1.0 - persp_bias); }
	else { va.z += ortho_bias; vb.z += ortho_bias; }
	vec4 ca = PROJECTION_MATRIX * va;
	vec4 cb = PROJECTION_MATRIX * vb;
	if (cb.w < 1e-4 && ca.w > 1e-4) { cb = mix(ca, cb, (ca.w - 1e-4) / (ca.w - cb.w)); }
	vec2 sa = ca.xy / ca.w * VIEWPORT_SIZE;
	vec2 sb = cb.xy / max(cb.w, 1e-4) * VIEWPORT_SIZE;
	vec2 dir = sb - sa;
	vec2 n = length(dir) > 1e-5 ? normalize(vec2(-dir.y, dir.x)) : vec2(0.0);
	ca.xy += n * UV2.y * line_width / VIEWPORT_SIZE * ca.w;
	POSITION = ca;
}
void fragment() { ALBEDO = COLOR.rgb; ALPHA = COLOR.a; }
"""

var grid_size := 0.25
var snap_enabled := true
var xray := false
var mode := Mode.OBJECT
var sel_mode := SelMode.VERT

var objects: Array[MeshObject] = []
var selected: Array[MeshObject] = []
var active: MeshObject = null
var _name_counter := {}

# transform state
var tf := Tf.NONE
var tf_axis := -1                 # world axis index, -1 = none
var tf_axis_vec := Vector3.ZERO   # constraint direction, ZERO = free
var tf_targets: Array = []        # [{obj, idx, orig}]
var tf_pivot := Vector3.ZERO
var tf_start_mouse := Vector2.ZERO
var tf_prev_angle := 0.0
var tf_angle := 0.0
var tf_cancel_undoes := false
var tf_info := ""
var tf_plane_n := Vector3.ZERO    # plane constraint normal (grab), ZERO = none
var tf_drag := false              # transform driven by a gizmo drag (confirm on release)
var tf_gizmo_id := ""

# gizmo (transform handles)
enum Gizmo { NONE, MOVE, ROTATE, SCALE }
const GIZMO_PX := 100.0           # handle length in logical pixels
const AXIS_COLORS := [Color(0.93, 0.3, 0.33), Color(0.5, 0.82, 0.25), Color(0.3, 0.52, 0.96)]
const COL_HOVER := Color(1.0, 0.92, 0.45)
var gizmo_mode := Gizmo.MOVE
var gizmo_hover := ""
var gizmo_im: ImmediateMesh
var gizmo_line_mat: ShaderMaterial
var gizmo_tri_mat: ShaderMaterial
var gizmo_btns: Array[Button] = []

# dockable tool strip
const CONFIG_PATH := "user://pixelpoly3d.cfg"
var tool_strip: PanelContainer
var tool_box: BoxContainer
var tool_grip: Control
var tool_seps: Array[Control] = []
var strip_side := "right"  # left / right / top / bottom of the 3D viewport
var viewport_area: Control  # region of the window that shows the 3D view
var _strip_drag := false
var _strip_drag_offset := Vector2.ZERO

var undo_stack: Array = []
var redo_stack: Array = []

# mouse state
var lmb_down := false
var lmb_start := Vector2.ZERO
var box_active := false
var nav_mode := ""  # "", "orbit", "pan"
var add_menu_pos := Vector2.ZERO
var message := ""
var message_time := 0.0

var ui_scale := 1.0
var head_light: DirectionalLight3D
var world_env: WorldEnvironment
var light_mode := 0  # 0 = head light, 1 = back right (rim)
var px := 2  # integer pixel scale of the UI
var camera: OrbitCamera
var grid: MeshInstance3D
var grid_mat: ShaderMaterial
var objects_root: Node3D
var overlay_im: ImmediateMesh
var overlay_mats := {}  # name -> [normal, xray]
var overlay_dirty := true

# UI
var ui_root: Control
var status_label: Label
var stats_label: Label
var mode_btn: Button
var sel_btns: Array[Button] = []
var loopcut_btn: Button
var snap_check: CheckBox
var grid_spin: SpinBox
var xray_check: CheckBox
var help_panel: PanelContainer
var add_menu: PopupMenu
var file_dialog: FileDialog

# palette / texture (shared by all objects)
const DEFAULT_PALETTE := [
	"1e1c22", "4a4458", "8c8478", "c4bcae", "f4efe5", "7a3b3b", "c2543f", "e8a04e",
	"f2d36b", "6aa84f", "2f6b4f", "3f7fbf", "8fc7e8", "6b4f9a", "c77dab", "8a5a3c",
]
const MAX_SWATCHES := 256
var palette_image: Image
var palette_tex: ImageTexture
var palette_colors: Array = []  # [Color, Vector2i first texel]
var palette_sel := 3
var swatch_grid: GridContainer
var swatch_btns: Array[Button] = []
var color_popup: PopupPanel
var color_picker: ColorPicker
var _recolor_texels := PackedVector2Array()
var _recolor_index := -1
var _recolor_before: Image
var _recolor_colors_before: Array = []
var uv_view: UVView
var uv_info: Label

# palette tabs: tab 0 = colors of the object texture (palette_colors),
# further tabs = user palettes {"name", "colors": Array[Color]}
var palettes: Array = []
var palette_tab := 0
var palette_tabbar: TabBar

# source / reference texture (bottom panel)
var source_image: Image
var source_tex: ImageTexture
var source_view: PixelCanvas
var source_info: Label
var source_panel: PanelContainer
var source_split: VSplitContainer

# paint tools (order matches PixelCanvas.TOOL_*)
enum PaintTool { NONE, MARQUEE, PENCIL, STAMP, ERASER, BUCKET }
const PAINTING_TOOLS := [PaintTool.PENCIL, PaintTool.STAMP, PaintTool.ERASER, PaintTool.BUCKET]  # object mode only
const TOOL_STRIP := [PaintTool.MARQUEE, PaintTool.PENCIL, PaintTool.ERASER, PaintTool.BUCKET, PaintTool.STAMP]
var paint_tool := PaintTool.NONE
var tool_btns: Array[Button] = []
var brush_color := Color("f4efe5")
var brush_swatch: Panel
var stamp_image: Image
var stamp_tex: ImageTexture
var _paint_dirty := {}      # target -> true (texture needs upload)
var _painting_3d := false
var _last_paint_texel := Vector2i.ZERO
var _has_paint_anchor := false
var _hit_collapsed := false

# tool options
var brush_size := 1
var brush_shape := 0  # 0 = square, 1 = circle
var bucket_contiguous := true
var _brush_cache := {}
var tool_opts: HBoxContainer
var opt_size: SpinBox
var opt_shape: OptionButton
var opt_contig: CheckBox
var tool_icons := {}  # Button -> [color texture, b/w texture]

# loop cut (Ctrl+R): "" off, "hover" choose ring, "slide" position the cut
var lc_state := ""
var lc_cuts := 1
var lc_ring := {}
var lc_slide := 0.0
var lc_start_mouse := Vector2.ZERO

# knife (K in edit mode): points = [{"pos": Vector3, "vert": id or -1, "edge": Vector2i or (-1,-1), "t": float}]
var knife_active := false
var knife_points: Array = []
var _knife_preview: Array = []  # 3D hit positions for drawing
var knife_btn: Button
var knife_focus := {}  # selected faces when the knife started (empty = whole mesh)

# separate / join / mirror
var separate_btn: Button
var join_btn: Button
var _mirror_pending := false

# merge vertex tracker
var merge_threshold := 0.001
var merge_clusters: Array = []  # Array of Array[int] (vertex indices of the active mesh)
var merge_mode := false
var merge_btn: Button
var merge_panel: PanelContainer
var merge_slider: HSlider
var merge_value: SpinBox
var merge_info: Label
var _merge_dots := []  # [screen pos, vertex index] for picking in merge mode

# dynamic texture: never-used / newly discovered texels are opaque #ff00ff,
# erased texels are transparent. Only never-used texels get auto-filled.
const UNUSED := Color(1, 0, 1, 1)
const UNUSED_KEY := 0xff00ffff
const CUBE_FILL := Color("c4bcae")
# default cube sections per projection direction (+X, -X, +Y, -Y, +Z, -Z),
# DEFAULT_PALETTE indices: blue, red, yellow, purple, green, orange
const SECTION_COLORS := [11, 6, 8, 13, 9, 7]
var auto_uv := false
var auto_uv_check: CheckBox
var auto_detach := false  # off: refitted islands may overlap others (no copies / new sections)
var auto_detach_check: CheckBox
var tf_auto_faces := []  # [[obj, faces]] refitted live while transforming (auto UV)


# =============================================================================
# Setup
# =============================================================================

func _ready() -> void:
	ui_scale = clampf(DisplayServer.screen_get_scale(), 1.0, 3.0)
	px = maxi(2, roundi(ui_scale * 1.5))
	_setup_world()
	_setup_overlay()
	_setup_ui()
	var cfg0 := ConfigFile.new()
	if cfg0.load(CONFIG_PATH) == OK:
		auto_uv = cfg0.get_value("ui", "auto_uv", false)
		auto_uv_check.set_pressed_no_signal(auto_uv)
		auto_detach = cfg0.get_value("ui", "auto_detach", false)
		auto_detach_check.set_pressed_no_signal(auto_detach)
	if not (_session_enabled() and _load_session()):
		_default_scene()
	_refresh_all()
	_update_ui()


func _default_scene() -> void:
	palettes.clear()
	palettes.append({"name": "Default", "colors": _default_palette_colors()})
	var cube_mesh := EditMesh.make_cube(Vector3(0, 1, 0), 1.0)
	var cell := int(round(2.0 / grid_size))
	_set_palette_image(_cross_texture(cell), false)
	_place_islands(cube_mesh, cube_mesh.cube_cross_texels(grid_size, Vector2.ZERO))
	palette_tab = 1
	_rebuild_swatches()
	set_brush_color(CUBE_FILL)
	var cube := _new_object(cube_mesh, "Cube")
	_select_only(cube)


# =============================================================================
# Session (autosave + restore on start)
# =============================================================================

const SESSION_PATH := "user://session.pp3d"
var session_path := SESSION_PATH  # overridable (tests never touch the real session)
const AUTOSAVE_SECONDS := 4.0
var _autosave_t := 0.0


## Only the real app (main scene) touches the session, never test harnesses.
func _session_enabled() -> bool:
	return is_inside_tree() and get_tree().current_scene == self


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST and _session_enabled():
		_save_session()


func _save_session() -> void:
	var objs := []
	for o in objects:
		objs.append({
			"name": String(o.name), "verts": o.data.verts, "faces": Array(o.data.faces),
			"uvs": Array(o.data.uvs), "selected": selected.has(o), "active": o == active,
		})
	var data := {
		"version": 1, "objs": objs, "grid": grid_size, "snap": snap_enabled,
		"mode": int(mode), "sel_mode": int(sel_mode),
		"tex": palette_image.save_png_to_buffer(),
		"tex_colors": palette_colors, "palette_sel": palette_sel,
		"palettes": palettes, "palette_tab": palette_tab, "brush": brush_color,
		"src": source_image.save_png_to_buffer() if source_image != null else PackedByteArray(),
		"cam": [camera.target, camera.yaw, camera.pitch, camera.distance, camera.ortho],
		"light": light_mode, "gizmo": int(gizmo_mode),
	}
	var tmp := session_path + ".tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		return
	f.store_var(data)
	f.close()
	DirAccess.rename_absolute(ProjectSettings.globalize_path(tmp), ProjectSettings.globalize_path(session_path))


func _load_session() -> bool:
	if not FileAccess.file_exists(session_path):
		return false
	var f := FileAccess.open(session_path, FileAccess.READ)
	if f == null:
		return false
	var data: Variant = f.get_var()
	f.close()
	if typeof(data) != TYPE_DICTIONARY or data.get("version", 0) != 1:
		return false
	grid_size = data.get("grid", grid_size)
	grid_spin.set_value_no_signal(grid_size)
	snap_enabled = data.get("snap", true)
	var tex := Image.new()
	if tex.load_png_from_buffer(data.tex) != OK:
		return false
	_set_palette_image(tex, false)
	if data.has("tex_colors"):
		palette_colors = data.tex_colors
		palette_sel = data.get("palette_sel", 0)
	palettes = data.get("palettes", [])
	palette_tab = data.get("palette_tab", 0)
	set_brush_color(data.get("brush", CUBE_FILL))
	_rebuild_swatches()
	var src: PackedByteArray = data.get("src", PackedByteArray())
	if not src.is_empty():
		var simg := Image.new()
		if simg.load_png_from_buffer(src) == OK:
			_set_source_image(simg)
	for e in data.objs:
		var d := EditMesh.new()
		d.verts = e.verts
		d.faces.assign(e.faces)
		d.uvs.assign(e.uvs)
		var o := _new_object(d, "Cube")
		o.name = e.name
		if e.selected:
			selected.append(o)
		if e.active:
			active = o
	var cam: Array = data.get("cam", [])
	if cam.size() == 5:
		camera.target = cam[0]
		camera.yaw = cam[1]
		camera.pitch = cam[2]
		camera.distance = cam[3]
		camera.ortho = cam[4]
		camera.refresh()
	light_mode = data.get("light", 0)
	_apply_light_mode()
	gizmo_mode = data.get("gizmo", Gizmo.MOVE) as Gizmo
	sel_mode = data.get("sel_mode", 0) as SelMode
	if data.get("mode", 0) == Mode.EDIT and active != null:
		mode = Mode.EDIT
	_flash("Session restored")
	return true


func _new_scene() -> void:
	if tf != Tf.NONE:
		return
	for o in objects.duplicate():
		_remove_object(o)
	undo_stack.clear()
	redo_stack.clear()
	source_image = null
	source_tex = null
	_set_source_collapsed(true)
	mode = Mode.OBJECT
	_default_scene()
	_refresh_all()
	_selection_changed()
	if _session_enabled():
		_save_session()
	_flash("New scene")


func _setup_world() -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = PixelTheme.VIEWPORT_BG
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(1, 1, 1)
	env.ambient_light_energy = 0.45
	var we := WorldEnvironment.new()
	we.environment = env
	add_child(we)

	camera = OrbitCamera.new()
	add_child(camera)
	camera.make_current()
	# head light: follows the view like Blender's solid mode lighting
	head_light = DirectionalLight3D.new()
	head_light.light_energy = 0.85
	camera.add_child(head_light)
	world_env = we
	_apply_light_mode()

	grid = MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(4000, 4000)
	grid.mesh = plane
	grid.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	grid_mat = ShaderMaterial.new()
	grid_mat.shader = load("res://shaders/grid.gdshader")
	grid_mat.render_priority = -10
	grid_mat.set_shader_parameter("line_width", ui_scale)
	grid.material_override = grid_mat
	add_child(grid)

	objects_root = Node3D.new()
	objects_root.name = "Objects"
	add_child(objects_root)


## Lighting presets (light is attached to the camera, so it follows the view).
func _apply_light_mode() -> void:
	if light_mode == 0:
		head_light.rotation_degrees = Vector3(-25, -30, 0)
		head_light.light_energy = 0.85
		world_env.environment.ambient_light_energy = 0.45
	else:
		# light from behind-right of the scene towards the viewer (rim light)
		head_light.basis = Basis.looking_at(Vector3(-0.9, -0.55, 1.0).normalized(), Vector3.UP)
		head_light.light_energy = 1.1
		world_env.environment.ambient_light_energy = 0.6


func _setup_overlay() -> void:
	# NOTE: writing POINT_SIZE turns every primitive into points in the
	# compatibility renderer, so only the point shader may use it.
	# *_bg = dark outline pass drawn under the light core, so wire / dots read on
	# light textures and on the dark background alike
	var prio := {"face": 8, "line_bg": 9, "line": 10, "point_bg": 11, "dot_bg": 11, "point": 12, "dot": 12}
	for key in ["line", "line_bg", "point", "point_bg", "dot", "dot_bg", "face"]:
		var pair := []
		for depth in ["", ", depth_test_disabled"]:
			var sh := Shader.new()
			if key.begins_with("line"):
				sh.code = LINE_SHADER.format({"DEPTH": depth})
			else:
				sh.code = OVERLAY_SHADER.format({"DEPTH": depth, "POINT": "POINT_SIZE = point_size;" if key.begins_with("point") or key.begins_with("dot") else ""})
			var m := ShaderMaterial.new()
			m.shader = sh
			m.render_priority = prio[key]
			m.set_shader_parameter("point_size", {"point": 11.0, "point_bg": 16.0, "dot": 9.0, "dot_bg": 13.0}.get(key, 5.0) * ui_scale)
			m.set_shader_parameter("line_width", 1.5 * ui_scale)
			pair.append(m)
		overlay_mats[key] = pair
	overlay_im = ImmediateMesh.new()
	var mi := MeshInstance3D.new()
	mi.mesh = overlay_im
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)

	# gizmo: always drawn on top of everything
	var gl := Shader.new()
	gl.code = LINE_SHADER.format({"DEPTH": ", depth_test_disabled"})
	gizmo_line_mat = ShaderMaterial.new()
	gizmo_line_mat.shader = gl
	gizmo_line_mat.render_priority = 30
	gizmo_line_mat.set_shader_parameter("line_width", 2.5 * ui_scale)
	gizmo_line_mat.set_shader_parameter("persp_bias", 0.0)
	gizmo_line_mat.set_shader_parameter("ortho_bias", 0.0)
	var gt := Shader.new()
	gt.code = OVERLAY_SHADER.format({"DEPTH": ", depth_test_disabled", "POINT": ""})
	gizmo_tri_mat = ShaderMaterial.new()
	gizmo_tri_mat.shader = gt
	gizmo_tri_mat.render_priority = 31
	gizmo_tri_mat.set_shader_parameter("persp_bias", 0.0)
	gizmo_tri_mat.set_shader_parameter("ortho_bias", 0.0)
	gizmo_im = ImmediateMesh.new()
	var gmi := MeshInstance3D.new()
	gmi.mesh = gizmo_im
	gmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(gmi)


func _setup_ui() -> void:
	var th := PixelTheme.build(px)
	get_window().theme = th  # popups / dialogs

	var layer := CanvasLayer.new()
	add_child(layer)
	ui_root = Control.new()
	ui_root.set_anchors_preset(Control.PRESET_FULL_RECT)
	ui_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui_root.theme = th  # theme does not propagate through CanvasLayer
	ui_root.draw.connect(_draw_ui)
	layer.add_child(ui_root)

	var vb := VBoxContainer.new()
	vb.set_anchors_preset(Control.PRESET_FULL_RECT)
	vb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui_root.add_child(vb)

	# --- top toolbar
	var top := PanelContainer.new()
	vb.add_child(top)
	# wraps into a second row instead of pushing the window wider
	var hb := HFlowContainer.new()
	hb.add_theme_constant_override("h_separation", 2 * px)
	hb.add_theme_constant_override("v_separation", 2 * px)
	top.add_child(hb)
	mode_btn = _btn(hb, "Object Mode", _toggle_mode)
	mode_btn.custom_minimum_size.x = 66 * px
	hb.add_child(VSeparator.new())
	var group := ButtonGroup.new()
	for i in 3:
		var b := _btn(hb, ["Vertex", "Edge", "Face"][i], _set_sel_mode.bind(i))
		b.toggle_mode = true
		b.button_group = group
		sel_btns.append(b)
	loopcut_btn = _btn(hb, "Loop Cut", func():
		if mode == Mode.EDIT and tf == Tf.NONE:
			_start_loop_cut())
	loopcut_btn.tooltip_text = "Loop cut (Ctrl/Cmd+R): hover an edge, wheel = count, click, slide"
	knife_btn = _btn(hb, "Knife", func():
		if mode == Mode.EDIT and tf == Tf.NONE:
			_start_knife())
	knife_btn.tooltip_text = "Knife (K in edit mode): click points, Enter to cut"
	separate_btn = _btn(hb, "Separate", _op_separate)
	separate_btn.tooltip_text = "P (edit mode): selected faces become their own object"
	join_btn = _btn(hb, "Join", _op_join)
	join_btn.tooltip_text = "Ctrl/Cmd+J (object mode): merge the selected objects into the active one"
	var mirror_btn := MenuButton.new()
	mirror_btn.text = "Mirror"
	mirror_btn.tooltip_text = "Ctrl/Cmd+M then X / Y / Z: mirror across the world axis through the origin"
	mirror_btn.focus_mode = Control.FOCUS_NONE
	mirror_btn.flat = false
	for i in 3:
		mirror_btn.get_popup().add_item("Mirror " + AXIS_NAMES[i], i)
	mirror_btn.get_popup().id_pressed.connect(_op_mirror)
	hb.add_child(mirror_btn)
	hb.add_child(VSeparator.new())
	_btn(hb, "+ Cube", func(): _op_add(0, _viewport_center()))
	_btn(hb, "+ Plane", func(): _op_add(1, _viewport_center()))
	hb.add_child(VSeparator.new())
	snap_check = CheckBox.new()
	snap_check.text = "Snap"
	snap_check.button_pressed = snap_enabled
	snap_check.focus_mode = Control.FOCUS_NONE
	snap_check.toggled.connect(func(on: bool): snap_enabled = on; _update_ui())
	hb.add_child(snap_check)
	var gl := Label.new()
	gl.text = "Grid = 1px"
	hb.add_child(gl)
	grid_spin = SpinBox.new()
	grid_spin.min_value = 0.01
	grid_spin.max_value = 100.0
	grid_spin.step = 0.01
	grid_spin.value = grid_size
	grid_spin.custom_minimum_size.x = 44 * px
	grid_spin.value_changed.connect(_on_grid_spin)
	hb.add_child(grid_spin)
	xray_check = CheckBox.new()
	xray_check.text = "X-Ray"
	xray_check.focus_mode = Control.FOCUS_NONE
	xray_check.toggled.connect(func(on: bool): _set_xray(on))
	hb.add_child(xray_check)
	var light_opt := OptionButton.new()
	light_opt.focus_mode = Control.FOCUS_NONE
	light_opt.add_item("Light: Head", 0)
	light_opt.add_item("Light: Back right", 1)
	light_opt.item_selected.connect(func(i: int):
		light_mode = i
		_apply_light_mode())
	hb.add_child(light_opt)
	hb.add_child(VSeparator.new())
	_btn(hb, "Top", func(): camera.set_view(0.0, -PI * 0.5))
	_btn(hb, "Front", func(): camera.set_view(0.0, 0.0))
	_btn(hb, "Right", func(): camera.set_view(PI * 0.5, 0.0))
	_btn(hb, "Persp/Ortho", func(): camera.toggle_ortho())
	_btn(hb, "Frame", _frame_selected)
	var confirm := ConfirmationDialog.new()
	confirm.dialog_text = "Start a new scene? The current session is replaced."
	confirm.confirmed.connect(_new_scene)
	add_child(confirm)
	_btn(hb, "New", func(): confirm.popup_centered())
	_btn(hb, "Undo", _undo)
	_btn(hb, "Redo", _redo)
	_btn(hb, "Export OBJ", func(): file_dialog.popup_centered_ratio(0.6))
	_btn(hb, "?", func(): help_panel.visible = not help_panel.visible)

	# --- middle (help panel on the right)
	# resizable: drag the divider between viewport and dock
	var split := HSplitContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.mouse_filter = Control.MOUSE_FILTER_IGNORE
	split.add_theme_constant_override("separation", 3 * px)
	split.dragger_visibility = SplitContainer.DRAGGER_VISIBLE
	vb.add_child(split)
	var mid := HBoxContainer.new()
	mid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	split.add_child(mid)
	viewport_area = mid
	var mspacer := Control.new()
	mspacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mspacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	help_panel = PanelContainer.new()
	help_panel.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	var help := Label.new()
	help.text = _help_text()
	help_panel.add_child(help)
	help_panel.visible = false
	mid.add_child(help_panel)
	mid.add_child(mspacer)
	split.add_child(_build_dock())

	# --- bottom status bar
	var bottom := PanelContainer.new()
	vb.add_child(bottom)
	var bhb := HBoxContainer.new()
	bottom.add_child(bhb)
	merge_btn = _btn(bhb, "Doubles: 0", _toggle_merge_mode)
	merge_btn.tooltip_text = "Vertices at the same spot (within the merge distance). Click to inspect and merge."
	status_label = Label.new()
	status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status_label.clip_text = true
	bhb.add_child(status_label)
	bhb.add_child(VSeparator.new())
	stats_label = Label.new()
	bhb.add_child(stats_label)

	var cfg := ConfigFile.new()
	if cfg.load(CONFIG_PATH) == OK:
		strip_side = cfg.get_value("ui", "tool_strip", "right")
	ui_root.add_child(_build_merge_panel())
	ui_root.add_child(_build_tool_strip())
	# tool buttons: same backdrop pressed or not (the icon color shows the state)
	for b in tool_icons:
		b.add_theme_stylebox_override("pressed", b.get_theme_stylebox("normal"))
		b.add_theme_stylebox_override("hover_pressed", b.get_theme_stylebox("hover"))
	viewport_area.resized.connect(_layout_tool_strip)
	_layout_tool_strip.call_deferred()

	add_menu = PopupMenu.new()
	add_menu.add_item("Cube", 0)
	add_menu.add_item("Plane", 1)
	add_menu.id_pressed.connect(func(id: int): _op_add(id, add_menu_pos))
	add_child(add_menu)

	file_dialog = FileDialog.new()
	file_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	file_dialog.access = FileDialog.ACCESS_FILESYSTEM
	file_dialog.filters = PackedStringArray(["*.obj ; Wavefront OBJ"])
	file_dialog.current_file = "model.obj"
	file_dialog.use_native_dialog = true
	file_dialog.file_selected.connect(_export_obj)
	add_child(file_dialog)

	color_popup = PopupPanel.new()
	color_picker = ColorPicker.new()
	color_picker.edit_alpha = false
	color_picker.color_changed.connect(_on_recolor)
	color_popup.add_child(color_picker)
	color_popup.popup_hide.connect(func():
		if _recolor_index >= 0 and palette_tab == 0:
			_push_undo_texture_change()
		_recolor_index = -1
		_rebuild_swatches())
	add_child(color_popup)


func _btn(parent: Control, text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(cb)
	parent.add_child(b)
	return b


func _help_text() -> String:
	var sections := [
		["NAVIGATION", [
			["MMB / Alt+LMB drag", "orbit"],
			["Shift+MMB / Alt+Shift+LMB", "pan"],
			["Wheel / pinch", "zoom"],
			["Trackpad 2-finger", "orbit (Shift pan, Ctrl zoom)"],
			["Numpad 1/3/7 (Ctrl)", "front/right/top (opposite)"],
			["Numpad 5", "persp / ortho"],
			["Numpad . / Home", "frame selected / all"]]],
		["GENERAL", [
			["LMB / Shift+LMB", "select / toggle"],
			["LMB drag", "box select (Shift add, Ctrl remove)"],
			["A / Alt+A", "select all / none"],
			["G / R / S", "grab / rotate / scale"],
			["  X Y Z", "constrain to axis"],
			["  Ctrl (hold)", "invert snapping"],
			["  LMB,Enter / RMB,Esc", "confirm / cancel"],
			["Shift+A", "add primitive"],
			["Shift+D", "duplicate"],
			["X / Del", "delete"],
			["Shift+S", "snap selection to grid"],
			["+ / -", "grid size x2 / ÷2"],
			["Alt+Z", "X-ray"],
			["Tab / Shift+Tab", "object > vertex > edge > face"],
			["W", "cycle handles (select/move/rotate/scale)"],
			["Handle drag", "axis / plane / ring / center"],
			["  Shift+X Y Z", "lock plane (during grab)"],
			["Ctrl+Z / Ctrl+Shift+Z", "undo / redo"]]],
		["EDIT MODE", [
			["1 / 2 / 3", "vertex / edge / face"],
			["E", "extrude"],
			["F", "fill (face from vertices)"],
			["M", "merge at center"],
			["U", "match UVs to mesh (apply shadow)"],
			["V", "detach UV: own island, pixels kept"],
			["Ctrl+R", "loop cut (wheel: count, click, slide)"],
			["K (edit mode)", "knife: click points, Enter cuts"],
			["P (edit mode)", "separate selected faces"],
			["Ctrl+J (object)", "join selected objects"],
			["Ctrl+M, X/Y/Z", "mirror across world axis"],
			["H / Shift+H over UV", "flip UVs horizontal / vertical"],
			["G/R/S over UV", "move / rotate (90°) / scale UVs"],
			["Q / B / C", "marquee / pencil / clone stamp"],
			["E (object mode)", "eraser (transparent)"],
			["K", "paint bucket"],
			["  Opt+click / RMB", "pick color"],
			["  Shift+click", "straight line (Ctrl: 0/45/90°)"],
			["Cmd+D", "deselect (marquee / 3D)"],
			["  RMB (tool)", "pick color"],
			["  Esc", "back to modeling"],
			["F1", "toggle this help"]]],
	]
	var lines := PackedStringArray()
	for sec in sections:
		if not lines.is_empty():
			lines.append("")
		lines.append(sec[0])
		for row in sec[1]:
			lines.append(" " + String(row[0]).rpad(27) + row[1])
	return "\n".join(lines)


# =============================================================================
# Frame update
# =============================================================================

func _process(delta: float) -> void:
	if tf != Tf.NONE:
		_update_transform()
	_update_grid()
	_update_view_center()
	var ob := camera.distance * 0.002 + 0.002
	for key in overlay_mats:
		for m in overlay_mats[key]:
			m.set_shader_parameter("ortho_bias", ob)
	if overlay_dirty:
		_rebuild_overlay()
	if tf == Tf.NONE and not lmb_down and nav_mode == "" and paint_tool not in PAINTING_TOOLS and lc_state == "" and not knife_active:
		var h := _gizmo_pick(get_viewport().get_mouse_position())
		if h != gizmo_hover:
			gizmo_hover = h
	_rebuild_gizmo()
	if lc_state != "":
		_update_loop_cut()
	if knife_active:
		if active == null or mode != Mode.EDIT:
			_end_knife()
		else:
			var pts := knife_points.duplicate()
			pts.append(_knife_snap(get_viewport().get_mouse_position()))
			_knife_preview = _knife_hits(pts)[2]
			ui_root.queue_redraw()
	if not _paint_dirty.is_empty():
		_flush_paint()
	if merge_mode:
		ui_root.queue_redraw()  # dots follow the camera
	if _session_enabled():
		_autosave_t += delta
		if _autosave_t >= AUTOSAVE_SECONDS and tf == Tf.NONE and not _painting_3d and uv_view.uv_tf == "":
			_autosave_t = 0.0
			_save_session()
	if uv_view != null and uv_view.is_visible_in_tree():
		uv_view.queue_redraw()
	if message != "":
		message_time -= delta
		if message_time <= 0.0:
			message = ""
			_update_status()


## The dock / panels cover part of the window: shift the projection so the
## orbit target sits in the middle of the area that actually shows the 3D view.
func _update_view_center() -> void:
	if viewport_area == null:
		return
	var win := get_viewport().get_visible_rect()
	var off := viewport_area.get_global_rect().get_center() - win.get_center()
	if not off.is_equal_approx(camera.screen_offset):
		camera.screen_offset = off
		camera.refresh()


func _update_grid() -> void:
	grid_mat.set_shader_parameter("grid_size", grid_size)
	grid_mat.set_shader_parameter("fade_center", camera.target)
	grid_mat.set_shader_parameter("fade_radius", maxf(camera.distance * 6.0, grid_size * 40.0))
	var fwd := -camera.global_basis.z
	var red := Color(0.9, 0.25, 0.3)
	var green := Color(0.45, 0.8, 0.2)
	var blue := Color(0.25, 0.45, 0.95)
	if camera.ortho and absf(fwd.z) > 0.999:
		grid.basis = Basis(Vector3.RIGHT, PI * 0.5)  # XY plane
		grid_mat.set_shader_parameter("axis_u_color", red)
		grid_mat.set_shader_parameter("axis_v_color", green)
	elif camera.ortho and absf(fwd.x) > 0.999:
		grid.basis = Basis(Vector3.BACK, PI * 0.5)  # YZ plane
		grid_mat.set_shader_parameter("axis_u_color", green)
		grid_mat.set_shader_parameter("axis_v_color", blue)
	else:
		grid.basis = Basis.IDENTITY  # XZ ground plane
		grid_mat.set_shader_parameter("axis_u_color", red)
		grid_mat.set_shader_parameter("axis_v_color", blue)


func _rebuild_overlay() -> void:
	overlay_dirty = false
	_update_merge_clusters()
	if merge_mode:
		ui_root.queue_redraw()
	overlay_im.clear_surfaces()
	var xi := 1 if xray else 0
	if mode == Mode.EDIT and active != null:
		var d := active.data
		var s := active.sel_verts
		var sf := d.selected_faces(s)
		# selection is shown in the style of the current mode only:
		# vertex = yellow dots, edge = yellow edges, face = yellow faces (+ center dots)
		var face_tiles := []  # rounded, inset outlines of selected faces (face mode)
		if sel_mode == SelMode.FACE and not sf.is_empty():
			overlay_im.surface_begin(Mesh.PRIMITIVE_TRIANGLES, overlay_mats["face"][xi])
			for fi in sf:
				var pts := PackedVector3Array()
				for v in d.faces[fi]:
					pts.append(d.verts[v])
				var tile := _rounded_inset(pts)
				face_tiles.append(tile)
				var c := Vector3.ZERO
				for p in tile:
					c += p
				c /= tile.size()
				for i in tile.size():
					for p in [c, tile[i], tile[(i + 1) % tile.size()]]:
						overlay_im.surface_set_color(COL_FACE_SEL)
						overlay_im.surface_add_vertex(p)
			overlay_im.surface_end()
		# wire: thick and bright in edge mode, subtle in vertex / face mode
		var edge_mode := sel_mode == SelMode.EDGE
		var core_w := (3.0 if edge_mode else 1.25) * ui_scale
		for m in overlay_mats["line"]:
			m.set_shader_parameter("line_width", core_w)
		for m in overlay_mats["line_bg"]:
			m.set_shader_parameter("line_width", core_w + (3.0 if edge_mode else 2.0) * ui_scale)
		var core := COL_WIRE_EDGE if edge_mode else COL_WIRE_DIM
		var edges := d.get_edges()
		if not edges.is_empty():
			overlay_im.surface_begin(Mesh.PRIMITIVE_TRIANGLES, overlay_mats["line_bg"][xi])
			for e in edges:
				_add_line(d.verts[e.x], d.verts[e.y], COL_OUTLINE)
			for tile in face_tiles:
				for i in tile.size():
					_add_line(tile[i], tile[(i + 1) % tile.size()], COL_OUTLINE)
			overlay_im.surface_end()
			overlay_im.surface_begin(Mesh.PRIMITIVE_TRIANGLES, overlay_mats["line"][xi])
			for pass_sel in [false, true]:  # selected edges drawn last (on top)
				for e in edges:
					var is_sel := edge_mode and s.has(e.x) and s.has(e.y)
					if is_sel == pass_sel:
						_add_line(d.verts[e.x], d.verts[e.y], COL_SEL if pass_sel else core)
			for tile in face_tiles:
				for i in tile.size():
					_add_line(tile[i], tile[(i + 1) % tile.size()], COL_SEL)
			overlay_im.surface_end()
		if sel_mode == SelMode.VERT and not d.verts.is_empty():
			# every vertex as a big light dot with a dark rim
			overlay_im.surface_begin(Mesh.PRIMITIVE_POINTS, overlay_mats["point_bg"][xi])
			for i in d.verts.size():
				overlay_im.surface_set_color(COL_OUTLINE)
				overlay_im.surface_add_vertex(d.verts[i])
			overlay_im.surface_end()
			overlay_im.surface_begin(Mesh.PRIMITIVE_POINTS, overlay_mats["point"][xi])
			for i in d.verts.size():
				overlay_im.surface_set_color(COL_SEL if s.has(i) else COL_VERT)
				overlay_im.surface_add_vertex(d.verts[i])
			overlay_im.surface_end()
		elif sel_mode == SelMode.FACE and not d.faces.is_empty():
			# a dot in the middle of every face
			var sset := {}
			for fi in sf:
				sset[fi] = true
			overlay_im.surface_begin(Mesh.PRIMITIVE_POINTS, overlay_mats["dot_bg"][xi])
			for fi in d.faces.size():
				overlay_im.surface_set_color(COL_OUTLINE)
				overlay_im.surface_add_vertex(d.face_center(fi))
			overlay_im.surface_end()
			overlay_im.surface_begin(Mesh.PRIMITIVE_POINTS, overlay_mats["dot"][xi])
			for fi in d.faces.size():
				overlay_im.surface_set_color(COL_SEL if sset.has(fi) else COL_VERT)
				overlay_im.surface_add_vertex(d.face_center(fi))
			overlay_im.surface_end()
	else:
		var any := false
		for o in selected:
			if not o.data.faces.is_empty():
				any = true
		if not any:
			return
		for m in overlay_mats["line"]:
			m.set_shader_parameter("line_width", 1.5 * ui_scale)
		overlay_im.surface_begin(Mesh.PRIMITIVE_TRIANGLES, overlay_mats["line"][xi])
		for o in selected:
			var c := COL_ACTIVE if o == active else COL_OBJ
			for e in o.data.get_edges():
				_add_line(o.data.verts[e.x], o.data.verts[e.y], c)
		overlay_im.surface_end()


## Face-mode highlight shape: the face shrunk towards its center with rounded
## corners (two rounds of Chaikin corner cutting), so it never looks like edges.
func _rounded_inset(pts: PackedVector3Array) -> PackedVector3Array:
	var c := Vector3.ZERO
	for p in pts:
		c += p
	c /= pts.size()
	var shortest := INF
	for i in pts.size():
		shortest = minf(shortest, pts[i].distance_to(pts[(i + 1) % pts.size()]))
	var inset := PackedVector3Array()
	for p in pts:
		var to_c := c - p
		var amount := minf(shortest * 0.12, to_c.length() * 0.5)
		inset.append(p + to_c.normalized() * amount)
	var poly := inset
	# slightly rounded corners: a short quadratic Bezier arc at every corner
	var r := shortest * 0.18
	var out := PackedVector3Array()
	var n := poly.size()
	for i in n:
		var p := poly[i]
		var a := p + (poly[(i - 1 + n) % n] - p).normalized() * r
		var b := p + (poly[(i + 1) % n] - p).normalized() * r
		for t in [0.0, 0.25, 0.5, 0.75, 1.0]:
			out.append(a * (1.0 - t) * (1.0 - t) + p * 2.0 * (1.0 - t) * t + b * t * t)
	return out


## Emits a screen-space thick line as two triangles (expanded in LINE_SHADER).
func _add_line(a: Vector3, b: Vector3, c: Color, im: ImmediateMesh = null) -> void:
	if im == null:
		im = overlay_im
	for corner in [[a, b, 1.0], [a, b, -1.0], [b, a, 1.0], [a, b, 1.0], [b, a, 1.0], [b, a, -1.0]]:
		var o: Vector3 = corner[1]
		im.surface_set_color(c)
		im.surface_set_uv(Vector2(o.x, o.y))
		im.surface_set_uv2(Vector2(o.z, corner[2]))
		im.surface_add_vertex(corner[0])


# =============================================================================
# Gizmo (transform handles)
# =============================================================================
# Handle ids: "ax0..2" move axis, "pl0..2" move plane (normal axis), "c" center,
# "rot0..2" rotate ring, "rotv" view ring, "sc0..2" scale axis.

func _gizmo_pivot() -> Variant:
	var pts := PackedVector3Array()
	if mode == Mode.EDIT:
		if active == null:
			return null
		for i in active.sel_verts:
			pts.append(active.data.verts[i])
	else:
		for o in selected:
			pts.append(o.data.center())
	if pts.is_empty():
		return null
	var c := Vector3.ZERO
	for p in pts:
		c += p
	return c / pts.size()


## World length of a handle so it stays GIZMO_PX pixels long on screen.
func _gizmo_len(piv: Vector3) -> float:
	var vh := maxf(1.0, get_viewport().get_visible_rect().size.y)
	var wpp: float
	if camera.ortho:
		wpp = camera.size / vh
	else:
		var depth := (piv - camera.global_position).dot(-camera.global_basis.z)
		wpp = 2.0 * maxf(depth, 0.01) * tan(deg_to_rad(camera.fov) * 0.5) / vh
	return GIZMO_PX * ui_scale * wpp


func _view_dir(piv: Vector3) -> Vector3:
	## direction from the pivot towards the viewer
	if camera.ortho:
		return camera.global_basis.z
	return (camera.global_position - piv).normalized()


func _axis_visible(i: int, piv: Vector3) -> bool:
	return absf(_view_dir(piv).dot(AXES[i])) < 0.97


func _plane_visible(i: int, piv: Vector3) -> bool:
	return absf(_view_dir(piv).dot(AXES[i])) > 0.2


func _plane_quad(i: int, piv: Vector3, L: float) -> PackedVector3Array:
	var a: Vector3 = AXES[(i + 1) % 3]
	var b: Vector3 = AXES[(i + 2) % 3]
	var q := PackedVector3Array()
	for uv in [Vector2(0.25, 0.25), Vector2(0.45, 0.25), Vector2(0.45, 0.45), Vector2(0.25, 0.45)]:
		q.append(piv + (a * uv.x + b * uv.y) * L)
	return q


func _ring_points(piv: Vector3, u: Vector3, v: Vector3, r: float, segs := 48) -> PackedVector3Array:
	var pts := PackedVector3Array()
	for s in segs + 1:
		var t := TAU * s / segs
		pts.append(piv + (u * cos(t) + v * sin(t)) * r)
	return pts


func _screen_poly_dist(m: Vector2, pts: PackedVector3Array) -> float:
	var best := INF
	for i in pts.size() - 1:
		if camera.is_position_behind(pts[i]) or camera.is_position_behind(pts[i + 1]):
			continue
		var a := camera.unproject_position(pts[i])
		var b := camera.unproject_position(pts[i + 1])
		best = minf(best, Geometry2D.get_closest_point_to_segment(m, a, b).distance_to(m))
	return best


func _gizmo_pick(m: Vector2) -> String:
	if gizmo_mode == Gizmo.NONE:
		return ""
	var pv: Variant = _gizmo_pivot()
	if pv == null or camera.is_position_behind(pv):
		return ""
	var piv: Vector3 = pv
	var L := _gizmo_len(piv)
	var thr := 8.0 * ui_scale
	var sp := camera.unproject_position(piv)
	var best := ""
	var best_d := thr
	match gizmo_mode:
		Gizmo.MOVE, Gizmo.SCALE:
			if gizmo_mode == Gizmo.MOVE:
				for i in 3:
					if not _plane_visible(i, piv):
						continue
					var poly := PackedVector2Array()
					for p in _plane_quad(i, piv, L):
						poly.append(camera.unproject_position(p))
					if Geometry2D.is_point_in_polygon(m, poly):
						return "pl%d" % i
			for i in 3:
				if not _axis_visible(i, piv):
					continue
				var d := _screen_poly_dist(m, PackedVector3Array([piv + AXES[i] * L * 0.2, piv + AXES[i] * L * 1.05]))
				if d < best_d:
					best_d = d
					best = ("ax%d" if gizmo_mode == Gizmo.MOVE else "sc%d") % i
			if best == "" and m.distance_to(sp) < 11.0 * ui_scale:
				best = "c"
		Gizmo.ROTATE:
			for i in 3:
				var a: Vector3 = AXES[(i + 1) % 3]
				var b: Vector3 = AXES[(i + 2) % 3]
				var d := _screen_poly_dist(m, _ring_points(piv, a, b, L * 0.85))
				if d < best_d:
					best_d = d
					best = "rot%d" % i
			var rv := _ring_points(piv, camera.global_basis.x, camera.global_basis.y, L * 1.05)
			var dv := _screen_poly_dist(m, rv)
			if dv < best_d:
				best = "rotv"
	return best


func _rebuild_gizmo() -> void:
	gizmo_im.clear_surfaces()
	_draw_axis_guides()
	_draw_loop_cut_preview()
	if lc_state != "" or knife_active:
		return
	if gizmo_mode == Gizmo.NONE or (tf != Tf.NONE and not tf_drag) or paint_tool in PAINTING_TOOLS:
		return
	var pv: Variant = _gizmo_pivot()
	if pv == null or camera.is_position_behind(pv):
		return
	var piv: Vector3 = pv
	var L := _gizmo_len(piv)
	var hot := tf_gizmo_id if tf_drag else gizmo_hover
	var cx := camera.global_basis.x
	var cy := camera.global_basis.y
	var lines := []  # [a, b, color]
	var tris := []   # [a, b, c, color]

	var col := func(id: String, base: Color) -> Color:
		return COL_HOVER if id == hot else base
	var show := func(id: String) -> bool:
		return not tf_drag or id == tf_gizmo_id

	match gizmo_mode:
		Gizmo.MOVE, Gizmo.SCALE:
			var is_move := gizmo_mode == Gizmo.MOVE
			for i in 3:
				var id := ("ax%d" if is_move else "sc%d") % i
				if not _axis_visible(i, piv) or not show.call(id):
					continue
				var c: Color = col.call(id, AXIS_COLORS[i])
				var ax: Vector3 = AXES[i]
				lines.append([piv + ax * L * 0.2, piv + ax * L * (0.82 if is_move else 0.9), c])
				if is_move:
					_cone_tris(tris, piv + ax * L * 0.8, ax, L * 0.22, L * 0.065, c)
				else:
					_box_tris(tris, piv + ax * L * 0.95, L * 0.06, c)
			if is_move:
				for i in 3:
					var id := "pl%d" % i
					if not _plane_visible(i, piv) or not show.call(id):
						continue
					var c: Color = col.call(id, AXIS_COLORS[i])
					c.a = 0.95 if id == hot else 0.55
					var q := _plane_quad(i, piv, L)
					tris.append([q[0], q[1], q[2], c])
					tris.append([q[0], q[2], q[3], c])
			if show.call("c"):
				var ring := _ring_points(piv, cx, cy, L * 0.1, 16)
				var c: Color = col.call("c", Color(0.95, 0.93, 0.88))
				for k in ring.size() - 1:
					lines.append([ring[k], ring[k + 1], c])
		Gizmo.ROTATE:
			var vd := _view_dir(piv)
			for i in 3:
				var id := "rot%d" % i
				if not show.call(id):
					continue
				var c: Color = col.call(id, AXIS_COLORS[i])
				var ring := _ring_points(piv, AXES[(i + 1) % 3], AXES[(i + 2) % 3], L * 0.85)
				for k in ring.size() - 1:
					# dim the half of the ring that faces away from the viewer
					var mid := (ring[k] + ring[k + 1]) * 0.5
					var cc := c
					if (mid - piv).dot(vd) < -L * 0.05 and not tf_drag:
						cc = c.darkened(0.45)
					lines.append([ring[k], ring[k + 1], cc])
			if show.call("rotv"):
				var c: Color = col.call("rotv", Color(0.95, 0.93, 0.88))
				var ring := _ring_points(piv, cx, cy, L * 1.05, 64)
				for k in ring.size() - 1:
					lines.append([ring[k], ring[k + 1], c])

	if not tris.is_empty():
		gizmo_im.surface_begin(Mesh.PRIMITIVE_TRIANGLES, gizmo_tri_mat)
		for t in tris:
			for k in 3:
				gizmo_im.surface_set_color(t[3])
				gizmo_im.surface_add_vertex(t[k])
		gizmo_im.surface_end()
	if not lines.is_empty():
		gizmo_im.surface_begin(Mesh.PRIMITIVE_TRIANGLES, gizmo_line_mat)
		for l in lines:
			_add_line(l[0], l[1], l[2], gizmo_im)
		gizmo_im.surface_end()


## While a transform is constrained, draw the locked axis (or the two axes of
## a locked plane) as long lines through the pivot.
func _draw_axis_guides() -> void:
	if tf == Tf.NONE:
		return
	var dirs := []
	if tf_axis >= 0:
		dirs.append([AXES[tf_axis], AXIS_COLORS[tf_axis]])
	elif tf_axis_vec != Vector3.ZERO:
		dirs.append([tf_axis_vec, Color(1, 1, 1, 0.85)])
	elif _plane_axis() >= 0:
		for j in 3:
			if j != _plane_axis():
				dirs.append([AXES[j], AXIS_COLORS[j]])
	var far := maxf(camera.distance, 1.0) * 60.0
	var segs := []
	for dc in dirs:
		var seg: Variant = _clip_to_view(tf_pivot - dc[0] * far, tf_pivot + dc[0] * far)
		if seg != null:
			segs.append([seg[0], seg[1], dc[1]])
	if segs.is_empty():
		return
	gizmo_im.surface_begin(Mesh.PRIMITIVE_TRIANGLES, gizmo_line_mat)
	for sg in segs:
		_add_line(sg[0], sg[1], sg[2], gizmo_im)
	gizmo_im.surface_end()


## Clips a segment to the part in front of the camera (null if fully behind).
func _clip_to_view(a: Vector3, b: Vector3) -> Variant:
	var ct := camera.get_camera_transform()
	var f := -ct.basis.z
	var n := camera.near * 2.0
	var da := (a - ct.origin).dot(f) - n
	var db := (b - ct.origin).dot(f) - n
	if da < 0.0 and db < 0.0:
		return null
	if da < 0.0:
		a = a + (b - a) * (da / (da - db))
	elif db < 0.0:
		b = b + (a - b) * (db / (db - da))
	return [a, b]


func _cone_tris(tris: Array, base: Vector3, dir: Vector3, length: float, radius: float, c: Color) -> void:
	var u := dir.cross(Vector3.UP if absf(dir.y) < 0.9 else Vector3.RIGHT).normalized()
	var v := dir.cross(u)
	var tip := base + dir * length
	var segs := 10
	for s in segs:
		var t0 := TAU * s / segs
		var t1 := TAU * (s + 1) / segs
		var p0 := base + (u * cos(t0) + v * sin(t0)) * radius
		var p1 := base + (u * cos(t1) + v * sin(t1)) * radius
		# simple fake shading: darker on one side
		var shade := 0.75 + 0.25 * cos(t0 - 0.8)
		var cc := Color(c.r * shade, c.g * shade, c.b * shade, c.a)
		tris.append([p0, p1, tip, cc])
		tris.append([p0, p1, base, c.darkened(0.3)])


func _box_tris(tris: Array, center: Vector3, h: float, c: Color) -> void:
	var cs := []
	for i in 8:
		cs.append(center + Vector3(float(i & 1) * 2.0 - 1.0, float((i >> 1) & 1) * 2.0 - 1.0, float((i >> 2) & 1) * 2.0 - 1.0) * h)
	var faces := [[1, 3, 7, 5], [0, 4, 6, 2], [2, 6, 7, 3], [0, 1, 5, 4], [4, 5, 7, 6], [0, 2, 3, 1]]
	var shades := [0.85, 0.7, 1.0, 0.55, 0.9, 0.65]
	for fi in 6:
		var f: Array = faces[fi]
		var s: float = shades[fi]
		var cc := Color(c.r * s, c.g * s, c.b * s, c.a)
		tris.append([cs[f[0]], cs[f[1]], cs[f[2]], cc])
		tris.append([cs[f[0]], cs[f[2]], cs[f[3]], cc])


func _start_gizmo_drag(id: String) -> void:
	var kind := Tf.GRAB
	var axis := Vector3.ZERO
	var plane := Vector3.ZERO
	if id.begins_with("ax"):
		axis = AXES[int(id.substr(2))]
	elif id.begins_with("pl"):
		plane = AXES[int(id.substr(2))]
	elif id.begins_with("sc"):
		kind = Tf.SCALE
		axis = AXES[int(id.substr(2))]
	elif id.begins_with("rot"):
		kind = Tf.ROTATE
		if id != "rotv":
			axis = AXES[int(id.substr(3))]
	elif id == "c":
		kind = Tf.SCALE if gizmo_mode == Gizmo.SCALE else Tf.GRAB
	_start_transform(kind, axis, true, false, plane)
	if tf != Tf.NONE:
		tf_drag = true
		tf_gizmo_id = id


func _set_gizmo_mode(m: int) -> void:
	gizmo_mode = m as Gizmo
	gizmo_hover = ""
	_update_ui()


func _draw_ui() -> void:
	_draw_merge_overlay()
	_draw_knife()
	if _strip_drag:
		var r := _side_rect(_nearest_side(get_viewport().get_mouse_position()))
		ui_root.draw_rect(r, Color(PixelTheme.ACCENT_LIGHT, 0.6))
	if box_active:
		var r := Rect2(lmb_start, get_viewport().get_mouse_position() - lmb_start).abs()
		ui_root.draw_rect(r, Color(1, 1, 1, 0.07), true)
		ui_root.draw_rect(r, Color(1, 1, 1, 0.7), false, 1.0)


# =============================================================================
# Input
# =============================================================================

func _input(event: InputEvent) -> void:
	if _strip_drag:
		if event is InputEventMouseMotion:
			tool_strip.global_position = event.position - _strip_drag_offset
			var want := _nearest_side(event.position)
			if (want in ["left", "right"]) != tool_box.vertical:
				# preview the orientation of the target border
				tool_box.vertical = want in ["left", "right"]
				tool_grip.custom_minimum_size = Vector2(18, 9) * px if tool_box.vertical else Vector2(9, 18) * px
				tool_strip.reset_size()
			ui_root.queue_redraw()
		elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and not event.pressed:
			_end_strip_drag()
		get_viewport().set_input_as_handled()
		return
	# releases & drags are tracked globally so they work across UI widgets
	if event is InputEventMouseButton and not event.pressed:
		if event.button_index == MOUSE_BUTTON_LEFT and tf != Tf.NONE and tf_drag:
			_confirm_transform()
		if event.button_index == MOUSE_BUTTON_LEFT and _painting_3d:
			_painting_3d = false
			paint_end("tex")
		if event.button_index == MOUSE_BUTTON_MIDDLE or (event.button_index == MOUSE_BUTTON_LEFT and nav_mode != ""):
			nav_mode = ""
		if event.button_index == MOUSE_BUTTON_LEFT and lmb_down:
			lmb_down = false
			if box_active:
				box_active = false
				_box_select(Rect2(lmb_start, event.position - lmb_start).abs(), event.shift_pressed, event.ctrl_pressed or event.meta_pressed)
				ui_root.queue_redraw()
			else:
				_click_select(event.position, event.shift_pressed)
	elif event is InputEventMouseMotion:
		if _painting_3d:
			_paint_3d_drag(event.position)
		if nav_mode == "orbit":
			camera.orbit(event.relative / ui_scale)
		elif nav_mode == "pan":
			camera.pan(event.relative)
		elif lmb_down:
			if not box_active and event.position.distance_to(lmb_start) > DRAG_THRESHOLD * ui_scale:
				box_active = true
			if box_active:
				ui_root.queue_redraw()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		get_viewport().gui_release_focus()
		_on_mouse_press(event)
	elif event is InputEventPanGesture:
		if event.shift_pressed:
			camera.pan(-event.delta * 6.0 * ui_scale)
		elif event.ctrl_pressed or event.meta_pressed:
			camera.zoom(1.0 + event.delta.y * 0.05)
		else:
			camera.orbit(event.delta * 6.0)
	elif event is InputEventMagnifyGesture:
		camera.zoom(1.0 / maxf(event.factor, 0.01))
	elif event is InputEventKey and event.pressed:
		_on_key(event)


func _on_mouse_press(e: InputEventMouseButton) -> void:
	if knife_active:
		if e.button_index == MOUSE_BUTTON_LEFT:
			knife_points.append(_knife_snap(e.position))
			return
		if e.button_index == MOUSE_BUTTON_RIGHT:
			if knife_points.is_empty():
				_end_knife()
			else:
				knife_points.pop_back()
			return
		if e.button_index not in [MOUSE_BUTTON_MIDDLE, MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
			return
	if lc_state != "":
		match e.button_index:
			MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN:
				if lc_state == "hover":
					lc_cuts = clampi(lc_cuts + (1 if e.button_index == MOUSE_BUTTON_WHEEL_UP else -1), 1, 32)
					_update_status()
				return
			MOUSE_BUTTON_LEFT:
				if lc_state == "hover" and not lc_ring.is_empty():
					lc_state = "slide"
					lc_slide = 0.0
					lc_start_mouse = e.position
					_update_status()
				elif lc_state == "slide":
					_apply_loop_cut(false)
				return
			MOUSE_BUTTON_RIGHT:
				if lc_state == "slide":
					_apply_loop_cut(true)  # right click: keep the cut evenly spaced
				else:
					_end_loop_cut()
				return
	if uv_view.uv_tf != "":
		if e.button_index == MOUSE_BUTTON_LEFT:
			uv_view.tf_confirm()
		elif e.button_index == MOUSE_BUTTON_RIGHT:
			uv_view.tf_cancel()
		return
	if tf != Tf.NONE:
		if e.button_index == MOUSE_BUTTON_LEFT:
			_confirm_transform()
		elif e.button_index == MOUSE_BUTTON_RIGHT:
			_cancel_transform()
		return
	match e.button_index:
		MOUSE_BUTTON_MIDDLE:
			nav_mode = "pan" if e.shift_pressed else "orbit"
		MOUSE_BUTTON_WHEEL_UP:
			camera.zoom(pow(0.9, e.factor if e.factor > 0.0 else 1.0))
		MOUSE_BUTTON_WHEEL_DOWN:
			camera.zoom(pow(1.0 / 0.9, e.factor if e.factor > 0.0 else 1.0))
		MOUSE_BUTTON_RIGHT:
			if paint_tool in PAINTING_TOOLS:
				_pick_color_3d(e.position)
		MOUSE_BUTTON_LEFT:
			if merge_mode and _merge_pick(e.position, e.shift_pressed):
				pass
			elif e.alt_pressed and paint_tool in PAINTING_TOOLS:
				_pick_color_3d(e.position)  # Option+click = eyedropper while painting
			elif e.alt_pressed:
				nav_mode = "pan" if e.shift_pressed else "orbit"
			elif paint_tool in PAINTING_TOOLS and _paint_3d_press(e.position):
				pass
			elif gizmo_hover != "":
				_start_gizmo_drag(gizmo_hover)
			else:
				lmb_down = true
				lmb_start = e.position
				box_active = false


func _on_key(e: InputEventKey) -> void:
	var k := e.keycode
	var ctrl := e.ctrl_pressed or e.meta_pressed
	if knife_active:
		match k:
			KEY_ESCAPE:
				_end_knife()
			KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
				_apply_knife()
			KEY_BACKSPACE, KEY_DELETE:
				if not knife_points.is_empty():
					knife_points.pop_back()
			KEY_K:
				_end_knife()
		return
	if lc_state != "":
		match k:
			KEY_ESCAPE:
				_end_loop_cut()
			KEY_ENTER, KEY_KP_ENTER:
				if lc_state == "slide":
					_apply_loop_cut(false)
		return
	# UV editor: modal transforms while hovered (or already running)
	if tf == Tf.NONE and not ctrl and not e.echo and uv_view.uv_tf == "":
		var cv := _hovered_canvas()
		if cv != null and k == KEY_S and not e.shift_pressed:
			# S in a 2D view = marquee selection tool (S in 3D stays scale)
			_set_paint_tool(PaintTool.NONE if paint_tool == PaintTool.MARQUEE else PaintTool.MARQUEE)
			return
		if cv != null and k in [KEY_DELETE, KEY_BACKSPACE] and cv.has_selection():
			_erase_selection(cv)
			return
		if cv == uv_view and k == KEY_H:
			_op_flip_uv(1 if e.shift_pressed else 0)
			return
	if tf == Tf.NONE and not ctrl and not e.echo:
		if uv_view.uv_tf != "" or (uv_view.is_hovered() and k in [KEY_G, KEY_R] and not e.shift_pressed):
			if uv_view.handle_key(e):
				return
	if tf != Tf.NONE:
		match k:
			KEY_ESCAPE:
				_cancel_transform()
			KEY_ENTER, KEY_KP_ENTER:
				_confirm_transform()
			KEY_X, KEY_Y, KEY_Z:
				var ax: int = {KEY_X: 0, KEY_Y: 1, KEY_Z: 2}[k]
				var as_plane := e.shift_pressed and tf == Tf.GRAB
				if (as_plane and tf_plane_n == AXES[ax]) or (not as_plane and tf_axis == ax):
					tf_axis = -1
					tf_axis_vec = Vector3.ZERO
					tf_plane_n = Vector3.ZERO
				elif as_plane:
					tf_axis = -1
					tf_axis_vec = Vector3.ZERO
					tf_plane_n = AXES[ax]
				else:
					tf_axis = ax
					tf_axis_vec = AXES[ax]
					tf_plane_n = Vector3.ZERO
		return
	if e.echo and k not in [KEY_PLUS, KEY_MINUS, KEY_EQUAL, KEY_KP_ADD, KEY_KP_SUBTRACT]:
		return
	if not ctrl and not e.alt_pressed and not e.shift_pressed:
		if k == KEY_K and mode == Mode.EDIT and tf == Tf.NONE:
			_start_knife()  # K in edit mode = knife (object mode: paint bucket)
			return
		var tool_keys := {KEY_Q: PaintTool.MARQUEE, KEY_B: PaintTool.PENCIL, KEY_C: PaintTool.STAMP, KEY_K: PaintTool.BUCKET}
		if mode == Mode.OBJECT and k in [KEY_BRACKETLEFT, KEY_BRACKETRIGHT] and paint_tool in [PaintTool.PENCIL, PaintTool.ERASER]:
			opt_size.value = brush_size + (1 if k == KEY_BRACKETRIGHT else -1)
			return
		if tool_keys.has(k):
			var t: int = tool_keys[k]
			_set_paint_tool(PaintTool.NONE if paint_tool == t else t)
			return
		if k == KEY_ESCAPE and paint_tool != PaintTool.NONE:
			_set_paint_tool(PaintTool.NONE)
			return
	if ctrl:
		if k == KEY_Z:
			if e.shift_pressed:
				_redo()
			else:
				_undo()
		elif k == KEY_Y:
			_redo()
		elif k == KEY_D:
			_deselect()
		elif k == KEY_R and mode == Mode.EDIT and tf == Tf.NONE:
			_start_loop_cut()
		elif k == KEY_J and mode == Mode.OBJECT:
			_op_join()
		elif k == KEY_M:
			_mirror_pending = true
			_flash("Mirror: press X, Y or Z")
		return
	if _mirror_pending:
		_mirror_pending = false
		if k in [KEY_X, KEY_Y, KEY_Z]:
			_op_mirror({KEY_X: 0, KEY_Y: 1, KEY_Z: 2}[k])
		return
	match k:
		KEY_TAB:
			_cycle_mode(-1 if e.shift_pressed else 1)
		KEY_W:
			_set_gizmo_mode((gizmo_mode + 1) % 4)
		KEY_G:
			_start_transform(Tf.GRAB)
		KEY_R:
			_start_transform(Tf.ROTATE)
		KEY_S:
			if e.shift_pressed:
				_op_snap_selection()
			else:
				_start_transform(Tf.SCALE)
		KEY_X, KEY_DELETE, KEY_BACKSPACE:
			_op_delete()
		KEY_A:
			if e.shift_pressed:
				add_menu_pos = get_viewport().get_mouse_position()
				add_menu.popup(Rect2i(Vector2i(add_menu_pos), Vector2i.ZERO))
			elif e.alt_pressed:
				_op_select_all(false)
			else:
				_op_select_all(true)
		KEY_D:
			if e.shift_pressed:
				_op_duplicate()
		KEY_P:
			if mode == Mode.EDIT:
				_op_separate()
		KEY_E:
			if mode == Mode.EDIT:
				_op_extrude()
			else:
				_set_paint_tool(PaintTool.NONE if paint_tool == PaintTool.ERASER else PaintTool.ERASER)
		KEY_U:
			_op_match_uvs()
		KEY_V:
			if mode == Mode.EDIT:
				_op_detach()
		KEY_F:
			_op_fill()
		KEY_M:
			_op_merge()
		KEY_Z:
			if e.alt_pressed:
				_set_xray(not xray)
		KEY_1, KEY_2, KEY_3:
			_set_sel_mode(k - KEY_1)
		KEY_PLUS, KEY_EQUAL:
			_set_grid_size(grid_size * 2.0)
		KEY_MINUS:
			_set_grid_size(grid_size * 0.5)
		KEY_KP_1:
			camera.set_view(PI if ctrl else 0.0, 0.0)
		KEY_KP_3:
			camera.set_view(-PI * 0.5 if ctrl else PI * 0.5, 0.0)
		KEY_KP_7:
			camera.set_view(0.0, PI * 0.5 if ctrl else -PI * 0.5)
		KEY_KP_5:
			camera.toggle_ortho()
		KEY_KP_PERIOD:
			_frame_selected()
		KEY_HOME:
			_frame_all()
		KEY_KP_ADD:
			camera.zoom(0.85)
		KEY_KP_SUBTRACT:
			camera.zoom(1.0 / 0.85)
		KEY_F1:
			help_panel.visible = not help_panel.visible


# =============================================================================
# Picking & selection
# =============================================================================

func _ray(pos: Vector2) -> Array:
	return [camera.project_ray_origin(pos), camera.project_ray_normal(pos)]


func _raycast_mesh(d: EditMesh, ro: Vector3, rd: Vector3) -> Dictionary:
	var best := {}
	var best_t := INF
	for fi in d.faces.size():
		var f := d.faces[fi]
		for i in range(1, f.size() - 1):
			var hit: Variant = Geometry3D.ray_intersects_triangle(ro, rd, d.verts[f[0]], d.verts[f[i]], d.verts[f[i + 1]])
			if hit != null:
				var t := ro.distance_to(hit)
				if t < best_t:
					best_t = t
					best = {"face": fi, "t": t, "point": hit}
	return best


func _raycast_objects(pos: Vector2) -> Dictionary:
	var r := _ray(pos)
	var best := {}
	for o in objects:
		var h := _raycast_mesh(o.data, r[0], r[1])
		if not h.is_empty() and (best.is_empty() or h.t < best.t):
			h["obj"] = o
			best = h
	return best


func _is_occluded(d: EditMesh, p: Vector3, ignore_face := -1) -> bool:
	if xray:
		return false
	var sp := camera.unproject_position(p)
	var ro := camera.project_ray_origin(sp)
	var to := p - ro
	var dist := to.length()
	if dist < 1e-6:
		return false
	var rd := to / dist
	var eps := maxf(dist * 1e-3, 1e-4)
	for fi in d.faces.size():
		if fi == ignore_face:
			continue
		var f := d.faces[fi]
		for i in range(1, f.size() - 1):
			var hit: Variant = Geometry3D.ray_intersects_triangle(ro, rd, d.verts[f[0]], d.verts[f[i]], d.verts[f[i + 1]])
			if hit != null and ro.distance_to(hit) < dist - eps:
				return true
	return false


## Returns the vertex indices of the element (vertex/edge/face) under the mouse.
func _pick_element(pos: Vector2) -> PackedInt32Array:
	var d := active.data
	var radius := PICK_RADIUS * ui_scale
	match sel_mode:
		SelMode.VERT:
			var cands := []
			for i in d.verts.size():
				if camera.is_position_behind(d.verts[i]):
					continue
				var dd := camera.unproject_position(d.verts[i]).distance_to(pos)
				if dd < radius:
					cands.append([dd, i])
			cands.sort_custom(func(a, b): return a[0] < b[0])
			for c in cands:
				if not _is_occluded(d, d.verts[c[1]]):
					return PackedInt32Array([c[1]])
		SelMode.EDGE:
			var cands := []
			for e in d.get_edges():
				var a := d.verts[e.x]
				var b := d.verts[e.y]
				if camera.is_position_behind(a) or camera.is_position_behind(b):
					continue
				var sa := camera.unproject_position(a)
				var sb := camera.unproject_position(b)
				var cp := Geometry2D.get_closest_point_to_segment(pos, sa, sb)
				var dd := cp.distance_to(pos)
				if dd < radius:
					var t := 0.5 if sa.distance_to(sb) < 1e-3 else sa.distance_to(cp) / sa.distance_to(sb)
					cands.append([dd, e, a.lerp(b, t)])
			cands.sort_custom(func(a, b): return a[0] < b[0])
			for c in cands:
				if not _is_occluded(d, c[2]):
					return PackedInt32Array([c[1].x, c[1].y])
		SelMode.FACE:
			var r := _ray(pos)
			var h := _raycast_mesh(d, r[0], r[1])
			if not h.is_empty():
				return d.faces[h.face].duplicate()
	return PackedInt32Array()


func _click_select(pos: Vector2, extend: bool) -> void:
	if mode == Mode.OBJECT:
		var hit := _raycast_objects(pos)
		if hit.is_empty():
			if not extend:
				selected.clear()
		else:
			var o: MeshObject = hit.obj
			if extend:
				if selected.has(o) and active == o:
					selected.erase(o)
				else:
					if not selected.has(o):
						selected.append(o)
					active = o
			else:
				_select_only(o)
	else:
		var s := active.sel_verts
		var elem := _pick_element(pos)
		if elem.is_empty():
			if not extend:
				s.clear()
		elif extend:
			var all_in := true
			for v in elem:
				if not s.has(v):
					all_in = false
			for v in elem:
				if all_in:
					s.erase(v)
				else:
					s[v] = true
		else:
			s.clear()
			for v in elem:
				s[v] = true
	_selection_changed()


func _in_rect(rect: Rect2, p: Vector3) -> bool:
	return not camera.is_position_behind(p) and rect.has_point(camera.unproject_position(p))


func _box_select(rect: Rect2, extend: bool, subtract: bool) -> void:
	if mode == Mode.OBJECT:
		if not extend and not subtract:
			selected.clear()
		for o in objects:
			var inside := false
			for v in o.data.verts:
				if _in_rect(rect, v):
					inside = true
					break
			if inside:
				if subtract:
					selected.erase(o)
				elif not selected.has(o):
					selected.append(o)
					active = o
	else:
		var d := active.data
		var s := active.sel_verts
		if not extend and not subtract:
			s.clear()
		var hits := []
		match sel_mode:
			SelMode.VERT:
				for i in d.verts.size():
					if _in_rect(rect, d.verts[i]) and not _is_occluded(d, d.verts[i]):
						hits.append(i)
			SelMode.EDGE:
				for e in d.get_edges():
					var a := d.verts[e.x]
					var b := d.verts[e.y]
					if _in_rect(rect, a) and _in_rect(rect, b) and not _is_occluded(d, (a + b) * 0.5):
						hits.append(e.x)
						hits.append(e.y)
			SelMode.FACE:
				for fi in d.faces.size():
					var c := d.face_center(fi)
					if _in_rect(rect, c) and not _is_occluded(d, c, fi):
						hits.append_array(Array(d.faces[fi]))
		for v in hits:
			if subtract:
				s.erase(v)
			else:
				s[v] = true
	_selection_changed()


## Cmd/Ctrl+D: clears the marquee of the pixel view under the mouse,
## otherwise the 3D selection.
func _deselect() -> void:
	for cv in [uv_view, source_view]:
		if cv.is_hovered() and cv.has_selection():
			cv.clear_selection()
			return
	for cv in [uv_view, source_view]:
		if cv.has_selection() and paint_tool == PaintTool.MARQUEE:
			cv.clear_selection()
			return
	_op_select_all(false)


func _select_only(o: MeshObject) -> void:
	selected.clear()
	selected.append(o)
	active = o


func _op_select_all(sel: bool) -> void:
	if mode == Mode.OBJECT:
		selected.clear()
		if sel:
			selected.assign(objects)
		if sel and active == null and not objects.is_empty():
			active = objects.back()
	elif active != null:
		active.sel_verts.clear()
		if sel:
			for i in active.data.verts.size():
				active.sel_verts[i] = true
	_selection_changed()


func _selection_changed() -> void:
	if not _uv_sel_from_uv:
		uv_corner_sel.clear()  # a 3D selection takes over again
	overlay_dirty = true
	_update_ui()


# =============================================================================
# Transforms (G / R / S)
# =============================================================================

func _snapping() -> bool:
	return snap_enabled != (Input.is_key_pressed(KEY_CTRL) or Input.is_key_pressed(KEY_META))


func _snap_vec(v: Vector3) -> Vector3:
	return (v / grid_size).round() * grid_size


func _start_transform(kind: Tf, axis_vec := Vector3.ZERO, push := true, cancel_undoes := false, plane_n := Vector3.ZERO) -> void:
	if tf != Tf.NONE:
		return
	tf_targets.clear()
	var pts := PackedVector3Array()
	if mode == Mode.EDIT:
		if active == null or active.sel_verts.is_empty():
			return
		var idx := PackedInt32Array(active.sel_verts.keys())
		var orig := PackedVector3Array()
		for i in idx:
			orig.append(active.data.verts[i])
		pts = orig
		tf_targets.append({"obj": active, "idx": idx, "orig": orig})
	else:
		if selected.is_empty():
			return
		for o in selected:
			var idx := PackedInt32Array(range(o.data.verts.size()))
			tf_targets.append({"obj": o, "idx": idx, "orig": o.data.verts.duplicate()})
			pts.append(o.data.center())
	tf_pivot = Vector3.ZERO
	for p in pts:
		tf_pivot += p
	tf_pivot /= maxf(1.0, pts.size())
	if push:
		_push_undo()
	tf = kind
	tf_drag = false
	tf_gizmo_id = ""
	tf_plane_n = plane_n
	tf_axis_vec = axis_vec.normalized()
	tf_axis = -1
	for i in 3:
		if absf(tf_axis_vec.dot(AXES[i])) > 0.9999:
			tf_axis = i
	tf_cancel_undoes = cancel_undoes
	tf_auto_faces.clear()
	if auto_uv:
		for t in tf_targets:
			var faces := _faces_touching(t.obj.data, t.idx)
			var moved := {}
			for i in t.idx:
				moved[i] = true
			var anchors := {}
			var pins := {}
			for fi in faces:
				anchors[fi] = t.obj.data.uvs[fi].duplicate()
				# corners whose vertex stays put keep their UV: the island grows at the moved edge
				var m := PackedByteArray()
				for v in t.obj.data.faces[fi]:
					m.append(0 if moved.has(v) else 1)
				pins[fi] = m
			tf_auto_faces.append([t.obj, faces, anchors, pins])
	tf_start_mouse = get_viewport().get_mouse_position()
	tf_angle = 0.0
	tf_prev_angle = _screen_angle(tf_start_mouse)
	_update_transform()


func _screen_angle(m: Vector2) -> float:
	return (m - camera.unproject_position(tf_pivot)).angle()


func _axis_param(m: Vector2) -> float:
	var r := _ray(m)
	var a := tf_axis_vec
	var pts := Geometry3D.get_closest_points_between_segments(tf_pivot - a * 1e4, tf_pivot + a * 1e4, r[0], r[0] + r[1] * 1e5)
	return (pts[0] - tf_pivot).dot(a)


## World axis index of the plane constraint normal, -1 if none.
func _plane_axis() -> int:
	for i in 3:
		if tf_plane_n != Vector3.ZERO and absf(tf_plane_n.dot(AXES[i])) > 0.9999:
			return i
	return -1


## Snaps a vertex position, leaving components the constraint does not move untouched.
func _snap_constrained(p: Vector3) -> Vector3:
	if tf_axis >= 0:
		p[tf_axis] = snappedf(p[tf_axis], grid_size)
		return p
	var s := _snap_vec(p)
	var pi_ := _plane_axis()
	if pi_ >= 0:
		s[pi_] = p[pi_]
	return s


func _grab_delta(m0: Vector2, m1: Vector2) -> Vector3:
	if tf_axis_vec == Vector3.ZERO:
		var plane := Plane(tf_plane_n if tf_plane_n != Vector3.ZERO else camera.global_basis.z, tf_pivot)
		var r0 := _ray(m0)
		var r1 := _ray(m1)
		var p0: Variant = plane.intersects_ray(r0[0], r0[1])
		var p1: Variant = plane.intersects_ray(r1[0], r1[1])
		if p0 == null or p1 == null:
			return Vector3.ZERO
		return p1 - p0
	return tf_axis_vec * (_axis_param(m1) - _axis_param(m0))


func _update_transform() -> void:
	var mouse := get_viewport().get_mouse_position()
	var snapping := _snapping()
	var edit := mode == Mode.EDIT
	var axis_txt := ""
	if tf_axis >= 0:
		axis_txt = " along " + AXIS_NAMES[tf_axis]
	elif tf_axis_vec != Vector3.ZERO:
		axis_txt = " along normal"
	elif _plane_axis() >= 0:
		axis_txt = " on %s%s plane" % [AXIS_NAMES[(_plane_axis() + 1) % 3], AXIS_NAMES[(_plane_axis() + 2) % 3]]
	match tf:
		Tf.GRAB:
			var delta := _grab_delta(tf_start_mouse, mouse)
			if snapping and not edit:
				delta = _snap_vec(delta)
				if tf_axis >= 0:
					delta = AXES[tf_axis] * delta[tf_axis]
				if _plane_axis() >= 0:
					delta[_plane_axis()] = 0.0
			for t in tf_targets:
				var verts: PackedVector3Array = t.obj.data.verts
				for k in t.idx.size():
					var p: Vector3 = t.orig[k] + delta
					if snapping and edit:
						p = _snap_constrained(p)
					verts[t.idx[k]] = p
				t.obj.data.verts = verts
			tf_info = "Grab%s   Δ %.3f  %.3f  %.3f" % [axis_txt, delta.x, delta.y, delta.z]
		Tf.ROTATE:
			var a := _screen_angle(mouse)
			tf_angle += wrapf(a - tf_prev_angle, -PI, PI)
			tf_prev_angle = a
			var cam_z := camera.global_basis.z
			var axis := tf_axis_vec if tf_axis_vec != Vector3.ZERO else cam_z
			var ang := -tf_angle * (1.0 if axis.dot(cam_z) >= 0.0 else -1.0)
			if snapping:
				ang = snappedf(ang, ROT_SNAP)
			var b := Basis(axis, ang)
			for t in tf_targets:
				var verts: PackedVector3Array = t.obj.data.verts
				for k in t.idx.size():
					var p: Vector3 = tf_pivot + b * (t.orig[k] - tf_pivot)
					if snapping and edit:
						p = _snap_vec(p)
					verts[t.idx[k]] = p
				t.obj.data.verts = verts
			tf_info = "Rotate%s   %.1f°" % [axis_txt, rad_to_deg(ang)]
		Tf.SCALE:
			var sp := camera.unproject_position(tf_pivot)
			var f := (mouse - sp).length() / maxf((tf_start_mouse - sp).length(), 1.0)
			if tf_drag and tf_axis_vec != Vector3.ZERO:
				# axis handle: project the mouse onto the handle's screen direction
				var d0 := tf_start_mouse - sp
				if d0.length() > 1.0:
					f = (mouse - sp).dot(d0.normalized()) / d0.length()
			if snapping:
				f = snappedf(f, SCALE_SNAP)
			for t in tf_targets:
				var verts: PackedVector3Array = t.obj.data.verts
				for k in t.idx.size():
					var rel: Vector3 = t.orig[k] - tf_pivot
					var p: Vector3
					if tf_axis_vec != Vector3.ZERO:
						p = tf_pivot + rel + tf_axis_vec * rel.dot(tf_axis_vec) * (f - 1.0)
					else:
						p = tf_pivot + rel * f
					if snapping and edit:
						p = _snap_constrained(p)
					verts[t.idx[k]] = p
				t.obj.data.verts = verts
			tf_info = "Scale%s   %.2f" % [axis_txt, f]
	for af in tf_auto_faces:
		_auto_fit(af[0].data, af[1], false, af[2], af[3])
	for t in tf_targets:
		t.obj.refresh(xray)
	overlay_dirty = true
	_update_status()


func _confirm_transform() -> void:
	tf = Tf.NONE
	tf_drag = false
	if not tf_auto_faces.is_empty():
		# the undo snapshot was taken without the texture: add it so growth/fill undoes too
		if not undo_stack.is_empty() and not undo_stack.back().has("tex"):
			undo_stack.back()["tex"] = palette_image.duplicate()
			undo_stack.back()["tex_colors"] = palette_colors.duplicate(true)
		for af in tf_auto_faces:
			_auto_fit(af[0].data, af[1], true, af[2], af[3])
			af[0].refresh(xray)
		tf_auto_faces.clear()
	tf_targets.clear()
	redo_stack.clear()
	_update_ui()


func _cancel_transform() -> void:
	tf = Tf.NONE
	tf_drag = false
	tf_auto_faces.clear()
	if tf_cancel_undoes:
		_restore(undo_stack.pop_back())
	else:
		for t in tf_targets:
			var verts: PackedVector3Array = t.obj.data.verts
			for k in t.idx.size():
				verts[t.idx[k]] = t.orig[k]
			t.obj.data.verts = verts
			t.obj.refresh(xray)
		undo_stack.pop_back()
	tf_targets.clear()
	overlay_dirty = true
	_update_ui()


# =============================================================================
# Operators
# =============================================================================

func _new_object(d: EditMesh, base: String) -> MeshObject:
	var o := MeshObject.new()
	o.data = d
	var n: int = _name_counter.get(base, 0)
	_name_counter[base] = n + 1
	o.name = base if n == 0 else "%s_%03d" % [base, n]
	objects_root.add_child(o)
	objects.append(o)
	o.refresh(xray)
	return o


func _remove_object(o: MeshObject) -> void:
	objects.erase(o)
	selected.erase(o)
	if active == o:
		active = null
	objects_root.remove_child(o)
	o.queue_free()


func _viewport_center() -> Vector2:
	return get_viewport().get_visible_rect().size * 0.5


func _ground_point(screen: Vector2) -> Vector3:
	var r := _ray(screen)
	var hit: Variant = Plane(Vector3.UP, 0.0).intersects_ray(r[0], r[1])
	var p: Vector3 = hit if hit != null else Vector3(camera.target.x, 0.0, camera.target.z)
	return _snap_vec(p) if snap_enabled else p


func _op_add(kind: int, screen: Vector2) -> void:
	if tf != Tf.NONE:
		return
	var half := maxf(grid_size, snappedf(1.0, grid_size)) if snap_enabled else 1.0
	var base := _ground_point(screen)
	var d: EditMesh
	if kind == 0:
		d = EditMesh.make_cube(base + Vector3(0, half, 0), half)
	else:
		d = EditMesh.make_plane(base, half)
	paint_begin("tex")
	# new islands go below the existing texture content (texture grows)
	var origin := Vector2(0, palette_image.get_height())
	if kind == 0:
		_place_islands(d, d.cube_cross_texels(grid_size, origin))
	else:
		_place_islands(d, d.pack_texels(_all_faces(d), grid_size, origin, palette_image.get_width()))
	for fi in d.faces.size():
		_fill_faces(d, [fi], _section_color(d.face_axis(fi)), true)
	_flush_paint()
	_refresh_texture_palette()
	if mode == Mode.EDIT and active != null:
		var new_idx := active.data.append_mesh(d)
		active.sel_verts.clear()
		for i in new_idx:
			active.sel_verts[i] = true
		active.refresh(xray)
	else:
		var o := _new_object(d, "Cube" if kind == 0 else "Plane")
		_select_only(o)
	_selection_changed()


func _op_delete() -> void:
	if mode == Mode.OBJECT:
		if selected.is_empty():
			return
		_push_undo()
		for o in selected.duplicate():
			_remove_object(o)
	else:
		var d := active.data
		var s := active.sel_verts
		if s.is_empty():
			return
		_push_undo()
		match sel_mode:
			SelMode.VERT:
				d.delete_verts(s)
			SelMode.EDGE:
				d.delete_edges(d.selected_edges(s))
			SelMode.FACE:
				d.delete_faces(d.selected_faces(s))
		s.clear()
		active.refresh(xray)
	_selection_changed()


func _op_duplicate() -> void:
	if mode == Mode.OBJECT:
		if selected.is_empty():
			return
		_push_undo()
		var copies: Array[MeshObject] = []
		for o in selected:
			copies.append(_new_object(o.data.copy(), String(o.name).get_slice("_", 0)))
		selected = copies
		active = copies.back()
	else:
		var d := active.data
		var sf := d.selected_faces(active.sel_verts)
		if sf.is_empty():
			_flash("Duplicate needs selected faces")
			return
		_push_undo()
		var new_idx := d.duplicate_faces(sf)
		active.sel_verts.clear()
		for i in new_idx:
			active.sel_verts[i] = true
		active.refresh(xray)
	_selection_changed()
	_start_transform(Tf.GRAB, Vector3.ZERO, false, true)


func _op_extrude() -> void:
	if mode != Mode.EDIT or active == null:
		return
	var d := active.data
	var s := active.sel_verts
	var sf := d.selected_faces(s)
	var axis := Vector3.ZERO
	var new_idx: PackedInt32Array
	if not sf.is_empty():
		for fi in sf:
			axis += d.face_normal(fi)
		_push_undo()
		new_idx = d.extrude_faces(sf)
	else:
		var se := d.selected_edges(s)
		if se.is_empty():
			_flash("Extrude needs selected faces or edges")
			return
		_push_undo()
		new_idx = d.extrude_edges(se)
	s.clear()
	for i in new_idx:
		s[i] = true
	active.refresh(xray)
	_selection_changed()
	if axis.length() < 1e-4:
		axis = Vector3.ZERO
	_start_transform(Tf.GRAB, axis, false, true)


func _op_fill() -> void:
	if mode != Mode.EDIT or active == null:
		return
	var ids := active.sel_verts.keys()
	if ids.size() < 3:
		_flash("Fill needs at least 3 selected vertices")
		return
	_push_undo()
	if not active.data.add_face(ids, camera.global_position, _palette_uv(palette_sel)):
		undo_stack.pop_back()
		_flash("Vertices are collinear")
		return
	active.refresh(xray)
	_auto_uv_after_op(active)
	_selection_changed()


func _op_merge() -> void:
	if mode != Mode.EDIT or active == null:
		return
	var ids := active.sel_verts.keys()
	if ids.size() < 2:
		return
	var c := Vector3.ZERO
	for i in ids:
		c += active.data.verts[i]
	c /= ids.size()
	if snap_enabled:
		c = _snap_vec(c)
	_push_undo()
	var keep := active.data.merge_verts(ids, c)
	active.sel_verts.clear()
	if keep >= 0:
		active.sel_verts[keep] = true
	active.refresh(xray)
	_auto_uv_after_op(active)
	_selection_changed()


func _op_snap_selection() -> void:
	var targets := []
	if mode == Mode.EDIT and active != null:
		targets.append([active, active.sel_verts.keys()])
	else:
		for o in selected:
			targets.append([o, range(o.data.verts.size())])
	if targets.is_empty():
		return
	_push_undo()
	for t in targets:
		var o: MeshObject = t[0]
		var verts := o.data.verts
		for i in t[1]:
			verts[i] = _snap_vec(verts[i])
		o.data.verts = verts
		o.refresh(xray)
		_auto_uv_after_op(o)
	overlay_dirty = true
	_flash("Snapped to grid")


func _toggle_mode() -> void:
	if tf != Tf.NONE:
		return
	if mode == Mode.OBJECT:
		if active == null and not selected.is_empty():
			active = selected.back()
		if active == null:
			_flash("Select an object first")
			return
		if not selected.has(active):
			selected.append(active)
		mode = Mode.EDIT
		if paint_tool in PAINTING_TOOLS:
			_set_paint_tool(PaintTool.NONE)
	else:
		mode = Mode.OBJECT
		if merge_mode:
			merge_mode = false
			merge_panel.visible = false
	_selection_changed()


## Tab cycle: Object -> Vertex -> Edge -> Face -> Object (Shift+Tab reverses).
func _cycle_mode(dir: int) -> void:
	if tf != Tf.NONE:
		return
	var steps := 4  # 0 = object, 1..3 = vertex/edge/face
	var cur := 0 if mode == Mode.OBJECT else int(sel_mode) + 1
	var nxt := posmod(cur + dir, steps)
	if nxt == 0:
		if mode == Mode.EDIT:
			_toggle_mode()
		return
	sel_mode = (nxt - 1) as SelMode
	if mode == Mode.OBJECT:
		_toggle_mode()  # enters edit mode (needs an active object)
	_selection_changed()


func _set_sel_mode(m: int) -> void:
	if mode != Mode.EDIT:
		return
	sel_mode = m as SelMode
	_selection_changed()


func _set_xray(on: bool) -> void:
	xray = on
	xray_check.set_pressed_no_signal(on)
	_refresh_all()


func _set_grid_size(v: float) -> void:
	_change_grid(clampf(v, 0.01, 100.0))
	grid_spin.set_value_no_signal(grid_size)


func _on_grid_spin(v: float) -> void:
	_change_grid(v)
	grid_spin.get_line_edit().release_focus()


## One grid cell = one texel for unwrap/match. UVs are never changed
## automatically; the UV shadow shows the mismatch and U fixes it.
func _change_grid(v: float) -> void:
	if tf != Tf.NONE:
		return
	grid_size = v
	_update_ui()


func _frame_selected() -> void:
	var pts := PackedVector3Array()
	if mode == Mode.EDIT and active != null:
		for i in active.sel_verts:
			pts.append(active.data.verts[i])
		if pts.is_empty():
			pts = active.data.verts
	else:
		for o in (selected if not selected.is_empty() else objects):
			pts.append_array(o.data.verts)
	_frame_points(pts)


func _frame_all() -> void:
	var pts := PackedVector3Array()
	for o in objects:
		pts.append_array(o.data.verts)
	_frame_points(pts)


func _frame_points(pts: PackedVector3Array) -> void:
	if pts.is_empty():
		camera.frame(Vector3.ZERO, 3.0)
		return
	var box := AABB(pts[0], Vector3.ZERO)
	for p in pts:
		box = box.expand(p)
	camera.frame(box.get_center(), box.size.length() * 0.5)


func _refresh_all() -> void:
	for o in objects:
		o.refresh(xray)
	overlay_dirty = true


func _export_obj(path: String) -> void:
	var base := path.get_basename()
	var stem := base.get_file()
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		_flash("Export failed: %s" % error_string(FileAccess.get_open_error()))
		return
	f.store_line("# PixelPoly3D export")
	f.store_line("mtllib %s.mtl" % stem)
	var v_off := 1
	var vt_off := 1
	for o in objects:
		f.store_line("o %s" % o.name)
		f.store_line("usemtl palette")
		for v in o.data.verts:
			f.store_line("v %.6f %.6f %.6f" % [v.x, v.y, v.z])
		for u in o.data.uvs:
			for uv in u:
				f.store_line("vt %.6f %.6f" % [uv.x, 1.0 - uv.y])
		for fi in o.data.faces.size():
			var face := o.data.faces[fi]
			var parts := PackedStringArray()
			for k in face.size():
				parts.append("%d/%d" % [face[k] + v_off, vt_off + k])
			vt_off += face.size()
			f.store_line("f " + " ".join(parts))
		v_off += o.data.verts.size()
	f.close()
	var m := FileAccess.open(base + ".mtl", FileAccess.WRITE)
	if m != null:
		m.store_line("newmtl palette")
		m.store_line("Kd 1.000 1.000 1.000")
		m.store_line("map_Kd %s_palette.png" % stem)
		m.close()
	palette_image.save_png(base + "_palette.png")
	_flash("Exported " + path + " (+ .mtl, _palette.png)")


# =============================================================================
# Right dock: palette + UV editor
# =============================================================================

func _build_dock() -> Control:
	var dock := VBoxContainer.new()
	dock.custom_minimum_size.x = 200 * px
	dock.add_theme_constant_override("separation", 2 * px)

	# --- tool options (shown for the active paint tool)
	var top_opts := PanelContainer.new()
	dock.add_child(top_opts)
	tool_opts = HBoxContainer.new()
	top_opts.add_child(tool_opts)
	var ot := Label.new()
	ot.name = "Title"
	tool_opts.add_child(ot)
	opt_size = SpinBox.new()
	opt_size.min_value = 1
	opt_size.max_value = 32
	opt_size.value = brush_size
	opt_size.prefix = "Size"
	opt_size.value_changed.connect(func(v: float):
		brush_size = int(v)
		opt_size.get_line_edit().release_focus())
	tool_opts.add_child(opt_size)
	opt_shape = OptionButton.new()
	opt_shape.focus_mode = Control.FOCUS_NONE
	opt_shape.add_item("Square", 0)
	opt_shape.add_item("Circle", 1)
	opt_shape.item_selected.connect(func(i: int): brush_shape = i)
	tool_opts.add_child(opt_shape)
	opt_contig = CheckBox.new()
	opt_contig.text = "Contiguous"
	opt_contig.focus_mode = Control.FOCUS_NONE
	opt_contig.button_pressed = bucket_contiguous
	opt_contig.toggled.connect(func(on: bool): bucket_contiguous = on)
	tool_opts.add_child(opt_contig)

	# resizable stack: palette | uv | source (drag the dividers)
	var vs1 := VSplitContainer.new()
	vs1.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vs1.add_theme_constant_override("separation", 3 * px)
	dock.add_child(vs1)

	# --- palette (tabs)
	var pal := PanelContainer.new()
	vs1.add_child(pal)
	var pv := VBoxContainer.new()
	pv.add_theme_constant_override("separation", 2 * px)
	pal.add_child(pv)
	var ph := HBoxContainer.new()
	pv.add_child(ph)
	palette_tabbar = TabBar.new()
	palette_tabbar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	palette_tabbar.clip_tabs = true
	palette_tabbar.tab_close_display_policy = TabBar.CLOSE_BUTTON_SHOW_ACTIVE_ONLY
	palette_tabbar.focus_mode = Control.FOCUS_NONE
	palette_tabbar.tab_changed.connect(func(t: int):
		palette_tab = t
		_rebuild_swatches())
	palette_tabbar.tab_close_pressed.connect(_close_palette_tab)
	ph.add_child(palette_tabbar)
	_btn(ph, "+PNG", func(): _ask_file(false, "*.png ; PNG image", "", _new_palette_from_png))
	_btn(ph, "Save", func(): _ask_file(true, "*.png ; PNG image", "palette.png", _save_palette_png))
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size.y = 2 * 13 * px
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	pv.add_child(scroll)
	swatch_grid = GridContainer.new()
	swatch_grid.columns = 8
	swatch_grid.add_theme_constant_override("h_separation", px)
	swatch_grid.add_theme_constant_override("v_separation", px)
	scroll.add_child(swatch_grid)
	var ph2 := Label.new()
	ph2.text = "click: paint · shift: apply to faces · RMB: edit"
	ph2.clip_text = true
	ph2.add_theme_color_override("font_color", PixelTheme.TEXT_DIM)
	pv.add_child(ph2)

	source_split = VSplitContainer.new()
	source_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	source_split.add_theme_constant_override("separation", 3 * px)
	vs1.add_child(source_split)
	vs1.split_offset = 0

	# --- uv editor (object texture)
	var uvp := PanelContainer.new()
	uvp.size_flags_vertical = Control.SIZE_EXPAND_FILL
	uvp.custom_minimum_size.y = 40 * px
	source_split.add_child(uvp)
	var uvb := VBoxContainer.new()
	uvb.add_theme_constant_override("separation", 2 * px)
	uvp.add_child(uvb)
	var uh := HFlowContainer.new()
	uvb.add_child(uh)
	var ut := Label.new()
	ut.text = "UV / TEXTURE"
	uh.add_child(ut)
	_btn(uh, "Load", func(): _ask_file(false, "*.png ; PNG image", "", _import_palette_png))
	_btn(uh, "Save", func(): _ask_file(true, "*.png ; PNG image", "texture.png", func(path: String):
		palette_image.save_png(path)
		_flash("Saved " + path)))
	_btn(uh, "Reset", func(): _reset_palette(true))
	auto_uv_check = CheckBox.new()
	auto_uv_check.text = "Auto UV"
	auto_uv_check.focus_mode = Control.FOCUS_NONE
	auto_uv_check.tooltip_text = "Refit UVs automatically when vertices change"
	auto_uv_check.toggled.connect(_set_auto_uv)
	uh.add_child(auto_uv_check)
	auto_detach_check = CheckBox.new()
	auto_detach_check.text = "Auto detach"
	auto_detach_check.focus_mode = Control.FOCUS_NONE
	auto_detach_check.tooltip_text = "When a refitted island would overlap other faces, move it to its own copy (texture grows)"
	auto_detach_check.toggled.connect(func(on: bool):
		auto_detach = on
		var cfg := ConfigFile.new()
		cfg.load(CONFIG_PATH)
		cfg.set_value("ui", "auto_detach", on)
		cfg.save(CONFIG_PATH))
	uh.add_child(auto_detach_check)
	_btn(uh, "Match U", _op_match_uvs)
	_btn(uh, "Unwrap", _op_unwrap)
	_btn(uh, "Detach V", _op_detach)
	_btn(uh, "-> Mesh", func(): _mesh_from_selection(uv_view))
	_btn(uh, "Trim", _op_trim_texture)
	var cbtn := _btn(uh, "Compact", _op_compact_texture)
	cbtn.tooltip_text = "Pack the texture as tightly as possible (pieces may move / rotate); every face keeps exactly its pixels"
	_btn(uh, "Flip H", func(): _op_flip_uv(0))
	_btn(uh, "Flip V", func(): _op_flip_uv(1))
	_btn(uh, "Fit", func(): uv_view.fit())
	uv_view = UVView.new()
	uv_view.ed = self
	uv_view.target = "tex"
	uv_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	uvb.add_child(uv_view)
	uv_info = Label.new()
	uv_info.text = "1 grid cell = 1 px · shadow = fitted (U)"
	uv_info.clip_text = true
	uvb.add_child(uv_info)
	uv_view.info_label = uv_info

	# --- source / reference texture
	var srp := PanelContainer.new()
	source_panel = srp
	source_split.add_child(srp)
	var srb := VBoxContainer.new()
	srb.add_theme_constant_override("separation", 2 * px)
	srp.add_child(srb)
	var sh := HFlowContainer.new()
	srb.add_child(sh)
	var st := Label.new()
	st.text = "SOURCE"
	sh.add_child(st)
	_btn(sh, "Load", func(): _ask_file(false, "*.png ; PNG image", "", _load_source_png))
	_btn(sh, "Save", func():
		if source_image == null:
			return
		_ask_file(true, "*.png ; PNG image", "source.png", func(path: String):
			source_image.save_png(path)
			_flash("Saved " + path)))
	_btn(sh, "-> Palette", _palette_from_source)
	_btn(sh, "-> Mesh", func(): _mesh_from_selection(source_view))
	_btn(sh, "Fit", func(): source_view.fit())
	source_view = PixelCanvas.new()
	source_view.ed = self
	source_view.target = "src"
	source_view.empty_hint = "Load a source PNG"
	source_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	srb.add_child(source_view)
	source_info = Label.new()
	source_info.text = "Q select · C stamp · B pencil · RMB pick"
	source_info.clip_text = true
	srb.add_child(source_info)
	source_view.info_label = source_info
	_set_source_collapsed(true)
	return dock


## Vertical icon tool strip (left edge of the viewport).
## Icon tool strip floating over the 3D view. Drag the dotted grip to dock it
## to any border of the viewport (left/right = vertical, top/bottom = horizontal).
func _build_tool_strip() -> Control:
	tool_strip = PanelContainer.new()
	tool_box = BoxContainer.new()
	tool_box.add_theme_constant_override("separation", px)
	tool_strip.add_child(tool_box)
	var ggroup := ButtonGroup.new()
	var gtips := ["Select (W cycles)", "Move", "Rotate", "Scale"]
	var gicons := ["select", "move", "rotate", "scale"]
	for i in 4:
		var b := _icon_btn(tool_box, gicons[i], gtips[i])
		b.button_group = ggroup
		b.pressed.connect(_set_gizmo_mode.bind(i))
		gizmo_btns.append(b)
	tool_seps.append(_strip_sep())
	var tgroup := ButtonGroup.new()
	tgroup.allow_unpress = true
	var ticons := ["marquee", "pencil", "eraser", "bucket", "stamp"]
	var ttips := ["Marquee select (Q)", "Pencil (B)", "Eraser (E in object mode)", "Paint bucket (K)", "Clone stamp (C)"]
	for i in 5:
		var b := _icon_btn(tool_box, ticons[i], ttips[i])
		b.button_group = tgroup
		var tool: int = TOOL_STRIP[i]
		b.toggled.connect(func(on: bool):
			if on:
				_set_paint_tool(tool, false)
			elif paint_tool == tool:
				_set_paint_tool(PaintTool.NONE, false))
		tool_btns.append(b)
	tool_seps.append(_strip_sep())
	brush_swatch = Panel.new()
	brush_swatch.custom_minimum_size = Vector2(18, 18) * px
	brush_swatch.tooltip_text = "Brush color (RMB with a tool = pick)"
	tool_box.add_child(brush_swatch)
	_style_brush_swatch()
	tool_seps.append(_strip_sep())

	# dotted grip: drag to re-dock
	tool_grip = Control.new()
	tool_grip.mouse_default_cursor_shape = Control.CURSOR_MOVE
	tool_grip.tooltip_text = "Drag to dock the toolbar to another border"
	tool_grip.draw.connect(func():
		var sz := tool_grip.size
		var dot := float(px)
		var step := 3.0 * px
		var cols := int(sz.x / step)
		var rows := int(sz.y / step)
		var off := (sz - Vector2(cols, rows) * step) * 0.5 + Vector2(dot, dot)
		for y in rows:
			for x in cols:
				tool_grip.draw_rect(Rect2(off + Vector2(x, y) * step, Vector2(dot, dot)), PixelTheme.TEXT_DIM))
	tool_grip.gui_input.connect(func(ev: InputEvent):
		if ev is InputEventMouseButton and ev.button_index == MOUSE_BUTTON_LEFT and ev.pressed:
			_strip_drag = true
			_strip_drag_offset = get_viewport().get_mouse_position() - tool_strip.global_position
			tool_grip.accept_event())
	tool_box.add_child(tool_grip)
	return tool_strip


func _strip_sep() -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(2, 2) * px
	tool_box.add_child(c)
	return c


func _layout_tool_strip() -> void:
	if tool_strip == null or viewport_area == null:
		return
	var vertical := strip_side in ["left", "right"]
	tool_box.vertical = vertical
	tool_grip.custom_minimum_size = Vector2(18, 9) * px if vertical else Vector2(9, 18) * px
	tool_grip.queue_redraw()
	tool_strip.reset_size()
	if _strip_drag:
		return
	var area := viewport_area.get_global_rect()
	var m := 3.0 * px
	var sz := tool_strip.get_combined_minimum_size()
	var pos := area.position + Vector2(m, m)
	match strip_side:
		"right":
			pos.x = area.end.x - sz.x - m
		"bottom":
			pos.y = area.end.y - sz.y - m
	tool_strip.global_position = pos


## Border of the viewport nearest to a screen point.
func _nearest_side(p: Vector2) -> String:
	var a := viewport_area.get_global_rect()
	var d := {"left": p.x - a.position.x, "right": a.end.x - p.x, "top": p.y - a.position.y, "bottom": a.end.y - p.y}
	var best := "right"
	for k in d:
		if d[k] < d[best]:
			best = k
	return best


func _side_rect(side: String) -> Rect2:
	var a := viewport_area.get_global_rect()
	var t := 6.0 * px
	match side:
		"left":
			return Rect2(a.position, Vector2(t, a.size.y))
		"right":
			return Rect2(Vector2(a.end.x - t, a.position.y), Vector2(t, a.size.y))
		"top":
			return Rect2(a.position, Vector2(a.size.x, t))
	return Rect2(Vector2(a.position.x, a.end.y - t), Vector2(a.size.x, t))


func _end_strip_drag() -> void:
	_strip_drag = false
	strip_side = _nearest_side(get_viewport().get_mouse_position())
	var cfg := ConfigFile.new()
	cfg.load(CONFIG_PATH)
	cfg.set_value("ui", "tool_strip", strip_side)
	cfg.save(CONFIG_PATH)
	_layout_tool_strip()
	ui_root.queue_redraw()


func _icon_btn(parent: Control, icon_name: String, tip: String) -> Button:
	var b := Button.new()
	var col := PixelTheme.icon(icon_name, px)
	var img := col.get_image()
	for y in img.get_height():
		for x in img.get_width():
			var c := img.get_pixel(x, y)
			if c.a > 0.0:
				var l := c.get_luminance() * 0.75 + 0.25
				img.set_pixel(x, y, Color(l, l, l, c.a))
	tool_icons[b] = [col, ImageTexture.create_from_image(img)]
	b.icon = tool_icons[b][1]
	b.tooltip_text = tip
	b.toggle_mode = true
	b.focus_mode = Control.FOCUS_NONE
	b.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	b.custom_minimum_size = Vector2(18, 18) * px
	b.toggled.connect(func(_on: bool): _refresh_tool_icons())
	parent.add_child(b)
	return b


## Active tool = colored icon, inactive = black & white; no tinted backdrop.
func _refresh_tool_icons() -> void:
	for b in tool_icons:
		if is_instance_valid(b):
			b.icon = tool_icons[b][0] if b.button_pressed else tool_icons[b][1]


# --- separate / join / mirror -----------------------------------------------------

## P: the selected faces become a new object (removed from the active one).
## Switches to object mode with the new part selected, ready to transform.
func _op_separate() -> void:
	if mode != Mode.EDIT or active == null or tf != Tf.NONE:
		return
	var d := active.data
	var sf := d.selected_faces(active.sel_verts)
	if sf.is_empty():
		_flash("Separate: select faces first")
		return
	if sf.size() == d.faces.size():
		_flash("Separate: that's the whole object already")
		return
	_push_undo()
	var nd := EditMesh.new()
	var remap := {}
	for fi in sf:
		var nf := PackedInt32Array()
		for v in d.faces[fi]:
			if not remap.has(v):
				remap[v] = nd.verts.size()
				nd.verts.append(d.verts[v])
			nf.append(remap[v])
		nd.add_face_raw(nf, d.uvs[fi].duplicate())
	d.delete_faces(sf)
	active.sel_verts.clear()
	active.refresh(xray)
	var o := _new_object(nd, String(active.name).get_slice("_", 0) + "Part")
	_toggle_mode()
	_select_only(o)
	_selection_changed()
	_flash("Separated %d face(s) into %s" % [sf.size(), o.name])


## Ctrl+J: merges the selected objects into the active one.
func _op_join() -> void:
	if mode != Mode.OBJECT or tf != Tf.NONE or active == null:
		return
	if selected.size() < 2:
		_flash("Join: select two or more objects (Shift+click), the active one receives the rest")
		return
	_push_undo()
	var target := active
	var n := 0
	for o in selected.duplicate():
		if o == target:
			continue
		target.data.append_mesh(o.data)
		_remove_object(o)
		n += 1
	_select_only(target)
	target.refresh(xray)
	_selection_changed()
	_update_merge_clusters()
	var doubles := merge_clusters.size()
	_flash("Joined %d object(s) into %s%s" % [n, target.name,
		(" · %d overlapping spot(s): click 'Doubles' to merge the seam" % doubles) if doubles > 0 else ""])


## Ctrl+M then X/Y/Z: mirror across the world plane through the origin
## (object mode: selected objects, edit mode: selection). Mirrored faces are
## reversed so their normals keep pointing outwards.
func _op_mirror(axis: int) -> void:
	if tf != Tf.NONE:
		return
	var targets := []  # [obj, verts set, faces to flip]
	if mode == Mode.EDIT and active != null:
		if active.sel_verts.is_empty():
			_flash("Mirror: select something first")
			return
		targets.append([active, active.sel_verts.keys(), active.data.selected_faces(active.sel_verts)])
	else:
		for o in selected:
			targets.append([o, range(o.data.verts.size()), range(o.data.faces.size())])
	if targets.is_empty():
		_flash("Mirror: select objects first")
		return
	_push_undo()
	for t in targets:
		var d: EditMesh = t[0].data
		var verts := d.verts
		for i in t[1]:
			var p := verts[i]
			p[axis] = -p[axis]
			verts[i] = p
		d.verts = verts
		for fi in t[2]:
			var f := d.faces[fi].duplicate()
			var u := d.uvs[fi].duplicate()
			f.reverse()
			u.reverse()
			d.faces[fi] = f
			d.uvs[fi] = u
		t[0].refresh(xray)
	overlay_dirty = true
	_update_merge_clusters()
	_flash("Mirrored across %s = 0" % AXIS_NAMES[axis])


# --- knife ---------------------------------------------------------------------

func _start_knife() -> void:
	if active == null:
		return
	_set_paint_tool(PaintTool.NONE)
	knife_active = true
	knife_points.clear()
	# with faces selected, the knife only sees (and cuts) those faces
	knife_focus.clear()
	for fi in active.data.selected_faces(active.sel_verts):
		knife_focus[fi] = true
	_update_status()


func _end_knife() -> void:
	knife_active = false
	knife_points.clear()
	_knife_preview.clear()
	ui_root.queue_redraw()
	_update_status()


## Knife point under the mouse: snaps to a vertex, then an edge, then the
## surface; in empty space it lies on the view plane through the object center.
func _knife_snap(pos: Vector2) -> Dictionary:
	var d := active.data
	var r := 12.0 * ui_scale
	var best_v := -1
	var bd := r
	for i in _knife_verts():
		if camera.is_position_behind(d.verts[i]):
			continue
		var dist := camera.unproject_position(d.verts[i]).distance_to(pos)
		if dist < bd and not _knife_occluded(d.verts[i]):
			bd = dist
			best_v = i
	if best_v >= 0:
		return {"pos": d.verts[best_v], "vert": best_v, "edge": Vector2i(-1, -1), "t": 0.0}
	var e := _knife_edge_under(pos)
	if e.x >= 0 and camera.unproject_position(d.verts[e.x]).distance_to(pos) > 0.0:
		var ray := _ray(pos)
		var cps := Geometry3D.get_closest_points_between_segments(d.verts[e.x], d.verts[e.y], ray[0], ray[0] + ray[1] * 1e4)
		var length := d.verts[e.x].distance_to(d.verts[e.y])
		var t := clampf(d.verts[e.x].distance_to(cps[0]) / maxf(length, 1e-6), 0.0, 1.0)
		t = _snap_on_edge(d.verts[e.x], d.verts[e.y], t)
		var p: Vector3 = d.verts[e.x].lerp(d.verts[e.y], t)
		if t <= 0.001:
			return {"pos": p, "vert": e.x, "edge": Vector2i(-1, -1), "t": 0.0}
		if t >= 0.999:
			return {"pos": p, "vert": e.y, "edge": Vector2i(-1, -1), "t": 0.0}
		return {"pos": p, "vert": -1, "edge": e, "t": t}
	var ray := _ray(pos)
	var h := _knife_raycast(ray[0], ray[1])
	if not h.is_empty():
		return {"pos": _snap_on_face(d, h.face, h.point), "vert": -1, "edge": Vector2i(-1, -1), "t": 0.0}
	var plane := Plane(camera.global_basis.z, d.center())
	var hit: Variant = plane.intersects_ray(ray[0], ray[1])
	var free: Vector3 = hit if hit != null else d.center()
	if _snapping():
		free = _snap_vec(free)
	return {"pos": free, "vert": -1, "edge": Vector2i(-1, -1), "t": 0.0}


## Snaps a parameter on the edge a->b to the nearest spot where the edge
## crosses a grid line (for grid-aligned edges: the grid points on the edge).
func _snap_on_edge(a: Vector3, b: Vector3, t: float) -> float:
	if not _snapping():
		return t
	var best := t
	var bd := INF
	var dlt := b - a
	for ax in 3:
		if absf(dlt[ax]) < 1e-6:
			continue
		var lo := minf(a[ax], b[ax])
		var hi := maxf(a[ax], b[ax])
		var k := ceili(lo / grid_size - 1e-6)
		while k * grid_size <= hi + 1e-6:
			var tc := (k * grid_size - a[ax]) / dlt[ax]
			if tc >= -1e-6 and tc <= 1.0 + 1e-6 and absf(tc - t) < bd:
				bd = absf(tc - t)
				best = clampf(tc, 0.0, 1.0)
			k += 1
	return best


## Snaps a point on a face to the grid within the face's plane: the two
## coordinates across the face snap, the third follows from the plane.
func _snap_on_face(d: EditMesh, fi: int, p: Vector3) -> Vector3:
	if not _snapping():
		return p
	var n := d.face_normal(fi)
	var a := 0
	for i in 3:
		if absf(n[i]) > absf(n[a]):
			a = i
	var q := _snap_vec(p)
	var p0 := d.verts[d.faces[fi][0]]
	var rest := 0.0
	for i in 3:
		if i != a:
			rest += n[i] * (q[i] - p0[i])
	q[a] = p0[a] - rest / n[a]
	return q


## Faces the knife works on: the selection captured at start, else all.
func _knife_faces() -> Array:
	if not knife_focus.is_empty():
		return knife_focus.keys()
	return range(active.data.faces.size())


func _knife_verts() -> Array:
	if knife_focus.is_empty():
		return range(active.data.verts.size())
	var vs := {}
	for fi in knife_focus:
		for v in active.data.faces[fi]:
			vs[v] = true
	return vs.keys()


func _knife_edges() -> Array:
	if knife_focus.is_empty():
		return active.data.get_edges()
	var es := {}
	for fi in knife_focus:
		var f := active.data.faces[fi]
		for k in f.size():
			es[EditMesh.edge_key(f[k], f[(k + 1) % f.size()])] = true
	return es.keys()


## Hidden behind one of the knife's faces? Other faces are ignored while
## a selection is focused, so cuts reach faces behind / inside other geometry.
func _knife_occluded(p: Vector3) -> bool:
	if xray:
		return false
	if knife_focus.is_empty():
		return _is_occluded(active.data, p)
	var d := active.data
	var sp := camera.unproject_position(p)
	var ro := camera.project_ray_origin(sp)
	var dist := (p - ro).length()
	if dist < 1e-6:
		return false
	var rd := (p - ro) / dist
	var eps := maxf(dist * 1e-3, 1e-4)
	for fi in knife_focus:
		var f := d.faces[fi]
		for i in range(1, f.size() - 1):
			var hit: Variant = Geometry3D.ray_intersects_triangle(ro, rd, d.verts[f[0]], d.verts[f[i]], d.verts[f[i + 1]])
			if hit != null and ro.distance_to(hit) < dist - eps:
				return true
	return false


func _knife_raycast(ro: Vector3, rd: Vector3) -> Dictionary:
	var d := active.data
	var best := {}
	var best_t := INF
	for fi in _knife_faces():
		var f := d.faces[fi]
		for i in range(1, f.size() - 1):
			var hit: Variant = Geometry3D.ray_intersects_triangle(ro, rd, d.verts[f[0]], d.verts[f[i]], d.verts[f[i + 1]])
			if hit != null and ro.distance_to(hit) < best_t:
				best_t = ro.distance_to(hit)
				best = {"face": fi, "point": hit}
	return best


func _knife_edge_under(pos: Vector2) -> Vector2i:
	var d := active.data
	var best := Vector2i(-1, -1)
	var bd := 14.0 * ui_scale
	for e in _knife_edges():
		var a := d.verts[e.x]
		var b := d.verts[e.y]
		if camera.is_position_behind(a) or camera.is_position_behind(b):
			continue
		var dist := Geometry2D.get_closest_point_to_segment(pos, camera.unproject_position(a), camera.unproject_position(b)).distance_to(pos)
		if dist < bd and not _knife_occluded(a.lerp(b, 0.5)):
			bd = dist
			best = e
	return best


## Intersections of the knife polyline (screen space) with the visible edges.
## Returns [edge_hits, vert_hits, 3D positions for the preview].
func _knife_hits(pts: Array) -> Array:
	var d := active.data
	var edge_hits := {}
	var vert_hits := {}
	var preview := []
	var add_edge_hit := func(key: Vector2i, t: float, order: float) -> void:
		if not edge_hits.has(key):
			edge_hits[key] = []
		for h in edge_hits[key]:
			if absf(h[0] - t) < 0.01:
				return
		edge_hits[key].append([t, order])
		preview.append(d.verts[key.x].lerp(d.verts[key.y], t))
	for i in pts.size():
		var kp: Dictionary = pts[i]
		if kp.vert >= 0 and not vert_hits.has(kp.vert):
			vert_hits[kp.vert] = float(i)
			preview.append(d.verts[kp.vert])
		elif kp.edge.x >= 0:
			add_edge_hit.call(kp.edge, kp.t, float(i))
	for i in range(pts.size() - 1):
		var pa: Vector3 = pts[i].pos
		var pb: Vector3 = pts[i + 1].pos
		if camera.is_position_behind(pa) or camera.is_position_behind(pb):
			continue
		var sa := camera.unproject_position(pa)
		var sb := camera.unproject_position(pb)
		var seg_len := maxf(sa.distance_to(sb), 1e-3)
		for e in _knife_edges():
			var v1 := d.verts[e.x]
			var v2 := d.verts[e.y]
			if camera.is_position_behind(v1) or camera.is_position_behind(v2):
				continue
			var x: Variant = Geometry2D.segment_intersects_segment(sa, sb, camera.unproject_position(v1), camera.unproject_position(v2))
			if x == null:
				continue
			var xs: Vector2 = x
			if xs.distance_to(sa) < 1.5 or xs.distance_to(sb) < 1.5:
				continue  # the knife point itself (handled as a snapped hit)
			var ray := _ray(xs)
			var cps := Geometry3D.get_closest_points_between_segments(v1, v2, ray[0], ray[0] + ray[1] * 1e4)
			var p: Vector3 = cps[0]
			if _knife_occluded(p):
				continue
			var t := _snap_on_edge(v1, v2, v1.distance_to(p) / maxf(v1.distance_to(v2), 1e-6))
			var order := i + sa.distance_to(xs) / seg_len
			if t < 0.01:
				if not vert_hits.has(e.x):
					vert_hits[e.x] = order
					preview.append(v1)
			elif t > 0.99:
				if not vert_hits.has(e.y):
					vert_hits[e.y] = order
					preview.append(v2)
			else:
				add_edge_hit.call(e, t, order)
	return [edge_hits, vert_hits, preview]


func _apply_knife() -> void:
	if knife_points.size() < 2:
		_end_knife()
		return
	var hits := _knife_hits(knife_points)
	if hits[0].is_empty() and hits[1].size() < 2:
		_flash("Knife: the line does not cross any edge")
		_end_knife()
		return
	_push_undo()
	var before := active.data.faces.size()
	# with a selection only the selected faces are cut (neighbours just get the
	# new points on shared edges, so the mesh stays watertight)
	var cut := active.data.knife_apply(hits[0], hits[1], knife_focus)
	active.sel_verts.clear()
	for v in cut:
		active.sel_verts[v] = true
	sel_mode = SelMode.EDGE
	active.refresh(xray)
	var added := active.data.faces.size() - before
	_end_knife()
	_selection_changed()
	_flash("Knife: %d new face(s)" % added)


func _draw_knife() -> void:
	if not knife_active or active == null:
		return
	var pts := []
	for kp in knife_points:
		if not camera.is_position_behind(kp.pos):
			pts.append(camera.unproject_position(kp.pos))
	pts.append(_knife_snap(get_viewport().get_mouse_position()).pos)
	pts[-1] = camera.unproject_position(pts[-1])
	var w := 2.0 * ui_scale
	for i in range(pts.size() - 1):
		ui_root.draw_line(pts[i], pts[i + 1], Color(0, 0, 0, 0.8), w + 2.0 * ui_scale)
		ui_root.draw_line(pts[i], pts[i + 1], Color(1.0, 0.3, 0.45), w)
	for p in pts:
		ui_root.draw_circle(p, 4.0 * ui_scale, Color(1.0, 0.3, 0.45))
	for p3 in _knife_preview:
		if camera.is_position_behind(p3):
			continue
		var sp := camera.unproject_position(p3)
		ui_root.draw_rect(Rect2(sp - Vector2(4, 4) * ui_scale, Vector2(8, 8) * ui_scale), Color.BLACK)
		ui_root.draw_rect(Rect2(sp - Vector2(3, 3) * ui_scale, Vector2(6, 6) * ui_scale), COL_SEL)


# --- loop cut ------------------------------------------------------------------

func _start_loop_cut() -> void:
	if active == null:
		return
	_set_paint_tool(PaintTool.NONE)
	lc_state = "hover"
	lc_ring = {}
	_update_status()


func _end_loop_cut() -> void:
	lc_state = ""
	lc_ring = {}
	_update_status()


## Edge (key) closest to the mouse on screen, or Vector2i(-1, -1).
func _edge_under_mouse(pos: Vector2) -> Vector2i:
	var d := active.data
	var best := Vector2i(-1, -1)
	var bd := 14.0 * ui_scale
	for e in d.get_edges():
		var a := d.verts[e.x]
		var b := d.verts[e.y]
		if camera.is_position_behind(a) or camera.is_position_behind(b):
			continue
		var sa := camera.unproject_position(a)
		var sb := camera.unproject_position(b)
		var dist := Geometry2D.get_closest_point_to_segment(pos, sa, sb).distance_to(pos)
		if dist < bd and not _is_occluded(d, a.lerp(b, 0.5)):
			bd = dist
			best = e
	return best


## Cut positions (0..1 from p) for the current count and slide offset.
func _loop_cut_ts(centered: bool) -> Array:
	var ts := []
	for i in lc_cuts:
		ts.append(float(i + 1) / (lc_cuts + 1))
	if centered or lc_ring.is_empty():
		return ts
	var lo: float = ts[0]
	var hi: float = ts[-1]
	var off := clampf(lc_slide, -lo + 0.02, 1.0 - hi - 0.02)
	var e: Vector2i = lc_ring.edges[0]
	var d := active.data
	var length := d.verts[e.x].distance_to(d.verts[e.y])
	if _snapping() and length > 1e-6:
		# snap the first cut onto the grid along the edge
		var step := grid_size / length
		off = snappedf(lo + off, step) - lo
		off = clampf(off, -lo + 0.001, 1.0 - hi - 0.001)
	for i in ts.size():
		ts[i] += off
	return ts


func _update_loop_cut() -> void:
	if active == null or mode != Mode.EDIT:
		_end_loop_cut()
		return
	var m := get_viewport().get_mouse_position()
	if lc_state == "hover":
		var e := _edge_under_mouse(m)
		lc_ring = active.data.edge_ring(e) if e.x >= 0 else {}
		if not lc_ring.is_empty() and lc_ring.faces.is_empty():
			lc_ring = {}
	elif lc_state == "slide" and not lc_ring.is_empty():
		var d := active.data
		var e: Vector2i = lc_ring.edges[0]
		var sa := camera.unproject_position(d.verts[e.x])
		var sb := camera.unproject_position(d.verts[e.y])
		var dir := sb - sa
		if dir.length() > 1.0:
			lc_slide = (m - lc_start_mouse).dot(dir) / dir.length_squared()


## Preview lines of the loop cut (drawn into the gizmo layer).
func _draw_loop_cut_preview() -> void:
	if lc_state == "" or lc_ring.is_empty() or active == null:
		return
	var d := active.data
	var edges: Array = lc_ring.edges
	var ts := _loop_cut_ts(false)
	var segs := []
	var n := edges.size()
	var count: int = lc_ring.faces.size()
	for i in count:
		var e0: Vector2i = edges[i]
		var e1: Vector2i = edges[(i + 1) % n]
		for t in ts:
			segs.append([d.verts[e0.x].lerp(d.verts[e0.y], t), d.verts[e1.x].lerp(d.verts[e1.y], t)])
	if segs.is_empty():
		return
	gizmo_im.surface_begin(Mesh.PRIMITIVE_TRIANGLES, gizmo_line_mat)
	for sg in segs:
		_add_line(sg[0], sg[1], COL_SEL, gizmo_im)
	gizmo_im.surface_end()


func _apply_loop_cut(centered: bool) -> void:
	if lc_ring.is_empty():
		_end_loop_cut()
		return
	var ts := _loop_cut_ts(centered)
	var ring_faces: int = lc_ring.faces.size()
	_push_undo()
	var new_ids := active.data.loop_cut(lc_ring, ts)
	active.sel_verts.clear()
	for i in new_ids:
		active.sel_verts[i] = true
	sel_mode = SelMode.EDGE
	active.refresh(xray)
	_end_loop_cut()
	_selection_changed()
	_flash("Loop cut: %d cut(s) through %d face(s)" % [ts.size(), ring_faces])


# --- merge vertex tracker ------------------------------------------------------

func _build_merge_panel() -> Control:
	merge_panel = PanelContainer.new()
	merge_panel.visible = false
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 2 * px)
	merge_panel.add_child(vb)
	var t := Label.new()
	t.text = "MERGE VERTS"
	vb.add_child(t)
	merge_info = Label.new()
	vb.add_child(merge_info)
	var row := HBoxContainer.new()
	vb.add_child(row)
	var dl := Label.new()
	dl.text = "Distance"
	row.add_child(dl)
	merge_slider = HSlider.new()
	merge_slider.custom_minimum_size.x = 70 * px
	merge_slider.min_value = 0.0
	merge_slider.max_value = 1.0
	merge_slider.step = 0.001
	merge_slider.value = merge_threshold
	merge_slider.focus_mode = Control.FOCUS_NONE
	row.add_child(merge_slider)
	merge_value = SpinBox.new()
	merge_value.min_value = 0.0
	merge_value.max_value = 10.0
	merge_value.step = 0.001
	merge_value.value = merge_threshold
	merge_value.custom_minimum_size.x = 46 * px
	row.add_child(merge_value)
	merge_slider.value_changed.connect(func(v: float):
		merge_value.set_value_no_signal(v)
		_set_merge_threshold(v))
	merge_value.value_changed.connect(func(v: float):
		merge_slider.set_value_no_signal(v)
		merge_value.get_line_edit().release_focus()
		_set_merge_threshold(v))
	var hint := Label.new()
	hint.text = "click dots to select · Shift add"
	hint.add_theme_color_override("font_color", PixelTheme.TEXT_DIM)
	vb.add_child(hint)
	var br := HBoxContainer.new()
	vb.add_child(br)
	_btn(br, "Merge selected", func(): _merge_clusters(true))
	_btn(br, "Merge all", func(): _merge_clusters(false))
	_btn(br, "Done", _toggle_merge_mode)
	return merge_panel


func _set_merge_threshold(v: float) -> void:
	merge_threshold = v
	_update_merge_clusters()
	ui_root.queue_redraw()


func _update_merge_clusters() -> void:
	merge_clusters = active.data.coincident_groups(merge_threshold) if active != null else []
	if merge_btn != null:
		merge_btn.text = "Doubles: %d" % merge_clusters.size()
		merge_btn.modulate = Color(1, 0.6, 0.7) if not merge_clusters.is_empty() else Color(1, 1, 1, 0.6)
	if merge_info != null:
		var n := 0
		for g in merge_clusters:
			n += g.size()
		merge_info.text = "%d spots · %d verts" % [merge_clusters.size(), n]


func _toggle_merge_mode() -> void:
	merge_mode = not merge_mode
	if merge_mode:
		if active == null:
			merge_mode = false
			return
		if mode == Mode.OBJECT:
			_toggle_mode()
		sel_mode = SelMode.VERT
		_set_paint_tool(PaintTool.NONE)
		_update_merge_clusters()
		merge_panel.position = viewport_area.global_position + Vector2(3, 3) * px
		if help_panel.visible:
			help_panel.visible = false
	merge_panel.visible = merge_mode
	merge_panel.reset_size()
	_selection_changed()
	ui_root.queue_redraw()


## Merges the coincident groups: only the selected verts of each group
## (selected_only) or every group completely.
func _merge_clusters(selected_only: bool) -> void:
	if active == null:
		return
	var groups := []
	for g in merge_clusters:
		var sel := []
		for v in g:
			if not selected_only or active.sel_verts.has(v):
				sel.append(v)
		if sel.size() >= 2:
			groups.append(sel)
	if groups.is_empty():
		_flash("Select at least two dots of the same spot")
		return
	_push_undo()
	var removed := active.data.weld(groups)
	active.sel_verts.clear()
	active.refresh(xray)
	_update_merge_clusters()
	_selection_changed()
	_flash("Merged %d spot(s), %d vertices removed" % [groups.size(), removed])


## Merge mode: every coincident vertex is drawn as its own colored dot, fanned
## out around the shared spot so each one can be picked.
func _draw_merge_overlay() -> void:
	_merge_dots.clear()
	if not merge_mode or active == null:
		return
	var cols := [Color("ff3b6b"), Color("3bd1ff"), Color("ffd23b"), Color("7dff3b"), Color("c77dff"), Color("ff9a3b")]
	var font := ui_root.get_theme_default_font()
	var fs := ui_root.get_theme_default_font_size()
	for g in merge_clusters:
		var p: Vector3 = active.data.verts[g[0]]
		if camera.is_position_behind(p):
			continue
		var c := camera.unproject_position(p)
		var rad: float = (10.0 + 3.0 * g.size()) * ui_scale
		ui_root.draw_arc(c, rad, 0, TAU, 24, Color(1, 1, 1, 0.25), ui_scale)
		for i in g.size():
			var a: float = TAU * i / g.size() - PI * 0.5
			var dp: Vector2 = c + Vector2(cos(a), sin(a)) * rad
			var v: int = g[i]
			ui_root.draw_line(c, dp, Color(1, 1, 1, 0.4), ui_scale)
			var sel := active.sel_verts.has(v)
			var r := 4.0 * ui_scale
			ui_root.draw_circle(dp, r + ui_scale * (2.0 if sel else 1.0), Color.WHITE if sel else Color.BLACK)
			ui_root.draw_circle(dp, r, cols[i % cols.size()])
			_merge_dots.append([dp, v])
		ui_root.draw_circle(c, 2.0 * ui_scale, Color.WHITE)
		ui_root.draw_string(font, c + Vector2(rad + 4 * ui_scale, -rad), str(g.size()), HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color.WHITE)


## Picks a merge-mode dot (true if one was hit).
func _merge_pick(pos: Vector2, extend: bool) -> bool:
	var best := -1
	var bd := 9.0 * ui_scale
	for d in _merge_dots:
		var dist: float = d[0].distance_to(pos)
		if dist < bd:
			bd = dist
			best = d[1]
	if best < 0:
		return false
	if not extend:
		active.sel_verts.clear()
	if extend and active.sel_verts.has(best):
		active.sel_verts.erase(best)
	else:
		active.sel_verts[best] = true
	_selection_changed()
	ui_root.queue_redraw()
	return true


func _update_tool_options() -> void:
	if tool_opts == null:
		return
	var title: Label = tool_opts.get_node("Title")
	var brush := paint_tool in [PaintTool.PENCIL, PaintTool.ERASER]
	opt_size.visible = brush
	opt_shape.visible = brush
	opt_contig.visible = paint_tool == PaintTool.BUCKET
	title.text = {
		PaintTool.NONE: "TOOL: modeling", PaintTool.MARQUEE: "MARQUEE  Shift add · Opt subtract",
		PaintTool.PENCIL: "PENCIL", PaintTool.ERASER: "ERASER", PaintTool.BUCKET: "BUCKET",
		PaintTool.STAMP: "STAMP  hold to paint",
	}[paint_tool]


## The source panel stays collapsed (header only) until a texture is loaded.
func _set_source_collapsed(on: bool) -> void:
	source_view.visible = not on
	source_info.visible = not on
	source_split.collapsed = on
	source_panel.size_flags_vertical = Control.SIZE_SHRINK_END if on else Control.SIZE_EXPAND_FILL
	if not on:
		source_split.split_offset = 0


## The 64 default colors: 16 base colors x 4 shades (light, base, dark, darker).
func _default_palette_colors() -> Array:
	var out := []
	for row in 2:
		for sh in 4:
			for col in 8:
				var base := Color(DEFAULT_PALETTE[row * 8 + col])
				var c: Color = [base.lightened(0.3), base, base.darkened(0.25), base.darkened(0.5)][sh]
				out.append(Color.from_rgba8(c.r8, c.g8, c.b8))
	return out


## Starting texture: just the unwrapped cube cross (4 sides + 2 ears) of
## `cell` x `cell` texels each; everything else is unused.
func _cross_texture(cell: int) -> Image:
	var img := Image.create(cell * 4, cell * 3, false, Image.FORMAT_RGBA8)
	img.fill(UNUSED)
	# cells per projection direction (+X, -X, +Y, -Y, +Z, -Z) as in cube_cross_texels
	var cells := [Vector2i(2, 1), Vector2i(0, 1), Vector2i(1, 0), Vector2i(1, 2), Vector2i(1, 1), Vector2i(3, 1)]
	for axis in 6:
		var base := _section_color(axis)
		for y in cell:
			for x in cell:
				var p: Vector2i = cells[axis] * cell + Vector2i(x, y)
				img.set_pixelv(p, _checker_shade(base, p))
	return img


func _section_color(axis: int) -> Color:
	return Color(DEFAULT_PALETTE[SECTION_COLORS[axis]])


## Checkerboard: base color and its darker palette shade (darkened 0.25, as in
## the Default palette).
func _checker_shade(base: Color, p: Vector2i) -> Color:
	if (p.x + p.y) % 2 == 0:
		return base
	var d := base.darkened(0.25)
	return Color.from_rgba8(d.r8, d.g8, d.b8)


func _reset_palette(_remap: bool) -> void:
	var cell := int(round(2.0 / grid_size))
	paint_begin("tex")
	var old_size := Vector2(palette_image.get_size())
	_set_palette_image(_cross_texture(cell), false)
	# keep every island at its texel position (UVs are normalized to the texture size)
	var k := old_size / Vector2(palette_image.get_size())
	for o in objects:
		for fi in o.data.uvs.size():
			var u := o.data.uvs[fi]
			for j in u.size():
				u[j] *= k
			o.data.uvs[fi] = u
	_ensure_uv_coverage()
	_flush_paint()
	_refresh_texture_palette()


func _find_palette_color(c: Color) -> int:
	for i in palette_colors.size():
		if (palette_colors[i][0] as Color).is_equal_approx(c):
			return i
	return 0


func _palette_uv(i: int) -> Vector2:
	if palette_colors.is_empty():
		return EditMesh.DEFAULT_UV
	var t: Vector2i = palette_colors[clampi(i, 0, palette_colors.size() - 1)][1]
	return (Vector2(t) + Vector2(0.5, 0.5)) / Vector2(palette_image.get_size())


func _import_palette_png(path: String) -> void:
	var img := Image.load_from_file(path)
	if img == null or img.is_empty():
		_flash("Could not load " + path)
		return
	_set_palette_image(img, true)
	_flash("Palette: %d colors from %s" % [palette_colors.size(), path.get_file()])


## Installs a new palette/texture. With `remap`, solid-color faces keep their
## look by moving to the nearest color of the new palette.
func _set_palette_image(img: Image, remap: bool, explicit_colors: Array = []) -> void:
	img = img.duplicate()
	img.decompress()
	img.convert(Image.FORMAT_RGBA8)
	var old_img := palette_image
	var old_targets := []  # [obj, face index, old color]
	if remap and old_img != null:
		var osz := Vector2(old_img.get_size())
		for o in objects:
			for fi in o.data.faces.size():
				var u := o.data.uvs[fi]
				var same := true
				for uv in u:
					if uv.distance_to(u[0]) > 1e-6:
						same = false
				if same:
					var t := Vector2i((u[0] * osz).floor())
					t = Vector2i(posmod(t.x, old_img.get_width()), posmod(t.y, old_img.get_height()))
					old_targets.append([o, fi, old_img.get_pixelv(t)])
	if remap and not objects.is_empty():
		_push_undo()
	palette_image = img
	palette_tex = ImageTexture.create_from_image(img)
	MeshObject.set_texture(palette_tex)
	if explicit_colors.is_empty():
		_scan_palette()
	else:
		palette_colors = explicit_colors.duplicate(true)
	palette_sel = clampi(palette_sel, 0, maxi(0, palette_colors.size() - 1))
	for t in old_targets:
		var best := 0
		var best_d := INF
		for i in palette_colors.size():
			var c: Color = palette_colors[i][0]
			var oc: Color = t[2]
			var d := Vector3(c.r - oc.r, c.g - oc.g, c.b - oc.b).length_squared()
			if d < best_d:
				best_d = d
				best = i
		t[0].data.set_face_uv([t[1]] as Array[int], _palette_uv(best))
	_refresh_all()
	_rebuild_swatches()
	if uv_view != null:
		uv_view.zoom = 0.0
		uv_view.fit()


func _scan_palette() -> void:
	palette_colors.clear()
	var seen := {}
	var w := palette_image.get_width()
	var h := palette_image.get_height()
	var data := palette_image.get_data()
	for y in h:
		for x in w:
			var i := (y * w + x) * 4
			if data[i + 3] == 0:
				continue
			var key := (data[i] << 24) | (data[i + 1] << 16) | (data[i + 2] << 8) | data[i + 3]
			if seen.has(key) or key == UNUSED_KEY:
				continue
			seen[key] = true
			palette_colors.append([Color8(data[i], data[i + 1], data[i + 2], data[i + 3]), Vector2i(x, y)])
			if palette_colors.size() >= MAX_SWATCHES:
				break
		if palette_colors.size() >= MAX_SWATCHES:
			break
	# Prefer the center of a color's block as its sample texel (robust, centered marker).
	for e in palette_colors:
		var t: Vector2i = e[1]
		var c: Color = e[0]
		var x1 := t.x
		while x1 + 1 < w and palette_image.get_pixel(x1 + 1, t.y).is_equal_approx(c):
			x1 += 1
		var y1 := t.y
		while y1 + 1 < h and palette_image.get_pixel(t.x, y1 + 1).is_equal_approx(c):
			y1 += 1
		var mid := Vector2i((t.x + x1) / 2, (t.y + y1) / 2)
		if palette_image.get_pixelv(mid).is_equal_approx(c):
			e[1] = mid


func _rebuild_swatches() -> void:
	for b in swatch_btns:
		b.queue_free()
	swatch_btns.clear()
	_sync_palette_tabs()
	var cols := _tab_colors(palette_tab)
	for i in cols.size():
		var b := Button.new()
		b.custom_minimum_size = Vector2(12, 12) * px
		b.focus_mode = Control.FOCUS_NONE
		b.tooltip_text = "#" + (cols[i] as Color).to_html(false)
		b.pressed.connect(_on_swatch.bind(i))
		b.gui_input.connect(func(ev: InputEvent):
			if ev is InputEventMouseButton and ev.pressed and ev.button_index == MOUSE_BUTTON_RIGHT:
				_open_recolor(i))
		swatch_grid.add_child(b)
		swatch_btns.append(b)
	_style_swatches()


func _style_swatches() -> void:
	var cols := _tab_colors(palette_tab)
	for i in mini(swatch_btns.size(), cols.size()):
		var on: bool = (i == palette_sel) if palette_tab == 0 else (cols[i] as Color).is_equal_approx(brush_color)
		var sb := StyleBoxFlat.new()
		sb.bg_color = cols[i]
		sb.set_border_width_all(px * 2 if on else px)
		sb.border_color = Color.WHITE if on else PixelTheme.OUTLINE
		for st in ["normal", "hover", "pressed", "hover_pressed", "focus"]:
			swatch_btns[i].add_theme_stylebox_override(st, sb)


func _on_swatch(i: int) -> void:
	var cols := _tab_colors(palette_tab)
	if i >= cols.size():
		return
	set_brush_color(cols[i])
	if palette_tab == 0:
		palette_sel = i
		_style_swatches()
	# Shift+click (texture tab, edit mode): apply the color to the selected faces.
	# Plain click: pick the brush color and switch to painting (object mode + pencil).
	var apply := Input.is_key_pressed(KEY_SHIFT) and palette_tab == 0 and mode == Mode.EDIT
	if not apply:
		if paint_tool != PaintTool.PENCIL:
			_set_paint_tool(PaintTool.PENCIL)
		return
	var targets := _uv_targets()
	if targets.is_empty():
		return
	_push_undo()
	for t in targets:
		t[0].data.set_face_uv(t[1], _palette_uv(i))
		t[0].refresh(xray)


func _open_recolor(i: int) -> void:
	var cols := _tab_colors(palette_tab)
	if i >= cols.size():
		return
	_recolor_index = i
	var c: Color = cols[i]
	_recolor_texels.clear()
	if palette_tab == 0:
		_recolor_before = palette_image.duplicate()
		_recolor_colors_before = palette_colors.duplicate(true)
		for y in palette_image.get_height():
			for x in palette_image.get_width():
				if palette_image.get_pixel(x, y).is_equal_approx(c):
					_recolor_texels.append(Vector2(x, y))
	color_picker.color = c
	color_popup.popup(Rect2i(Vector2i(get_viewport().get_mouse_position()) - Vector2i(320 * px / 2, 0), Vector2i.ZERO))


func _on_recolor(c: Color) -> void:
	if _recolor_index < 0:
		return
	c.a = 1.0
	if palette_tab == 0:
		# texture tab: recolor every texel of that color (palette swap)
		for t in _recolor_texels:
			palette_image.set_pixelv(Vector2i(t), c)
		palette_tex.update(palette_image)
		palette_colors[_recolor_index][0] = c
	else:
		palettes[palette_tab - 1].colors[_recolor_index] = c
	_style_swatches()


# =============================================================================
# Palette tabs, source texture, paint tools
# =============================================================================

func _tab_colors(tab: int) -> Array:
	if tab == 0:
		var out := []
		for e in palette_colors:
			out.append(e[0])
		return out
	if tab - 1 < palettes.size():
		return palettes[tab - 1].colors
	return []


func _sync_palette_tabs() -> void:
	if palette_tabbar == null:
		return
	var want := 1 + palettes.size()
	while palette_tabbar.tab_count > want:
		palette_tabbar.remove_tab(palette_tabbar.tab_count - 1)
	while palette_tabbar.tab_count < want:
		palette_tabbar.add_tab("")
	palette_tabbar.set_tab_title(0, "Texture")
	for i in palettes.size():
		palette_tabbar.set_tab_title(i + 1, palettes[i].name)
	palette_tab = clampi(palette_tab, 0, want - 1)
	if palette_tabbar.current_tab != palette_tab:
		palette_tabbar.set_current_tab(palette_tab)
	# the texture tab cannot be closed -> no close button while it is active
	palette_tabbar.tab_close_display_policy = TabBar.CLOSE_BUTTON_SHOW_NEVER if palette_tab == 0 else TabBar.CLOSE_BUTTON_SHOW_ACTIVE_ONLY


func _add_palette(pname: String, colors: Array) -> void:
	if colors.is_empty():
		_flash("No colors found")
		return
	palettes.append({"name": pname, "colors": colors})
	palette_tab = palettes.size()
	_rebuild_swatches()
	_flash("Palette '%s': %d colors" % [pname, colors.size()])


func _close_palette_tab(t: int) -> void:
	if t == 0:
		return  # the texture tab is permanent
	palettes.remove_at(t - 1)
	palette_tab = clampi(t - 1, 0, palettes.size())
	_rebuild_swatches()


## Unique opaque colors of an image region in reading order (max MAX_SWATCHES).
func _unique_colors(img: Image, region := Rect2i(), mask_from: PixelCanvas = null) -> Array:
	if mask_from != null and mask_from.has_selection():
		region = mask_from.sel_rect
	if not region.has_area():
		region = Rect2i(Vector2i.ZERO, img.get_size())
	var seen := {}
	var out := []
	for y in range(region.position.y, region.end.y):
		for x in range(region.position.x, region.end.x):
			var c := img.get_pixel(x, y)
			if c.a < 0.5:
				continue
			if mask_from != null and mask_from.has_selection() and not mask_from.is_selected(Vector2i(x, y)):
				continue
			var key := c.to_rgba32()
			if not seen.has(key):
				seen[key] = true
				out.append(c)
				if out.size() >= MAX_SWATCHES:
					return out
	return out


func _new_palette_from_png(path: String) -> void:
	var img := Image.load_from_file(path)
	if img == null or img.is_empty():
		_flash("Could not load " + path)
		return
	img.convert(Image.FORMAT_RGBA8)
	_add_palette(path.get_file().get_basename(), _unique_colors(img))


func _palette_from_source() -> void:
	if source_image == null:
		_flash("Load a source texture first")
		return
	_add_palette("Source %d" % (palettes.size() + 1), _unique_colors(source_image, Rect2i(), source_view))


## Saves the current palette tab as a PNG strip (1 px per color, 16 per row).
func _save_palette_png(path: String) -> void:
	var cols := _tab_colors(palette_tab)
	if cols.is_empty():
		return
	var w := mini(cols.size(), 16)
	var img := Image.create(w, ceili(cols.size() / float(w)), false, Image.FORMAT_RGBA8)
	for i in cols.size():
		img.set_pixel(i % w, i / w, cols[i])
	img.save_png(path)
	_flash("Saved palette " + path)


func _load_source_png(path: String) -> void:
	var img := Image.load_from_file(path)
	if img == null or img.is_empty():
		_flash("Could not load " + path)
		return
	img.decompress()
	img.convert(Image.FORMAT_RGBA8)
	_set_source_image(img)
	await get_tree().process_frame  # let the panel expand before fitting
	source_view.fit()
	_flash("Source: %s (%dx%d)" % [path.get_file(), img.get_width(), img.get_height()])


func _set_source_image(img: Image) -> void:
	source_image = img
	source_tex = ImageTexture.create_from_image(img)
	source_view.clear_selection()
	_set_source_collapsed(false)
	source_view.zoom = 0.0


## Generic file dialog (native), freed after use.
func _ask_file(save: bool, filter: String, default_name: String, cb: Callable) -> void:
	var fd := FileDialog.new()
	fd.file_mode = FileDialog.FILE_MODE_SAVE_FILE if save else FileDialog.FILE_MODE_OPEN_FILE
	fd.access = FileDialog.ACCESS_FILESYSTEM
	fd.filters = PackedStringArray([filter])
	fd.use_native_dialog = true
	if default_name != "":
		fd.current_file = default_name
	fd.file_selected.connect(func(path: String):
		cb.call(path)
		fd.queue_free())
	fd.canceled.connect(fd.queue_free)
	add_child(fd)
	fd.popup_centered_ratio(0.6)


# --- canvases ---------------------------------------------------------------

func get_canvas_image(t: String) -> Image:
	return palette_image if t == "tex" else source_image


func get_canvas_texture(t: String) -> Texture2D:
	return palette_tex if t == "tex" else source_tex


func _set_paint_tool(t: int, sync_buttons := true) -> void:
	# painting (pencil / stamp) happens in object mode only
	if t in PAINTING_TOOLS and mode == Mode.EDIT:
		if tf != Tf.NONE or uv_view.uv_tf != "":
			return
		_toggle_mode()
		sync_buttons = true
	paint_tool = t as PaintTool
	if sync_buttons:
		for i in tool_btns.size():
			tool_btns[i].set_pressed_no_signal(TOOL_STRIP[i] == paint_tool)
	_refresh_tool_icons()
	_update_tool_options()
	gizmo_hover = ""
	_update_status()


## Texel offsets covered by the pencil / eraser (size + shape).
func brush_offsets() -> Array:
	var key := Vector2i(brush_size, brush_shape)
	if _brush_cache.has(key):
		return _brush_cache[key]
	var out := []
	var lo := -((brush_size - 1) / 2)
	var hi := lo + brush_size - 1
	var cx := (lo + hi) * 0.5
	var r := brush_size * 0.5
	for y in range(lo, hi + 1):
		for x in range(lo, hi + 1):
			if brush_shape == 1 and Vector2(x - cx, y - cx).length() > r - 0.25 and brush_size > 2:
				continue
			out.append(Vector2i(x, y))
	_brush_cache[key] = out
	return out


## End point of a Shift+click line: free angle, or snapped to the 8 directions
## (horizontal, vertical, diagonal) when `snap8` is set.
func line_target(from: Vector2i, to: Vector2i, snap8: bool) -> Vector2i:
	if not snap8:
		return to
	var d := to - from
	var ax := absi(d.x)
	var ay := absi(d.y)
	if ax > 2 * ay:
		return Vector2i(to.x, from.y)
	if ay > 2 * ax:
		return Vector2i(from.x, to.y)
	var m := maxi(ax, ay)
	return from + Vector2i(signi(d.x) * m, signi(d.y) * m)


func _canvas_for(t: String) -> PixelCanvas:
	return uv_view if t == "tex" else source_view


func _hovered_canvas() -> PixelCanvas:
	for cv in [uv_view, source_view]:
		if cv.is_hovered() and cv.has_image():
			return cv
	return null


## Delete in a 2D view: erase the selected pixels (transparent).
func _erase_selection(cv: PixelCanvas) -> void:
	var img := cv.get_image()
	paint_begin(cv.target)
	var r := cv.sel_rect
	for y in range(r.position.y, r.end.y):
		for x in range(r.position.x, r.end.x):
			if cv.is_selected(Vector2i(x, y)):
				img.set_pixel(x, y, Color(0, 0, 0, 0))
	_paint_dirty[cv.target] = true
	paint_end(cv.target)
	_flash("Erased selection")


## Color the pencil-like tools put down (eraser = fully transparent).
func paint_color() -> Color:
	return Color(0, 0, 0, 0) if paint_tool == PaintTool.ERASER else brush_color


func set_brush_color(c: Color) -> void:
	c.a = 1.0
	brush_color = c
	_style_brush_swatch()
	_style_swatches()


func _style_brush_swatch() -> void:
	if brush_swatch == null:
		return
	var sb := StyleBoxFlat.new()
	sb.bg_color = brush_color
	sb.set_border_width_all(px)
	sb.border_color = PixelTheme.OUTLINE
	brush_swatch.add_theme_stylebox_override("panel", sb)


## Copies the selected pixels (mask) of a view into the stamp; unselected
## pixels inside the bounding box become transparent.
func set_stamp_from(img: Image, cv: PixelCanvas) -> void:
	var rect := cv.sel_rect
	if not rect.has_area():
		return
	stamp_image = img.get_region(rect)
	for y in rect.size.y:
		for x in rect.size.x:
			if not cv.is_selected(rect.position + Vector2i(x, y)):
				stamp_image.set_pixel(x, y, Color(0, 0, 0, 0))
	stamp_tex = ImageTexture.create_from_image(stamp_image)
	_flash("Stamp: %dx%d px copied (C to stamp)" % [rect.size.x, rect.size.y])


## Starts a paint operation (one undo step) on "tex" or "src".
func paint_begin(t: String) -> void:
	undo_stack.append(_snapshot(t == "tex", t == "src"))
	if undo_stack.size() > MAX_UNDO:
		undo_stack.pop_front()
	redo_stack.clear()


func paint_end(t: String) -> void:
	if t == "tex":
		_refresh_texture_palette()


## Paints one texel. On the object texture, painting outside grows the texture
## (returns the shift that was applied to texel coordinates).
func _paint_px(t: String, p: Vector2i, c: Color) -> Vector2i:
	var img := get_canvas_image(t)
	if img == null:
		return Vector2i.ZERO
	var sz := img.get_size()
	var shift := Vector2i.ZERO
	if p.x < 0 or p.y < 0 or p.x >= sz.x or p.y >= sz.y:
		if t != "tex":
			return shift
		shift = _grow_texture_to(Rect2i(p, Vector2i.ONE))
		p += shift
		img = palette_image
	img.set_pixelv(p, c)
	_paint_dirty[t] = true
	return shift


## Pencil line (Bresenham) so fast strokes stay connected.
## Pencil line (Bresenham) so fast strokes stay connected. Returns the total
## texel shift caused by texture growth (callers offset their coordinates).
func paint_line(t: String, a: Vector2i, b: Vector2i, c: Color) -> Vector2i:
	var total := Vector2i.ZERO
	var d := (b - a).abs()
	var sx := 1 if a.x < b.x else -1
	var sy := 1 if a.y < b.y else -1
	var err := d.x - d.y
	var p := a
	for _i in d.x + d.y + 1:
		var sh := Vector2i.ZERO
		for o in brush_offsets():
			var s2 := _paint_px(t, p + o, c)
			p += s2
			sh += s2
		b += sh
		total += sh
		if p == b:
			break
		var e2 := 2 * err
		if e2 > -d.y:
			err -= d.y
			p.x += sx
		if e2 < d.x:
			err += d.x
			p.y += sy
	return total


## Clone stamp: copies the stamp image (opaque pixels) with top-left at `tl`.
## Clone stamp: copies the stamp image (opaque pixels) with top-left at `tl`.
func stamp_at(t: String, tl: Vector2i) -> Vector2i:
	var total := Vector2i.ZERO
	if stamp_image == null:
		return total
	for y in stamp_image.get_height():
		for x in stamp_image.get_width():
			var c := stamp_image.get_pixel(x, y)
			if c.a >= 0.5:
				var sh := _paint_px(t, tl + Vector2i(x, y), c)
				tl += sh
				total += sh
	return total


func _flush_paint() -> void:
	if _paint_dirty.has("tex"):
		palette_tex.update(palette_image)
		uv_view.queue_redraw()
	if _paint_dirty.has("src") and source_tex != null:
		source_tex.update(source_image)
		source_view.queue_redraw()
	_paint_dirty.clear()


## Keeps the texture tab in sync after painting: existing colors keep their
## order, colors that vanished are dropped, new colors are appended.
func _refresh_texture_palette() -> void:
	var first := {}
	var order := []
	var w := palette_image.get_width()
	var h := palette_image.get_height()
	for y in h:
		for x in w:
			var c := palette_image.get_pixel(x, y)
			if c.a < 0.5:
				continue
			var key := c.to_rgba32()
			if key == UNUSED_KEY:
				continue
			if not first.has(key):
				first[key] = Vector2i(x, y)
				order.append(key)
	var out := []
	var used := {}
	for e in palette_colors:
		var key: int = (e[0] as Color).to_rgba32()
		if first.has(key) and not used.has(key):
			used[key] = true
			var tx: Vector2i = e[1]
			var still := tx.x < w and tx.y < h and palette_image.get_pixelv(tx).to_rgba32() == key
			out.append([e[0], tx if still else first[key]])
	for key in order:
		if out.size() >= MAX_SWATCHES:
			break
		if not used.has(key):
			used[key] = true
			out.append([palette_image.get_pixelv(first[key]), first[key]])
	palette_colors = out
	palette_sel = clampi(palette_sel, 0, maxi(0, palette_colors.size() - 1))
	_rebuild_swatches()


func _push_undo_texture_change() -> void:
	var snap := _snapshot(true, false)
	snap["tex"] = _recolor_before
	snap["tex_colors"] = _recolor_colors_before
	undo_stack.append(snap)
	redo_stack.clear()


# --- dynamic texture -----------------------------------------------------------

func _is_unused(c: Color) -> bool:
	return c.to_rgba32() == UNUSED_KEY


## Grows the texture to `r` (in current texel coords, must contain the old
## image). All UVs are remapped so nothing moves. Returns the shift applied to
## old texel coordinates.
func _resize_texture(r: Rect2i) -> Vector2i:
	var old := palette_image
	var osz := old.get_size()
	var img := Image.create(r.size.x, r.size.y, false, Image.FORMAT_RGBA8)
	img.fill(UNUSED)
	var shift := -r.position
	img.blit_rect(old, Rect2i(Vector2i.ZERO, osz), shift)
	for o in objects:
		for fi in o.data.uvs.size():
			var u := o.data.uvs[fi]
			for k in u.size():
				u[k] = (u[k] * Vector2(osz) + Vector2(shift)) / Vector2(r.size)
			o.data.uvs[fi] = u
		o.refresh(xray)
	palette_image = img
	palette_tex = ImageTexture.create_from_image(img)
	MeshObject.set_texture(palette_tex)
	for e in palette_colors:
		e[1] = Vector2i(e[1]) + shift
	if uv_view != null:
		uv_view.shift_selection(shift, r.size)
		uv_view.origin -= Vector2(shift) * uv_view.zoom
		uv_view._clamp_view()
	return shift


## Ensures the texture covers `rect` (texel coords). `step` rounds the growth
## (8 while painting to avoid a resize per pixel, 1 = exactly what is needed).
func _grow_texture_to(rect: Rect2i, step := 8) -> Vector2i:
	var cur := Rect2i(Vector2i.ZERO, palette_image.get_size())
	if cur.encloses(rect):
		return Vector2i.ZERO
	var u := cur.merge(rect)
	var st := float(step)
	var lo := Vector2i(floori(u.position.x / st) * step, floori(u.position.y / st) * step)
	var hi := Vector2i(ceili(u.end.x / st) * step, ceili(u.end.y / st) * step)
	lo = lo.min(Vector2i.ZERO)
	hi = hi.max(cur.end)
	return _resize_texture(Rect2i(lo, hi - lo))


func _texel_bounds(polys: Array) -> Rect2i:
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for poly in polys:
		for t in poly:
			lo = lo.min(t)
			hi = hi.max(t)
	if lo.x == INF:
		return Rect2i()
	return Rect2i(Vector2i(lo.floor()), Vector2i((hi - lo.floor()).ceil()).max(Vector2i.ONE))


## Grows the texture so every UV island of every object lies inside it.
func _ensure_uv_coverage() -> void:
	var ts := Vector2(palette_image.get_size())
	var polys := []
	for o in objects:
		for u in o.data.uvs:
			var p := PackedVector2Array()
			for uv in u:
				p.append(uv * ts)
			polys.append(p)
	var b := _texel_bounds(polys)
	if b.has_area():
		_grow_texture_to(b, 1)  # islands: grow exactly as much as needed


## Assigns texel-space islands to faces of `d`, growing the texture as needed.
func _place_islands(d: EditMesh, texels: Dictionary) -> void:
	var b := _texel_bounds(texels.values())
	var shift := _grow_texture_to(b) if b.has_area() else Vector2i.ZERO
	var ts := Vector2(palette_image.get_size())
	for fi in texels:
		var u := PackedVector2Array()
		for t in texels[fi]:
			u.append((t + Vector2(shift)) / ts)
		d.uvs[fi] = u


## Fills never-used texels under the faces' UV islands (keeps erased holes).
func _fill_faces(d: EditMesh, face_ids: Array, base: Color, checker := false) -> void:
	var ts := Vector2(palette_image.get_size())
	var sz := palette_image.get_size()
	for fi in face_ids:
		var poly := PackedVector2Array()
		for uv in d.uvs[fi]:
			poly.append(uv * ts)
		var b := _texel_bounds([poly])
		for y in range(maxi(b.position.y, 0), mini(b.end.y, sz.y)):
			for x in range(maxi(b.position.x, 0), mini(b.end.x, sz.x)):
				var c := Vector2(x + 0.5, y + 0.5)
				if b.size == Vector2i.ONE or Geometry2D.is_point_in_polygon(c, poly):
					if _is_unused(palette_image.get_pixel(x, y)):
						palette_image.set_pixel(x, y, _checker_shade(base, Vector2i(x, y)) if checker else base)
						_paint_dirty["tex"] = true


## Color a face currently shows (sampled at its UV centroid), for filling.
func _face_color(d: EditMesh, fi: int) -> Color:
	var ts := Vector2(palette_image.get_size())
	var c := Vector2.ZERO
	for uv in d.uvs[fi]:
		c += uv
	c = c / maxf(1.0, d.uvs[fi].size()) * ts
	var t := Vector2i(c.floor())
	if t.x >= 0 and t.y >= 0 and t.x < ts.x and t.y < ts.y:
		var col := palette_image.get_pixelv(t)
		if col.a >= 0.5 and not _is_unused(col):
			return col
	return CUBE_FILL


## Auto UV: refit textured faces to their geometry (islands keep their place),
## then grow the texture where the islands now reach (new texels = #ff00ff).
func _auto_fit(d: EditMesh, face_ids: Array, finalize: bool, anchors := {}, pins := {}) -> void:
	var ts := Vector2(palette_image.get_size())
	var refit := []
	var old := {}
	for fi in face_ids:
		if fi >= d.faces.size() or d.is_collapsed(fi):
			continue
		refit.append(fi)
		old[fi] = anchors.get(fi, d.uvs[fi]).duplicate()
		var anchor: PackedVector2Array = anchors.get(fi, PackedVector2Array())
		var pin: PackedByteArray = pins.get(fi, PackedByteArray())
		d.uvs[fi] = d.fitted_uvs(fi, grid_size, ts, anchor, pin)
	if finalize and not refit.is_empty():
		if auto_detach:
			_resolve_overlaps(d, refit, old)
		# texels the islands newly reach stay #ff00ff until painted
		_ensure_uv_coverage()


## Texels covered by a UV island (texel centers inside the polygon).
func _island_cells(uv: PackedVector2Array, ts: Vector2) -> Array:
	var poly := PackedVector2Array()
	for u in uv:
		poly.append(u * ts)
	var area := 0.0
	for i in poly.size():
		area += poly[i].cross(poly[(i + 1) % poly.size()])
	if absf(area) < 1.0:
		return [Vector2i(poly[0].floor())]
	var b := _texel_bounds([poly])
	var out := []
	for y in range(b.position.y, b.end.y):
		for x in range(b.position.x, b.end.x):
			if Geometry2D.is_point_in_polygon(Vector2(x + 0.5, y + 0.5), poly):
				out.append(Vector2i(x, y))
	return out


## A refitted island must not cover texels used by other faces (it would show
## their pixels and painting would hit both). Such faces are detached
## automatically: moved to free space, their own previous pixels copied 1:1,
## newly reached area stays #ff00ff. Returns the number of detached faces.
func _resolve_overlaps(d: EditMesh, faces: Array, old: Dictionary) -> int:
	var ts := Vector2(palette_image.get_size())
	var own := {}
	for fi in faces:
		own[fi] = true
	var occ := {}
	for o in objects:
		for fi in o.data.faces.size():
			if o.data == d and own.has(fi):
				continue
			for t in _island_cells(o.data.uvs[fi], ts):
				occ[t] = true
	var src_img := palette_image.duplicate()
	var src_size := ts
	var cursor := Vector2(0, palette_image.get_height())
	var shelf := 0.0
	var moved := 0
	# faces whose island changed least keep their place first; the ones that
	# grew into foreign pixels are the ones that get detached
	var growth := {}
	for fi in faces:
		var before := {}
		for t in _island_cells(old.get(fi, d.uvs[fi]), ts):
			before[t] = true
		var n := 0
		for t in _island_cells(d.uvs[fi], ts):
			if not before.has(t):
				n += 1
		growth[fi] = n
	faces = faces.duplicate()
	faces.sort_custom(func(a, b): return growth[a] < growth[b])
	for fi in faces:
		ts = Vector2(palette_image.get_size())
		var cells := _island_cells(d.uvs[fi], ts)
		var clash := false
		for t in cells:
			if occ.has(t):
				clash = true
				break
		if not clash:
			for t in cells:
				occ[t] = true
			continue
		var tx := PackedVector2Array()
		for uv in d.uvs[fi]:
			tx.append(uv * ts)
		var b := _texel_bounds([tx])
		if cursor.x > 0.0 and cursor.x + b.size.x > palette_image.get_width():
			cursor = Vector2(0, cursor.y + shelf)
			shelf = 0.0
		var delta := cursor - Vector2(b.position)
		cursor.x += b.size.x
		shelf = maxf(shelf, b.size.y)
		var new_tx := PackedVector2Array()
		for t in tx:
			new_tx.append(t + delta)
		var shift := Vector2(_grow_texture_to(_texel_bounds([new_tx])))
		ts = Vector2(palette_image.get_size())
		var nu := PackedVector2Array()
		for t in new_tx:
			nu.append((t + shift) / ts)
		d.uvs[fi] = nu
		# copy the face's own previous pixels where the old island had them
		var old_poly := PackedVector2Array()
		for uv in old.get(fi, PackedVector2Array()):
			old_poly.append(uv * src_size)
		var has_old := old_poly.size() >= 3
		for q in _island_cells(nu, ts):
			occ[q] = true
			if not has_old:
				continue
			var src := Vector2(q) + Vector2(0.5, 0.5) - delta - shift
			if Geometry2D.is_point_in_polygon(src, old_poly):
				var st := Vector2i(src.floor())
				if st.x >= 0 and st.y >= 0 and st.x < src_img.get_width() and st.y < src_img.get_height():
					palette_image.set_pixelv(q, src_img.get_pixelv(st))
					_paint_dirty["tex"] = true
		moved += 1
	if moved > 0:
		_flush_paint()
		_refresh_texture_palette()
		_flash("Auto-detached %d face(s): their islands would have overlapped other faces" % moved)
	return moved


func _faces_touching(d: EditMesh, idx: PackedInt32Array) -> Array:
	var set := {}
	for i in idx:
		set[i] = true
	var out := []
	for fi in d.faces.size():
		for v in d.faces[fi]:
			if set.has(v):
				out.append(fi)
				break
	return out


func _all_faces(d: EditMesh) -> Array[int]:
	var a: Array[int] = []
	a.assign(range(d.faces.size()))
	return a


## After a geometry operator: refit textured faces when auto UV is on
## (texture state is added to the operator's undo step).
func _auto_uv_after_op(o: MeshObject) -> void:
	if not auto_uv or o == null:
		return
	if not undo_stack.is_empty() and not undo_stack.back().has("tex"):
		undo_stack.back()["tex"] = palette_image.duplicate()
		undo_stack.back()["tex_colors"] = palette_colors.duplicate(true)
	_auto_fit(o.data, _all_faces(o.data), true)
	o.refresh(xray)


func _set_auto_uv(on: bool) -> void:
	auto_uv = on
	var cfg := ConfigFile.new()
	cfg.load(CONFIG_PATH)
	cfg.set_value("ui", "auto_uv", on)
	cfg.save(CONFIG_PATH)
	_flash("Auto UV " + ("on: UVs follow vertex edits" if on else "off: shadows show mismatches (U)"))


# --- 3D painting --------------------------------------------------------------

## Texel of the object texture under the mouse (nearest object), or null.
func _texel_under(pos: Vector2) -> Variant:
	var r := _ray(pos)
	var best_t := INF
	var best: Variant = null
	var ts := Vector2(palette_image.get_size())
	for o in objects:
		var d := o.data
		for fi in d.faces.size():
			var f := d.faces[fi]
			for i in range(1, f.size() - 1):
				var a := d.verts[f[0]]
				var b := d.verts[f[i]]
				var c := d.verts[f[i + 1]]
				var hit: Variant = Geometry3D.ray_intersects_triangle(r[0], r[1], a, b, c)
				if hit == null:
					continue
				var dist: float = r[0].distance_to(hit)
				if dist >= best_t:
					continue
				best_t = dist
				_hit_collapsed = d.is_collapsed(fi)
				var w := Geometry3D.get_triangle_barycentric_coords(hit, a, b, c)
				var uv: Vector2 = d.uvs[fi][0] * w.x + d.uvs[fi][i] * w.y + d.uvs[fi][i + 1] * w.z
				best = Vector2i((uv * ts).floor())
	return best


func _pick_color_3d(pos: Vector2) -> void:
	var t: Variant = _texel_under(pos)
	var sz := palette_image.get_size()
	if t != null and t.x >= 0 and t.y >= 0 and t.x < sz.x and t.y < sz.y and palette_image.get_pixelv(t).a >= 0.5:
		set_brush_color(palette_image.get_pixelv(t))


## Paint bucket: flood fills the contiguous area of the same color (4-neighbour).
## Paint bucket: fills the connected area of the same color (4-neighbour), or
## every pixel of that color when "contiguous" is off. Limited to the
## selection of the view when one exists.
func bucket_fill(t: String, start: Vector2i, c: Color) -> void:
	var img := get_canvas_image(t)
	if img == null:
		return
	var sz := img.get_size()
	if start.x < 0 or start.y < 0 or start.x >= sz.x or start.y >= sz.y:
		return
	var cv := _canvas_for(t)
	var masked := cv.has_selection()
	if masked and not cv.is_selected(start):
		return
	var target := img.get_pixelv(start).to_rgba32()
	if target == c.to_rgba32():
		return
	if not bucket_contiguous:
		var r := cv.sel_rect if masked else Rect2i(Vector2i.ZERO, sz)
		for y in range(r.position.y, r.end.y):
			for x in range(r.position.x, r.end.x):
				if (not masked or cv.is_selected(Vector2i(x, y))) and img.get_pixel(x, y).to_rgba32() == target:
					img.set_pixel(x, y, c)
		_paint_dirty[t] = true
		return
	var stack: Array[Vector2i] = [start]
	var seen := {}
	while not stack.is_empty():
		var p: Vector2i = stack.pop_back()
		if seen.has(p):
			continue
		seen[p] = true
		if img.get_pixelv(p).to_rgba32() != target:
			continue
		if masked and not cv.is_selected(p):
			continue
		img.set_pixelv(p, c)
		for dlt in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
			var q: Vector2i = p + dlt
			if q.x >= 0 and q.y >= 0 and q.x < sz.x and q.y < sz.y and not seen.has(q):
				stack.append(q)
	_paint_dirty[t] = true


func _paint_3d_press(pos: Vector2) -> bool:
	var t: Variant = _texel_under(pos)
	if t == null:
		return false
	if _hit_collapsed:
		_flash("Solid-color face: painting recolors that palette pixel everywhere — Unwrap the face to paint details (Ctrl+Z to undo)")
	match paint_tool:
		PaintTool.PENCIL, PaintTool.ERASER:
			paint_begin("tex")
			if Input.is_key_pressed(KEY_SHIFT) and _has_paint_anchor:
				# Shift+click: straight line (texture space), any angle;
				# with Ctrl/Cmd snapped to 0° / 45° / 90°
				var snap8 := Input.is_key_pressed(KEY_CTRL) or Input.is_key_pressed(KEY_META)
				var to := line_target(_last_paint_texel, Vector2i(t), snap8)
				_last_paint_texel = to + paint_line("tex", _last_paint_texel, to, paint_color())
				paint_end("tex")
				return true
			_painting_3d = true
			_last_paint_texel = Vector2i(t) + paint_line("tex", t, t, paint_color())
			_has_paint_anchor = true
		PaintTool.STAMP:
			if stamp_image == null:
				_flash("Stamp: select an area with the marquee (S / Q) first")
				return true
			paint_begin("tex")
			_painting_3d = true  # keeps stamping while held
			_last_paint_texel = Vector2i(t) + stamp_at("tex", Vector2i(t) - stamp_image.get_size() / 2)
		PaintTool.BUCKET:
			paint_begin("tex")
			bucket_fill("tex", t, brush_color)
			paint_end("tex")
	return true


func _paint_3d_drag(pos: Vector2) -> void:
	var t: Variant = _texel_under(pos)
	if t == null:
		return
	var ti: Vector2i = t
	if ti == _last_paint_texel:
		return
	if paint_tool == PaintTool.STAMP:
		_last_paint_texel = ti + stamp_at("tex", ti - stamp_image.get_size() / 2)
		return
	# connect nearby texels, jump across seams / islands
	var sh: Vector2i
	if (ti - _last_paint_texel).abs().x <= 4 and (ti - _last_paint_texel).abs().y <= 4:
		sh = paint_line("tex", _last_paint_texel, ti, paint_color())
	else:
		sh = paint_line("tex", ti, ti, paint_color())
	_last_paint_texel = ti + sh


## Builds ONE upright quad from the selection of a 2D view (size of its bounding
## box, 1 pixel = 1 grid cell). Pixels outside the selection become transparent
## so the shape is cut out pixel-exactly by the material (alpha scissor).
## The pixels are copied into their own island (a fully selected rectangle of
## the object texture is referenced directly).
func _mesh_from_selection(cv: PixelCanvas) -> void:
	if not cv.has_selection():
		_flash("-> Mesh: select pixels with the marquee (S) first")
		return
	if tf != Tf.NONE:
		return
	var r := cv.sel_rect
	var full := true
	for y in range(r.position.y, r.end.y):
		for x in range(r.position.x, r.end.x):
			if not cv.is_selected(Vector2i(x, y)):
				full = false
	paint_begin("tex")
	var island := Vector2(r.position)
	if not (cv.target == "tex" and full):
		var src: Image = cv.get_image().duplicate()
		island = Vector2(0, palette_image.get_height())
		_grow_texture_to(Rect2i(Vector2i(island), r.size), 1)
		for y in r.size.y:
			for x in r.size.x:
				var sp := r.position + Vector2i(x, y)
				var c := src.get_pixelv(sp) if cv.is_selected(sp) else Color(0, 0, 0, 0)
				palette_image.set_pixelv(Vector2i(island) + Vector2i(x, y), c)
		_paint_dirty["tex"] = true
	var ts := Vector2(palette_image.get_size())
	var w := r.size.x * grid_size
	var h := r.size.y * grid_size
	var base := _ground_point(_viewport_center())
	var d := EditMesh.new()
	# upright in the XY plane, bottom on the ground, centered on x; CCW seen from +Z
	d.verts.append(base + Vector3(-w * 0.5, 0, 0))
	d.verts.append(base + Vector3(w * 0.5, 0, 0))
	d.verts.append(base + Vector3(w * 0.5, h, 0))
	d.verts.append(base + Vector3(-w * 0.5, h, 0))
	d.add_face_raw(PackedInt32Array([0, 1, 2, 3]), PackedVector2Array([
		(island + Vector2(0, r.size.y)) / ts, (island + Vector2(r.size)) / ts,
		(island + Vector2(r.size.x, 0)) / ts, island / ts]))
	var o := _new_object(d, "Sprite")
	if mode == Mode.EDIT:
		_toggle_mode()
	_select_only(o)
	_flush_paint()
	_refresh_texture_palette()
	_selection_changed()
	_flash("-> Mesh: one %dx%d plane (unselected pixels are transparent)" % [r.size.x, r.size.y])


## Mirrors UVs (negative scale) horizontally (axis 0) or vertically (axis 1)
## around the center of their bounding box, so texel edges stay on texel edges.
## Edit mode: the selected UV corners; object mode: whole selected objects.
func _op_flip_uv(axis: int) -> void:
	var groups := []  # [obj, Array of Vector2i(face, corner)]
	if mode == Mode.EDIT and active != null:
		var keys := uv_selected_corners()
		if not keys.is_empty():
			groups.append([active, keys])
	else:
		for o in selected:
			var keys := []
			for fi in o.data.faces.size():
				for k in o.data.faces[fi].size():
					keys.append(Vector2i(fi, k))
			groups.append([o, keys])
	if groups.is_empty():
		_flash("Flip: select UVs (edit mode) or objects")
		return
	_push_undo()
	var ts := Vector2(palette_image.get_size())
	for g in groups:
		var o: MeshObject = g[0]
		var lo := INF
		var hi := -INF
		for key in g[1]:
			var v: float = (o.data.uvs[key.x][key.y] * ts)[axis]
			lo = minf(lo, v)
			hi = maxf(hi, v)
		var mid := (lo + hi) * 0.5
		var by_face := {}
		for key in g[1]:
			if not by_face.has(key.x):
				by_face[key.x] = o.data.uvs[key.x].duplicate()
			var t: Vector2 = by_face[key.x][key.y] * ts
			t[axis] = 2.0 * mid - t[axis]
			by_face[key.x][key.y] = t / ts
		for fi in by_face:
			o.data.uvs[fi] = by_face[fi]
		o.refresh(xray)
	overlay_dirty = true
	_flash("Flipped UVs " + ("horizontally" if axis == 0 else "vertically"))


# --- texture compactor ------------------------------------------------------------

## Every texel a face can sample: texels whose center lies inside the island
## plus texels its edges pass through (sampled slightly inwards so pixel-aligned
## edges don't grab the neighbour texel). Thin / degenerate islands (lines,
## points) give the texels along their edges.
func _sampled_cells(uv: PackedVector2Array, ts: Vector2) -> Dictionary:
	var poly := PackedVector2Array()
	var c := Vector2.ZERO
	for u in uv:
		poly.append(u * ts)
		c += u * ts
	c /= maxf(1.0, poly.size())
	var cells := {}
	var area := 0.0
	for i in poly.size():
		area += poly[i].cross(poly[(i + 1) % poly.size()])
	if absf(area) >= 1.0:
		var b := _texel_bounds([poly])
		for y in range(b.position.y, b.end.y):
			for x in range(b.position.x, b.end.x):
				if Geometry2D.is_point_in_polygon(Vector2(x + 0.5, y + 0.5), poly):
					cells[Vector2i(x, y)] = true
	for i in poly.size():
		var a := poly[i]
		var bb := poly[(i + 1) % poly.size()]
		var steps := maxi(1, ceili(a.distance_to(bb) * 4.0))
		for k in steps + 1:
			var p := a.lerp(bb, float(k) / steps)
			p += (c - p).normalized() * 1e-3 if p.distance_to(c) > 1e-3 else Vector2.ZERO
			cells[Vector2i(p.floor())] = true
	return cells


## Compact: packs all used texels as tightly as possible. Only faces that share
## texels stay together; pieces are placed by their exact pixel shape (they may
## interlock) and may be rotated by 90°. Pixels and UVs move together, so every
## face shows exactly the same pixels as before.
func _op_compact_texture() -> void:
	if tf != Tf.NONE:
		return
	var ts := Vector2(palette_image.get_size())
	var faces := []  # [obj, fi]
	var cells_of := []
	for o in objects:
		for fi in o.data.faces.size():
			faces.append([o, fi])
			cells_of.append(_sampled_cells(o.data.uvs[fi], ts))
	if faces.is_empty():
		return
	# pieces: faces that share at least one texel
	var parent := []
	parent.resize(faces.size())
	for i in faces.size():
		parent[i] = i
	var find := func(x: int) -> int:
		while parent[x] != x:
			x = parent[x]
		return x
	var owner := {}
	for i in faces.size():
		for cell in cells_of[i]:
			if owner.has(cell):
				var a: int = find.call(owner[cell])
				var b: int = find.call(i)
				if a != b:
					parent[b] = a
			else:
				owner[cell] = i
	var groups := {}
	for i in faces.size():
		var r: int = find.call(i)
		if not groups.has(r):
			groups[r] = {"faces": [], "cells": {}}
		groups[r].faces.append(i)
		for cell in cells_of[i]:
			groups[r].cells[cell] = true
	var pieces := []
	var total := 0
	for r in groups:
		var g: Dictionary = groups[r]
		var lo := Vector2i(1 << 30, 1 << 30)
		var hi := Vector2i(-(1 << 30), -(1 << 30))
		for cell in g.cells:
			lo = lo.min(cell)
			hi = hi.max(cell)
		var size := hi - lo + Vector2i.ONE
		var local := []  # cells relative to the bounding box
		for cell in g.cells:
			local.append(cell - lo)
		pieces.append({"faces": g.faces, "origin": lo, "size": size, "cells": local})
		total += local.size()
	pieces.sort_custom(func(a, b): return a.cells.size() > b.cells.size())
	# try several target widths, keep the smallest result
	var widest := 1
	for pc in pieces:
		widest = maxi(widest, mini(pc.size.x, pc.size.y))
	var base := maxi(widest, ceili(sqrt(float(total))))
	var best := {}
	for f in [1.0, 1.15, 1.3, 1.5, 1.75, 2.0]:
		var res := _pack_pieces(pieces, maxi(base, ceili(base * f)))
		if best.is_empty() or res.area < best.area or (res.area == best.area and absi(res.w - res.h) < absi(best.w - best.h)):
			best = res
	var out_size := Vector2i(best.w, best.h)
	var old_size := palette_image.get_size()
	if out_size.x * out_size.y >= old_size.x * old_size.y:
		_flash("Compact: the texture is already packed tightly (%dx%d)" % [old_size.x, old_size.y])
		return
	paint_begin("tex")
	var old := palette_image
	var img := Image.create(out_size.x, out_size.y, false, Image.FORMAT_RGBA8)
	img.fill(UNUSED)
	for pi in pieces.size():
		var pc: Dictionary = pieces[pi]
		var place: Array = best.places[pi]  # [dest Vector2i, rotated bool]
		var dest: Vector2i = place[0]
		var rot: bool = place[1]
		var h: int = pc.size.y
		for lc in pc.cells:
			var src: Vector2i = pc.origin + lc
			var dl: Vector2i = Vector2i(h - 1 - lc.y, lc.x) if rot else lc
			if src.x >= 0 and src.y >= 0 and src.x < old_size.x and src.y < old_size.y:
				img.set_pixelv(dest + dl, old.get_pixelv(src))
		for i in pc.faces:
			var o: MeshObject = faces[i][0]
			var fi: int = faces[i][1]
			var u := o.data.uvs[fi]
			for k in u.size():
				var p: Vector2 = u[k] * ts - Vector2(pc.origin)
				if rot:
					p = Vector2(h - p.y, p.x)  # 90° turn, consistent with the texels
				u[k] = (p + Vector2(dest)) / Vector2(out_size)
			o.data.uvs[fi] = u
	palette_image = img
	palette_tex = ImageTexture.create_from_image(img)
	MeshObject.set_texture(palette_tex)
	uv_view.clear_selection()
	_refresh_all()
	_refresh_texture_palette()
	uv_view.zoom = 0.0
	uv_view.fit()
	var fill := 100.0 * total / float(out_size.x * out_size.y)
	_flash("Compact: %dx%d -> %dx%d (%d pieces, %.0f%% used)" % [old_size.x, old_size.y, out_size.x, out_size.y, pieces.size(), fill])


## Bottom-left placement of pixel-shaped pieces into a `width`-wide strip.
## Returns {"w", "h", "area", "places": [[dest, rotated]...]}.
func _pack_pieces(pieces: Array, width: int) -> Dictionary:
	var occ := {}  # Vector2i -> true
	var height := 0
	var places := []
	for pc in pieces:
		var opts := []
		var c0: Array = pc.cells
		var sz0: Vector2i = pc.size
		opts.append([c0, sz0, false])
		if sz0.x != sz0.y or c0.size() != sz0.x * sz0.y:
			var c1 := []
			for lc in c0:
				c1.append(Vector2i(sz0.y - 1 - lc.y, lc.x))
			opts.append([c1, Vector2i(sz0.y, sz0.x), true])
		var chosen := []
		var chosen_score := INF
		for op in opts:
			var cells: Array = op[0]
			var sz: Vector2i = op[1]
			if sz.x > width:
				continue
			var found := false
			var y := 0
			while not found and y <= height:
				for x in range(0, width - sz.x + 1):
					var fits := true
					for lc in cells:
						if occ.has(Vector2i(x, y) + lc):
							fits = false
							break
					if fits:
						var score: float = (y + sz.y) * 10000.0 + x
						if score < chosen_score:
							chosen_score = score
							chosen = [Vector2i(x, y), op[2], cells, sz]
						found = true
						break
				y += 1
		if chosen.is_empty():
			# wider than the strip: place below everything
			chosen = [Vector2i(0, height), false, c0, sz0]
		for lc in chosen[2]:
			occ[chosen[0] + lc] = true
		height = maxi(height, chosen[0].y + chosen[3].y)
		places.append([chosen[0], chosen[1]])
	var w := 0
	for cell in occ:
		w = maxi(w, cell.x + 1)
	return {"w": maxi(w, 1), "h": maxi(height, 1), "area": maxi(w, 1) * maxi(height, 1), "places": places}


## Trim: drops every texel no face uses and packs the remaining islands tightly.
## Faces whose islands overlap or touch stay together as one block (shared
## pixels and layouts like the cube cross are kept); pixels are copied 1:1 and
## all UVs are remapped.
func _op_trim_texture() -> void:
	if tf != Tf.NONE:
		return
	var ts := Vector2(palette_image.get_size())
	var faces := []  # [obj, fi]
	var cells_of := []
	for o in objects:
		for fi in o.data.faces.size():
			faces.append([o, fi])
			cells_of.append(_island_cells(o.data.uvs[fi], ts))
	if faces.is_empty():
		return
	# union faces whose cells overlap or touch
	var parent := []
	parent.resize(faces.size())
	for i in faces.size():
		parent[i] = i
	var find := func(x: int) -> int:
		while parent[x] != x:
			x = parent[x]
		return x
	var owner := {}
	for i in faces.size():
		for c in cells_of[i]:
			for dlt in [Vector2i.ZERO, Vector2i(-1, 0), Vector2i(0, -1), Vector2i(1, 0), Vector2i(0, 1)]:
				var q: Vector2i = c + dlt
				if owner.has(q):
					var a: int = find.call(owner[q])
					var b: int = find.call(i)
					if a != b:
						parent[b] = a
			if not owner.has(c):
				owner[c] = i
	# blocks: member faces, cell set, bounds
	var blocks := {}
	for i in faces.size():
		var r: int = find.call(i)
		if not blocks.has(r):
			blocks[r] = {"faces": [], "cells": {}}
		blocks[r].faces.append(i)
		for c in cells_of[i]:
			blocks[r].cells[c] = true
	var list := []
	var total := 0
	var widest := 1
	for r in blocks:
		var bl: Dictionary = blocks[r]
		var lo := Vector2i(1 << 30, 1 << 30)
		var hi := Vector2i(-(1 << 30), -(1 << 30))
		for c in bl.cells:
			lo = lo.min(c)
			hi = hi.max(c)
		bl["rect"] = Rect2i(lo, hi - lo + Vector2i.ONE)
		total += bl.rect.get_area()
		widest = maxi(widest, bl.rect.size.x)
		list.append(bl)
	list.sort_custom(func(a, b): return a.rect.size.y > b.rect.size.y)
	# shelf packing into a roughly square texture
	var width := maxi(widest, ceili(sqrt(total * 1.15)))
	var x := 0
	var y := 0
	var shelf := 0
	var out_w := 0
	for bl in list:
		var sz: Vector2i = bl.rect.size
		if x > 0 and x + sz.x > width:
			x = 0
			y += shelf
			shelf = 0
		bl["dest"] = Vector2i(x, y)
		x += sz.x
		shelf = maxi(shelf, sz.y)
		out_w = maxi(out_w, x)
	var out_size := Vector2i(maxi(out_w, 1), maxi(y + shelf, 1))
	paint_begin("tex")
	var old := palette_image
	var img := Image.create(out_size.x, out_size.y, false, Image.FORMAT_RGBA8)
	img.fill(UNUSED)
	var osz := old.get_size()
	for bl in list:
		var off: Vector2i = bl.dest - bl.rect.position
		for c in bl.cells:
			if c.x >= 0 and c.y >= 0 and c.x < osz.x and c.y < osz.y:
				img.set_pixelv(c + off, old.get_pixelv(c))
		for i in bl.faces:
			var o: MeshObject = faces[i][0]
			var fi: int = faces[i][1]
			var u := o.data.uvs[fi]
			for k in u.size():
				u[k] = (u[k] * ts + Vector2(off)) / Vector2(out_size)
			o.data.uvs[fi] = u
	palette_image = img
	palette_tex = ImageTexture.create_from_image(img)
	MeshObject.set_texture(palette_tex)
	uv_view.clear_selection()
	_refresh_all()
	_refresh_texture_palette()
	uv_view.zoom = 0.0
	uv_view.fit()
	_flash("Trim: %dx%d -> %dx%d (%d block(s))" % [osz.x, osz.y, out_size.x, out_size.y, list.size()])


## Faces affected by palette/UV operations: selected faces (edit mode)
## or all faces of the selected objects (object mode). Returns [[obj, faces]].
func _uv_targets() -> Array:
	var out := []
	if mode == Mode.EDIT and active != null:
		var sf := active.data.selected_faces(active.sel_verts)
		if not sf.is_empty():
			out.append([active, sf])
	elif mode == Mode.OBJECT:
		for o in selected:
			var all: Array[int] = []
			all.assign(range(o.data.faces.size()))
			out.append([o, all])
	return out


func _op_unwrap() -> void:
	_relayout_faces(true)


## V / "Detach": every selected face gets its own free island (pixels copied).
func _op_detach() -> void:
	_relayout_faces(false)


## Gives the target faces new islands below the current texture content
## (1 grid cell = 1 texel) and copies each face's current pixels over, so the
## look is kept while the islands are separated from their neighbours.
## group = true: connected faces facing the same way share one island (Unwrap).
func _relayout_faces(group: bool) -> void:
	var targets := _uv_targets()
	if targets.is_empty():
		_flash(("Unwrap" if group else "Detach") + ": select faces (edit mode) or objects")
		return
	paint_begin("tex")
	var count := 0
	for t in targets:
		var d: EditMesh = t[0].data
		# old mapping in texel coordinates + a copy of the texture to sample from
		var old_size := Vector2(palette_image.get_size())
		var old_img := palette_image.duplicate()
		var old_tx := {}
		for fi in t[1]:
			var u := PackedVector2Array()
			for uv in d.uvs[fi]:
				u.append(uv * old_size)
			old_tx[fi] = u
		var origin := Vector2(0, palette_image.get_height())
		var tx := d.pack_texels(t[1], grid_size, origin, maxf(palette_image.get_width(), 8), group)
		var shift := _place_islands_shift(d, tx)
		for fi in t[1]:
			_copy_face_pixels(d, fi, old_tx[fi], old_img, Vector2(shift))
			count += 1
		t[0].refresh(xray)
	_flush_paint()
	_refresh_texture_palette()
	_flash("%s: %d face(s) got their own island · texture %dx%d" % ["Unwrap" if group else "Detach", count, palette_image.get_width(), palette_image.get_height()])


## Like _place_islands, but returns the texel shift caused by texture growth.
func _place_islands_shift(d: EditMesh, texels: Dictionary) -> Vector2i:
	var b := _texel_bounds(texels.values())
	var shift := _grow_texture_to(b) if b.has_area() else Vector2i.ZERO
	var ts := Vector2(palette_image.get_size())
	for fi in texels:
		var u := PackedVector2Array()
		for t in texels[fi]:
			u.append((t + Vector2(shift)) / ts)
		d.uvs[fi] = u
	return shift


## Fills the face's (new) island with the pixels its old island showed, using
## barycentric mapping per fan triangle (works for distorted old mappings too).
func _copy_face_pixels(d: EditMesh, fi: int, old_tx: PackedVector2Array, src: Image, shift: Vector2) -> void:
	var ts := Vector2(palette_image.get_size())
	var sz := palette_image.get_size()
	var ssz := src.get_size()
	var new_tx := PackedVector2Array()
	for uv in d.uvs[fi]:
		new_tx.append(uv * ts)
	var b := _texel_bounds([new_tx])
	var n := new_tx.size()
	for y in range(maxi(b.position.y, 0), mini(b.end.y, sz.y)):
		for x in range(maxi(b.position.x, 0), mini(b.end.x, sz.x)):
			var p := Vector2(x + 0.5, y + 0.5)
			for i in range(1, n - 1):
				var a := new_tx[0]
				var bb := new_tx[i]
				var c := new_tx[i + 1]
				var w: Variant = _bary2(p, a, bb, c)
				if w == null:
					continue
				var q: Vector2 = old_tx[0] * w.x + old_tx[i] * w.y + old_tx[i + 1] * w.z + shift
				var sx := clampi(int(floor(q.x)), 0, ssz.x - 1)
				var sy := clampi(int(floor(q.y)), 0, ssz.y - 1)
				palette_image.set_pixel(x, y, src.get_pixel(sx, sy))
				_paint_dirty["tex"] = true
				break


## Barycentric weights of p in triangle abc (null if outside / degenerate).
func _bary2(p: Vector2, a: Vector2, b: Vector2, c: Vector2) -> Variant:
	var v0 := b - a
	var v1 := c - a
	var v2 := p - a
	var den := v0.x * v1.y - v1.x * v0.y
	if absf(den) < 1e-9:
		return null
	var v := (v2.x * v1.y - v1.x * v2.y) / den
	var w := (v0.x * v2.y - v2.x * v0.y) / den
	var u := 1.0 - v - w
	var eps := -1e-4
	if u < eps or v < eps or w < eps:
		return null
	return Vector3(u, v, w)


func _unwrap_all(d: EditMesh) -> void:
	var all: Array[int] = []
	all.assign(range(d.faces.size()))
	d.box_unwrap(all, grid_size, Vector2(palette_image.get_size()))


## U: fits the UVs of the selected (textured) faces to their current geometry,
## i.e. applies the UV shadow. Solid-color faces are left alone.
func _op_match_uvs() -> void:
	var targets := _uv_targets()
	var ts := Vector2(palette_image.get_size())
	var changed := 0
	var expanded := []  # [data, face, color]: solid-color faces turned back into islands
	var refit := {}  # data -> [faces, old uvs]
	for t in targets:
		var d: EditMesh = t[0].data
		for fi in t[1]:
			var fit := d.fitted_uvs(fi, grid_size, ts)
			if _uvs_close(fit, d.uvs[fi]):
				continue
			if changed == 0:
				paint_begin("tex")
			if d.is_collapsed(fi):
				expanded.append([d, fi, _face_color(d, fi)])
			if not refit.has(d):
				refit[d] = [[], {}]
			refit[d][0].append(fi)
			refit[d][1][fi] = d.uvs[fi].duplicate()
			d.uvs[fi] = fit
			changed += 1
	if auto_detach:
		for d in refit:
			_resolve_overlaps(d, refit[d][0], refit[d][1])
	if changed > 0:
		_ensure_uv_coverage()
		# a former solid-color face keeps its color where its island reaches unused texels
		for e in expanded:
			_fill_faces(e[0], [e[1]], e[2])
		_flush_paint()
		_refresh_texture_palette()
	for t in targets:
		t[0].refresh(xray)
	_flash("Matched %d face(s) to mesh" % changed if changed > 0 else "UVs already match the mesh")


func _uvs_close(a: PackedVector2Array, b: PackedVector2Array) -> bool:
	for k in a.size():
		if a[k].distance_squared_to(b[k]) > 1e-10:
			return false
	return true


# --- UV editor callbacks ----------------------------------------------------
# The UV editor works on face corners (Vector2i(face, corner)). A selection made
# in the UV editor is kept as corners (so seams can be separated); otherwise the
# corners follow the 3D selection of the current mode.

var uv_corner_sel := {}   # Vector2i(face, corner) -> true (made in the UV editor)
var _uv_sel_from_uv := false


func uv_selected_corners() -> Array:
	var out := []
	if mode != Mode.EDIT or active == null:
		return out
	var d := active.data
	if not uv_corner_sel.is_empty():
		for key in uv_corner_sel:
			if key.x < d.faces.size() and key.y < d.faces[key.x].size():
				out.append(key)
		return out
	if sel_mode == SelMode.FACE:
		for fi in d.selected_faces(active.sel_verts):
			for k in d.faces[fi].size():
				out.append(Vector2i(fi, k))
	else:
		var s := active.sel_verts
		for fi in d.faces.size():
			var f := d.faces[fi]
			for k in f.size():
				if s.has(f[k]):
					if sel_mode == SelMode.EDGE:
						# only corners on a selected edge of this face
						var n := f.size()
						if not (s.has(f[(k + 1) % n]) or s.has(f[(k - 1 + n) % n])):
							continue
					out.append(Vector2i(fi, k))
	return out


## Faces whose corners are all selected (shadows / face highlighting).
func uv_selected_faces() -> Array[int]:
	var out: Array[int] = []
	if mode != Mode.EDIT or active == null:
		return out
	var count := {}
	for key in uv_selected_corners():
		count[key.x] = count.get(key.x, 0) + 1
	for fi in count:
		if count[fi] == active.data.faces[fi].size():
			out.append(fi)
	return out


## Selection from the UV editor. op = "replace", "add", "toggle".
func uv_select(keys: Array, op: String) -> void:
	if mode != Mode.EDIT or active == null:
		return
	var cur := {}
	if op != "replace":
		for key in uv_selected_corners():
			cur[key] = true
	if op == "toggle":
		var all_in := not keys.is_empty()
		for key in keys:
			if not cur.has(key):
				all_in = false
		for key in keys:
			if all_in:
				cur.erase(key)
			else:
				cur[key] = true
	else:
		for key in keys:
			cur[key] = true
	uv_corner_sel = cur
	# mirror into the 3D selection
	active.sel_verts.clear()
	for key in cur:
		active.sel_verts[active.data.faces[key.x][key.y]] = true
	_uv_sel_from_uv = true
	_selection_changed()
	_uv_sel_from_uv = false


func uv_begin_edit() -> Dictionary:
	_push_undo()
	var orig := {}
	for key in uv_selected_corners():
		orig[key] = active.data.uvs[key.x][key.y]
	return orig


## Applies `fn(original uv) -> new uv` to the corners in `orig`.
func uv_apply(orig: Dictionary, fn: Callable) -> void:
	var by_face := {}
	for key in orig:
		if not by_face.has(key.x):
			by_face[key.x] = active.data.uvs[key.x].duplicate()
		by_face[key.x][key.y] = fn.call(orig[key])
	for fi in by_face:
		active.data.uvs[fi] = by_face[fi]
	active.refresh(xray)


func uv_apply_offset(orig: Dictionary, delta: Vector2) -> void:
	uv_apply(orig, func(uv: Vector2) -> Vector2: return uv + delta)


func uv_end_edit() -> void:
	redo_stack.clear()


func uv_cancel_edit(orig: Dictionary) -> void:
	uv_apply(orig, func(uv: Vector2) -> Vector2: return uv)
	undo_stack.pop_back()


func uv_assign_texel(t: Vector2i) -> void:
	var sz := palette_image.get_size()
	if t.x < 0 or t.y < 0 or t.x >= sz.x or t.y >= sz.y:
		return
	var targets := _uv_targets()
	if targets.is_empty():
		_flash("Select faces to paint")
		return
	_push_undo()
	var uv := (Vector2(t) + Vector2(0.5, 0.5)) / Vector2(sz)
	for tg in targets:
		tg[0].data.set_face_uv(tg[1], uv)
		tg[0].refresh(xray)


# =============================================================================
# Undo / redo (full scene snapshots)
# =============================================================================

func _snapshot(with_tex := false, with_src := false) -> Dictionary:
	var objs := []
	for o in objects:
		objs.append({
			"name": String(o.name), "data": o.data.copy(), "sel": o.sel_verts.duplicate(),
			"selected": selected.has(o), "active": o == active,
		})
	var snap := {"objs": objs, "mode": mode, "grid": grid_size}
	if with_tex:
		snap["tex"] = palette_image.duplicate()
		snap["tex_colors"] = palette_colors.duplicate(true)
	if with_src and source_image != null:
		snap["src"] = source_image.duplicate()
	return snap


func _push_undo() -> void:
	undo_stack.append(_snapshot())
	if undo_stack.size() > MAX_UNDO:
		undo_stack.pop_front()
	redo_stack.clear()


func _restore(snap: Dictionary) -> void:
	for o in objects.duplicate():
		_remove_object(o)
	for e in snap.objs:
		var o := MeshObject.new()
		o.data = e.data.copy()
		o.name = e.name
		o.sel_verts = e.sel.duplicate()
		objects_root.add_child(o)
		objects.append(o)
		o.refresh(xray)
		if e.selected:
			selected.append(o)
		if e.active:
			active = o
	mode = snap.mode
	# UVs are stored relative to the grid (1 cell = 1 texel), so the grid is part of the state
	grid_size = snap.get("grid", grid_size)
	grid_spin.set_value_no_signal(grid_size)
	if snap.has("tex"):
		var img: Image = snap.tex
		if img.get_size() == palette_image.get_size():
			palette_image.copy_from(img)
			palette_tex.update(palette_image)
		else:
			palette_image = img.duplicate()
			palette_tex = ImageTexture.create_from_image(palette_image)
			MeshObject.set_texture(palette_tex)
		palette_colors = snap.tex_colors.duplicate(true)
		_rebuild_swatches()
	if snap.has("src") and source_image != null:
		source_image.copy_from(snap.src)
		source_tex.update(source_image)
		source_view.queue_redraw()
	if mode == Mode.EDIT and active == null:
		mode = Mode.OBJECT
	_selection_changed()


func _undo() -> void:
	if tf != Tf.NONE or undo_stack.is_empty():
		return
	var snap: Dictionary = undo_stack.pop_back()
	redo_stack.append(_snapshot(snap.has("tex"), snap.has("src")))
	_restore(snap)


func _redo() -> void:
	if tf != Tf.NONE or redo_stack.is_empty():
		return
	var snap: Dictionary = redo_stack.pop_back()
	undo_stack.append(_snapshot(snap.has("tex"), snap.has("src")))
	_restore(snap)


# =============================================================================
# UI state
# =============================================================================

func _flash(text: String) -> void:
	message = text
	message_time = 3.0
	_update_status()


func _update_ui() -> void:
	mode_btn.text = "Edit Mode" if mode == Mode.EDIT else "Object Mode"
	loopcut_btn.disabled = mode != Mode.EDIT
	knife_btn.disabled = mode != Mode.EDIT
	separate_btn.disabled = mode != Mode.EDIT
	join_btn.disabled = mode != Mode.OBJECT
	for i in sel_btns.size():
		sel_btns[i].disabled = mode != Mode.EDIT
		sel_btns[i].set_pressed_no_signal(i == sel_mode)
	snap_check.set_pressed_no_signal(snap_enabled)
	for i in gizmo_btns.size():
		gizmo_btns[i].set_pressed_no_signal(i == gizmo_mode)
	_refresh_tool_icons()
	_update_tool_options()
	if mode == Mode.EDIT and active != null:
		var d := active.data
		stats_label.text = "%s | V %d/%d | F %d/%d | Grid %s%s" % [
			active.name, active.sel_verts.size(), d.verts.size(),
			d.selected_faces(active.sel_verts).size(), d.faces.size(),
			str(grid_size), " snap" if snap_enabled else ""]
	else:
		var vc := 0
		var fc := 0
		for o in objects:
			vc += o.data.verts.size()
			fc += o.data.faces.size()
		stats_label.text = "%s | Obj %d/%d | V %d | F %d | Grid %s%s" % [
			active.name if active != null else "-", selected.size(), objects.size(), vc, fc,
			str(grid_size), " snap" if snap_enabled else ""]
	_update_status()


func _update_status() -> void:
	if tf != Tf.NONE:
		status_label.text = "%s   ·   X/Y/Z axis · Ctrl: %s · LMB/Enter confirm · RMB/Esc cancel" % [
			tf_info, "snap off" if snap_enabled else "snap on"]
	elif knife_active:
		status_label.text = ("KNIFE (selected faces only) · " if not knife_focus.is_empty() else "KNIFE · ") + "click points (snaps to verts / edges / grid) · Enter/Space cut · Backspace/RMB undo point · Esc cancel"
	elif lc_state == "hover":
		status_label.text = "LOOP CUT · hover an edge · wheel: %d cut(s) · click to place · Esc cancel" % lc_cuts
	elif lc_state == "slide":
		status_label.text = "LOOP CUT · slide along the edges (Ctrl: snap) · click/Enter confirm · RMB centered · Esc cancel"
	elif message != "":
		status_label.text = message
	elif paint_tool != PaintTool.NONE:
		status_label.text = {
			PaintTool.MARQUEE: "MARQUEE · drag on a texture to select (= stamp source)",
			PaintTool.PENCIL: "PENCIL · paint on textures or the 3D model · RMB pick color",
			PaintTool.ERASER: "ERASER · makes texels (and the mesh there) transparent",
			PaintTool.BUCKET: "BUCKET · fills the connected area of one color · Opt/RMB pick color",
			PaintTool.STAMP: "STAMP · click to stamp the selection on textures or the 3D model",
		}[paint_tool] + " · Esc: back to modeling"
	elif mode == Mode.EDIT:
		status_label.text = "EDIT · 1/2/3 vert/edge/face · G/R/S · E extrude · F fill · M merge · X delete · Tab next mode · F1 help"
	else:
		status_label.text = "OBJECT · LMB select · G/R/S · Shift+A add · Shift+D dup · X delete · Tab vertex mode · MMB orbit · F1 help"
