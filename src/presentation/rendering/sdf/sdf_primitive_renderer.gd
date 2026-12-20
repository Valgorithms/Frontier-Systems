extends Node

## Presentation-only SDF renderer service (autoload `SdfPrimitiveRenderer`).
##
## Owner: presentation. Cadence: once per rendered frame, right before drawing.
## Persistence: none; it derives everything from MeshInstance3D and Label3D nodes.
## Failure behavior: unsupported meshes and fonts keep rendering as raster
## geometry and are counted, never hidden. Profiling: `stats()`.
##
## Modes (project setting `frontier/rendering/sdf_mode`):
##   raymarch (default)  polygon-free: no scene mesh or text quad is rasterized.
##                       For every World3D in use, SdfScene and SdfTextScene pack
##                       its primitives and labels, and one screen-space pass
##                       (a RenderingServer instance, not a node) traces them all.
##   proxy               phase 1 fallback: each mesh is a raster proxy hull
##                       that traces its own primitive (SdfMaterial shaders).
##
## Meshes are picked up when material_override is an SdfMaterial, or when no
## material is set at all (drawn with a default SdfMaterial). Other materials
## stay raster. Label3D nodes without an explicit font get a shared MSDF font.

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


## Polygon-free rendering state for one World3D.
class WorldPass:
	var world: World3D
	var viewport: Viewport
	var scene := SdfScene.new()
	var text := SdfTextScene.new()
	var material := ShaderMaterial.new()
	var quad := QuadMesh.new()
	var instance: RID

	func _init(target: World3D) -> void:
		world = target
		material.shader = RAYMARCH_SHADER
		quad.size = Vector2(2.0, 2.0)
		instance = RenderingServer.instance_create2(quad.get_rid(), world.scenario)
		RenderingServer.instance_geometry_set_material_override(instance, material.get_rid())
		RenderingServer.instance_geometry_set_cast_shadows_setting(instance, RenderingServer.SHADOW_CASTING_SETTING_OFF)
		RenderingServer.instance_set_ignore_culling(instance, true)
		# Never frustum culled: its vertices are placed in clip space by the shader.
		RenderingServer.instance_set_custom_aabb(instance, AABB(Vector3.ONE * -1.0e6, Vector3.ONE * 2.0e6))

	func release() -> void:
		if instance.is_valid():
			RenderingServer.free_rid(instance)
			instance = RID()


var mode: StringName = MODE_RAYMARCH
var _passes: Dictionary = {}  # World3D instance id -> WorldPass
var _labels: Dictionary = {}  # instance_id -> true, every Label3D seen
var _hidden_instances: int = 0
var _default_material := SdfMaterial.new()

## The root viewport's packed primitives and text (for tests and diagnostics).
var scene: SdfScene:
	get:
		var pass_state := _root_pass()
		return pass_state.scene if pass_state != null else SdfScene.new()
var text: SdfTextScene:
	get:
		var pass_state := _root_pass()
		return pass_state.text if pass_state != null else SdfTextScene.new()


func _ready() -> void:
	process_priority = 1000
	process_mode = Node.PROCESS_MODE_ALWAYS
	get_tree().node_added.connect(_on_node_added)
	_scan(get_tree().root)
	set_mode(StringName(ProjectSettings.get_setting(MODE_SETTING, String(MODE_RAYMARCH))))
	RenderingServer.frame_pre_draw.connect(_on_frame_pre_draw)


func _exit_tree() -> void:
	for pass_state in _passes.values():
		pass_state.release()
	_passes.clear()


## Switches between polygon-free raymarching and per-object proxy hulls.
func set_mode(value: StringName) -> void:
	mode = MODE_PROXY if value == MODE_PROXY else MODE_RAYMARCH
	if mode == MODE_PROXY:
		for pass_state in _passes.values():
			pass_state.release()
		_passes.clear()
		_restore_raster()


## The root world's trace pass: {"instance": RID, "material": ShaderMaterial},
## or an empty Dictionary in proxy mode or before the first frame.
func raymarch_pass() -> Dictionary:
	var pass_state := _root_pass()
	if mode != MODE_RAYMARCH or pass_state == null:
		return {}
	return {"instance": pass_state.instance, "material": pass_state.material}


func _root_pass() -> WorldPass:
	if not is_inside_tree():
		return null
	var world := get_tree().root.find_world_3d()
	return _passes.get(world.get_instance_id()) if world != null else null


func stats() -> Dictionary:
	return {"tracked": _tracked.size(), "bound": _bound_count, "unsupported": _unsupported_count, "syncs": _syncs, "msdf_labels": _msdf_labels, "mode": String(mode), "raymarched": _sum(&"scene"), "hidden_raster": _hidden_instances, "traced_labels": _sum(&"labels"), "traced_glyphs": _sum(&"glyphs"), "worlds": _passes.size()}


func _sum(kind: StringName) -> int:
	var total := 0
	for pass_state in _passes.values():
		match kind:
			&"scene": total += pass_state.scene.count
			&"labels": total += pass_state.text.label_count
			&"glyphs": total += pass_state.text.glyph_count
	return total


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
	if node is Label3D:
		_labels[node.get_instance_id()] = true
		if (node as Label3D).font == null:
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
	if mode == MODE_RAYMARCH:
		pack_scene()


