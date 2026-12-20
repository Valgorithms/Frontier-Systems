// Frontier Systems SDF shape library. First-party MIT code.
// Pure functions shared by the proxy renderer and the polygon-free raymarcher.
//
// Shape kinds:
//   0 box       dims.xyz = half extents (rounding = edge radius)
//   1 frustum   dims.x = bottom radius, .y = half height, .z = top radius
//   2 capsule   dims.x = radius, .y = half length of the core segment
//   3 prism     dims.xyz = half extents, .w = apex position 0..1 along x
//   4 ellipsoid dims.xyz = radii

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

float sdf_shape(int kind, vec4 dims, float rounding, vec3 p) {
	if (kind == 1) return sdf_frustum(p, dims.x, dims.y, dims.z);
	if (kind == 2) return sdf_capsule(p, dims.x, dims.y);
	if (kind == 3) return sdf_prism(p, dims.xyz, dims.w);
	if (kind == 4) return sdf_ellipsoid(p, dims.xyz);
	return sdf_box(p, dims.xyz, rounding);
}

// Object-space half extents that enclose the shape.
vec3 sdf_shape_bounds(int kind, vec4 dims) {
	if (kind == 1) {
		float r = max(dims.x, dims.z);
		return vec3(r, dims.y, r);
	}
	if (kind == 2) return vec3(dims.x, dims.y + dims.x, dims.x);
	return dims.xyz;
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

