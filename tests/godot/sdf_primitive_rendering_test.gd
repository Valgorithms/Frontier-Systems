extends SceneTree

## Headless contract checks for SDF primitive rendering. GPU output is covered
## by the graphical render checks; this verifies material variants, shape
## fitting and runtime binding without a rendering device.
var failures: int = 0


func _initialize() -> void:
	call_deferred("run")


func check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)


func run() -> void:
	check_material_variants()
	check_shape_fitting()
	check_scene_packing()
	await check_runtime_binding()
	await check_polygon_free_mode()
	await check_traced_text()
	check_presentation_policy()
	print("sdf_primitive_rendering_test failures=%d" % failures)
	quit(1 if failures > 0 else 0)


func check_material_variants() -> void:
	var material := SdfMaterial.new()
	check(material.variant_name() == "lit" and material.shader == SdfMaterial.SHADERS["lit"], "default material is lit and opaque")
	material.albedo_color = Color("#ffe066")
	check(material.get_shader_parameter(&"albedo") == Color("#ffe066"), "albedo color reaches the shader")
	material.roughness = 3.0
	check(is_equal_approx(material.roughness, 1.0) and is_equal_approx(float(material.get_shader_parameter(&"roughness")), 1.0), "roughness is clamped like StandardMaterial3D")
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	check(material.shader == SdfMaterial.SHADERS["unshaded"], "unshaded selects the unshaded variant")
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	check(material.shader == SdfMaterial.SHADERS["unshaded_alpha"], "transparency selects the blended variant")
	check(material.get_shader_parameter(&"albedo") == Color("#ffe066"), "variant switches keep parameters")
	for key in SdfMaterial.SHADERS:
		var shader: Shader = SdfMaterial.SHADERS[key]
		check(shader.code.contains("sdf_trace") and shader.code.contains("DEPTH"), "%s variant traces and writes depth" % key)


func check_shape_fitting() -> void:
	var box := BoxMesh.new()
	box.size = Vector3(2, 1, 0.5)
	var shape := SdfShapeBinding.describe(box)
	check(shape["kind"] == SdfShapeBinding.Kind.BOX and shape["dims"] == Vector4(1, 0.5, 0.25, 0), "box half extents match the proxy exactly")
	var cylinder := CylinderMesh.new()
	cylinder.top_radius = 0.1
	cylinder.bottom_radius = 0.3
	cylinder.height = 0.8
	cylinder.radial_segments = 16
	shape = SdfShapeBinding.describe(cylinder)
	var dims: Vector4 = shape["dims"]
	check(shape["kind"] == SdfShapeBinding.Kind.FRUSTUM and is_equal_approx(dims.y, 0.4), "cylinder becomes a frustum with matching half height")
	check(dims.x < 0.3 and dims.x > 0.29 and dims.z < 0.1 and dims.z > 0.098, "faceted radii use the inscribed radius so the SDF stays inside the proxy")
	var capsule := CapsuleMesh.new()
	capsule.radius = 0.2
	capsule.height = 1.0
	shape = SdfShapeBinding.describe(capsule)
	check(shape["kind"] == SdfShapeBinding.Kind.CAPSULE and is_equal_approx(shape["dims"].y, 0.3) and shape["dims"].x <= 0.2, "capsule core segment excludes the caps")
	var prism := PrismMesh.new()
	prism.size = Vector3(1, 2, 3)
	prism.left_to_right = 0.25
	shape = SdfShapeBinding.describe(prism)
	check(shape["kind"] == SdfShapeBinding.Kind.PRISM and shape["dims"] == Vector4(0.5, 1, 1.5, 0.25), "prism keeps apex placement")
	var sphere := SphereMesh.new()
	check(SdfShapeBinding.describe(sphere)["kind"] == SdfShapeBinding.Kind.ELLIPSOID, "spheres are supported")
	check(SdfShapeBinding.describe(ArrayMesh.new()).is_empty(), "arbitrary meshes are reported unsupported, not guessed")