## Packs every visible SDF primitive and label per World3D and hides their
## raster instances, so the frame about to draw contains no scene polygons.
## Runs right before drawing, after every _process, so visibility toggled this
## frame is honored.
func pack_scene() -> void:
	if mode != MODE_RAYMARCH:
		return
	for pass_state in _passes.values():
		pass_state.scene.clear()
		pass_state.text.clear()
		pass_state.viewport = null
	var hidden := 0
	for id in _tracked:
		var node := instance_from_id(id) as MeshInstance3D
		if node == null or not node.is_inside_tree():
			continue
		var material := _material_for(node)
		if material == null:
			continue
		if node.is_visible_in_tree() and node.mesh != null:
			var shape := SdfShapeBinding.describe(node.mesh)
			if not shape.is_empty():
				var pass_state := _pass_for(node)
				if pass_state != null and pass_state.scene.add(node.global_transform, int(shape["kind"]), shape["dims"], material):
					RenderingServer.instance_set_visible(node.get_instance(), false)
					hidden += 1
					continue
		# Unsupported shapes keep drawing as a proxy rather than vanishing.
		RenderingServer.instance_set_visible(node.get_instance(), node.is_visible_in_tree())
	hidden += _pack_text()
	_hidden_instances = hidden
	var gone: Array = []
	for key in _passes:
		var pass_state: WorldPass = _passes[key]
		if not is_instance_valid(pass_state.world):
			pass_state.release()
			gone.append(key)
			continue
		pass_state.text.commit()
		var m := pass_state.material
		m.set_shader_parameter(&"sdf_scene_data", pass_state.scene.commit())
		m.set_shader_parameter(&"sdf_primitive_count", pass_state.scene.count)
		m.set_shader_parameter(&"sdf_label_data", pass_state.text.label_texture)
		m.set_shader_parameter(&"sdf_glyph_data", pass_state.text.glyph_texture)
		m.set_shader_parameter(&"sdf_glyph_atlas", pass_state.text.atlas)
		m.set_shader_parameter(&"sdf_label_count", pass_state.text.label_count)
		m.set_shader_parameter(&"msdf_pixel_range", pass_state.text.pixel_range)
		_apply_background(pass_state)
	for key in gone:
		_passes.erase(key)


func _material_for(node: MeshInstance3D) -> SdfMaterial:
	if node.material_override is SdfMaterial:
		return node.material_override
	if node.material_override == null and node.material_overlay == null and node.mesh is PrimitiveMesh and (node.mesh as PrimitiveMesh).material == null:
		return _default_material
	return null


func _pass_for(node: Node3D) -> WorldPass:
	var world := node.get_world_3d()
	if world == null:
		return null
	var key := world.get_instance_id()
	var pass_state: WorldPass = _passes.get(key)
	if pass_state == null:
		pass_state = WorldPass.new(world)
		_passes[key] = pass_state
	if pass_state.viewport == null:
		pass_state.viewport = node.get_viewport()
	return pass_state


## Packs Label3D text as traced MSDF planes and hides the label quads.
func _pack_text() -> int:
	var hidden := 0
	var stale: Array[int] = []
	for id in _labels:
		var label := instance_from_id(id) as Label3D
		if label == null:
			stale.append(id)
			continue
		if not label.is_inside_tree():
			continue
		var traced := false
		if label.is_visible_in_tree():
			var pass_state := _pass_for(label)
			traced = pass_state != null and pass_state.text.add(label, label.get_viewport().get_camera_3d())
		if traced:
			RenderingServer.instance_set_visible(label.get_instance(), false)
			hidden += 1
		else:
			# Text that cannot be traced (non-MSDF font) keeps its quad.
			RenderingServer.instance_set_visible(label.get_instance(), label.is_visible_in_tree())
	for id in stale:
		_labels.erase(id)
	return hidden


## Text over empty space blends with a solid background colour when there is one.
func _apply_background(pass_state: WorldPass) -> void:
	var environment := pass_state.world.environment
	var camera := pass_state.viewport.get_camera_3d() if pass_state.viewport != null else null
	if camera != null and camera.environment != null:
		environment = camera.environment
	var color: Color = ProjectSettings.get_setting("rendering/environment/defaults/default_clear_color", Color(0.3, 0.3, 0.3))
	var solid := environment == null or environment.background_mode == Environment.BG_CLEAR_COLOR
	if environment != null and environment.background_mode == Environment.BG_COLOR:
		color = environment.background_color
		solid = true
	pass_state.material.set_shader_parameter(&"background_is_color", solid)
	pass_state.material.set_shader_parameter(&"background_color", color)


func _restore_raster() -> void:
	for id in _labels:
		var label := instance_from_id(id) as Label3D
		if label != null and label.is_inside_tree():
			RenderingServer.instance_set_visible(label.get_instance(), label.is_visible_in_tree())
	for id in _tracked:
		var node := instance_from_id(id) as MeshInstance3D
		if node != null and node.is_inside_tree():
			RenderingServer.instance_set_visible(node.get_instance(), node.is_visible_in_tree())
	_hidden_instances = 0
