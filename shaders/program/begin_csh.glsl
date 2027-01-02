// ==============================================================================
// Aetheris Shaders — Frame-Begin Shadow Grid Anchor Update (1x1x1 Compute)
// Runs once per frame before shadow.vsh. Integrates camera translation in
// shadow-texel space so the shadow grid stays world-locked during movement with
// zero lever-arm rotation slide and zero 128-block tile seams when stationary.
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/space.glsl"

layout(local_size_x = 1, local_size_y = 1, local_size_z = 1) in;
const ivec3 workGroups = ivec3(1, 1, 1);

layout(std430, binding = 2) buffer ShadowGridState {
    vec2 shadowGridPhase;
    uint shadowGridInitialized;
    uint shadowGridFrame;
    vec4 shadowBasisAxis;  // xyz = previous world light axis, w = smooth settle ramp [0..1]
    vec4 shadowBasisFlags; // x = basis jumped this frame (1/0), yzw = reserved
};

#ifndef DIMENSION_NETHER
uniform mat4 shadowModelView;
uniform mat4 shadowProjection;
uniform vec3 cameraPosition;
uniform vec3 previousCameraPosition;
uniform int  frameCounter;
#endif

void main() {
#ifdef DIMENSION_NETHER
    shadowGridPhase = vec2(0.0);
    shadowGridInitialized = 0u;
    shadowGridFrame = 0u;
    shadowBasisAxis = vec4(0.0, 1.0, 0.0, 1.0);
    shadowBasisFlags = vec4(0.0);
#else
    vec2 pitch = (2.0 * SHADOW_SCALE / float(shadowMapResolution))
               / vec2(shadowProjection[0][0], shadowProjection[1][1]);
    vec3 currAxis = safeNormalize(vec3(shadowModelView[0][2], shadowModelView[1][2], shadowModelView[2][2]));
    vec3 dCam = cameraPosition - previousCameraPosition;
    bool reset = (shadowGridInitialized == 0u) || (frameCounter <= 1)
              || (dot(dCam, dCam) > 256.0)
              || any(isnan(shadowGridPhase)) || any(isinf(shadowGridPhase));
    if (reset) {
        vec2 localXZ = mod(cameraPosition.xz + 64.0, 128.0) - 64.0;
        vec3 local = vec3(localXZ.x, cameraPosition.y - 64.0, localXZ.y);
        vec2 light = (mat3(shadowModelView) * local).xy;
        shadowGridPhase = light / pitch - floor(light / pitch + 0.5);
        shadowGridInitialized = 1u;
        shadowGridFrame = uint(frameCounter);
        shadowBasisAxis = vec4(currAxis, 1.0);
        shadowBasisFlags = vec4(0.0);
    } else if (shadowGridFrame != uint(frameCounter)) {
        vec3 prevAxis = shadowBasisAxis.xyz;
        bool prevValid = !any(isnan(prevAxis)) && !any(isinf(prevAxis)) && dot(prevAxis, prevAxis) > 0.5;
        float axisDot = prevValid ? dot(currAxis, prevAxis) : 1.0;
#ifdef DIMENSION_END
        // End Flash shadow handover snaps shadowModelView discontinuously; detect even modest shifts.
        bool basisJumped = prevValid && (axisDot < 0.9995);
#else
        // Overworld sun/moon rotates smoothly; only trigger on abrupt flips (e.g., sun <-> moon).
        bool basisJumped = prevValid && (axisDot < 0.985);
#endif
        if (basisJumped) {
            vec2 localXZ = mod(cameraPosition.xz + 64.0, 128.0) - 64.0;
            vec3 local = vec3(localXZ.x, cameraPosition.y - 64.0, localXZ.y);
            vec2 light = (mat3(shadowModelView) * local).xy;
            shadowGridPhase = light / pitch - floor(light / pitch + 0.5);
            shadowBasisAxis = vec4(currAxis, 0.0);
            shadowBasisFlags = vec4(1.0, 0.0, 0.0, 0.0);
        } else {
            vec2 dLight = (mat3(shadowModelView) * dCam).xy;
            vec2 nextPhase = shadowGridPhase + dLight / pitch;
            shadowGridPhase = nextPhase - floor(nextPhase + 0.5);
            float prevSettle = (isnan(shadowBasisAxis.w) || isinf(shadowBasisAxis.w)) ? 1.0 : saturate(shadowBasisAxis.w);
            shadowBasisAxis = vec4(currAxis, min(prevSettle + 0.18, 1.0));
            shadowBasisFlags = vec4(0.0);
        }
        shadowGridFrame = uint(frameCounter);
    }
#endif
}
