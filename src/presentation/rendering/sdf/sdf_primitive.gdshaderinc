// Frontier Systems SDF primitive renderer. First-party MIT code.
//
// Each MeshInstance3D keeps its primitive mesh as a conservative raster proxy
// (bounding hull). The visible surface is found by sphere tracing the analytic
// signed distance field of the same primitive in object space, then written
// back through DEPTH and NORMAL so Godot lighting, shadows, fog and post
// processing treat it like any other opaque surface.
//
// Shape kinds and dims: see sdf_shapes.gdshaderinc (instance uniform sdf_kind):
//   0 box       sdf_dims.xyz = half extents
//   1 frustum   sdf_dims.x = bottom radius, .y = half height, .z = top radius
//   2 capsule   sdf_dims.x = radius, .y = half length of the core segment
//   3 prism     sdf_dims.xyz = half extents, .w = apex position 0..1 along x
//   4 ellipsoid sdf_dims.xyz = radii

instance uniform int sdf_kind = 0;
instance uniform vec4 sdf_dims = vec4(0.5, 0.5, 0.5, 0.5);

uniform vec4 albedo : source_color = vec4(1.0);
uniform float roughness : hint_range(0.0, 1.0) = 1.0;
uniform float metallic : hint_range(0.0, 1.0) = 0.0;
uniform float edge_rounding : hint_range(0.0, 0.5) = 0.0;

const int SDF_MAX_STEPS = 96;

#include "res://src/presentation/rendering/sdf/sdf_shapes.gdshaderinc"

varying vec3 v_object;

float sdf_scene(vec3 p) {
	return sdf_shape(sdf_kind, sdf_dims, edge_rounding, p);
}

vec3 sdf_bounds() {
	return sdf_shape_bounds(sdf_kind, sdf_dims);
}

vec3 sdf_normal(vec3 p, float eps) {
	// Tetrahedral central differences: four evaluations.
	vec2 k = vec2(1.0, -1.0);
	return normalize(
		k.xyy * sdf_scene(p + k.xyy * eps) +
		k.yyx * sdf_scene(p + k.yyx * eps) +
		k.yxy * sdf_scene(p + k.yxy * eps) +
		k.xxx * sdf_scene(p + k.xxx * eps));
}

void vertex() {
	v_object = VERTEX;
}

// Sphere traces the primitive. Returns false on a miss (caller discards).
// In shadow passes the far (exit) surface is written instead of the near one:
// closed solids then never self-shadow their lit faces (no acne), while the
// silhouette, and therefore the cast shadow, is unchanged.
bool sdf_trace(mat4 model, mat4 view, mat4 inv_view, mat4 projection, bool exit_surface, float fragment_depth, out vec3 hit, out vec3 view_normal, out float ndc_depth) {
	mat4 inv_model = inverse(model);
	bool orthographic = projection[3][3] == 1.0;
	vec3 direction;
	vec3 origin;
	if (orthographic) {
		direction = normalize((inv_model * vec4(-inv_view[2].xyz, 0.0)).xyz);
		origin = v_object;
	} else {
		origin = (inv_model * vec4(inv_view[3].xyz, 1.0)).xyz;
		direction = normalize(v_object - origin);
	}
	vec3 bounds = sdf_bounds() + vec3(1e-4);
	vec2 span = sdf_slab(origin, direction, bounds);
	if (orthographic) {
		// Back faces are rasterized; the entry point may lie behind the proxy fragment.
		span.x = max(span.x, -1e4);
	} else {
		span.x = max(span.x, 0.0);
	}
	if (span.y < span.x) return false;
	float scale = max(bounds.x, max(bounds.y, bounds.z));
	float epsilon = max(scale * 2e-4, 1e-5);
	vec3 start = origin + direction * span.x;
	vec3 step_direction = direction;
	float length_limit = span.y - span.x;
	if (exit_surface) {
		start = origin + direction * span.y;
		step_direction = -direction;
	}
	if (!exit_surface && span.x <= 0.0 && sdf_scene(start) < 0.0) {
		// The eye is inside the solid: match raster back-face culling and show nothing.
		return false;
	}
	float t = 0.0;
	bool found = false;
	for (int i = 0; i < SDF_MAX_STEPS; i++) {
		float d = sdf_scene(start + step_direction * t);
		if (d < epsilon) {
			found = true;
			break;
		}
		t += d;
		if (t > length_limit) break;
	}
	if (!found) return false;
	hit = start + step_direction * t;
	vec3 object_normal = sdf_normal(hit, epsilon * 2.0);
	mat3 normal_matrix = transpose(mat3(inv_model));
	view_normal = normalize(mat3(view) * normalize(normal_matrix * object_normal));
	// Depth is written relative to the rasterized proxy fragment so any bias,
	// pancaking or depth-range convention the pass applied is preserved.
	vec4 clip_hit = projection * view * model * vec4(hit, 1.0);
	vec4 clip_proxy = projection * view * model * vec4(v_object, 1.0);
	float ndc_delta = clip_hit.z / clip_hit.w - clip_proxy.z / clip_proxy.w;
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	// OpenGL maps NDC depth -1..1 onto window depth 0..1.
	ndc_delta *= 0.5;
#endif
	ndc_depth = fragment_depth + ndc_delta;
	return true;
}
