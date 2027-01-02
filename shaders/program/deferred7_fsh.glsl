// ==============================================================================
// Aetheris Shaders — Deferred Pass 7 FSH
// Hybrid Reflections:
//   1) SSR Fast-Path (on-screen high-detail reflections)
//   2) 3D Voxel DDA Ray-Traced Reflections (caves, geodes, interiors & Nether!)
//   3) World-Space Shadow-Volume RT Reflections (Overworld far terrain)
//   4) Analytical Sky + Cloud / Deep Cavern IBL
// + Clears colortex7 to vec4(0.0) for gbuffers_water
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/lighting/pbr.glsl"
#define VOXEL_USE_FACE_CACHE
#include "/lib/lighting/voxel.glsl"
#include "/lib/water/water.glsl"
#ifndef DIMENSION_NETHER
#include "/lib/util/shadow_grid.glsl"
#include "/lib/atmosphere/clouds.glsl"
#include "/lib/lighting/raytrace.glsl"
#endif

uniform sampler2D colortex0; // Fully lit HDR scene from deferred6
uniform sampler2D colortex1; // Encoded view surface & geometric normals
uniform sampler2D colortex2; // blockLight, skyLight, matId/255, vanillaAO
uniform sampler2D colortex3; // smoothness, f0, poroSSS, emission
uniform sampler2D colortex6; // True linear albedo RGB + combinedAO A from deferred6
uniform sampler2D depthtex0;

uniform sampler3D voxelAlbedoTex;
uniform sampler3D voxelEmitTex;
uniform sampler3D voxelIrradATex;
uniform sampler3D voxelIrradBTex;
uniform usampler3D voxelFaceATex;
uniform usampler3D voxelFaceBTex;

#ifndef DIMENSION_NETHER
uniform sampler2D shadowtex1;
uniform sampler2D shadowcolor0;
uniform sampler2D shadowcolor1;
#endif

uniform mat4 gbufferProjection;
uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
#ifndef DIMENSION_NETHER
uniform mat4 shadowModelView;
uniform mat4 shadowModelViewInverse;
uniform mat4 shadowProjection;
uniform mat4 shadowProjectionInverse;
#endif

uniform vec3 cameraPosition;
uniform vec3 sunPosition;
uniform vec3 moonPosition;
uniform vec3 shadowLightPosition;
uniform vec3 fogColor;
#ifdef DIMENSION_END
uniform vec3 endFlashPosition;
uniform float endFlashIntensity;
uniform float previousEndFlashIntensity;
#endif
uniform float frameTimeCounter;
uniform float rainStrength;
uniform float thunderStrength;
uniform int frameCounter;
uniform int moonPhase;

in vec2 texcoord;

layout(location = 0) out vec4 outColor;
layout(location = 1) out vec4 outClearTrans;

