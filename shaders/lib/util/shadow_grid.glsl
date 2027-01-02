// ==============================================================================
// Aetheris Shaders — Persistent Differential Shadow-Grid Anchor (SSBO binding = 2)
// Updated once per frame by begin.csh before shadow.vsh runs.
// ==============================================================================
#ifndef AETHERIS_SHADOW_GRID_GLSL
#define AETHERIS_SHADOW_GRID_GLSL

#include "/lib/util/space.glsl"

layout(std430, binding = 2) readonly buffer ShadowGridState {
    vec2 shadowGridPhase;
    uint shadowGridInitialized;
    uint shadowGridFrame;
};

// Uses the differentially integrated camera-motion grid phase when available,
// locking static world shadows to texels during movement while keeping the
// solar-rotation pivot directly at the camera (zero lever arm, zero tile seams).
mat4 resolveStableShadowView(mat4 mv, mat4 proj, vec3 camera, float resolution) {
    if (shadowGridInitialized != 0u
        && !any(isnan(shadowGridPhase)) && !any(isinf(shadowGridPhase))) {
        vec2 pitch = (2.0 * SHADOW_SCALE / resolution) / vec2(proj[0][0], proj[1][1]);
        mv[3].xy = shadowGridPhase * pitch;
        return mv;
    }
    return stableShadowView(mv, proj, camera, resolution);
}

#endif
