---
id: TASK-36
title: >-
  Upgrade 3D VisualStage to hardware-accelerated WebGL PBR engine, hierarchical
  groups, cutaway/HUD controls, mechanical/anatomical 3D routing, and orbit-safe
  VisualStagePanel
status: Done
assignee: []
created_date: '2026-12-12T22:59:09Z'
updated_date: '2026-12-12T23:10:37Z'
labels:
  - feature
  - visual-3d
  - bug
  - testing
dependencies: []
priority: high
ordinal: 36000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Fix 'visualize how a V8 engine looks' routing to crude 2D screenSketch boxes and upgrade window.LC3D from flat Canvas2D Painter's Algorithm to a zero-dependency hardware-accelerated WebGL (with automatic Canvas2D fallback) PBR/Blinn-Phong 3D engine featuring GPU depth buffer, smooth vertex normals, metallic/roughness/emissive/translucent cutaway shading, hierarchical scene.createGroup transforms, addGear/addCapsule/addTube + all 12 existing primitives, HTML projected 3D callout labels, and built-in addToggle/addSlider HUD controls. Fix VisualStagePanel isMovableByWindowBackground stealing 3D orbit drags, widen 3D stage to 820x520, bump 3D maxTokens to 3600, and expand VisualStageIntent for mechanical/anatomical/architectural 3D subjects.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Mechanical, anatomical, and physical 3D requests ('visualize how a V8 engine looks', 'visualize and sketch me out the V8 engine', 'show how a jet turbine works', 'visualize a human heart cutaway') route to .visualStage with wants3D == true across Studio Broker, T3 Pi, and T3 Maple
- [x] #2 window.LC3D renders via hardware-accelerated WebGL with true Z-buffer, smooth metallic/emissive/translucent cutaway shaders, hierarchical createGroup, built-in HUD controls, HTML 3D callout labels, and automatic Canvas2D fallback with strict CSP and zero external URLs
- [x] #3 VisualStagePanel drags only from headerBar so 3D canvas drag always orbits smoothly, with spacious 820x520 3D framing and 3600 maxTokens
- [x] #4 All Swift tests, headless Node.js runtime verification, and visual preview of a 3D V8 engine pass with zero Studio Broker calls
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
VisualStagePanel header-only drag handle, 820x520 3D sizing with screen clamping, and 3600 3D maxTokens completed in VisualStagePanel.swift and CompanionManager.swift.

Upgraded window.LC3D to hardware-accelerated WebGL1 PBR/Blinn-Phong (GPU depth buffer, 2-pass opaque + sorted translucent cutaway, Fresnel rim, metallic/roughness/emissive, createGroup hierarchy, addBox/addGear/addCapsule/addTube + 12 existing primitives, HTML projected 3D labels, addToggle/addSlider HUD, automatic Canvas2D fallback), expanded 3D routing for mechanical/anatomical/cutaway subjects ('visualize how a V8 engine looks'), fixed VisualStagePanel header-only drag + 820x520 3D framing, bumped 3D maxTokens to 3600. Verified with full Swift test suite, --selftest (218/218), --drive-sim (12/12), headless Node.js WebGL1+Canvas2D checks, and live WebGL html_preview/html_render of a 3D V8 engine.
<!-- SECTION:NOTES:END -->
