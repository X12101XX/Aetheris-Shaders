// ==============================================================================
// Aetheris Shaders — Deferred Pass 1 FSH
// Pure 3D Voxel DDA Ray-Traced Colored Lighting & Multi-Bounce Diffuse GI
//   - Stream A: Stratified Cosine-Weighted Hemisphere DDA (RT_SAMPLES)
//   - Stream B: Unbiased RIS NEE on 32^3 Macro-Emitter SSBO (RT_NEE_SAMPLES)
//   - Stream C: Shadowed True-Colored Dynamic Handheld Light
// colortex11 carries irradiance in RGB and ray-traced sky visibility in A.
// ==============================================================================

#define VOXEL_USE_MACRO_SSBO
#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/lighting/voxel.glsl"

uniform sampler2D depthtex0;
uniform sampler2D colortex1;
uniform sampler2D colortex2;

uniform sampler3D voxelAlbedoTex;
uniform sampler3D voxelEmitTex;
uniform sampler3D voxelIrradATex;
uniform sampler3D voxelIrradBTex;

uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelViewInverse;
uniform vec3 cameraPosition;
uniform vec3 sunPosition;
uniform vec3 moonPosition;
uniform vec3 fogColor;
uniform float rainStrength;
uniform float thunderStrength;
uniform int frameCounter;
uniform int heldItemId;
uniform int heldItemId2;
uniform int heldBlockLightValue;
uniform int heldBlockLightValue2;

in vec2 texcoord;

layout(location = 0) out vec4 outRTIrrad;
layout(location = 1) out vec4 outLocalLight; // Deterministic direct light bypasses SVGF

void main() {
    outLocalLight = vec4(0.0);
    float depth = texture(depthtex0, texcoord).r;
    if (depth >= 0.9999 || isHandDepth(depth)) {
        outRTIrrad  = vec4(0.0, 0.0, 0.0, 1.0);
        return;
    }

    vec4 matLight = texture(colortex2, texcoord);
    int matId = int(floor(matLight.b * 255.0 + 0.5));
    if (matId == MAT_HAND || matId == MAT_FIRE || matId == MAT_SOUL_FIRE || matId == MAT_LAVA || matId == MAT_LIGHTNING) {
        outRTIrrad = vec4(0.0, 0.0, 0.0, matLight.g);
        return;
    }

    vec2 jitterUV = rasterJitterUV(frameCounter, textureSize(depthtex0, 0));
    vec3 viewPos = screenToView(vec3(texcoord - jitterUV, depth), gbufferProjectionInverse);
    vec3 feetPos = viewToFeet(viewPos, gbufferModelViewInverse);

    vec4 normEnc = texture(colortex1, texcoord);
    vec3 worldSurfN = viewDirToWorld(decodeNormal(normEnc.xy), gbufferModelViewInverse);
    vec3 worldGeoN  = viewDirToWorld(decodeNormal(normEnc.zw), gbufferModelViewInverse);

    vec3 sunDir  = viewDirToWorld(safeNormalize(sunPosition), gbufferModelViewInverse);
    vec3 moonDir = viewDirToWorld(safeNormalize(moonPosition), gbufferModelViewInverse);
    AtmosphereParams atm = computeAtmosphereParams(sunDir, moonDir, rainStrength, thunderStrength);
    atm = applyNetherBiomeMood(atm, fogColor);

    float skyRTVis = 0.0;
    vec3 irrad, localLight;
    if ((frameCounter & 1) == 0) {
        irrad = evaluateVoxelColoredLighting(
            voxelAlbedoTex, voxelEmitTex, voxelIrradATex,
            feetPos, cameraPosition, worldSurfN, worldGeoN,
            matId == MAT_LEAVES, matLight.g, atm.skyZenith, atm.skyHorizon,
            heldItemId, heldBlockLightValue, heldItemId2, heldBlockLightValue2,
            gl_FragCoord.xy, frameCounter, skyRTVis, localLight
        );
    } else {
        irrad = evaluateVoxelColoredLighting(
            voxelAlbedoTex, voxelEmitTex, voxelIrradBTex,
            feetPos, cameraPosition, worldSurfN, worldGeoN,
            matId == MAT_LEAVES, matLight.g, atm.skyZenith, atm.skyHorizon,
            heldItemId, heldBlockLightValue, heldItemId2, heldBlockLightValue2,
            gl_FragCoord.xy, frameCounter, skyRTVis, localLight
        );
    }

    outRTIrrad = vec4(irrad, skyRTVis);
    outLocalLight = vec4(localLight, 0.0);
}
