class_name MeshObject
extends MeshInstance3D
## A scene object. Its EditMesh stores vertices directly in world space,
## so every vertex can live on the world grid.

static var _mat_solid: StandardMaterial3D
static var _mat_xray: StandardMaterial3D

var data := EditMesh.new()
var sel_verts := {}  # vertex index -> true (edit mode selection)


func refresh(xray: bool) -> void:
	mesh = data.build_mesh()
	material_override = get_material(xray)


static func get_material(xray: bool) -> StandardMaterial3D:
	if _mat_solid == null:
		_mat_solid = StandardMaterial3D.new()
		_mat_solid.albedo_color = Color.WHITE
		_mat_solid.roughness = 0.85
		_mat_solid.cull_mode = BaseMaterial3D.CULL_DISABLED
		_mat_solid.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
		_mat_solid.texture_repeat = true
		# erased (transparent) texels cut real, pixel-exact holes into the mesh
		_mat_solid.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		_mat_solid.alpha_scissor_threshold = 0.5
		_mat_xray = _mat_solid.duplicate()
		_mat_xray.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_mat_xray.albedo_color = Color(1, 1, 1, 0.35)
	return _mat_xray if xray else _mat_solid


## Shared palette / texture used by all objects.
static func set_texture(tex: Texture2D) -> void:
	get_material(false)
	_mat_solid.albedo_texture = tex
	_mat_xray.albedo_texture = tex