void main() {
    outClearTrans = vec4(0.0);
    vec4 scene = texture(colortex0, texcoord);
    vec3 color = scene.rgb;
    float depth = texture(depthtex0, texcoord).r;
    vec4 normEnc = texture(colortex1, texcoord);

    vec3 viewN    = decodeNormal(normEnc.xy);
    vec3 viewGeoN = decodeNormal(normEnc.zw);
    vec3 worldN    = viewDirToWorld(viewN, gbufferModelViewInverse);
    vec3 worldGeoN = viewDirToWorld(viewGeoN, gbufferModelViewInverse);
    vec3 dNdx = dFdx(worldN);
    vec3 dNdy = dFdy(worldN);
    float normalVar = dot(dNdx, dNdx) + dot(dNdy, dNdy);

    if (depth >= 0.9999) {
        outColor = scene;
        return;
    }

    vec4 matLight = texture(colortex2, texcoord);
    int  matId    = int(floor(matLight.b * 255.0 + 0.5));
    if (isHandMaterial(matId) || matId == MAT_FIRE || matId == MAT_SOUL_FIRE || matId == MAT_LAVA || matId == MAT_LIGHTNING || matId == MAT_BEACON) {
        outColor = scene;
        return;
    }

    vec4 pbrRaw = texture(colortex3, texcoord);
    float smoothness = pbrRaw.r;
    float skyLight   = matLight.g;

    if (smoothness < 0.36) {
        outColor = scene;
        return;
    }

    vec2 jitterUV = rasterJitterUV(frameCounter, textureSize(depthtex0, 0));
    vec3 viewPos = screenToView(vec3(texcoord - jitterUV, depth), gbufferProjectionInverse);
    vec3 feetPos = viewToFeet(viewPos, gbufferModelViewInverse);
    float viewDist = length(feetPos);
    vec3 viewDir = safeNormalize(viewPos);

    float baseRoughness = clamp(sq(1.0 - smoothness), 0.015, 1.0);
    float roughness = applySpecularAAFromVariance(baseRoughness, normalVar, viewDist);
    float effSmooth = saturate(1.0 - sqrt(roughness));

    if (effSmooth < 0.36 || (matId == MAT_SNOW && effSmooth <= 0.41)) {
        outColor = vec4(max(color, vec3(0.0)), scene.a);
        return;
    }

    vec3 trueAlbedo = max(textureLod(colortex6, texcoord, 0.0).rgb, vec3(0.0));
    MaterialPBR mat = unpackMaterial(trueAlbedo, pbrRaw, matId);
    vec3 F0 = computeF0(mat);

    vec3 viewRefl  = reflect(viewDir, viewN);
    vec3 worldRefl = viewDirToWorld(viewRefl, gbufferModelViewInverse);
    float reflAboveGeo = dot(worldRefl, worldGeoN);
    if (reflAboveGeo < 0.03) {
        worldRefl = safeNormalize(worldRefl + worldGeoN * (0.03 - reflAboveGeo));
        viewRefl  = worldDirToView(worldRefl, gbufferModelView);
    }

    float NdotV = max(dot(viewN, -viewDir), 0.001);
    vec3 fresnel = fresnelSchlickRoughness(NdotV, F0, roughness);
    float reflWeight = smoothstep(0.36, 0.82, effSmooth);
    float ssrWeight = screenReflectionWeight(viewDist);

    // 1. SSR Fast-Path
    vec4 ssr = vec4(0.0);
#ifdef SSR_REFLECTIONS
    if (ssrWeight > 0.0) {
        ssr = traceSSR(colortex0, depthtex0, colortex2, viewPos, viewGeoN, viewRefl, gbufferProjection, gbufferProjectionInverse, jitterUV);
        ssr.a *= ssrWeight;
    }
#endif

    vec3 envFallback = vec3(0.0);
    if (ssr.a < 0.995) {
#ifdef DIMENSION_END
        vec3 endShadowVec = dot(shadowLightPosition, shadowLightPosition) > 0.01 ? shadowLightPosition : sunPosition;
        vec3 sunDir  = viewDirToWorld(safeNormalize(endShadowVec), gbufferModelViewInverse);
        EndFlashState endFlash = computeEndFlashState(
            endFlashPosition, endFlashIntensity, previousEndFlashIntensity, gbufferModelViewInverse
        );
#else
        vec3 sunDir  = viewDirToWorld(safeNormalize(sunPosition), gbufferModelViewInverse);
#endif
        vec3 moonDir = viewDirToWorld(safeNormalize(moonPosition), gbufferModelViewInverse);
        AtmosphereParams atm = computeAtmosphereParams(sunDir, moonDir, rainStrength, thunderStrength);
        atm = applyNetherBiomeMood(atm, fogColor);

        // 2. 3D Voxel DDA Reflection (off-screen walls, geodes, torches, lava & Nether!)
        vec4 voxelRT = vec4(0.0);
#ifdef RT_REFLECTIONS
        vec4 reflFirst;
        vec3 originV = resolveVoxelRayOrigin(voxelAlbedoTex, feetPos, cameraPosition, worldGeoN, 0.12, reflFirst);
        if (inVoxelBounds(ivec3(floor(originV)))) {
            if ((frameCounter & 1) == 0) {
                voxelRT = traceVoxelReflectionRay(voxelAlbedoTex, voxelEmitTex, voxelIrradATex, voxelFaceATex, originV, worldRefl, 48, atm.lightDir, atm.directColor);
            } else {
                voxelRT = traceVoxelReflectionRay(voxelAlbedoTex, voxelEmitTex, voxelIrradBTex, voxelFaceBTex, originV, worldRefl, 48, atm.lightDir, atm.directColor);
            }
        }
#endif

        vec3 farFallback = vec3(0.0);
        if (voxelRT.a < 0.995) {
            // 3. Overworld Shadow-Volume RT for far outdoor terrain beyond voxel grid
            vec4 worldRT = vec4(0.0);
#ifndef DIMENSION_NETHER
#ifdef RT_REFLECTIONS
            mat4 shadowView = resolveStableShadowView(shadowModelView, shadowProjection, cameraPosition,
                                                      float(shadowMapResolution));
            mat4 shadowInv = stableShadowInverse(shadowModelView, shadowView, shadowModelViewInverse);
            worldRT = traceWorldShadowReflection(
                shadowtex1, shadowcolor0, shadowcolor1,
                feetPos, worldGeoN, worldRefl, atm,
                shadowView, shadowProjection, shadowProjectionInverse, shadowInv, viewDist
            );
#endif
#endif

            // 4. Analytical Sky + Cloud / Deep Cavern IBL
            vec3 skyFallback = vec3(0.0);
            if (worldRT.a < 0.995) {
#ifdef DIMENSION_NETHER
                vec3 worldPos = feetPos + cameraPosition;
                float lavaProx = exp(-max(worldPos.y - 31.0, 0.0) * 0.038) * smoothstep(130.0, 118.0, worldPos.y);
                vec3 netherSky = computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, effSmooth > 0.72);
                float reflUp = smoothstep(-0.35, 0.45, worldRefl.y);
                vec3 lavaSeaRefl = atm.netherLavaGlow * (0.04 + 0.16 * lavaProx) + atm.ambientGround * 0.08 * INV_PI;
                vec3 upperCavern = max(netherSky, atm.ambientSky * 0.18 * INV_PI);
                skyFallback = mix(lavaSeaRefl, upperCavern, reflUp);
#elif defined(DIMENSION_END)
                vec3 endSkyRaw = computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, effSmooth > 0.62);
                endSkyRaw += computeEndFlashSky(worldRefl, endFlash, frameTimeCounter, true);
                vec3 endSky = min(endSkyRaw, vec3(3.4));
                float reflUp = worldRefl.y * 0.5 + 0.5;
                vec3 endBounce = mix(atm.ambientGround * 0.46, atm.ambientSky * 0.58, reflUp) * INV_PI
                               + computeEndFlashEnvBounce(worldRefl, endFlash);
                skyFallback = max(endSky, endBounce);
#else
                float skyVis = safePow(saturate(skyLight), 2.0);
                float upMask = smoothstep(-0.18, 0.22, worldRefl.y);
                bool showCelestials = effSmooth > 0.88;
                vec3 skyRefl = computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, showCelestials);
                if (ssrWeight > 0.0 && worldRefl.y > 0.015 && skyVis > 0.08 && effSmooth > 0.65) {
                    vec3 worldPos = feetPos + cameraPosition;
                    vec4 reflClouds = renderFastCloudReflection(worldRefl, worldPos, atm, frameTimeCounter) * ssrWeight;
                    skyRefl = skyRefl * (1.0 - reflClouds.a) + reflClouds.rgb;
                }
                vec3 softSky = mix(atm.ambientSky * INV_PI * 1.10, skyRefl, smoothstep(0.45, 0.90, effSmooth));
                vec3 groundBounce = atm.ambientGround * INV_PI * mix(0.06, 0.85, skyVis);
                skyFallback = mix(groundBounce, softSky * skyVis + groundBounce * (1.0 - skyVis), upMask);
#endif
            }
            farFallback = mix(skyFallback, worldRT.rgb, worldRT.a);
        }
        envFallback = mix(farFallback, voxelRT.rgb, voxelRT.a);
    }

    vec3 reflRadiance = mix(envFallback, ssr.rgb, ssr.a);
    reflRadiance *= mix(0.54, 1.0, effSmooth);
    if (matId == MAT_POLISHED && pbrRaw.g < (229.5 / 255.0)) {
        reflRadiance *= 0.88;
    }

    float emitProtect = 1.0 - saturate(mat.emission) * 0.88;
    float mirrorBoost = mix(0.88, 0.99, smoothstep(0.82, 0.96, effSmooth));
    vec3 finalCol = mix(color, reflRadiance, saturate(fresnel * reflWeight * mirrorBoost * emitProtect));
    outColor = vec4(max(finalCol, vec3(0.0)), scene.a);
}
