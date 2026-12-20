extends SceneTree

## Verifies the polygon-free SDF tracer against an exact second picture.
##
## The truth is computed on the CPU from the same packed scene rows
## (SdfScene layout), with analytic ray intersections only: slabs and planes
## for boxes and prisms, quadratics for ellipsoids, capsules and cone frusta.
## It shares no code, step rule or epsilon with the sphere tracer.
##
## Checks: holes and extras (primitive ids), normal error, stillness (two
## identical frames), pops (id changes the truth does not have while the
## camera moves) and hard-shadow agreement (light checked apart from shape).
## `--break=<steps|epsilon|normal|jitter|layout>` injects a defect that the
## checks must catch. Needs a graphical renderer (xvfb-run is fine).
## Procedure: .agents/skills/frontier-render-verification/SKILL.md

const SIZE := Vector2i(192, 144)
const BREAKS := {"": 0, "steps": 1, "epsilon": 2, "normal": 3, "jitter": 4, "layout": 5}
const LIGHT_DIRECTION := Vector3(0.45, 0.8, 0.35)
const POP_FRAMES: int = 10
const MAX_NORMAL_ERROR_DEGREES: float = 4.0
const MAX_EDGE_MISMATCH_RATIO: float = 0.01

var renderer: Node
var camera: Camera3D
var material: ShaderMaterial
var rows: Array = []
var failures: int = 0
var output_dir := "res://var/captures/sdf-verification"


func _initialize() -> void:
	call_deferred("run")


func check(ok: bool, message: String) -> void:
	print(("PASS " if ok else "FAIL ") + message)
	if not ok:
		failures += 1


func run() -> void:
	if DisplayServer.get_name() == "headless":
		push_error("verify_sdf_trace needs a graphical renderer")
		quit(2)
		return
	var defect := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--break="):
			defect = arg.trim_prefix("--break=")
	if not BREAKS.has(defect):
		push_error("unknown defect " + defect)
		quit(2)
		return
	root.size = SIZE
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(output_dir))
	_build_scene()
	renderer = root.get_node("SdfPrimitiveRenderer")
	await _frames(3)
	material = renderer.raymarch_pass()["material"]
	material.set_shader_parameter(&"debug_break", BREAKS[defect])
	material.set_shader_parameter(&"debug_light", LIGHT_DIRECTION.normalized())
	print("Renderer: %s; viewport %dx%d; defect: %s" % [RenderingServer.get_current_rendering_method(), SIZE.x, SIZE.y, defect if defect != "" else "none"])
	_read_rows()

	# Shape: ids and normals against the analytic truth.
	var ids := await _capture(1, "ids")
	var truth := _truth()
	var shape := _compare_ids(ids, truth["ids"])
	print("ids: %d truth-hit pixels, %d interior holes, %d interior extras, %d edge mismatches of %d edge pixels" % [shape["hits"], shape["holes"], shape["extras"], shape["edge_mismatch"], shape["edge"]])
	check(shape["holes"] == 0, "no interior holes (truth hits, tracer misses or hits another primitive)")
	check(shape["extras"] == 0, "no interior extras (tracer hits where the truth sees background)")
	check(float(shape["edge_mismatch"]) <= MAX_EDGE_MISMATCH_RATIO * float(maxi(shape["edge"], 1)), "silhouette pixels agree within %.0f%%" % (MAX_EDGE_MISMATCH_RATIO * 100.0))
	var normals := await _capture(2, "normals")
	var error := _normal_error(normals, truth, ids)
	print("normals: mean %.2f deg, max %.2f deg over %d interior pixels" % [error["mean"], error["max"], error["count"]])
	check(error["count"] > 0 and error["max"] <= MAX_NORMAL_ERROR_DEGREES, "normals within %.1f degrees of the analytic normal" % MAX_NORMAL_ERROR_DEGREES)

	# Stillness: nothing moves, nothing may change.
	var again := await _capture(1, "ids-again")
	var changed := 0
	for i in ids.size():
		if ids[i] != again[i]:
			changed += 1
	print("stillness: %d pixels changed between identical frames" % changed)
	check(changed == 0, "two identical frames are identical")

	# Light apart from shape: hard shadows where the truth is unambiguous.
	var shadow := await _capture(3, "shadow")
	var light := _compare_shadow(shadow, truth, ids)
	print("shadow: %d robust lit/shadowed pixels, %d disagree" % [light["robust"], light["wrong"]])
	check(light["robust"] > 0 and light["wrong"] <= light["robust"] / 200, "SDF shadows agree with analytic shadow rays (<= 0.5%)")

	# Pops: small camera steps; id changes the truth does not make.
	var worst := 0
	var previous: PackedInt32Array = ids
	var previous_truth: PackedInt32Array = truth["ids"]
	var start := camera.transform
	for frame in POP_FRAMES:
		camera.transform = start.translated(Vector3(0.004 * (frame + 1), 0.0, 0.0)).rotated_local(Vector3.UP, deg_to_rad(0.08 * (frame + 1)))
		var now := await _capture(1, "")
		var now_truth: PackedInt32Array = _truth()["ids"]
		var pops := 0
		for i in now.size():
			if now[i] != previous[i] and now_truth[i] == previous_truth[i] and now[i] != now_truth[i] and not _near_edge(now_truth, i):
				pops += 1
		worst = maxi(worst, pops)
		previous = now
		previous_truth = now_truth
	camera.transform = start
	print("pops: worst frame %d unexplained interior changes over %d steps" % [worst, POP_FRAMES])
	check(worst == 0, "no pops while the camera moves")

	print("SDF verification: %d failures; pictures in %s" % [failures, output_dir])
	quit(1 if failures > 0 else 0)


