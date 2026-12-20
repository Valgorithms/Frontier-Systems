# SDF rendering

Status: phase 1 implemented (all 3D presentation primitives and world-space text).
Owner: presentation. No simulation, persistence or network contract changes.

## Goal

Render everything with signed distance fields (SDFs). Visible surfaces are
found by evaluating analytic distance functions per pixel rather than by
rasterizing triangle meshes, so silhouettes stay exact at any distance or
zoom level, shapes can later be combined with smooth CSG, and procedural art
stays first-party MIT geometry with no texture assets.

## Phase 1: SDF primitives on raster proxy hulls (this change)

Every `MeshInstance3D` the client builds keeps its `BoxMesh`, `CylinderMesh`,
`CapsuleMesh`, `PrismMesh` or `SphereMesh` as a **proxy hull**. The GPU still
needs some geometry to know which pixels to shade, so the hull only bounds
the shape. Its material is an `SdfMaterial`, whose shader:

1. Casts the camera ray through the pixel in object space and clips it to the
   shape bounds with a slab test.
2. Sphere traces the analytic SDF of the same primitive (box, cone frustum,
   capsule, triangular prism, ellipsoid), up to 96 steps.
3. Discards misses. On a hit it writes `DEPTH`, `NORMAL` and `LIGHT_VERTEX`,
   so Godot's own lighting, shadows, fog, SSAO and post-processing treat the
   traced surface like any other opaque surface.

| File | Role |
| --- | --- |
| `src/presentation/rendering/sdf/sdf_primitive.gdshaderinc` | Distance functions, tracer, depth and normal reconstruction |
| `src/presentation/rendering/sdf/sdf_primitive_*.gdshader` | Render-mode variants: lit, lit_alpha, unshaded, unshaded_alpha |
| `src/presentation/rendering/sdf/sdf_material.gd` | `SdfMaterial`: the `StandardMaterial3D` subset presentation uses (`albedo_color`, `roughness`, `metallic`, `shading_mode`, `transparency`) plus `edge_rounding` |
| `src/presentation/rendering/sdf/sdf_shape_binding.gd` | Converts a proxy mesh into per-instance `sdf_kind`/`sdf_dims` shader parameters |
| `src/presentation/rendering/sdf/sdf_primitive_renderer.gd` | Autoload `SdfPrimitiveRenderer`: binds and re-binds instances when proxies are added, resized or replaced |

Design rules:

- **Shape is per instance, appearance is per material.** Shape parameters are
  `instance uniform`s, so one `SdfMaterial` can be shared by every part of an
  inventory silhouette and the whole-item highlight still works.
- **The SDF stays inside the proxy.** Boxes and prisms match exactly. Faceted
  round proxies use their inscribed radius (`r·cos(π/segments)`), so picking
  envelopes, collision shapes and tests that measure mesh AABBs keep their
  meaning.
- **Shadows.** Shadow passes write the far (exit) surface of the solid. Lit
  faces then never self-shadow (no acne), while the silhouette, and so the
  cast shadow, is unchanged. Depth is written relative to the rasterized proxy
  fragment, so each pass keeps its own bias and depth-range convention.
- **Renderer support.** Forward+ (default) and Mobile (VR) rasterize proxy
  back faces, so shapes stay visible when the camera is inside a hull.
  Compatibility computes directional shadow coordinates per vertex, so it
  rasterizes front faces instead. If the eye is inside a solid, nothing is
  drawn, which matches raster back-face culling (for example a first-person
  camera inside the walker's head).
- **Failure behaviour.** A mesh without an analytic SDF is never hidden. It
  is counted as `unsupported` in `SdfPrimitiveRenderer.stats()` and, until it
  is bound, renders as a unit box. `tests/godot/sdf_primitive_rendering_test.gd`
  fails if any presentation script creates a `StandardMaterial3D` or
  `ORMMaterial3D`.
- **Profiling.** `SdfPrimitiveRenderer.stats()` returns `tracked`, `bound`,
  `unsupported`, `msdf_labels` and the cumulative `syncs`. Binding runs once per frame
  and only touches instances whose mesh or material changed.

World text is SDF too: `SdfPrimitiveRenderer` gives every `Label3D` that has no
explicit font a shared multichannel-SDF copy of the default font, so labels
stay sharp at any distance and angle. 2D UI text is not switched yet. Turning
on `gui/theme/default_font_multichannel_signed_distance_field` changes 2D
glyph metrics, and seven layout tests for wrapped panels and cards fail. That
switch needs its own layout pass.

Verification: the habitat captures (`tools/godot/capture_habitat_visual_readability.gd`)
were rendered before and after on Forward+ (Vulkan, lavapipe) and
Compatibility (OpenGL, llvmpipe). Fewer than 1% of pixels differ by more than
16/255 in the overview, geometry and terrain views, and 2.6% in the labelled
context view. Hardware GPU, D3D12 and VR acceptance are not claimed yet.

Not SDF yet: 2D UI text (see above), UI panel backgrounds (`StyleBoxFlat`, already resolution-independent
analytic rectangles), the solid-colour environment background, and colliders
(Jolt primitives, which are not rendered).

## Later phases

2. **Composite shapes.** An `SdfShape` resource tree (union, subtraction,
   intersection and smooth blends of primitives with local transforms),
   flattened into a small instruction array that a single proxy evaluates.
   This replaces multi-mesh silhouettes with one traced object, adds real
   cut-outs (door openings, ports, bevels) and keeps a data-driven, versioned
   definition alongside the existing catalogs.
3. **World SDF.** A sparse brick or clipmap distance volume baked with
   `RenderingDevice` compute from the shape list. It feeds soft shadows,
   ambient occlusion and reflections, and deformable regolith: excavation and
   fill become SDF edits that match the terrain-parcel gameplay. Opaque
   objects can then move from per-object proxies to one full-screen trace in a
   `CompositorEffect` that writes depth.
4. **Top-down 2D mode.** Civ13, Space Station 13 and Pocket Stronghold are
   tile-based top-down games. Their remakes can use the same SDF vocabulary in
   2D `CanvasItem` shaders (tiles, walls, items and lighting from 2D distance
   fields, plus Godot's built-in 2D SDF for occluders), rather than sprite
   sheets.

## Engine decision: stay on Godot

Recommendation: keep Godot 4.7 as the engine and own the SDF renderer inside it.

- Phase 1 shows the requirement fits inside Godot's normal pipeline: the
  traced surfaces receive Godot's lighting, shadows and post-processing
  without engine changes, on all three renderers.
- Phases 2 and 3 have supported extension points: shader includes, instance
  uniforms, `RenderingDevice` compute and `CompositorEffect`. None needs a fork.
- A custom engine would first have to replace what the project already relies
  on: Jolt physics, OpenXR (Quest 3), GodotSteam, headless world hosts,
  Windows and Linux exports in CI, input, audio, UI and the editor, plus 214
  typed GDScript files of simulation and presentation. That is years of work
  before any SDF or gameplay progress, and it would add a second
  maintenance burden.
- The remake goal (everything possible from Civ13, Pocket Stronghold and
  Space Station 13) is gameplay and simulation scope. It is limited by
  systems work, not by the engine: tile grids, atmospherics, power and
  machinery all map onto the existing fixed-tick, server-authoritative core.

Revisit the decision only if one of these measured triggers occurs:
- A representative station scene with about 5,000 traced primitives cannot
  hold 90 fps in VR, or 60 fps on desktop, after phase 3's single-pass trace.
- Godot cannot expose a frame-graph stage the world SDF needs.

Even then, the first step would be a native GDExtension renderer module, not
a new engine.
