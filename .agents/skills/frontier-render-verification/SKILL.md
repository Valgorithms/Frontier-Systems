---
name: frontier-render-verification
description: Procedure for verifying any change to Frontier Systems SDF tracing, shading or render data layouts against an exact second picture, with checks that are shown to fail. Use before claiming a renderer, shader, scene-packing or text-tracing change works.
---

# Render verification

A renderer change is verified only when its output agrees with an answer
worked out another way, and each check has been seen to fail. Screenshots
that "look right" are evidence for a reviewer, not a verification.

The approach follows lessons from mote (3merillon/mote, MIT, read at
c0f0807; see `docs/research/reference-manifest.csv`). The procedure and code
here are the project's own.

## 1. Draw an exact second picture

- Compute the truth with code that shares none of the tracer's shortcuts. For
  SDF primitives, use analytic ray intersection where it exists (slabs and
  convex planes for boxes and prisms, quadratics for spheres) and a dense
  fixed-step march with bisection elsewhere. Never use the sphere tracer, its
  step rule or its epsilon.
- Compare like with like: the same camera, viewport size and pixel centres,
  the same packed scene data (read the layout, don't re-derive it), and
  per-pixel answers the GPU can output exactly (a primitive id palette, and
  encoded normals). Lit colour is compared last, separately.
- The raster mesh baseline (`sdf_mode = "proxy"` or plain meshes) exists only
  while shapes are single primitives. Composite shapes have no mesh twin, so
  the exact picture is the long-term baseline.
- The truth code has bugs too. Save both pictures and a difference map, and
  look at them before believing either.

## 2. Make every check fail once

For each check, inject a defect the check should catch (too few march steps,
a wrong epsilon, a flipped normal, an off-by-one in the packed layout), run
it, and record that it failed and by how much. Remove the defect and record
the pass. A check that has never failed doesn't count.

## 3. Count what goes wrong, not just the average

- **Holes**: pixels where the truth hits and the tracer misses, or the
  tracer hits a different primitive. Report the count and where they are.
- **Extras**: tracer hits where the truth sees background.
- **Stillness**: draw the same frame twice with nothing moving; any changed
  pixel is a failure (dither, uninitialized data, frame-order bugs).
- **Pops**: move the camera in small steps. Pixels whose answer changes
  between frames where the truth's answer doesn't are pops. Count them per
  frame and keep the worst frame.
- **Light apart from shape**: check shape first (ids, depth, normals). Only
  then compare shading, with the shape errors masked out, so a lighting
  change isn't mistaken for a shape change or the reverse. Check shadows
  with rays toward the light computed by the truth code.

## 4. One layout definition

The packed texture layouts (`SdfScene`, `SdfTextScene`) are declared once,
with a version, and both the GDScript packer and the shader follow that one
declaration. A headless test packs known values and reads them back by the
documented offsets. Change the layout version with any layout change.

## 5. Report honestly

State what was measured, on which renderer, driver and device, at what
resolution, and with which scene. Examples: "Forward+ on lavapipe (CPU
Vulkan), 256×192, test scene, 0 holes", or "not measured on a GPU". Never
present software-rasterizer timings as performance. Say which checks were
seen to fail and how. Keep thresholds in the check, not in the report.

## In this repository

- Graphical runner: `tools/godot/verify_sdf_trace.gd` (added with the
  polygon-free renderer, PR 164). Run it with a real
  display or under `xvfb-run`, for both `--rendering-method forward_plus`
  and `gl_compatibility`. It prints holes, extras, stillness, pops and
  normal error, and `--break=<defect>` injects each defect.
- Headless layout and packing checks: `tests/godot/sdf_primitive_rendering_test.gd`.
- Design and current limits: `docs/architecture/sdf-rendering.md`.
