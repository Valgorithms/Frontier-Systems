extends RefCounted
class_name SdfScene

## Packs SDF primitives into a float texture for the polygon-free raymarcher.
##
## Layout version 1: one row per primitive, TEXELS_PER_PRIMITIVE RGBA32F texels.
##   0..2  world-to-object affine matrix rows (x, y, z)
##   3     shape dims (see SdfShapeBinding.Kind)
##   4     albedo RGBA (sRGB, as authored)
##   5     kind, roughness, metallic, flags (FLAG_*)
##   6     edge rounding, 0, 0, 0
##   7     reserved (zero)
## Derived each frame from presentation nodes; never persisted.

const LAYOUT_VERSION: int = 1
const TEXELS_PER_PRIMITIVE: int = 8
const FLOATS_PER_PRIMITIVE: int = TEXELS_PER_PRIMITIVE * 4
const FLAG_UNSHADED: int = 1
const FLAG_ALPHA: int = 2

var texture: ImageTexture
var count: int = 0
var _floats := PackedFloat32Array()


## Packs one primitive. `world` is its global transform; returns false when
## the transform cannot be inverted (zero scale), so the primitive is skipped.
func add(world: Transform3D, kind: int, dims: Vector4, material: SdfMaterial) -> bool:
	if is_zero_approx(world.basis.determinant()):
		return false
	var inverse := world.affine_inverse()
	var b := inverse.basis
	var o := inverse.origin
	var flags := 0
	if material.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED:
		flags |= FLAG_UNSHADED
	if material.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
		flags |= FLAG_ALPHA
	# Stored as authored (sRGB); the shader linearizes where the renderer needs it.
	var c := material.albedo_color
	_floats.append_array([
		b.x.x, b.y.x, b.z.x, o.x,
		b.x.y, b.y.y, b.z.y, o.y,
		b.x.z, b.y.z, b.z.z, o.z,
		dims.x, dims.y, dims.z, dims.w,
		c.r, c.g, c.b, c.a,
		float(kind), material.roughness, material.metallic, float(flags),
		material.edge_rounding, 0.0, 0.0, 0.0,
		0.0, 0.0, 0.0, 0.0,
	])
	count += 1
	return true


func clear() -> void:
	_floats.clear()
	count = 0


## Uploads the packed rows. The texture keeps at least one row so the shader
## always has a valid sampler; `count` tells it how many rows are live.
func commit() -> ImageTexture:
	var rows := maxi(count, 1)
	var data := _floats.duplicate()
	if count == 0:
		data.resize(FLOATS_PER_PRIMITIVE)
		data.fill(0.0)
	var image := Image.create_from_data(TEXELS_PER_PRIMITIVE, rows, false, Image.FORMAT_RGBAF, data.to_byte_array())
	if texture != null and texture.get_height() == rows:
		texture.update(image)
	else:
		texture = ImageTexture.create_from_image(image)
	return texture


## Floats for row `index`, for tests and diagnostics.
func row(index: int) -> PackedFloat32Array:
	return _floats.slice(index * FLOATS_PER_PRIMITIVE, (index + 1) * FLOATS_PER_PRIMITIVE)
