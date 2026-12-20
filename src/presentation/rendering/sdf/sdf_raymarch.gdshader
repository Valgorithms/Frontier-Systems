// Frontier Systems polygon-free scene renderer. First-party MIT code.
//
// No scene geometry is rasterized. This shader runs once per screen pixel
// (launched by a single screen-covering quad that is placed directly in clip
// space) and ray traces every SDF primitive packed by SdfScene into
// sdf_scene_data. It writes DEPTH, NORMAL and LIGHT_VERTEX, so Godot's
// ambient light, fog, tonemapping and transparent pass still compose with it.
// Direct light and shadows are evaluated here with SDF soft-shadow rays,
// so no shadow maps (and no shadow casters) are needed.
shader_type spatial;
render_mode cull_disabled, depth_draw_always, skip_vertex_transform, shadows_disabled;

#include "res://src/presentation/rendering/sdf/sdf_shapes.gdshaderinc"

// Row layout per primitive (8 RGBA32F texels), see SdfScene.TEXELS_PER_PRIMITIVE:
//   0..2 world-to-object matrix rows   3 dims   4 albedo
//   5 (kind, roughness, metallic, flags)   6 (edge rounding, 0, 0, 0)   7 reserved
uniform sampler2D sdf_scene_data : filter_nearest, repeat_disable;
uniform int sdf_primitive_count = 0;
uniform float shadow_softness : hint_range(1.0, 64.0) = 16.0;
uniform float shadow_distance = 60.0;

const int SDF_MAX_STEPS = 96;
const int FLAG_UNSHADED = 1;
const int FLAG_ALPHA = 2;

varying vec3 v_world_hit;
varying vec3 v_world_normal;

void vertex() {
	// The quad is 2x2 in model space; map it straight onto the viewport in
	// every pass and view. It is a launch surface, not scene geometry.
	POSITION = vec4(VERTEX.xy, 0.5, 1.0);
}

struct Primitive {
	mat4 world_to_object;
	vec4 dims;
	vec4 albedo;
	int kind;
	float roughness;
	float metallic;
	int flags;
	float rounding;
};

Primitive sdf_fetch(int index) {
	Primitive p;
	vec4 r0 = texelFetch(sdf_scene_data, ivec2(0, index), 0);
	vec4 r1 = texelFetch(sdf_scene_data, ivec2(1, index), 0);
	vec4 r2 = texelFetch(sdf_scene_data, ivec2(2, index), 0);
	// Rows of the affine matrix; GLSL constructors take columns.
	p.world_to_object = transpose(mat4(r0, r1, r2, vec4(0.0, 0.0, 0.0, 1.0)));
	p.dims = texelFetch(sdf_scene_data, ivec2(3, index), 0);
	p.albedo = texelFetch(sdf_scene_data, ivec2(4, index), 0);
#if CURRENT_RENDERER != RENDERER_COMPATIBILITY
	// Match `source_color` uniforms: Forward+ and Mobile shade in linear space.
	p.albedo.rgb = mix(p.albedo.rgb / 12.92, pow((p.albedo.rgb + vec3(0.055)) / 1.055, vec3(2.4)), step(vec3(0.04045), p.albedo.rgb));
#endif
	vec4 params = texelFetch(sdf_scene_data, ivec2(5, index), 0);
	p.kind = int(params.x + 0.5);
	p.roughness = params.y;
	p.metallic = params.z;
	p.flags = int(params.w + 0.5);
	p.rounding = texelFetch(sdf_scene_data, ivec2(6, index), 0).x;
	return p;
}

float sdf_eval(Primitive p, vec3 object_point) {
	return sdf_shape(p.kind, p.dims, p.rounding, object_point);
}

