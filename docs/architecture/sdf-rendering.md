# SDF rendering

Status: phase 1 implemented (all 3D presentation primitives and world-space text).
Phase 2, polygon-free rendering, is planned below.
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

## Phase 2: polygon-free rendering (next)

Requirement from the project owner: the game must render **without polygons**.
Phase 1 still rasterizes proxy hulls to find which pixels to shade, so it is a
stepping stone. Phase 2 removes scene geometry from the GPU entirely.

### Frame structure

```
 SdfScene (CPU, once per frame, dirty-tracked)
   collect primitives, lights, camera  ->  packed storage buffers
        |
 CompositorEffect, callback PRE_TRANSPARENT (Forward+ and Mobile)
   pass 1  tile binning (compute): project each primitive's world AABB,
           write per 16x16-pixel tile candidate lists
   pass 2  trace + shade (compute, one thread per pixel and view):
           sphere trace min(SDF of tile candidates), shade, then write
           the colour image and the depth buffer
        |
 Godot continues: transparent pass, fog, glow, tonemap, UI
```

- **No mesh is drawn.** Compute shaders write the colour and depth images
  directly through `RenderingDevice`. No vertex or index buffer is involved,
  not even a fullscreen triangle. Writing depth keeps Godot's later passes
  (transparency, fog, post-processing) and `Camera3D.unproject` correct.
- **Scene data.** A new `SdfPrimitive3D` (a `Node3D`) holds a shape kind,
  dimensions and an `SdfMaterial`. `SdfScene` packs each primitive as a world
  to object 3x4 matrix, kind, dims, albedo, roughness, metallic and flags,
  and uploads only when something changed. Migration reuses Phase 1:
  existing `MeshInstance3D` + `BoxMesh` call sites are read as shape
  descriptions, and their raster instances are removed from the
  `RenderingServer` scenario, so tests that inspect `mesh.size` keep working
  while nothing is rasterized. Call sites then move to `SdfPrimitive3D`
  file by file.
- **Lighting is ours.** Without rasterized surfaces, Godot's light pipeline
  doesn't run for the scene, so pass 2 shades it: `DirectionalLight3D`,
  `OmniLight3D` and `SpotLight3D` nodes are collected into a light buffer,
  ambient light comes from the active `Environment`, shading is GGX/Lambert
  to match `StandardMaterial3D`, and shadows and ambient occlusion are traced
  through the SDF (soft shadows for free, no shadow maps or acne).
- **Acceleration.** Tile binning bounds per-pixel cost by local density
  rather than scene size. Later, phase 4's world SDF volume replaces most
  analytic evaluations for distant geometry.
- **Picking and physics are unaffected.** World selection and the XR
  pointer already use physics ray queries against colliders, not rendered
  geometry.
- **XR.** The compute passes loop over the render buffers' view count, so
  stereo/multiview works the same way.
- **Compatibility renderer.** OpenGL has no `RenderingDevice` or compute
  stage. There, the same tracing code runs in a fragment shader over one
  fullscreen triangle: one primitive per frame instead of one per object,
  used only for the graphical CI captures and low-end fallback. Forward+ and
  Mobile, the shipping renderers, draw zero polygons.
- **World text.** `Label3D` draws textured quads. Phase 2 moves world text
  into pass 2: each label becomes a plane SDF sampled from the same MSDF
  glyph atlas, so text needs no quads either.
- **Switch-over.** A project setting `frontier/rendering/sdf_mode`
  (`proxy` | `raymarch`) selects the path while both exist. Captures in both
  modes are compared like phase 1. The proxy path is deleted once raymarch
  passes the render checks and VR frame-time budget.

### Scope boundary: 2D UI

Godot's 2D UI (panels, buttons, text in `Control` nodes) is drawn with
quads by the engine's canvas renderer. Making it polygon-free would mean
replacing Godot's UI system with a custom SDF-drawn UI. This phase keeps
Godot UI unless the owner decides otherwise.

### Phase 2 tasks

1. `SdfScene` packing and `SdfPrimitive3D`, with headless tests for the
   buffer layout (versioned, documented here).
2. `CompositorEffect` skeleton writing a debug colour and depth from one
   primitive, verified with Forward+ captures.
3. Tile binning and multi-primitive tracing, at parity with phase 1 captures.
4. Lighting: directional, omni and spot lights, ambient, SDF soft shadows and AO.
5. Remove raster instances (`sdf_mode = raymarch`), plus the Compatibility
   fullscreen fallback.
6. World text in the trace pass, then delete the proxy path.

## Later phases

3. **Composite shapes.** An `SdfShape` resource tree (union, subtraction,
   intersection and smooth blends of primitives with local transforms),
   flattened into instructions in the scene buffer. This replaces multi-part
   silhouettes with one traced object, adds real cut-outs (door openings,
   ports, bevels) and keeps a data-driven, versioned definition alongside the
   existing catalogs.
4. **World SDF.** A sparse brick or clipmap distance volume baked with
   `RenderingDevice` compute from the shape list. It accelerates distant
   tracing, feeds wider soft shadows, AO and reflections, and supports
   deformable regolith: excavation and fill become SDF edits that match the
   terrain-parcel gameplay.
5. **Top-down 2D mode.** Civ13, Space Station 13 and Pocket Stronghold are
   tile-based top-down games. Their remakes can use the same SDF vocabulary
   in 2D (tiles, walls, items and lighting from 2D distance fields),
   rendered by the same compute path from an overhead orthographic camera.

## Engine decision: stay on Godot

Recommendation: keep Godot 4.7 as the engine and own the SDF renderer inside it.

- Phase 1 shows SDF surfaces fit inside Godot's normal pipeline on all
  three renderers without engine changes.
- Polygon-free rendering (phase 2) also has supported extension points:
  `CompositorEffect` and `RenderingDevice` compute can replace the opaque
  scene pass while keeping Godot's transparency, post-processing, XR and UI.
  None needs a fork.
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
  hold 90 fps in VR, or 60 fps on desktop, on the phase 2 compute path.
- Godot cannot expose a frame-graph stage the world SDF needs.

Even then, the first step would be a native GDExtension renderer module, not
a new engine.
