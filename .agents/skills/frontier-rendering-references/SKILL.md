---
name: frontier-rendering-references
description: Outside references for Frontier Systems SDF, raymarching and shader work, and CC0 sources for materials and environment maps, with the license and art-policy limits that apply to each. Use when planning or writing SDF or shader rendering code, or when choosing a third-party shader, texture or HDRI.
---

# Rendering references

Lookup sources for rendering work, each read on 2026-12-20. They are leads,
not project evidence: a source that shapes a requirement is recorded in
`docs/research/reference-manifest.csv`, and a question worth testing follows
[docs/research/README.md](../../../docs/research/README.md).

Read the one or two entries that match the task, not the whole list. If you
know a better source or approach than these, say so and propose it before
writing code.

## SDF and raymarching

- [Distance functions](https://iquilezles.org/articles/distfunctions/) by
  Inigo Quilez: 3D primitives, each marked exact or bound; rounding, onion
  shells and elongation; revolution and extrusion from 2D shapes; union,
  subtraction and intersection with smooth variants; repetition (infinite and
  clamped); displacement, twist and bend. Note which results are only a bound:
  the article warns that bounds and deformations make marching less accurate.
- [Raymarching distance fields](https://iquilezles.org/articles/raymarchingdf/)
  by the same author: a history of the technique and notes on about 40 of his
  published scenes, naming what each uses (soft shadows, ambient occlusion,
  smooth minimum, domain repetition, normals, step size control, antialiased
  edges, terrain, characters). Use it to find a worked example of a technique.
- [mote](https://github.com/3merillon/mote) by 3merillon (MIT, read at
  commit `c0f0807`): a WebGPU (TypeScript, WGSL) engine that samples a
  distance-field world once into small discs. It runs in desktop Chrome only,
  draws terrain only, and uses hidden helper triangles, so it is a study
  source, not something to adopt. Worth reading in `AGENTS.md` and
  `docs/log.md`: checks against an exact second picture that are made to fail
  once (now the `frontier-render-verification` skill), a brick pyramid where
  each child refines its parent exactly, whole-number positions relative to
  the eye at planet scale, level-of-detail switches that slide from the
  parent's look, and sunlight from nested height charts for open terrain.
  Its performance figures are the author's own and were not reproduced.
- Neither Quilez page stated a license for its code when read. Learn the maths there
  and write the project's own implementation; do not paste code from them.

## Shader study

- [Shadertoy](https://www.shadertoy.com): shader sharing site where the scenes
  above are published. Study only. Godot Shaders' license page says a
  Shadertoy shader is CC BY-NC-SA 3.0 unless its author states otherwise,
  which cannot be combined with this MIT project (Shadertoy's own terms were
  not read).
- [The Book of Shaders](https://thebookofshaders.com) by Patricio Gonzalez
  Vivo and Jen Lowe: step-by-step fragment shader lessons. The written
  chapters run from shaping functions to fractional Brownian motion; the 3D
  chapters, ray marching included, are listed but not written. All rights
  reserved: reading only.

## Godot

- [Godot Shaders](https://godotshaders.com): community shader library. Each
  shader is CC0, MIT, GPL v3 or a "Shadertoy port" that keeps the original
  license. Only CC0 and MIT ones are candidates here; GPL shaders and
  Shadertoy ports are not.
- [Godot demo projects](https://github.com/godotengine/godot-demo-projects):
  the engine's official demos, MIT. `master` tracks the next 4.x release; use
  the branch that matches the engine version in `project.godot`.
- [Material Maker](https://www.materialmaker.org): open source procedural
  material tool built on Godot. Materials are node graphs, new nodes can be
  written in GLSL, and it has 2D and 3D shapes described as signed distance
  functions. It is procedural, not generative; name it under creation tools
  in provenance when used.
- [RenderDoc](https://renderdoc.org): open source frame capture debugger for
  Windows, Linux and Android. Confirm it supports the renderer and API in use
  before planning around it. Capturing a running game is a runtime experiment
  and needs its own authorization (docs/research/README.md).

## CC0 materials and environment maps

- [Poly Haven](https://polyhaven.com): HDRIs, photoscanned PBR textures and
  models, all CC0. The site says its assets are made without generative AI.
- [ambientCG](https://ambientcg.com): PBR materials, HDRIs and models, all CC0.
- [Kenney](https://kenney.nl/assets): 2D sprite and UI packs, CC0. Useful for
  placeholder UI.

CC0 matches the project's default for shipped third-party assets (AGENTS.md).
Check the license on the asset's own page when you download it, and add the
file, author, source and license to `THIRD_PARTY_NOTICES.md` in the same
change.

## Not for this project

- Generative asset tools, such as image-to-3D models: AGENTS.md bars AI
  generated art at every stage, intermediate assets included.
- Assets or code under CC BY, CC BY-NC-SA, GPL or all rights reserved terms:
  reference only, unless the project owner changes the license policy.
