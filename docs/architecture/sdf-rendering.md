# SDF rendering

Status: phases 1 and 2 implemented (all 3D presentation primitives and world-space text).
Phase 2, polygon-free rendering, is implemented and is the default mode.
Owner: presentation. No simulation, persistence or network contract changes.

## Goal

Render everything with signed distance fields (SDFs). Visible surfaces are
found by evaluating analytic distance functions per pixel rather than by
rasterizing triangle meshes, so silhouettes stay exact at any distance or
zoom level, shapes can later be combined with smooth CSG, and procedural art
stays first-party MIT geometry with no texture assets.

## Phase 1: SDF primitives on raster proxy hulls (`sdf_mode = "proxy"`)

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

## Phase 2: polygon-free rendering (default mode)

Requirement from the project owner: the game must render **without polygons**.
Phase 1 still rasterized one proxy hull per object. Phase 2 removes scene
geometry from rendering entirely and is now the default
(`frontier/rendering/sdf_mode = "raymarch"`; `"proxy"` keeps phase 1).

### Frame structure

```
 every _process has run
        |
 RenderingServer.frame_pre_draw -> SdfPrimitiveRenderer.pack_scene()
   per World3D (root and every own_world_3d SubViewport):
   - SdfScene packs every visible SDF primitive into a float texture
   - SdfTextScene packs every Label3D's glyphs plus the MSDF font atlas
   - mesh and label server instances are hidden (node state untouched)
        |
 Godot opaque pass draws exactly one object per world: the screen launcher
   sdf_raymarch.gdshader, once per pixel and view:
     ray from INV_PROJECTION/INV_VIEW -> trace every packed primitive
     -> nearest hit; then text planes in front of it (MSDF coverage)
     -> DEPTH, NORMAL, LIGHT_VERTEX, ALBEDO, EMISSION
   light(): Lambert + GGX, times an SDF soft-shadow ray per light
        |
 Godot continues: ambient, fog, transparent pass, tonemap, 2D UI
```

| File | Role |
| --- | --- |
| `sdf_shapes.gdshaderinc` | Shape library shared by both modes |
| `sdf_raymarch.gdshader` | Scene tracer, lighting and soft shadows |
| `sdf_scene.gd` | `SdfScene`: versioned primitive texture layout (documented in the file) |
| `sdf_text_scene.gd` | `SdfTextScene`: versioned label and glyph layout, MSDF atlas upload |
| `sdf_primitive_renderer.gd` | Mode switch, per-frame packing, raster hiding, launcher |

- **What the GPU draws.** One quad per World3D, created directly as a
  `RenderingServer` instance (no scene node), which the vertex shader pins to
  the viewport in clip space. It is a launch surface that starts one pixel shader
  per screen pixel, like Shadertoy's fullscreen pass, not scene geometry.
  `RenderingServer` frame counters in the test scene: raster meshes
  **27,214 primitives in 25 draw calls**, SDF raymarch **2 primitives in
  1 draw call**. The count doesn't grow with scene size.
- **Shadows without shadow maps.** The launcher casts no shadows and the
  hidden meshes cast none, so no shadow-map geometry is drawn either.
  `light()` marches a soft-shadow ray through the SDF primitives toward each
  light, which gives penumbrae and no acne.
- **World text is traced too.** Each `Label3D` (MSDF font) becomes a text
  plane: billboards are oriented to the viewport camera on the CPU, glyph
  rectangles and atlas UVs come from the `TextServer`, and coverage and
  outline are computed from the atlas's multichannel distance at the
  pixel's footprint. Text over a lit surface is composited inside the same
  fragment (surface albedo and specular times 1 − a, plus text as
  emission), and text over empty space blends with the solid background
  colour. Labels with non-MSDF fonts keep their quads.
- **Integration kept.** Writing `DEPTH` keeps fog and the transparent pass
  correct. Godot still supplies ambient light,
  tonemapping, XR multiview (per-view matrices) and post-processing.
  Picking and physics are unaffected because world selection and the XR
  pointer use physics ray queries against colliders.
- **Node contracts unchanged.** Presentation code and tests still build
  `MeshInstance3D` + `BoxMesh` and so on. The meshes are now only shape
  descriptions read by `SdfScene`; a primitive mesh with no material at all
  is traced with a default `SdfMaterial`. Unsupported meshes keep drawing
  as proxies rather than vanishing.
