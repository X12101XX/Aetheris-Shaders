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
#else
    vec2 pitch = (2.0 * SHADOW_SCALE / float(shadowMapResolution))
               / vec2(shadowProjection[0][0], shadowProjection[1][1]);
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
    } else if (shadowGridFrame != uint(frameCounter)) {
        vec2 dLight = (mat3(shadowModelView) * dCam).xy;
        vec2 nextPhase = shadowGridPhase + dLight / pitch;
        shadowGridPhase = nextPhase - floor(nextPhase + 0.5);
        shadowGridFrame = uint(frameCounter);
    }
#endif
}
