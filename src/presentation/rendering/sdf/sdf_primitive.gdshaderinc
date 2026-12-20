// Frontier Systems SDF primitive renderer. First-party MIT code.
//
// Each MeshInstance3D keeps its primitive mesh as a conservative raster proxy
// (bounding hull). The visible surface is found by sphere tracing the analytic
// signed distance field of the same primitive in object space, then written
// back through DEPTH and NORMAL so Godot lighting, shadows, fog and post
// processing treat it like any other opaque surface.
//
// Shape kinds (instance uniform sdf_kind):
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

varying vec3 v_object;

float sdf_segment_2d(vec2 p, vec2 a, vec2 b) {
	vec2 ab = b - a;
	float along = clamp(dot(p - a, ab) / max(dot(ab, ab), 1e-12), 0.0, 1.0);
	return length(p - (a + ab * along));
}

float sdf_cross_2d(vec2 a, vec2 b) {
	return a.x * b.y - a.y * b.x;
}

// Signed distance to a counter-clockwise triangle.
float sdf_triangle_2d(vec2 p, vec2 a, vec2 b, vec2 c) {
	float d = min(sdf_segment_2d(p, a, b), min(sdf_segment_2d(p, b, c), sdf_segment_2d(p, c, a)));
	bool inside = sdf_cross_2d(b - a, p - a) >= 0.0 && sdf_cross_2d(c - b, p - b) >= 0.0 && sdf_cross_2d(a - c, p - c) >= 0.0;
	return inside ? -d : d;
}

// Combine a 2D cross-section distance with a symmetric extrusion distance.
float sdf_extrude(float section, float slab) {
	vec2 w = vec2(section, slab);
	return min(max(w.x, w.y), 0.0) + length(max(w, vec2(0.0)));
}

float sdf_box(vec3 p, vec3 half_extents, float rounding) {
	float r = min(rounding, min(half_extents.x, min(half_extents.y, half_extents.z)));
	vec3 q = abs(p) - (half_extents - vec3(r));
	return length(max(q, vec3(0.0))) + min(max(q.x, max(q.y, q.z)), 0.0) - r;
}

// Cone frustum around +Y as a revolved trapezoid in (radius, height) space.
float sdf_frustum(vec3 p, float bottom_radius, float half_height, float top_radius) {
	vec2 q = vec2(length(p.xz), p.y);
	vec2 bottom_axis = vec2(0.0, -half_height);
	vec2 bottom_rim = vec2(bottom_radius, -half_height);
	vec2 top_rim = vec2(top_radius, half_height);
	vec2 top_axis = vec2(0.0, half_height);
	float d = min(sdf_segment_2d(q, bottom_axis, bottom_rim), min(sdf_segment_2d(q, bottom_rim, top_rim), sdf_segment_2d(q, top_rim, top_axis)));
	float along = clamp((q.y + half_height) / max(2.0 * half_height, 1e-6), 0.0, 1.0);
	bool inside = abs(q.y) <= half_height && q.x <= mix(bottom_radius, top_radius, along);
	return inside ? -d : d;
}

float sdf_capsule(vec3 p, float radius, float core_half_length) {
	return length(p - vec3(0.0, clamp(p.y, -core_half_length, core_half_length), 0.0)) - radius;
}

float sdf_prism(vec3 p, vec3 half_extents, float apex) {
	vec2 a = vec2(-half_extents.x, -half_extents.y);
	vec2 b = vec2(half_extents.x, -half_extents.y);
	vec2 c = vec2(mix(-half_extents.x, half_extents.x, apex), half_extents.y);
	return sdf_extrude(sdf_triangle_2d(p.xy, a, b, c), abs(p.z) - half_extents.z);
}

// Conservative ellipsoid bound (exact for spheres).
float sdf_ellipsoid(vec3 p, vec3 radii) {
	vec3 r = max(radii, vec3(1e-6));
	float k0 = length(p / r);
	float k1 = length(p / (r * r));
	return k1 > 0.0 ? k0 * (k0 - 1.0) / k1 : -min(r.x, min(r.y, r.z));
}

float sdf_scene(vec3 p) {
	if (sdf_kind == 1) return sdf_frustum(p, sdf_dims.x, sdf_dims.y, sdf_dims.z);
	if (sdf_kind == 2) return sdf_capsule(p, sdf_dims.x, sdf_dims.y);
	if (sdf_kind == 3) return sdf_prism(p, sdf_dims.xyz, sdf_dims.w);
	if (sdf_kind == 4) return sdf_ellipsoid(p, sdf_dims.xyz);
	return sdf_box(p, sdf_dims.xyz, edge_rounding);
}

vec3 sdf_bounds() {
	if (sdf_kind == 1) {
		float r = max(sdf_dims.x, sdf_dims.z);
		return vec3(r, sdf_dims.y, r);
	}
	if (sdf_kind == 2) return vec3(sdf_dims.x, sdf_dims.y + sdf_dims.x, sdf_dims.x);
	return sdf_dims.xyz;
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

// Ray/box slab test. Returns (enter, exit); exit < enter means a miss.
vec2 sdf_slab(vec3 origin, vec3 direction, vec3 half_extents) {
	vec3 inv = 1.0 / direction;
	vec3 t0 = (-half_extents - origin) * inv;
	vec3 t1 = (half_extents - origin) * inv;
	vec3 lo = min(t0, t1);
	vec3 hi = max(t0, t1);
	return vec2(max(max(lo.x, lo.y), lo.z), min(min(hi.x, hi.y), hi.z));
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
