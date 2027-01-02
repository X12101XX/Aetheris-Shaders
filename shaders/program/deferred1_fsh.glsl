// ==============================================================================
// Aetheris Shaders — Deferred Pass 1 FSH
// Pure 3D Voxel DDA Ray-Traced Colored Lighting & Multi-Bounce Diffuse GI
//   - Stream A: Stratified Cosine-Weighted Hemisphere DDA (RT_SAMPLES)
//   - Stream B: Unbiased RIS NEE on 32^3 Macro-Emitter SSBO (RT_NEE_SAMPLES)
//   - Stream C: Shadowed True-Colored Dynamic Handheld Light
// colortex11 carries irradiance in RGB and ray-traced sky visibility in A.
// ==============================================================================

#define VOXEL_USE_MACRO_SSBO
#define VOXEL_USE_FACE_CACHE
#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/lighting/voxel.glsl"

uniform sampler2D depthtex0;
uniform sampler2D colortex1;
uniform sampler2D colortex2;
#ifdef TAA_ENABLED
uniform sampler2D colortex9;
uniform sampler2D colortex10;
uniform mat4 gbufferPreviousModelView;
uniform mat4 gbufferPreviousProjection;
uniform vec3 previousCameraPosition;
#endif

uniform sampler3D voxelAlbedoTex;
uniform sampler3D voxelEmitTex;
uniform sampler3D voxelIrradATex;
uniform sampler3D voxelIrradBTex;
uniform usampler3D voxelFaceATex;
uniform usampler3D voxelFaceBTex;

uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelViewInverse;
uniform vec3 cameraPosition;
uniform vec3 sunPosition;
uniform vec3 moonPosition;
#ifdef DIMENSION_END
uniform vec3 shadowLightPosition;
#endif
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

// Use the nearest reprojected history tap only to choose a ray budget.
// SVGF still validates all four taps independently for colour reconstruction.
bool stableReceiver(vec3 feet, vec3 normal, float blockLight) {
#ifdef TAA_ENABLED
    vec3 prevView = feetToView(feet + (cameraPosition - previousCameraPosition), gbufferPreviousModelView);
    vec4 clip = gbufferPreviousProjection * vec4(prevView, 1.0);
    if (clip.w <= 0.0 || frameCounter < 8) return false;
    ivec2 size = textureSize(colortex10, 0);
    vec2 uv = clip.xy / clip.w * 0.5 + 0.5 + rasterJitterUV(frameCounter - 1, size);
    if (any(lessThan(uv, vec2(0))) || any(greaterThanEqual(uv, vec2(1)))) return false;
    ivec2 p = ivec2(uv * vec2(size));
    vec4 meta = texelFetch(colortex10, p, 0);
    vec4 noise = texelFetch(colortex9, p, 0);
    return meta.a >= 8.0 && meta.a <= 16.0 && abs(meta.r + prevView.z) < max(0.04, -prevView.z * 0.01)
        && dot(decodeNormal(meta.gb), normal) > 0.95 && abs(noise.b - blockLight) < 0.05 && noise.g < 0.12;
#else
    return false;
#endif
}

void main() {
    outLocalLight = vec4(0.0);
    float depth = texture(depthtex0, texcoord).r;
    if (depth >= 0.9999) {
        outRTIrrad  = vec4(0.0, 0.0, 0.0, 1.0);
        return;
    }

    vec4 matLight = texture(colortex2, texcoord);
    int matId = int(floor(matLight.b * 255.0 + 0.5));
    if (isHandMaterial(matId) || matId == MAT_FIRE || matId == MAT_SOUL_FIRE || matId == MAT_LAVA || matId == MAT_LIGHTNING || matId == MAT_BEACON) {
        outRTIrrad = vec4(0.0, 0.0, 0.0, matLight.g);
        return;
    }

    vec2 jitterUV = rasterJitterUV(frameCounter, textureSize(depthtex0, 0));
    vec3 viewPos = screenToView(vec3(texcoord - jitterUV, depth), gbufferProjectionInverse);
    vec3 feetPos = viewToFeet(viewPos, gbufferModelViewInverse);

    vec4 normEnc = texture(colortex1, texcoord);
    vec3 worldSurfN = viewDirToWorld(decodeNormal(normEnc.xy), gbufferModelViewInverse);
    vec3 worldGeoN  = viewDirToWorld(decodeNormal(normEnc.zw), gbufferModelViewInverse);

#ifdef DIMENSION_END
    vec3 endLightView = dot(shadowLightPosition, shadowLightPosition) > 0.01 ? shadowLightPosition : sunPosition;
    vec3 sunDir  = viewDirToWorld(safeNormalize(endLightView), gbufferModelViewInverse);
#else
    vec3 sunDir  = viewDirToWorld(safeNormalize(sunPosition), gbufferModelViewInverse);
#endif
    vec3 moonDir = viewDirToWorld(safeNormalize(moonPosition), gbufferModelViewInverse);
    AtmosphereParams atm = computeAtmosphereParams(sunDir, moonDir, rainStrength, thunderStrength);
    atm = applyNetherBiomeMood(atm, fogColor);

    bool reducedBudget = matId == MAT_LEAVES || dot(feetPos, feetPos) > 400.0
                      || stableReceiver(feetPos, worldGeoN, matLight.r);
    float skyRTVis = 0.0;
    vec3 irrad, localLight;
    if ((frameCounter & 1) == 0) {
        irrad = evaluateVoxelColoredLighting(
            voxelAlbedoTex, voxelEmitTex, voxelIrradATex, voxelFaceATex,
            feetPos, cameraPosition, worldSurfN, worldGeoN,
            reducedBudget, matLight.g, atm.skyZenith, atm.skyHorizon, atm.lightDir, atm.directColor,
            heldItemId, heldBlockLightValue, heldItemId2, heldBlockLightValue2,
            gl_FragCoord.xy, frameCounter, skyRTVis, localLight
        );
    } else {
        irrad = evaluateVoxelColoredLighting(
            voxelAlbedoTex, voxelEmitTex, voxelIrradBTex, voxelFaceBTex,
            feetPos, cameraPosition, worldSurfN, worldGeoN,
            reducedBudget, matLight.g, atm.skyZenith, atm.skyHorizon, atm.lightDir, atm.directColor,
            heldItemId, heldBlockLightValue, heldItemId2, heldBlockLightValue2,
            gl_FragCoord.xy, frameCounter, skyRTVis, localLight
        );
    }

    outRTIrrad = vec4(irrad, skyRTVis);
    outLocalLight = vec4(localLight, 0.0);
}
