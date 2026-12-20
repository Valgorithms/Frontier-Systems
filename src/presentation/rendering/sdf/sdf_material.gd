extends ShaderMaterial
class_name SdfMaterial

## Surface appearance for SDF-rendered primitives.
##
## Mirrors the subset of StandardMaterial3D that presentation code uses so a
## material can be swapped without touching callers. Shape data is not stored
## here: it is per-instance (see SdfShapeBinding), so one material can be
## shared by every part of a silhouette for whole-item highlighting.

const SHADERS: Dictionary = {
	"lit": preload("res://src/presentation/rendering/sdf/sdf_primitive_lit.gdshader"),
	"lit_alpha": preload("res://src/presentation/rendering/sdf/sdf_primitive_lit_alpha.gdshader"),
	"unshaded": preload("res://src/presentation/rendering/sdf/sdf_primitive_unshaded.gdshader"),
	"unshaded_alpha": preload("res://src/presentation/rendering/sdf/sdf_primitive_unshaded_alpha.gdshader"),
}

var albedo_color: Color = Color.WHITE:
	set(value):
		albedo_color = value
		set_shader_parameter(&"albedo", value)
var roughness: float = 1.0:
	set(value):
		roughness = clampf(value, 0.0, 1.0)
		set_shader_parameter(&"roughness", roughness)
var metallic: float = 0.0:
	set(value):
		metallic = clampf(value, 0.0, 1.0)
		set_shader_parameter(&"metallic", metallic)
## World-unit edge radius for boxes. Rounding stays inside the proxy envelope.
var edge_rounding: float = 0.0:
	set(value):
		edge_rounding = maxf(value, 0.0)
		set_shader_parameter(&"edge_rounding", edge_rounding)
## BaseMaterial3D.ShadingMode; per-pixel and per-vertex both select the lit variant.
var shading_mode: int = BaseMaterial3D.SHADING_MODE_PER_PIXEL:
	set(value):
		shading_mode = value
		_select_variant()
## BaseMaterial3D.Transparency; any non-disabled mode selects the blended variant.
var transparency: int = BaseMaterial3D.TRANSPARENCY_DISABLED:
	set(value):
		transparency = value
		_select_variant()


func _init() -> void:
	_select_variant()
	set_shader_parameter(&"albedo", albedo_color)
	set_shader_parameter(&"roughness", roughness)
	set_shader_parameter(&"metallic", metallic)
	set_shader_parameter(&"edge_rounding", edge_rounding)


static func with_color(color: Color, surface_roughness: float = 1.0) -> SdfMaterial:
	var result := SdfMaterial.new()
	result.albedo_color = color
	result.roughness = surface_roughness
	return result


func variant_name() -> String:
	var base := "unshaded" if shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED else "lit"
	return base + ("_alpha" if transparency != BaseMaterial3D.TRANSPARENCY_DISABLED else "")


func _select_variant() -> void:
	shader = SHADERS[variant_name()]