func _build_scene() -> void:
	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color.BLACK
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color.BLACK
	environment.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	var world_environment := WorldEnvironment.new()
	world_environment.environment = environment
	root.add_child(world_environment)
	_add(_box(Vector3(8, 0.1, 8)), Vector3(0, -0.05, 0))
	_add(_box(Vector3(1, 0.6, 0.8)), Vector3(0, 0.3, 0), Vector3(0, 0.5, 0))
	var frustum := CylinderMesh.new()
	frustum.top_radius = 0.15
	frustum.bottom_radius = 0.35
	frustum.height = 1.0
	frustum.radial_segments = 24
	_add(frustum, Vector3(1.4, 0.5, 0.4))
	var capsule := CapsuleMesh.new()
	capsule.radius = 0.2
	capsule.height = 1.1
	_add(capsule, Vector3(-1.3, 0.6, 0.6), Vector3(0, 0, 0.3))
	var prism := PrismMesh.new()
	prism.size = Vector3(0.8, 0.7, 0.5)
	prism.left_to_right = 0.3
	_add(prism, Vector3(-0.4, 0.35, 1.5), Vector3(0, -0.6, 0))
	var ellipsoid := SphereMesh.new()
	ellipsoid.radius = 0.3
	ellipsoid.height = 0.4
	_add(ellipsoid, Vector3(0.7, 0.2, 1.6))
	# Thin plate and a non-uniformly scaled, rotated box.
	_add(_box(Vector3(1.2, 0.01, 0.4)), Vector3(0.2, 0.9, -0.9), Vector3(0.2, 0, 0))
	var squashed := _add(_box(Vector3(0.4, 0.4, 0.4)), Vector3(-1.6, 0.25, -0.8), Vector3(0.3, 0.7, 0.1))
	squashed.scale = Vector3(1.6, 0.6, 1.0)
	camera = Camera3D.new()
	camera.position = Vector3(2.6, 2.2, 3.4)
	root.add_child(camera)
	camera.look_at(Vector3(0, 0.3, 0.3))
	camera.make_current()


func _box(size: Vector3) -> BoxMesh:
	var mesh := BoxMesh.new()
	mesh.size = size
	return mesh


func _add(mesh: Mesh, location: Vector3, rotation_euler: Vector3 = Vector3.ZERO) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.mesh = mesh
	node.material_override = SdfMaterial.new()
	node.position = location
	node.rotation = rotation_euler
	root.add_child(node)
	return node


func _frames(count: int) -> void:
	for i in count:
		await process_frame
	await RenderingServer.frame_post_draw


func _read_rows() -> void:
	renderer.pack_scene()
	var scene: SdfScene = renderer.scene
	rows.clear()
	for i in scene.count:
		var r := scene.row(i)
		# Read through the documented layout: rows 0..2 matrix, 3 dims, 5 kind.
		var basis := Basis(Vector3(r[0], r[4], r[8]), Vector3(r[1], r[5], r[9]), Vector3(r[2], r[6], r[10]))
		rows.append({"to_object": Transform3D(basis, Vector3(r[3], r[7], r[11])), "dims": Vector4(r[12], r[13], r[14], r[15]), "kind": int(r[20]), "rounding": r[24]})