func check_runtime_binding() -> void:
	# The project autoload also runs under --script; use it so only one renderer binds.
	var renderer: Node = root.get_node_or_null("SdfPrimitiveRenderer")
	var owned := renderer == null
	if owned:
		renderer = load("res://src/presentation/rendering/sdf/sdf_primitive_renderer.gd").new()
		root.add_child(renderer)
	var instance := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(1, 2, 3)
	instance.mesh = box
	instance.material_override = SdfMaterial.new()
	root.add_child(instance)
	var plain := MeshInstance3D.new()
	plain.mesh = BoxMesh.new()
	root.add_child(plain)
	await process_frame
	await process_frame
	check(instance.get_instance_shader_parameter(&"sdf_dims") == Vector4(0.5, 1, 1.5, 0), "in-tree SDF instance is bound automatically")
	check(instance.get_child_count() == 0, "binding adds no nodes, colliders or pick surfaces")
	box.size = Vector3(4, 4, 4)
	await process_frame
	check(instance.get_instance_shader_parameter(&"sdf_dims") == Vector4(2, 2, 2, 0), "resized proxy mesh resyncs the SDF")
	var cylinder := CylinderMesh.new()
	instance.mesh = cylinder
	await process_frame
	check(instance.get_instance_shader_parameter(&"sdf_kind") == SdfShapeBinding.Kind.FRUSTUM, "replaced proxy mesh rebinds its shape kind")
	var label := Label3D.new()
	root.add_child(label)
	var explicit := Label3D.new()
	var chosen := SystemFont.new()
	explicit.font = chosen
	root.add_child(explicit)
	var msdf: Font = renderer.msdf_font()
	check(label.font == msdf and (not (msdf is FontFile) or (msdf as FontFile).multichannel_signed_distance_field), "world text uses the shared MSDF font")
	check(explicit.font == chosen, "an explicitly chosen font is respected")
	label.queue_free()
	explicit.queue_free()
	var stats: Dictionary = renderer.stats()
	check(stats["bound"] == 1 and stats["unsupported"] == 0, "only SDF-material instances are bound: %s" % stats)
	instance.queue_free()
	plain.queue_free()
	if owned:
		renderer.queue_free()
	await process_frame


func check_scene_packing() -> void:
	var scene := SdfScene.new()
	var material := SdfMaterial.new()
	material.albedo_color = Color(0.25, 0.5, 0.75, 1.0)
	material.roughness = 0.6
	material.metallic = 0.2
	material.edge_rounding = 0.01
	var world := Transform3D(Basis.from_euler(Vector3(0.3, 1.1, -0.4)).scaled(Vector3(2, 1, 0.5)), Vector3(4, -1, 7))
	check(scene.add(world, SdfShapeBinding.Kind.FRUSTUM, Vector4(0.3, 0.4, 0.1, 0), material), "invertible primitive is packed")
	check(not scene.add(Transform3D(Basis().scaled(Vector3(1, 0, 1)), Vector3.ZERO), 0, Vector4.ONE, material), "zero-scale primitive is skipped, not packed with a broken matrix")
	check(scene.count == 1 and scene.row(0).size() == SdfScene.FLOATS_PER_PRIMITIVE, "one row of the documented width")
	var row := scene.row(0)
	var probe := Vector3(4.5, -0.25, 6.0)
	var expected := world.affine_inverse() * probe
	var packed := Vector3(
		row[0] * probe.x + row[1] * probe.y + row[2] * probe.z + row[3],
		row[4] * probe.x + row[5] * probe.y + row[6] * probe.z + row[7],
		row[8] * probe.x + row[9] * probe.y + row[10] * probe.z + row[11])
	check(packed.is_equal_approx(expected), "rows 0..2 are the world-to-object matrix")
	check(Vector4(row[12], row[13], row[14], row[15]).is_equal_approx(Vector4(0.3, 0.4, 0.1, 0)), "dims follow the matrix")
	check(is_equal_approx(row[16], 0.25) and is_equal_approx(row[18], 0.75), "albedo is stored as authored")
	check(int(row[20]) == SdfShapeBinding.Kind.FRUSTUM and is_equal_approx(row[21], 0.6) and is_equal_approx(row[22], 0.2) and int(row[23]) == 0, "kind, roughness, metallic and flags")
	check(is_equal_approx(row[24], 0.01), "edge rounding")
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	scene.add(Transform3D.IDENTITY, 0, Vector4.ONE, material)
	check(int(scene.row(1)[23]) == SdfScene.FLAG_UNSHADED | SdfScene.FLAG_ALPHA, "unshaded and alpha flags")
	var texture := scene.commit()
	check(texture.get_width() == SdfScene.TEXELS_PER_PRIMITIVE and texture.get_height() == 2, "texture holds one row per primitive")
	scene.clear()
	check(scene.commit().get_height() == 1 and scene.count == 0, "an empty scene still binds a valid texture")