// Traces one primitive along a world ray inside [t_min, t_max].
// Returns the world-space hit distance, or -1.0 on a miss.
float sdf_trace_primitive(Primitive p, vec3 origin, vec3 direction, float t_min, float t_max) {
	vec3 o = (p.world_to_object * vec4(origin, 1.0)).xyz;
	vec3 d = (p.world_to_object * vec4(direction, 0.0)).xyz;
	float stretch = length(d);
	vec3 bounds = sdf_shape_bounds(p.kind, p.dims) + vec3(1e-4);
	vec2 span = sdf_slab(o, d, bounds);
	float t = max(span.x, t_min);
	float t_end = min(span.y, t_max);
	if (t_end < t) return -1.0;
	if (span.x <= t_min && sdf_eval(p, o + d * t) < 0.0) {
		// The ray starts inside the solid: behave like back-face culling.
		return -1.0;
	}
	float scale = max(bounds.x, max(bounds.y, bounds.z));
	float epsilon = max(scale * 2e-4, 1e-5);
	for (int i = 0; i < SDF_MAX_STEPS; i++) {
		float dist = sdf_eval(p, o + d * t);
		if (dist < epsilon) return t;
		t += dist / stretch;
		if (t > t_end) break;
	}
	return -1.0;
}

vec3 sdf_world_normal(Primitive p, vec3 world_point) {
	vec3 o = (p.world_to_object * vec4(world_point, 1.0)).xyz;
	vec3 bounds = sdf_shape_bounds(p.kind, p.dims);
	float eps = max(max(bounds.x, max(bounds.y, bounds.z)) * 4e-4, 2e-5);
	vec2 k = vec2(1.0, -1.0);
	vec3 n = normalize(
		k.xyy * sdf_eval(p, o + k.xyy * eps) +
		k.yyx * sdf_eval(p, o + k.yyx * eps) +
		k.yxy * sdf_eval(p, o + k.yxy * eps) +
		k.xxx * sdf_eval(p, o + k.xxx * eps));
	// Object-space normals go to world space with the inverse transpose,
	// which for a world-to-object matrix is its transpose.
	return normalize(transpose(mat3(p.world_to_object)) * n);
}

// Screen-door transparency: stable per-pixel threshold.
float sdf_dither(vec2 frag) {
	return fract(52.9829189 * fract(dot(floor(frag), vec2(0.06711056, 0.00583715))));
}

// Soft shadow toward a light: 0 = fully shadowed, 1 = lit.
float sdf_soft_shadow(vec3 origin, vec3 direction, float max_distance) {
	float result = 1.0;
	for (int index = 0; index < sdf_primitive_count; index++) {
		Primitive p = sdf_fetch(index);
		if ((p.flags & FLAG_ALPHA) != 0) continue;
		vec3 o = (p.world_to_object * vec4(origin, 1.0)).xyz;
		vec3 d = (p.world_to_object * vec4(direction, 0.0)).xyz;
		float stretch = length(d);
		vec3 bounds = sdf_shape_bounds(p.kind, p.dims);
		// Expand the slab so the penumbra outside the solid is sampled too.
		float margin = max(bounds.x, max(bounds.y, bounds.z));
		vec2 span = sdf_slab(o, d, bounds + vec3(margin));
		float t = max(span.x, 1e-3);
		float t_end = min(span.y, max_distance);
		for (int i = 0; i < 48 && t < t_end; i++) {
			float dist = sdf_eval(p, o + d * t) / stretch;
			if (dist < 1e-4) return 0.0;
			result = min(result, shadow_softness * dist / t);
			t += clamp(dist, 0.01, 1.0);
		}
	}
	return clamp(result, 0.0, 1.0);
}

