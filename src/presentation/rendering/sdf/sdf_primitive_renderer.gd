extends Node

## Presentation-only SDF renderer service (autoload `SdfPrimitiveRenderer`).
##
## Owner: presentation. Cadence: once per rendered frame, after scene changes.
## Persistence: none; it derives everything from MeshInstance3D proxies.
## Failure behavior: unsupported meshes keep rendering as their raster proxy
## and are counted, never hidden. Profiling: `stats()`.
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


func _ready() -> void:
	process_priority = 1000
	process_mode = Node.PROCESS_MODE_ALWAYS
	get_tree().node_added.connect(_on_node_added)
	_scan(get_tree().root)


func stats() -> Dictionary:
	return {"tracked": _tracked.size(), "bound": _bound_count, "unsupported": _unsupported_count, "syncs": _syncs, "msdf_labels": _msdf_labels}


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
