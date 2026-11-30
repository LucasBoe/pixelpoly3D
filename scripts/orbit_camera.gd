class_name OrbitCamera
extends Camera3D
## Blender-like viewport camera orbiting around `target`.

const ORBIT_SPEED := 0.005  # radians per (logical) pixel

var target := Vector3.ZERO
var yaw := deg_to_rad(35.0)
var pitch := deg_to_rad(-30.0)
var distance := 12.0
var ortho := false
var _auto_ortho := false
var screen_offset := Vector2.ZERO  # pixels: where the view center should be relative to the window center


func _ready() -> void:
	fov = 50.0
	_apply()


func orbit(rel: Vector2) -> void:
	yaw -= rel.x * ORBIT_SPEED
	pitch = clampf(pitch - rel.y * ORBIT_SPEED, -PI * 0.5, PI * 0.5)
	if _auto_ortho:
		ortho = false
		_auto_ortho = false
	_apply()


func pan(rel: Vector2) -> void:
	var b := global_basis
	target += (-b.x * rel.x + b.y * rel.y) * world_per_pixel()
	_apply()


func zoom(factor: float) -> void:
	distance = clampf(distance * factor, 0.05, 5000.0)
	_apply()


func set_view(new_yaw: float, new_pitch: float) -> void:
	yaw = new_yaw
	pitch = new_pitch
	ortho = true
	_auto_ortho = true
	_apply()


func toggle_ortho() -> void:
	ortho = not ortho
	_auto_ortho = false
	_apply()


func frame(center: Vector3, radius: float) -> void:
	target = center
	distance = maxf(radius, 0.25) * 2.8
	_apply()


func view_height() -> float:
	return 2.0 * distance * tan(deg_to_rad(fov) * 0.5)


func world_per_pixel() -> float:
	return view_height() / maxf(1.0, get_viewport().get_visible_rect().size.y)


func refresh() -> void:
	_apply()


func _apply() -> void:
	var b := Basis.from_euler(Vector3(pitch, yaw, 0.0))
	var back := maxf(distance * 4.0, 200.0) if ortho else distance
	global_transform = Transform3D(b, target + b.z * back)
	if ortho:
		projection = PROJECTION_ORTHOGONAL
		size = view_height()
		near = 0.05
		far = back * 2.0 + 1000.0
	else:
		projection = PROJECTION_PERSPECTIVE
		near = clampf(distance * 0.005, 0.01, 1.0)
		far = distance * 100.0 + 1000.0
	# shift the camera sideways so the target appears at the visible area's center
	var wpp := world_per_pixel()
	h_offset = -screen_offset.x * wpp
	v_offset = screen_offset.y * wpp