func _capture(view: int, name: String) -> PackedInt32Array:
	material.set_shader_parameter(&"debug_view", view)
	await _frames(2)
	var image := root.get_texture().get_image()
	if name != "":
		image.save_png(ProjectSettings.globalize_path(output_dir.path_join("%s-%s.png" % [RenderingServer.get_current_rendering_method(), name])))
	var out := PackedInt32Array()
	out.resize(SIZE.x * SIZE.y)
	for y in SIZE.y:
		for x in SIZE.x:
			var c := image.get_pixel(x, y)
			if view == 1:
				var code := int(round(c.r * 6.0)) + 7 * int(round(c.g * 6.0)) + 49 * int(round(c.b * 6.0))
				out[y * SIZE.x + x] = code - 1
			else:
				out[y * SIZE.x + x] = c.to_rgba32()
	return out


## Analytic truth per pixel: primitive id (-1 = background), world normal,
## world hit point.
func _truth() -> Dictionary:
	var ids := PackedInt32Array()
	var normals: Array[Vector3] = []
	var points: Array[Vector3] = []
	ids.resize(SIZE.x * SIZE.y)
	normals.resize(SIZE.x * SIZE.y)
	points.resize(SIZE.x * SIZE.y)
	# Rays from the camera's own projection, so window stretch settings
	# cannot change which pixel centre a ray goes through.
	var inverse := camera.get_camera_projection().inverse()
	var eye := camera.global_transform
	for y in SIZE.y:
		for x in SIZE.x:
			var ndc := Vector2((x + 0.5) / SIZE.x * 2.0 - 1.0, 1.0 - (y + 0.5) / SIZE.y * 2.0)
			var near_view := inverse * Vector4(ndc.x, ndc.y, 0.0, 1.0)
			var far_view := inverse * Vector4(ndc.x, ndc.y, 0.9, 1.0)
			var near := eye * (Vector3(near_view.x, near_view.y, near_view.z) / near_view.w)
			var far := eye * (Vector3(far_view.x, far_view.y, far_view.z) / far_view.w)
			var origin := eye.origin
			var direction := (far - near).normalized()
			var hit := _nearest(origin, direction)
			var i := y * SIZE.x + x
			ids[i] = hit["id"]
			normals[i] = hit["normal"]
			points[i] = origin + direction * hit["t"]
	return {"ids": ids, "normals": normals, "points": points}


func _nearest(origin: Vector3, direction: Vector3) -> Dictionary:
	var best := {"id": -1, "t": INF, "normal": Vector3.ZERO}
	for id in rows.size():
		var row: Dictionary = rows[id]
		var to_object: Transform3D = row["to_object"]
		var o := to_object * origin
		var d := to_object.basis * direction
		var hit := _intersect(row["kind"], row["dims"], o, d)
		if hit.is_empty() or hit["t"] >= best["t"]:
			continue
		# Object normal to world: inverse transpose of world-to-object is its transpose.
		var n: Vector3 = (to_object.basis.transposed() * hit["normal"]).normalized()
		best = {"id": id, "t": hit["t"], "normal": n}
	return best


func _intersect(kind: int, dims: Vector4, o: Vector3, d: Vector3) -> Dictionary:
	match kind:
		SdfShapeBinding.Kind.BOX:
			return _convex(o, d, [
				[Vector3.RIGHT, dims.x], [Vector3.LEFT, dims.x], [Vector3.UP, dims.y],
				[Vector3.DOWN, dims.y], [Vector3.BACK, dims.z], [Vector3.FORWARD, dims.z]])
		SdfShapeBinding.Kind.PRISM:
			var a := Vector2(-dims.x, -dims.y)
			var b := Vector2(dims.x, -dims.y)
			var c := Vector2(lerpf(-dims.x, dims.x, dims.w), dims.y)
			return _convex(o, d, [
				[Vector3.DOWN, dims.y], [Vector3.BACK, dims.z], [Vector3.FORWARD, dims.z],
				_edge_plane(b, c), _edge_plane(c, a)])
		SdfShapeBinding.Kind.ELLIPSOID:
			var r := Vector3(dims.x, dims.y, dims.z)
			var t := _first_root(o / r, d / r, 1.0)
			if t < 0.0:
				return {}
			var p := o + d * t
			return {"t": t, "normal": (p / (r * r)).normalized()}
		SdfShapeBinding.Kind.CAPSULE:
			return _capsule(o, d, dims.x, dims.y)
		SdfShapeBinding.Kind.FRUSTUM:
			return _frustum(o, d, dims.x, dims.y, dims.z)
	return {}