func check_polygon_free_mode() -> void:
	var renderer: Node = root.get_node_or_null("SdfPrimitiveRenderer")
	if renderer == null:
		check(false, "SdfPrimitiveRenderer autoload is registered")
		return
	check(renderer.mode == &"raymarch", "polygon-free raymarching is the default mode")
	var instance := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(1, 2, 3)
	instance.mesh = box
	instance.material_override = SdfMaterial.new()
	root.add_child(instance)
	var hidden := MeshInstance3D.new()
	hidden.mesh = BoxMesh.new()
	hidden.material_override = SdfMaterial.new()
	hidden.visible = false
	root.add_child(hidden)
	renderer.pack_scene()
	var stats: Dictionary = renderer.stats()
	check(stats["raymarched"] == 1 and stats["hidden_raster"] == 1 and stats["worlds"] == 1, "only visible primitives are packed and their raster instances hidden: %s" % stats)
	var trace: Dictionary = renderer.raymarch_pass()
	check(not trace.is_empty() and (trace["instance"] as RID).is_valid(), "the root world has one screen trace instance (a server instance, not a scene node)")
	check(int((trace["material"] as ShaderMaterial).get_shader_parameter(&"sdf_primitive_count")) == 1, "the trace pass sees the packed count")
	var bare := MeshInstance3D.new()
	bare.mesh = SphereMesh.new()
	root.add_child(bare)
	renderer.pack_scene()
	check(renderer.stats()["raymarched"] == 2, "a mesh with no material is traced with the default SDF material")
	bare.queue_free()
	check(instance.visible and (instance.mesh as BoxMesh).size == Vector3(1, 2, 3), "node state is untouched; only the server instance is hidden")
	renderer.set_mode(&"proxy")
	check(renderer.raymarch_pass().is_empty() and renderer.stats()["hidden_raster"] == 0, "proxy mode frees the trace pass and restores proxies")
	renderer.set_mode(&"raymarch")
	instance.queue_free()
	hidden.queue_free()
	await process_frame


func check_traced_text() -> void:
	var renderer: Node = root.get_node_or_null("SdfPrimitiveRenderer")
	if renderer == null:
		return
	var label := Label3D.new()
	label.text = "Ab\nc"
	label.font_size = 40
	label.pixel_size = 0.01
	label.modulate = Color("#ffe066")
	label.position = Vector3(1, 2, 3)
	root.add_child(label)
	var plain := Label3D.new()
	plain.text = "x"
	plain.font = SystemFont.new()
	root.add_child(plain)
	renderer.pack_scene()
	var text: SdfTextScene = renderer.text
	check(text.label_count == 1, "MSDF labels are traced; others keep their quads: %d" % text.label_count)
	check(text.glyph_count == 3, "one glyph row per visible glyph across lines: %d" % text.glyph_count)
	var row := text.label_row(0)
	var origin := Vector3(row[3], row[7], row[11])
	check(origin.is_equal_approx(-Vector3(1, 2, 3)), "label rows hold the world-to-label matrix")
	check(is_equal_approx(row[12], Color("#ffe066").r) and int(row[20]) == 0 and int(row[21]) == 3, "colour and glyph range")
	var top := text.glyph_row(0)
	var bottom := text.glyph_row(2)
	check(top[1] > bottom[3], "the first line sits above the second (label y is up)")
	check(top[0] < 0.0 and top[0] > row[24] and top[3] < row[27], "glyphs are centred and inside the label bounds")
	check(top[4] >= 0.0 and top[6] <= 1.0 and top[6] > top[4], "atlas UVs are normalized")
	check(text.atlas != null and text.atlas.get_layers() >= 1, "the MSDF atlas is uploaded")
	var stats: Dictionary = renderer.stats()
	check(stats["traced_labels"] == 1 and stats["traced_glyphs"] == 3, "text counters are reported")
	label.queue_free()
	plain.queue_free()
	await process_frame


func check_presentation_policy() -> void:
	var offenders: Array[String] = []
	_scan("res://src", offenders)
	check(offenders.is_empty(), "3D presentation must use SdfMaterial, not raster materials: %s" % ", ".join(offenders))


func _scan(path: String, offenders: Array[String]) -> void:
	for directory in DirAccess.get_directories_at(path):
		_scan(path.path_join(directory), offenders)
	for file in DirAccess.get_files_at(path):
		if not file.ends_with(".gd") or path.contains("rendering/sdf"):
			continue
		var text := FileAccess.get_file_as_string(path.path_join(file))
		for banned in ["StandardMaterial3D.new", "ORMMaterial3D.new"]:
			if text.contains(banned):
				offenders.append(path.path_join(file))
