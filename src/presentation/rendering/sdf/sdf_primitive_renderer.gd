extends Node

## Presentation-only SDF renderer service (autoload `SdfPrimitiveRenderer`).
##
## Owner: presentation. Cadence: once per rendered frame, after scene changes.
## Persistence: none; it derives everything from MeshInstance3D proxies.
## Failure behavior: unsupported meshes keep rendering as their raster proxy
## and are counted, never hidden. Profiling: `stats()`.
##
## Modes (project setting `frontier/rendering/sdf_mode`):
##   raymarch (default)  polygon-free: no scene mesh is rasterized. SdfScene packs
##                       every primitive each frame and one screen-space pass
##                       traces them all (sdf_raymarch.gdshader).
##   proxy               phase 1 fallback: each mesh is a raster proxy hull
##                       that traces its own primitive (SdfMaterial shaders).
##
## It watches the scene tree for MeshInstance3D nodes whose material_override is
## an SdfMaterial and keeps their per-instance shape parameters in sync with the
## proxy mesh, including meshes that are resized or replaced at runtime. World
## text (Label3D without an explicit font) is drawn from a multichannel SDF atlas.

var _tracked: Dictionary = {}  # instance_id -> {"node": MeshInstance3D, "mesh": int, "dirty": bool}
var _bound_count: int = 0
var _unsupported_count: int = 0
var _syncs: int = 0
var _msdf_labels: int = 0
var _msdf_font: Font

const MODE_SETTING: String = "frontier/rendering/sdf_mode"
const MODE_RAYMARCH: StringName = &"raymarch"
const MODE_PROXY: StringName = &"proxy"
const RAYMARCH_SHADER: Shader = preload("res://src/presentation/rendering/sdf/sdf_raymarch.gdshader")

var mode: StringName = MODE_RAYMARCH
var scene := SdfScene.new()
var _launcher: MeshInstance3D
var _launcher_material: ShaderMaterial
var _hidden_instances: int = 0


func _ready() -> void:
	process_priority = 1000
	process_mode = Node.PROCESS_MODE_ALWAYS
	get_tree().node_added.connect(_on_node_added)
	_scan(get_tree().root)
	set_mode(StringName(ProjectSettings.get_setting(MODE_SETTING, String(MODE_RAYMARCH))))
	RenderingServer.frame_pre_draw.connect(_on_frame_pre_draw)


## Switches between polygon-free raymarching and per-object proxy hulls.
func set_mode(value: StringName) -> void:
	mode = MODE_PROXY if value == MODE_PROXY else MODE_RAYMARCH
	if mode == MODE_RAYMARCH and _launcher == null:
		_launcher_material = ShaderMaterial.new()
		_launcher_material.shader = RAYMARCH_SHADER
		var quad := QuadMesh.new()
		quad.size = Vector2(2.0, 2.0)
		_launcher = MeshInstance3D.new()
		_launcher.name = "SdfRaymarchLauncher"
		_launcher.mesh = quad
		_launcher.material_override = _launcher_material
		_launcher.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_launcher.ignore_occlusion_culling = true
		# Never frustum culled: its vertices are placed in clip space by the shader.
		_launcher.custom_aabb = AABB(Vector3.ONE * -1.0e6, Vector3.ONE * 2.0e6)
		add_child(_launcher)
	if _launcher != null:
		_launcher.visible = mode == MODE_RAYMARCH
	if mode == MODE_PROXY:
		_restore_raster()


## The screen-space launcher, or null in proxy mode (for tests and captures).
func raymarch_launcher() -> MeshInstance3D:
	return _launcher if mode == MODE_RAYMARCH else null


func stats() -> Dictionary:
	return {"tracked": _tracked.size(), "bound": _bound_count, "unsupported": _unsupported_count, "syncs": _syncs, "msdf_labels": _msdf_labels, "mode": String(mode), "raymarched": scene.count if mode == MODE_RAYMARCH else 0, "hidden_raster": _hidden_instances}