## Outward plane through a counter-clockwise 2D edge, extruded along z.
func _edge_plane(a: Vector2, b: Vector2) -> Array:
	var edge := (b - a).normalized()
	var n := Vector3(edge.y, -edge.x, 0.0)
	return [n, n.dot(Vector3(a.x, a.y, 0.0))]


## Ray against a convex solid given as planes [normal, offset] (n.p <= offset inside).
func _convex(o: Vector3, d: Vector3, planes: Array) -> Dictionary:
	var t_in := -INF
	var t_out := INF
	var normal := Vector3.ZERO
	for plane in planes:
		var n: Vector3 = plane[0]
		var offset: float = plane[1]
		var dn := n.dot(d)
		var dist := offset - n.dot(o)
		if absf(dn) < 1e-12:
			if dist < 0.0:
				return {}
			continue
		var t := dist / dn
		if dn < 0.0:
			if t > t_in:
				t_in = t
				normal = n
		else:
			t_out = minf(t_out, t)
	if t_in > t_out or t_in <= 0.0:
		return {}
	return {"t": t_in, "normal": normal}


## Smallest positive root of |o + d t|^2 = radius^2.
func _first_root(o: Vector3, d: Vector3, radius: float) -> float:
	var a := d.dot(d)
	var b := 2.0 * o.dot(d)
	var c := o.dot(o) - radius * radius
	var disc := b * b - 4.0 * a * c
	if disc < 0.0 or c < 0.0:
		return -1.0
	var t := (-b - sqrt(disc)) / (2.0 * a)
	return t if t > 0.0 else -1.0


func _capsule(o: Vector3, d: Vector3, radius: float, half: float) -> Dictionary:
	var best := {}
	# Side: infinite cylinder around y, kept where |y| <= half.
	var a := d.x * d.x + d.z * d.z
	if a > 1e-12:
		var b := 2.0 * (o.x * d.x + o.z * d.z)
		var c := o.x * o.x + o.z * o.z - radius * radius
		var disc := b * b - 4.0 * a * c
		if disc >= 0.0:
			var t := (-b - sqrt(disc)) / (2.0 * a)
			var p := o + d * t
			if t > 0.0 and absf(p.y) <= half:
				best = {"t": t, "normal": Vector3(p.x, 0.0, p.z).normalized()}
	for cap in [half, -half]:
		var centre := Vector3(0.0, cap, 0.0)
		var t := _first_root(o - centre, d, radius)
		if t > 0.0 and (best.is_empty() or t < best["t"]):
			var p := o + d * t
			best = {"t": t, "normal": (p - centre).normalized()}
	return best


func _frustum(o: Vector3, d: Vector3, bottom: float, half: float, top: float) -> Dictionary:
	var best := {}
	# Side: x^2 + z^2 = (m y + q)^2 with r(-half) = bottom, r(half) = top.
	var m := (top - bottom) / (2.0 * half)
	var q := (top + bottom) * 0.5
	var a := d.x * d.x + d.z * d.z - m * m * d.y * d.y
	var b := 2.0 * (o.x * d.x + o.z * d.z - m * d.y * (m * o.y + q))
	var c := o.x * o.x + o.z * o.z - pow(m * o.y + q, 2.0)
	var roots: Array[float] = []
	if absf(a) > 1e-12:
		var disc := b * b - 4.0 * a * c
		if disc >= 0.0:
			roots.append((-b - sqrt(disc)) / (2.0 * a))
			roots.append((-b + sqrt(disc)) / (2.0 * a))
	elif absf(b) > 1e-12:
		roots.append(-c / b)
	for t in roots:
		var p := o + d * t
		if t > 0.0 and absf(p.y) <= half and m * p.y + q >= 0.0 and (best.is_empty() or t < best["t"]):
			var radial := Vector2(p.x, p.z).normalized()
			best = {"t": t, "normal": Vector3(radial.x, -m, radial.y).normalized()}
	for cap in [[half, top, 1.0], [-half, bottom, -1.0]]:
		if absf(d.y) < 1e-12:
			continue
		var t: float = (cap[0] - o.y) / d.y
		var p := o + d * t
		if t > 0.0 and p.x * p.x + p.z * p.z <= cap[1] * cap[1] and (best.is_empty() or t < best["t"]):
			best = {"t": t, "normal": Vector3(0.0, cap[2], 0.0)}
	return best