- **Materials.** Albedo is stored as authored and linearized in the shader on
  Forward+ and Mobile (Compatibility shades in sRGB, matching its
  `source_color` handling). Dielectric F0 is 0.04 (StandardMaterial3D's
  default `specular = 0.5`). Unshaded primitives become emission, and alpha
  primitives use stable screen-door transparency.
- **Verification.** Habitat captures, raster before versus raymarch after:
  overview 0.3%, context 1.0%, geometry 1.2% and terrain 2.8% of pixels
  differ by more than 16/255 on Forward+, and similar on Compatibility. The
  differences are the softer SDF shadow edges. In the primitive test scene,
  sampled pixels match within 1–5/255. In the integrated client
  (`capture_machinery_activity.gd`, own-world SubViewport with machine
  title text), 3.3% of pixels differ from proxy mode. Hardware GPU, D3D12
  and VR frame time are not measured yet.

### Exact-picture verification

`tools/godot/verify_sdf_trace.gd` follows the `frontier-render-verification`
skill. It renders a test scene (rotated, non-uniformly scaled, thin and
overlapping primitives of every kind) through debug views of the tracer
(primitive id palette, world normals, shadow toward a fixed light). It then
compares them per pixel with a CPU truth computed from the same packed
`SdfScene` rows using analytic intersections only: slabs and planes for boxes
and prisms, and quadratics for ellipsoids, capsules and cone frusta.

Results at 192×144 (Forward+ on lavapipe and Compatibility on llvmpipe,
both CPU drivers, December 2026):

| Check | Forward+ | Compatibility |
| --- | --- | --- |
| Interior holes / extras | 0 / 0 of 15,887 hit pixels | 0 / 0 |
| Silhouette pixels disagreeing | 0 of 1,971 | 0 of 1,971 |
| Normal error, mean / max | 0.31° / 0.32° (8-bit encoding) | 0.31° / 0.45° |
| Changed pixels between identical frames | 0 | 0 |
| Hard-shadow disagreement | 5 of 14,485 robust pixels | 5 of 14,485 |
| Pops over 10 camera steps (worst frame) | 0 | 0 |

Every check was seen to fail with an injected defect (`--break=`):
`steps` gave 110 holes and pops, `epsilon` failed silhouettes (4.6%) and
normals, `normal` failed normals and shadows, `jitter` changed 73 pixels
between identical frames, and `layout` failed every shape check. The
runner's first run caught a bug in the truth itself: window stretch had
skewed its rays. Not measured: hardware GPUs, D3D12, VR, or scenes beyond
the test set.

### Remaining work for phase 2

1. **Acceleration.** Each pixel currently slab-tests every primitive, plus
   one shadow ray per light. That is fine for hundreds of primitives. For
   thousands, bin primitives into screen tiles (or a world BVH or grid
   texture) and index them from the trace.
2. **Zero-primitive compute path.** On Forward+ and Mobile, a
   `CompositorEffect` compute pass can replace the launcher quad once the
   tracer also writes a depth target Godot's later passes can use.
3. **Text polish.** Oblique, non-billboard labels use the head-on pixel
   footprint, so their edges alias at grazing angles. Kerning and
   fallback-font glyphs are not applied yet.

### Scope boundary: 2D UI

Godot's 2D UI (panels, buttons, text in `Control` nodes) is drawn with
quads by the engine's canvas renderer. Making it polygon-free would mean
replacing Godot's UI system with a custom SDF-drawn UI. Decision (project
owner, December 2026): keep Godot's UI. The polygon-free requirement covers
the 3D world and world-space text, not menus and panels.

## Later phases

3. **Composite shapes.** An `SdfShape` resource tree (union, subtraction,
   intersection and smooth blends of primitives with local transforms),
   flattened into instructions in the scene texture. This replaces multi-part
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
   rendered by the same tracer from an overhead orthographic camera.

## Engine decision: stay on Godot

Recommendation: keep Godot 4.7 as the engine and own the SDF renderer inside it.

- Phase 1 shows SDF surfaces fit inside Godot's normal pipeline on all
  three renderers without engine changes.
- Polygon-free rendering (phase 2) runs inside Godot today: one screen pass
  replaces every scene mesh and shadow map while keeping Godot's ambient
  light, fog, transparency, XR, post-processing and UI. `CompositorEffect`
  and `RenderingDevice` compute are there for the next optimizations. None
  needs a fork.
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
  hold 90 fps in VR, or 60 fps on desktop, on the phase 2 tracer with acceleration.
- Godot cannot expose a frame-graph stage the world SDF needs.

Even then, the first step would be a native GDExtension renderer module, not
a new engine.
