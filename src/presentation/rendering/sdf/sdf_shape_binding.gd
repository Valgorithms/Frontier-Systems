extends RefCounted
class_name SdfShapeBinding

## Translates a primitive raster proxy mesh into SDF instance parameters.
##
## The proxy mesh stays authoritative for picking envelopes, tests and culling;
## the SDF is fitted inside it. Faceted round proxies use their inscribed radius
## so the traced surface never leaves the rasterized hull.

enum Kind { BOX = 0, FRUSTUM = 1, CAPSULE = 2, PRISM = 3, ELLIPSOID = 4 }

const KIND_PARAMETER: StringName = &"sdf_kind"
const DIMS_PARAMETER: StringName = &"sdf_dims"


## Returns {"kind": Kind, "dims": Vector4} or an empty Dictionary when the mesh
## has no analytic SDF (those instances keep their proxy look and are counted).
static func describe(mesh: Mesh) -> Dictionary:
	if mesh is BoxMesh:
		var box := mesh as BoxMesh
		return _shape(Kind.BOX, Vector4(box.size.x * 0.5, box.size.y * 0.5, box.size.z * 0.5, 0.0))
	if mesh is CylinderMesh:
		var cylinder := mesh as CylinderMesh
		var inset := _inscribed(cylinder.radial_segments)
		return _shape(Kind.FRUSTUM, Vector4(cylinder.bottom_radius * inset, cylinder.height * 0.5, cylinder.top_radius * inset, 0.0))
	if mesh is CapsuleMesh:
		var capsule := mesh as CapsuleMesh
		var radius := capsule.radius * _inscribed(capsule.radial_segments)
		return _shape(Kind.CAPSULE, Vector4(radius, maxf(capsule.height * 0.5 - capsule.radius, 0.0), 0.0, 0.0))
	if mesh is PrismMesh:
		var prism := mesh as PrismMesh
		return _shape(Kind.PRISM, Vector4(prism.size.x * 0.5, prism.size.y * 0.5, prism.size.z * 0.5, prism.left_to_right))
	if mesh is SphereMesh:
		var sphere := mesh as SphereMesh
		var inset := _inscribed(sphere.radial_segments)
		var radius := sphere.radius * inset
		return _shape(Kind.ELLIPSOID, Vector4(radius, sphere.height * 0.5 * inset, radius, 0.0))
	return {}


## Applies the proxy's SDF parameters. Returns false when the mesh is unsupported.
static func apply(instance: GeometryInstance3D, mesh: Mesh) -> bool:
	var shape := describe(mesh)
	if shape.is_empty():
		return false
	instance.set_instance_shader_parameter(KIND_PARAMETER, int(shape["kind"]))
	instance.set_instance_shader_parameter(DIMS_PARAMETER, shape["dims"])
	return true


static func _shape(kind: Kind, dims: Vector4) -> Dictionary:
	return {"kind": kind, "dims": dims}


static func _inscribed(segments: int) -> float:
	return cos(PI / float(maxi(segments, 3)))