void fragment() {
	vec2 ndc = (FRAGCOORD.xy / VIEWPORT_SIZE) * 2.0 - 1.0;
	// Godot uses reversed Z on every renderer: the near plane is NDC z = 1.
	float near_z = 1.0;
	float mid_z = 0.5;
	vec4 near_view = INV_PROJECTION_MATRIX * vec4(ndc, near_z, 1.0);
	vec4 mid_view = INV_PROJECTION_MATRIX * vec4(ndc, mid_z, 1.0);
	vec3 near_world = (INV_VIEW_MATRIX * vec4(near_view.xyz / near_view.w, 1.0)).xyz;
	vec3 mid_world = (INV_VIEW_MATRIX * vec4(mid_view.xyz / mid_view.w, 1.0)).xyz;
	vec3 origin = near_world;
	vec3 direction = normalize(mid_world - near_world);

	float best_t = 1e20;
	int best = -1;
	float threshold = sdf_dither(FRAGCOORD.xy);
	for (int index = 0; index < sdf_primitive_count; index++) {
		Primitive p = sdf_fetch(index);
		float t = sdf_trace_primitive(p, origin, direction, 0.0, best_t);
		if (t < 0.0 || t >= best_t) continue;
		if ((p.flags & FLAG_ALPHA) != 0 && p.albedo.a <= threshold) continue;
		best_t = t;
		best = index;
	}
	if (best < 0) {
		discard;
	}
	Primitive hit = sdf_fetch(best);
	vec3 world_hit = origin + direction * best_t;
	vec3 world_normal = sdf_world_normal(hit, world_hit);
	v_world_hit = world_hit;
	v_world_normal = world_normal;
	vec3 view_hit = (VIEW_MATRIX * vec4(world_hit, 1.0)).xyz;
	vec4 clip = PROJECTION_MATRIX * vec4(view_hit, 1.0);
	float depth = clip.z / clip.w;
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	depth = depth * 0.5 + 0.5;
#endif
	DEPTH = depth;
	LIGHT_VERTEX = view_hit;
	NORMAL = normalize(mat3(VIEW_MATRIX) * world_normal);
	if ((hit.flags & FLAG_UNSHADED) != 0) {
		ALBEDO = vec3(0.0);
		EMISSION = hit.albedo.rgb;
		ROUGHNESS = 1.0;
		SPECULAR = 0.0;
		METALLIC = 0.0;
	} else {
		ALBEDO = hit.albedo.rgb;
		ROUGHNESS = hit.roughness;
		METALLIC = hit.metallic;
	}
}

// Direct lighting: Lambert diffuse and GGX specular with Smith visibility and
// Schlick Fresnel, matching StandardMaterial3D's defaults, times an SDF soft shadow.
void light() {
	float n_dot_l = clamp(dot(NORMAL, LIGHT), 0.0, 1.0);
	if (n_dot_l > 0.0) {
		vec3 world_light = normalize(mat3(INV_VIEW_MATRIX) * LIGHT);
		float reach = LIGHT_IS_DIRECTIONAL ? shadow_distance : min(shadow_distance, 20.0);
		float shadow = sdf_soft_shadow(v_world_hit + v_world_normal * 2e-3, world_light, reach);
		vec3 radiance = LIGHT_COLOR * ATTENUATION * shadow;
		DIFFUSE_LIGHT += n_dot_l * radiance * (1.0 / PI) * (1.0 - METALLIC);
		vec3 half_vector = normalize(LIGHT + VIEW);
		float n_dot_v = clamp(dot(NORMAL, VIEW), 1e-4, 1.0);
		float n_dot_h = clamp(dot(NORMAL, half_vector), 0.0, 1.0);
		float l_dot_h = clamp(dot(LIGHT, half_vector), 0.0, 1.0);
		float alpha = max(ROUGHNESS * ROUGHNESS, 0.002);
		float a2 = alpha * alpha;
		float denom = n_dot_h * n_dot_h * (a2 - 1.0) + 1.0;
		float distribution = a2 / (PI * denom * denom);
		float visibility = 0.5 / (n_dot_l * sqrt(n_dot_v * n_dot_v * (1.0 - a2) + a2) + n_dot_v * sqrt(n_dot_l * n_dot_l * (1.0 - a2) + a2));
		vec3 f0 = mix(vec3(0.04), ALBEDO, METALLIC);
		vec3 fresnel = f0 + (vec3(1.0) - f0) * pow(1.0 - l_dot_h, 5.0);
		SPECULAR_LIGHT += distribution * visibility * fresnel * n_dot_l * radiance;
	}
}
