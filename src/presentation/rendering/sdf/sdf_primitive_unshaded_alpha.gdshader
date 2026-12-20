// Generated variant of the SDF primitive renderer; edit sdf_primitive.gdshaderinc.
shader_type spatial;
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
// Compatibility computes directional shadow coordinates per vertex, so the
// proxy's front faces (which coincide with or tightly wrap the surface) are drawn.
render_mode cull_back, unshaded, blend_mix, depth_draw_always;
#else
// Back faces keep primitives visible while the camera is inside a proxy hull.
render_mode cull_front, unshaded, blend_mix, depth_draw_always;
#endif

#include "res://src/presentation/rendering/sdf/sdf_primitive.gdshaderinc"

void fragment() {
	vec3 hit;
	vec3 view_normal;
	float ndc_depth;
	if (!sdf_trace(MODEL_MATRIX, VIEW_MATRIX, INV_VIEW_MATRIX, PROJECTION_MATRIX, IN_SHADOW_PASS, FRAGCOORD.z, hit, view_normal, ndc_depth)) {
		discard;
	}
	DEPTH = ndc_depth;
	NORMAL = view_normal;
	// Lighting and shadow lookups use the traced surface, not the proxy hull.
	LIGHT_VERTEX = (VIEW_MATRIX * MODEL_MATRIX * vec4(hit, 1.0)).xyz;
	ALBEDO = albedo.rgb;
	ROUGHNESS = roughness;
	METALLIC = metallic;
	ALPHA = albedo.a;
}