## Binds an instance immediately. Callers that build geometry outside the tree
## (offline captures, tests) may use this; in-tree nodes are bound automatically.
func bind_now(instance: MeshInstance3D) -> bool:
	return SdfShapeBinding.apply(instance, instance.mesh) if instance.material_override is SdfMaterial else false


func _scan(node: Node) -> void:
	_on_node_added(node)
	for child in node.get_children():
		_scan(child)


## Shared multichannel-SDF copy of the default font for world-space text.
func msdf_font() -> Font:
	if _msdf_font == null:
		var source := ThemeDB.fallback_font
		if source is FontFile:
			var copy := (source as FontFile).duplicate() as FontFile
			copy.multichannel_signed_distance_field = true
			_msdf_font = copy
		else:
			_msdf_font = source
	return _msdf_font


func _on_node_added(node: Node) -> void:
	if node is Label3D and (node as Label3D).font == null:
		(node as Label3D).font = msdf_font()
		_msdf_labels += 1
	elif node is MeshInstance3D:
		_tracked[node.get_instance_id()] = {"node": node, "mesh": 0, "material": 0, "dirty": true}


func _process(_delta: float) -> void:
	var bound := 0
	var unsupported := 0
	var stale: Array[int] = []
	for id in _tracked:
		var entry: Dictionary = _tracked[id]
		var node := instance_from_id(id) as MeshInstance3D
		if node == null or not node.is_inside_tree():
			stale.append(id)
			continue
		if not (node.material_override is SdfMaterial):
			continue
		var mesh := node.mesh
		var mesh_id := mesh.get_instance_id() if mesh != null else 0
		var material_id := node.material_override.get_instance_id()
		if entry["dirty"] or entry["mesh"] != mesh_id or entry["material"] != material_id:
			if mesh != null and entry["mesh"] != mesh_id:
				_watch(mesh, id)
			entry["ok"] = SdfShapeBinding.apply(node, mesh) if mesh != null else false
			entry["mesh"] = mesh_id
			entry["material"] = material_id
			entry["dirty"] = false
			_syncs += 1
		if entry.get("ok", false):
			bound += 1
		else:
			unsupported += 1
	for id in stale:
		_tracked.erase(id)
	_bound_count = bound
	_unsupported_count = unsupported


func _watch(mesh: Mesh, id: int) -> void:
	var callback := _mark_dirty.bind(id)
	if not mesh.changed.is_connected(callback):
		mesh.changed.connect(callback)


func _mark_dirty(id: int) -> void:
	if _tracked.has(id):
		_tracked[id]["dirty"] = true


func _on_frame_pre_draw() -> void:
	if mode != MODE_RAYMARCH or _launcher_material == null:
		return
	pack_scene()


## Packs every visible SDF primitive and hides its raster instance, so the
## frame that is about to draw contains no scene polygons. Runs right before
## drawing, after every _process, so visibility toggled this frame is honored.
func pack_scene() -> void:
	scene.clear()
	var hidden := 0
	for id in _tracked:
		var node := instance_from_id(id) as MeshInstance3D
		if node == null or not node.is_inside_tree() or not (node.material_override is SdfMaterial):
			continue
		if node.is_visible_in_tree() and node.mesh != null:
			var shape := SdfShapeBinding.describe(node.mesh)
			if not shape.is_empty():
				scene.add(node.global_transform, int(shape["kind"]), shape["dims"], node.material_override as SdfMaterial)
				RenderingServer.instance_set_visible(node.get_instance(), false)
				hidden += 1
				continue
		# Unsupported shapes keep drawing as a proxy rather than vanishing.
		RenderingServer.instance_set_visible(node.get_instance(), node.is_visible_in_tree())
	_hidden_instances = hidden
	_launcher_material.set_shader_parameter(&"sdf_scene_data", scene.commit())
	_launcher_material.set_shader_parameter(&"sdf_primitive_count", scene.count)


func _restore_raster() -> void:
	for id in _tracked:
		var node := instance_from_id(id) as MeshInstance3D
		if node != null and node.is_inside_tree():
			RenderingServer.instance_set_visible(node.get_instance(), node.is_visible_in_tree())
	_hidden_instances = 0