func _near_edge(ids: PackedInt32Array, i: int) -> bool:
	var x := i % SIZE.x
	var y := i / SIZE.x
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var nx := x + dx
			var ny := y + dy
			if nx < 0 or ny < 0 or nx >= SIZE.x or ny >= SIZE.y:
				return true
			if ids[ny * SIZE.x + nx] != ids[i]:
				return true
	return false


## True next to a crease of the truth (a normal jump between neighbours),
## where a pixel centre may legitimately land on either face.
func _near_crease(normals: Array, i: int) -> bool:
	var x := i % SIZE.x
	var y := i / SIZE.x
	var own: Vector3 = normals[i]
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var nx := x + dx
			var ny := y + dy
			if nx < 0 or ny < 0 or nx >= SIZE.x or ny >= SIZE.y:
				continue
			if own.angle_to(normals[ny * SIZE.x + nx]) > deg_to_rad(15.0):
				return true
	return false


func _compare_ids(traced: PackedInt32Array, truth: PackedInt32Array) -> Dictionary:
	var result := {"hits": 0, "holes": 0, "extras": 0, "edge": 0, "edge_mismatch": 0}
	for i in truth.size():
		if truth[i] >= 0:
			result["hits"] += 1
		if _near_edge(truth, i):
			result["edge"] += 1
			if traced[i] != truth[i]:
				result["edge_mismatch"] += 1
			continue
		if truth[i] >= 0 and traced[i] != truth[i]:
			result["holes"] += 1
		elif truth[i] < 0 and traced[i] >= 0:
			result["extras"] += 1
	return result


func _normal_error(encoded: PackedInt32Array, truth: Dictionary, traced_ids: PackedInt32Array) -> Dictionary:
	var ids: PackedInt32Array = truth["ids"]
	var total := 0.0
	var worst := 0.0
	var count := 0
	for i in ids.size():
		if ids[i] < 0 or traced_ids[i] != ids[i] or _near_edge(ids, i) or _near_crease(truth["normals"], i):
			continue
		var c := Color.hex(encoded[i])
		var n := (Vector3(c.r, c.g, c.b) * 2.0 - Vector3.ONE).normalized()
		var angle := rad_to_deg(n.angle_to(truth["normals"][i]))
		total += angle
		if angle > worst and OS.has_environment("SDF_VERIFY_DEBUG"):
			print("worst so far: pixel %d,%d id %d angle %.2f traced %s truth %s" % [i % SIZE.x, i / SIZE.x, ids[i], angle, n, truth["normals"][i]])
		worst = maxf(worst, angle)
		count += 1
	return {"mean": total / maxf(count, 1), "max": worst, "count": count}


## Hard shadows by analytic rays; only pixels whose answer is the same for
## light directions tilted by about a degree count (no penumbra ambiguity).
func _compare_shadow(encoded: PackedInt32Array, truth: Dictionary, traced_ids: PackedInt32Array) -> Dictionary:
	var ids: PackedInt32Array = truth["ids"]
	var light := LIGHT_DIRECTION.normalized()
	var tilts := [light, (light + Vector3(0.02, 0, 0)).normalized(), (light + Vector3(-0.02, 0, 0)).normalized(), (light + Vector3(0, 0, 0.02)).normalized(), (light + Vector3(0, 0, -0.02)).normalized()]
	var robust := 0
	var wrong := 0
	for i in ids.size():
		if ids[i] < 0 or traced_ids[i] != ids[i] or _near_edge(ids, i):
			continue
		var point: Vector3 = truth["points"][i] + truth["normals"][i] * 2e-3
		if (truth["normals"][i] as Vector3).dot(light) <= 0.05:
			continue
		var states := {}
		for dir in tilts:
			states[_nearest(point, dir)["id"] >= 0] = true
		if states.size() != 1:
			continue
		robust += 1
		var shadowed: bool = states.keys()[0]
		var lit := Color.hex(encoded[i]).r
		if (shadowed and lit > 0.5) or (not shadowed and lit < 0.5):
			wrong += 1
	return {"robust": robust, "wrong": wrong}
