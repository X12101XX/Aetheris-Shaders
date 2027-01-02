// ==============================================================================
// Aetheris Shaders — Composite Pass 0 FSH
// Biome-Specific Physical Water (Beer-Lambert, Refraction, Hybrid RT+SSR, Delicate
// Shoreline Contact, Snell's Window) + Translucent Ice, Stained Glass, Slime & Portals
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/lighting/pbr.glsl"
#include "/lib/lighting/shadows.glsl"
#include "/lib/lighting/shadow_history.glsl"
#define VOXEL_USE_FACE_CACHE
#include "/lib/lighting/voxel.glsl"
#include "/lib/water/water.glsl"
#include "/lib/water/thickness.glsl"
#ifndef DIMENSION_NETHER
#include "/lib/util/shadow_grid.glsl"
#include "/lib/atmosphere/clouds.glsl"
#include "/lib/lighting/raytrace.glsl"
#endif

uniform sampler2D colortex0;
uniform sampler2D colortex2;
uniform sampler2D colortex5;
uniform sampler2D colortex6;
uniform sampler2D colortex7;
uniform sampler2D colortex13;
#ifdef DIMENSION_OVERWORLD
uniform sampler2D colortex15;
#endif
uniform sampler2D depthtex0;
uniform sampler2D depthtex1;
uniform sampler3D voxelAlbedoTex;
uniform sampler3D voxelEmitTex;
uniform sampler3D voxelIrradATex;
uniform sampler3D voxelIrradBTex;
uniform usampler3D voxelFaceATex;
uniform usampler3D voxelFaceBTex;
#ifndef DIMENSION_NETHER
uniform sampler2D shadowtex0;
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
uniform int isEyeInWater;
#ifdef HANDHELD_LIGHT
uniform int heldItemId;
uniform int heldItemId2;
uniform int heldBlockLightValue;
uniform int heldBlockLightValue2;
#endif

in vec2 texcoord;

layout(location = 0) out vec4 outColor;
layout(location = 1) out vec2 outShadowHistory;

void resolveTranslucency(bool hasOverlay) {
    vec4 background = texture(colortex0, texcoord);
    vec3 bgColor   = background.rgb;
    vec4 transData = texture(colortex7, texcoord);

    outShadowHistory = vec2(0.0);
    // No translucent geometry at this pixel -> pass straight through
    if (transData.a <= 0.0 && background.a <= 1.0) {
        outColor = background;
        return;
    }

    int frontMaterial = materialAt(colortex2, texcoord);
    bool isHand = frontMaterial == MAT_HAND;
    float frontDepth = texture(depthtex0, texcoord).r;
    float backDepth  = texture(depthtex1, texcoord).r;
    // Particles and translucent hands can write depth. Recover the scene
    // surface from its own clip W before projecting or computing absorption.
    if ((hasOverlay || frontMaterial == MAT_HAND_TRANSLUCENT) && transData.a > 0.0 && !isHand)
        frontDepth = viewToScreen(vec3(0.0, 0.0, -transData.a), gbufferProjection).z;
    // Save only the visible receiver. The sky, hand and near field do not
    // need history. Restore the player mask before fog and TAA.
    if (transData.a <= 0.0 || isHand || frontDepth >= backDepth - 1e-6) {
        if (background.a >= 2.0 && backDepth < 1.0 && !isHand) {
            float viewZ = screenToView(vec3(texcoord, backDepth), gbufferProjectionInverse).z;
            outShadowHistory = vec2(background.a - 2.0, -viewZ);
        }
        background.a = min(background.a, 1.0);
        outColor = background;
        return;
    }

#ifndef DIMENSION_NETHER
    mat4 shadowView = resolveStableShadowView(shadowModelView, shadowProjection, cameraPosition,
                                              float(shadowMapResolution));
    mat4 shadowInv = stableShadowInverse(shadowModelView, shadowView, shadowModelViewInverse);
#endif
    vec4 transAlbedo = texture(colortex5, texcoord);
    vec4 transNorms  = texture(colortex6, texcoord);

    float skyLight   = transData.g;
    int   matId      = int(floor(transData.b * 255.0 + 0.5));

    vec2 jitterUV = rasterJitterUV(frameCounter, textureSize(depthtex0, 0));
    vec3 frontView = screenToView(vec3(texcoord - jitterUV, frontDepth), gbufferProjectionInverse);
    vec3 backView  = screenToView(vec3(texcoord - jitterUV, backDepth), gbufferProjectionInverse);
    vec3 frontFeet = viewToFeet(frontView, gbufferModelViewInverse);
    vec3 backFeet  = viewToFeet(backView, gbufferModelViewInverse);
    vec3 worldPos  = frontFeet + cameraPosition;
    float viewDist = length(frontFeet);

    vec3 viewSurfN  = decodeNormal(transNorms.xy);
    vec3 viewGeoN   = decodeNormal(transNorms.zw);
    vec3 worldSurfN = viewDirToWorld(viewSurfN, gbufferModelViewInverse);
    vec3 worldGeoN  = viewDirToWorld(viewGeoN, gbufferModelViewInverse);

    vec3 viewDir  = safeNormalize(frontView);
    vec3 worldV   = safeNormalize(-frontFeet);
    float ssrWeight = screenReflectionWeight(viewDist);
    vec3 probeSideN = dot(worldGeoN, worldV) < 0.0 ? -worldGeoN : worldGeoN;
    vec3 voxelProbe = ((frameCounter & 1) == 0)
        ? sampleVoxelColoredProbe(voxelEmitTex, voxelIrradATex, frontFeet + probeSideN * 0.06, cameraPosition)
        : sampleVoxelColoredProbe(voxelEmitTex, voxelIrradBTex, frontFeet + probeSideN * 0.06, cameraPosition);
    vec3 handLight = vec3(0.0);
#ifdef HANDHELD_LIGHT
    if (max(heldBlockLightValue, heldBlockLightValue2) > 0 && matId != MAT_EMISSIVE_MAGIC) {
        float side = dot(worldGeoN, worldV) < 0.0 ? -1.0 : 1.0;
        vec3 origin = feetToVoxelPos(frontFeet, cameraPosition) + worldGeoN * (0.06 * side);
        handLight = evaluateHeldLight(voxelAlbedoTex, origin, frontFeet, worldSurfN * side, cameraPosition,
                                     heldItemId, heldBlockLightValue, heldItemId2, heldBlockLightValue2) * INV_PI;
    }
#endif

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

#ifdef DIMENSION_NETHER
    float skyVis    = 1.0;
    float directVis = 0.0;
    float ambScale  = INV_PI * 1.05;
#elif defined(DIMENSION_END)
    float skyVis    = 1.0;
    float directVis = 1.0;
    float ambScale  = INV_PI * 1.25;
#else
    float skyVis    = safePow(skyLight, 1.4);
    float directVis = skyVis;
    float ambScale  = 1.0;
#endif

    float shadowVis = 1.0;
    float playerOcclusion = 0.0;
#ifndef DIMENSION_NETHER
    if (directVis > 0.0) {
        shadowVis = sampleTranslucentShadow(shadowtex1, shadowcolor1, frontFeet, worldGeoN,
                                            shadowView, shadowProjection, playerOcclusion);
    }
    float historyWeight = shadowHistoryWeight(frontFeet, shadowView, shadowProjection, playerOcclusion);
#ifdef DIMENSION_END
    if (endFlash.transient > 0.08) {
        historyWeight = 0.0;
    }
#endif
    if (historyWeight > 0.0 && directVis > 0.0) {
        shadowVis = resolveObjectShadow(shadowVis, frontFeet, cameraPosition - previousCameraPosition,
                                        -1.0, historyWeight, frameCounter);
        outShadowHistory = vec2(shadowVis, frontView.z);
    }
#endif
    float playerVis = 1.0 - playerOcclusion;

    // --------------------------------------------------------------------------
    // 1. Physical Biome-Aware Water Shading (Beer-Lambert + Refraction + Hybrid RT/SSR)
    // --------------------------------------------------------------------------
    if (matId == MAT_WATER) {
        // Support both two-sided top water quads (+Y) and explicit underside quads (-Y) when submerged!
        bool fromBelow = (isEyeInWater == 1) && (abs(worldGeoN.y) > 0.5) && (frontFeet.y > 0.0);
        bool flipN     = dot(worldGeoN, worldV) < 0.0;
        vec3 N     = flipN ? -worldSurfN : worldSurfN;
        vec3 vN    = flipN ? -viewSurfN  : viewSurfN;
        vec3 wGeoN = flipN ? -worldGeoN  : worldGeoN;
        vec3 vGeoN = flipN ? -viewGeoN   : viewGeoN;

        bool skyBehind = backDepth >= 0.9998;
        bool side = abs(worldGeoN.y) < 0.5;
        float waterThickness = max(length(backFeet - frontFeet), 0.02);
        float verticalDepth = max(frontFeet.y - backFeet.y, 0.0);
        // Limit both sides of the sky/terrain silhouette by the same volume.
        // Keep measured lake/ocean floor depths for downward-facing rays.
        if (!fromBelow && (side || skyBehind)) {
            vec3 frontV = feetToVoxelPos(frontFeet, cameraPosition);
            float column = waterColumnLength(voxelAlbedoTex, frontV, -worldV, wGeoN);
            waterThickness = skyBehind ? column : min(waterThickness, column);
            verticalDepth = skyBehind ? column : min(verticalDepth, column);
        }

        // Screen-space underwater refraction (guarded against shoreline/hand/sky/non-water bleed)
        vec2 refractUV = texcoord;
#ifdef WATER_REFRACTION
        vec2 waveDelta = (vN - vGeoN).xy;
        float viewLen = max(length(frontView) * 0.08, 1.0);
        float refractScale = fromBelow
            ? clamp(0.018 / viewLen, 0.002, 0.022)
            : clamp(waterThickness * 0.022, 0.0, 0.030) / viewLen;
        vec2 candidateUV = clamp(texcoord + waveDelta * refractScale * 3.2, vec2(0.002), vec2(0.998));
        float candBackDepth = texture(depthtex1, candidateUV).r;
        if (fromBelow) {
            if (candBackDepth > frontDepth + 0.0001 && materialAt(colortex2, candidateUV) != MAT_HAND) {
                refractUV = candidateUV;
            }
        } else {
            vec4 candTrans = texture(colortex7, candidateUV);
            int candMatId = int(floor(candTrans.b * 255.0 + 0.5));
            if (candBackDepth > frontDepth + 0.0001 && candBackDepth < 0.9998 && materialAt(colortex2, candidateUV) != MAT_HAND
                && candTrans.a > 0.0 && candMatId == MAT_WATER) {
                refractUV = candidateUV;
                vec3 refrBackView = screenToView(vec3(refractUV - jitterUV, candBackDepth), gbufferProjectionInverse);
                float refractedDepth = max(length(refrBackView - frontView), 0.02);
                waterThickness = side || skyBehind ? min(waterThickness, refractedDepth) : refractedDepth;
            }
        }
#endif
        vec3 refractedBg = texture(colortex0, refractUV).rgb;

        // Biome-specific absorption, scattering & wave-crest subsurface color!
        vec3 absorption, scatterCol, crestTint;
        float biomeFoamScale;
        getBiomeWaterOpticalProps(transAlbedo.rgb, absorption, scatterCol, crestTint, biomeFoamScale);

        vec3 hemiWaterAmb = mix(atm.ambientGround, atm.ambientSky, 0.72) * ambScale;
        vec3 waterLight = (hemiWaterAmb * 0.88 + atm.directColor * shadowVis * 0.42 * directVis) * skyVis
                        + voxelProbe * 0.85 + handLight
                        + vec3(0.008, 0.015, 0.022);
#ifdef DIMENSION_END
        if (endFlash.isActive) {
            float flashShadW = (dot(sunDir, endFlash.dir) > 0.985) ? shadowVis : 0.82;
            waterLight += getEndFlashDirectRadiance(endFlash) * (0.28 * flashShadW)
                        + computeEndFlashEnvBounce(N, endFlash) * 0.55;
        }
#endif

        vec3 bodyColor;
        if (fromBelow) {
            bodyColor = refractedBg;
        } else {
            vec3 transmittance = exp(-absorption * waterThickness);
            bodyColor = refractedBg * transmittance + scatterCol * waterLight * (1.0 - transmittance);

            // Sunlit biome-tinted wave-crest subsurface glow
            float crestSSS = safePow(saturate(dot(worldV, -atm.lightDir)), 4.5) * saturate(1.0 - N.y + 0.12) * 2.2;
            crestSSS += safePow(saturate(dot(N, atm.lightDir)), 2.0) * 0.18;
            bodyColor += crestTint * atm.directColor * shadowVis * directVis * crestSSS * (1.0 - exp(-waterThickness * 0.8)) * 0.35;
        }

        // Hybrid Ray-Traced Reflections: optional fast SSR -> World-Space Shadow-Volume RT -> Sky + Dual-Layer Clouds
        vec3 viewRefl  = reflect(viewDir, vN);
        vec3 worldRefl = viewDirToWorld(viewRefl, gbufferModelViewInverse);

        vec4 ssr = vec4(0.0);
#ifdef SSR_REFLECTIONS
        if (ssrWeight > 0.0) {
            ssr = traceSSR(colortex0, depthtex1, colortex2, frontView, vGeoN, viewRefl, gbufferProjection, gbufferProjectionInverse, jitterUV);
            ssr.a *= ssrWeight;
        }
#endif

        vec3 reflection;
        if (fromBelow) {
            reflection = mix(scatterCol * waterLight * 1.15, ssr.rgb, ssr.a * 0.75);
        } else {
            vec3 envRefl = vec3(0.0);
            if (ssr.a < 0.995) {
                vec4 voxelRT = vec4(0.0);
#ifdef RT_REFLECTIONS
                vec4 waterReflFirst;
                vec3 vOrigin = resolveVoxelRayOrigin(voxelAlbedoTex, frontFeet, cameraPosition, wGeoN, 0.12, waterReflFirst);
                if (inVoxelBounds(ivec3(floor(vOrigin)))) {
                    voxelRT = ((frameCounter & 1) == 0)
                        ? traceVoxelReflectionRay(voxelAlbedoTex, voxelEmitTex, voxelIrradATex, voxelFaceATex, vOrigin, worldRefl, 40, atm.lightDir, atm.directColor)
                        : traceVoxelReflectionRay(voxelAlbedoTex, voxelEmitTex, voxelIrradBTex, voxelFaceBTex, vOrigin, worldRefl, 40, atm.lightDir, atm.directColor);
                }
#endif
                vec4 worldRT = vec4(0.0);
                if (voxelRT.a < 0.995) {
#ifndef DIMENSION_NETHER
#ifdef RT_REFLECTIONS
                    worldRT = traceWorldShadowReflection(
                        shadowtex1, shadowcolor0, shadowcolor1,
                        frontFeet, wGeoN, worldRefl, atm,
                        shadowView, shadowProjection, shadowProjectionInverse, shadowInv, viewDist
                    );
#endif
#endif
                }
                vec3 skyRefl = vec3(0.0);
                if (voxelRT.a < 0.995 && worldRT.a < 0.995) {
                    skyRefl = computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, true, shadowVis * directVis) * skyVis;
#ifdef DIMENSION_END
                    skyRefl += computeEndFlashSky(worldRefl, endFlash, frameTimeCounter, true) * skyVis
                             + computeEndFlashEnvBounce(worldRefl, endFlash);
#endif
#ifndef DIMENSION_NETHER
                    if (ssrWeight > 0.0 && worldRefl.y > 0.015 && skyVis > 0.08) {
                        vec4 reflClouds = renderFastCloudReflection(worldRefl, worldPos, atm, frameTimeCounter) * ssrWeight;
                        skyRefl = skyRefl * (1.0 - reflClouds.a) + reflClouds.rgb * skyVis;
                    }
#endif
                    skyRefl += atm.ambientGround * 0.08 * (1.0 - skyVis) + voxelProbe * 0.12 * (1.0 - skyVis * 0.7);
                }
                vec3 farRefl = mix(skyRefl, worldRT.rgb, worldRT.a);
                envRefl = mix(farRefl, voxelRT.rgb, voxelRT.a);
            }
            reflection = mix(envRefl, ssr.rgb, ssr.a);
        }

        // Exact Schlick Fresnel (F0 = 0.02 for water; total internal reflection outside Snell's window!)
        float NdotV = max(dot(N, worldV), 0.001);
        float fresnel = 0.02 + 0.98 * pow5(saturate(1.0 - NdotV));
        if (fromBelow) {
            fresnel = mix(fresnel, 0.96, smoothstep(0.72, 0.56, NdotV));
        }

        // Distance-anti-aliased Dual-Lobe GGX Sun/Moon Glitter (zero high-altitude sparkle shimmer!)
        vec3 H = safeNormalize(worldV + atm.lightDir);
        float NdotH = max(dot(N, H), 0.0);
        float NdotL = max(dot(N, atm.lightDir), 0.0);
        float farRough = smoothstep(24.0, 140.0, viewDist) * 0.085;
        float sharpSparkle = distributionGGX(NdotH, 0.024 + farRough) * 0.26;
        float broadSheen   = distributionGGX(NdotH, 0.090 + farRough * 0.8) * 0.14;
        float sunSpec = (sharpSparkle + broadSheen) * fresnel * NdotL;
        vec3 glitter = atm.directColor * min(sunSpec, 18.0) * shadowVis * directVis * (fromBelow ? 0.0 : 1.0);
#ifdef DIMENSION_END
        if (endFlash.isActive && !fromBelow) {
            float flashShadG = (dot(sunDir, endFlash.dir) > 0.985) ? shadowVis : 0.85;
            glitter += computeEndFlashWaterGlitter(N, worldV, fresnel, viewDist, flashShadG, endFlash);
        }
#endif

        if (!fromBelow && maxOf(voxelProbe) > 0.01) {
            float waveFacet = safePow(saturate(1.0 - abs(dot(N, worldV) - 0.35)), 4.0) * saturate(1.0 - N.y + 0.12) * 3.0;
            glitter += voxelProbe * waveFacet * fresnel * 0.72;
        }

        vec3 waterCol = mix(bodyColor, reflection, saturate(fresnel)) + glitter;

        // Delicate Broken-Up Lacy Shoreline Contact (strictly on top water faces, never underside!)
#ifdef WATER_FOAM
        if (!fromBelow && worldGeoN.y > 0.5) {
            float contactDepth = min(waterThickness, max(verticalDepth, 0.02) * 1.35);
            if (contactDepth < 0.18) {
                float f1 = valueNoise2D(worldPos.xz * 7.5 + vec2(frameTimeCounter * 0.38, -frameTimeCounter * 0.28));
                float f2 = valueNoise2D(worldPos.xz * 18.0 - vec2(frameTimeCounter * 0.56, frameTimeCounter * 0.42));
                // Ridged cellular froth pattern: mostly clear water with wispy broken micro-bubbles
                float lace = (1.0 - abs(f1 * 2.0 - 1.0)) * 0.55 + f2 * 0.45;
                float edgeBand = smoothstep(0.16, 0.02, contactDepth) * smoothstep(0.0, 0.025, contactDepth);
                float foamMask = edgeBand * smoothstep(0.60, 0.86, lace);
                float weatherBoost = mix(0.22, 0.38, rainStrength) * biomeFoamScale;
                vec3 foamLight = (hemiWaterAmb * 0.88 + atm.directColor * shadowVis * 0.32 * directVis) * skyVis
                               + voxelProbe * 0.75 + handLight
                               + vec3(0.012);
                // Water-tinted translucent meniscus froth instead of chalky opaque white!
                vec3 foamCol = mix(scatterCol * 2.2 + vec3(0.55), vec3(0.84, 0.92, 0.96), 0.62) * foamLight;
                waterCol = mix(waterCol, foamCol, foamMask * weatherBoost);
            }
        }
#endif

        outColor = vec4(max(waterCol, vec3(0.0)), playerVis);
        return;
    }

    // --------------------------------------------------------------------------
    // 2. Translucent Stained Glass, Ice, Slime & Nether Portal
    // --------------------------------------------------------------------------
    bool flipTransN = dot(worldSurfN, worldV) < 0.0;
    vec3 N     = flipTransN ? -worldSurfN : worldSurfN;
    vec3 vN    = worldDirToView(N, gbufferModelView);
    vec3 wGeoN = (dot(worldGeoN, worldV) < 0.0) ? -worldGeoN : worldGeoN;
    vec3 vGeoN = worldDirToView(wGeoN, gbufferModelView);

    float opacity = saturate(transAlbedo.a);
    vec3 tint = transAlbedo.rgb;

    vec3 transmitted = bgColor * mix(vec3(1.0), tint * 1.18, clamp(opacity * 1.15, 0.15, 0.92));

    vec3 hemiAmb = mix(atm.ambientGround, atm.ambientSky, N.y * 0.5 + 0.5) * ambScale;
#ifdef DIMENSION_NETHER
    vec3 surfLight = hemiAmb * 0.65
                   + atm.netherKeyCol * saturate(dot(N, atm.lightDir) * 0.70 + 0.30) * (INV_PI * 0.35)
                   + voxelProbe * 0.95
                   + vec3(0.008) * float(NETHER_BRIGHTNESS);
#else
    vec3 surfLight = hemiAmb * skyVis
                   + atm.directColor * saturate(dot(N, atm.lightDir)) * shadowVis * directVis * 0.55
                   + voxelProbe * 0.95
                   + vec3(0.006);
#ifdef DIMENSION_END
    if (endFlash.isActive) {
        float flashShadT = (dot(sunDir, endFlash.dir) > 0.985) ? shadowVis : 0.82;
        surfLight += getEndFlashDirectRadiance(endFlash) * saturate(dot(N, endFlash.dir)) * (0.48 * flashShadT)
                   + computeEndFlashEnvBounce(N, endFlash) * 0.65;
    }
#endif
#endif

    // Tint only the surface contribution. The background already contains
    // the ray traced through the glass and is blended by opacity below.
    vec3 surfaceCol = tint * (surfLight + handLight);

    if (matId == MAT_ICE || matId == MAT_SLIME) {
#ifdef DIMENSION_NETHER
        float sss = 0.24 + 0.32 * saturate(dot(N, atm.lightDir) * 0.5 + 0.5);
        surfaceCol += tint * (atm.netherKeyCol * 0.28 + atm.netherLavaGlow * 0.12) * sss * INV_PI;
#else
        float sss = safePow(saturate(dot(worldV, -atm.lightDir)), 3.0) * 0.45 + 0.18;
        surfaceCol += tint * atm.directColor * shadowVis * directVis * sss * 0.45;
#ifdef DIMENSION_END
        if (endFlash.isActive) {
            float flashShadS = (dot(sunDir, endFlash.dir) > 0.985) ? shadowVis : 0.82;
            float fsss = safePow(saturate(dot(worldV, -endFlash.dir)), 3.0) * 0.52 + 0.16;
            surfaceCol += tint * getEndFlashDirectRadiance(endFlash) * flashShadS * fsss * 0.40;
        }
#endif
#endif
    }

    // Deep Swirling Multi-Octave Dimensional Nether Portal Vortex
    bool isPortal = (matId == MAT_EMISSIVE_MAGIC);
    if (isPortal) {
        vec3 localPos = mod(cameraPosition, 256.0) + frontFeet;
        vec2 uv = abs(worldGeoN.x) > 0.5 ? localPos.zy : localPos.xy;
        float pt = frameTimeCounter;
        vec2 flow = vec2(gradientNoise2D(uv + vec2(0.09, -0.16) * pt),
                         gradientNoise2D(uv + vec2(42.3, 7.1) - vec2(0.13, 0.08) * pt));
        // Integer octave transforms preserve the lattice period across origin shifts.
        vec2 q = uv + flow * 0.32 + vec2(0.04, -0.21) * pt;
        float mist = gradientNoise2D(q + 13.7);
        float plume = gradientNoise2D(mat2(2,-1,1,2) * q + 57.2);
        float dust = gradientNoise2D(mat2(3,4,-4,3) * q - 21.4);
        float field = mist + plume * 0.48 + dust * 0.20;
        float energy = smoothstep(-0.46, 0.49, field);
        float core = smoothstep(0.12, 0.62, field);
        float pulse = 0.94 + 0.06 * sin(pt * 1.6);

        vec2 pRefract = clamp(texcoord + flow * 0.009, vec2(0.002), vec2(0.998));
        float pBackD = texture(depthtex1, pRefract).r;
        if (pBackD > frontDepth + 0.0001 && materialAt(colortex2, pRefract) != MAT_HAND) {
            transmitted = texture(colortex0, pRefract).rgb * vec3(0.72, 0.42, 0.95);
        }

        vec3 deepVoid   = vec3(0.055, 0.008, 0.16);
        vec3 vortexGlow = mix(vec3(0.42, 0.06, 0.88), vec3(1.15, 0.22, 1.35), energy);
        vec3 plasmaCore = vec3(1.45, 0.52, 1.75) * core;
        vec3 portalCol  = mix(deepVoid, vortexGlow, energy * 0.82) + plasmaCore * 1.35;
        float texDetail = mix(0.88, 1.10, saturate(maxOf(tint) * 1.2));
        surfaceCol = portalCol * texDetail * pulse * (1.85 * EMISSIVE_INTENSITY);
    }

    float NdotV = max(dot(N, worldV), 0.001);
    float f0 = (matId == MAT_GLASS) ? 0.065 : 0.045;
    float fresnel = f0 + (1.0 - f0) * pow5(saturate(1.0 - NdotV));

    vec3 viewRefl  = reflect(viewDir, vN);
    vec3 worldRefl = viewDirToWorld(viewRefl, gbufferModelViewInverse);
    vec4 ssr = vec4(0.0);
#ifdef SSR_REFLECTIONS
    if (ssrWeight > 0.0) {
        ssr = traceSSR(colortex0, depthtex1, colortex2, frontView, vGeoN, viewRefl, gbufferProjection, gbufferProjectionInverse, jitterUV);
        ssr.a *= ssrWeight;
    }
#endif

    vec3 envRefl = vec3(0.0);
    if (ssr.a < 0.995) {
        vec4 voxelRT = vec4(0.0);
#ifdef RT_REFLECTIONS
        vec4 glassReflFirst;
        vec3 vOrigin = resolveVoxelRayOrigin(voxelAlbedoTex, frontFeet, cameraPosition, wGeoN, 0.12, glassReflFirst);
        if (inVoxelBounds(ivec3(floor(vOrigin)))) {
            voxelRT = ((frameCounter & 1) == 0)
                ? traceVoxelReflectionRay(voxelAlbedoTex, voxelEmitTex, voxelIrradATex, voxelFaceATex, vOrigin, worldRefl, 40, atm.lightDir, atm.directColor)
                : traceVoxelReflectionRay(voxelAlbedoTex, voxelEmitTex, voxelIrradBTex, voxelFaceBTex, vOrigin, worldRefl, 40, atm.lightDir, atm.directColor);
        }
#endif
        vec4 worldRT = vec4(0.0);
        if (voxelRT.a < 0.995) {
#ifndef DIMENSION_NETHER
#ifdef RT_REFLECTIONS
            worldRT = traceWorldShadowReflection(
                shadowtex1, shadowcolor0, shadowcolor1,
                frontFeet, wGeoN, worldRefl, atm,
                shadowView, shadowProjection, shadowProjectionInverse, shadowInv, viewDist
            );
#endif
#endif
        }
        vec3 skyRefl = vec3(0.0);
        if (voxelRT.a < 0.995 && worldRT.a < 0.995) {
#ifdef DIMENSION_NETHER
            float lavaProx = exp(-max(worldPos.y - 31.0, 0.0) * 0.028) * smoothstep(130.0, 118.0, worldPos.y);
            vec3 nSky = computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, true);
            vec3 lavaRefl = atm.netherLavaGlow * (0.06 + 0.18 * lavaProx);
            skyRefl = mix(lavaRefl, max(nSky, atm.ambientSky * 0.20 * INV_PI), smoothstep(-0.35, 0.40, worldRefl.y))
                    + voxelProbe * 0.14;
#elif defined(DIMENSION_END)
            vec3 eSky = computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, true)
                      + computeEndFlashSky(worldRefl, endFlash, frameTimeCounter, true);
            vec3 eAmb = mix(atm.ambientGround * 0.42, atm.ambientSky * 0.55, worldRefl.y * 0.5 + 0.5) * INV_PI
                      + computeEndFlashEnvBounce(worldRefl, endFlash);
            skyRefl = max(min(eSky, vec3(3.4)), eAmb) + voxelProbe * 0.12;
#else
            skyRefl = computeSkyColor(worldRefl, atm, frameTimeCounter, moonPhase, false) * skyVis
                    + atm.ambientGround * 0.08 * (1.0 - skyVis)
                    + voxelProbe * 0.12 * (1.0 - skyVis * 0.6);
#endif
        }
        vec3 farRefl = mix(skyRefl, worldRT.rgb, worldRT.a);
        envRefl = mix(farRefl, voxelRT.rgb, voxelRT.a);
    }
    vec3 refl = mix(envRefl, ssr.rgb, ssr.a);

    vec3 H = safeNormalize(worldV + atm.lightDir);
    float spec = distributionGGX(max(dot(N, H), 0.0), 0.06) * fresnel * max(dot(N, atm.lightDir), 0.0);
#ifdef DIMENSION_NETHER
    vec3 specCol = atm.netherKeyCol * min(spec, 5.0) * 0.42;
#else
    vec3 specCol = atm.directColor * min(spec, 12.0) * shadowVis * directVis;
#ifdef DIMENSION_END
    if (endFlash.isActive) {
        float flashShadSpec = (dot(sunDir, endFlash.dir) > 0.985) ? shadowVis : 0.85;
        vec3 Hf = safeNormalize(worldV + endFlash.dir);
        float fSpec = distributionGGX(max(dot(N, Hf), 0.0), 0.06) * fresnel * max(dot(N, endFlash.dir), 0.0);
        specCol += getEndFlashDirectRadiance(endFlash) * min(fSpec, 10.0) * flashShadSpec;
    }
#endif
#endif

    vec3 baseBlend = mix(transmitted, surfaceCol, isPortal ? max(opacity, 0.78) : opacity * 0.85);
    vec3 finalCol = mix(baseBlend, refl, saturate(fresnel * (isPortal ? 0.16 : 0.72))) + specCol;

    outColor = vec4(max(finalCol, vec3(0.0)), playerVis);
}

void main() {
    vec4 overlay = texelFetch(colortex13, ivec2(gl_FragCoord.xy), 0);
    bool hasOverlay = any(greaterThan(overlay, vec4(0.0)));
    resolveTranslucency(hasOverlay);
#ifdef DIMENSION_OVERWORLD
    // Opaque particles may be drawn before water. Only attenuate those
    // behind the water surface, leaving foreground smoke and sparks intact.
    if (hasOverlay && isEyeInWater == 0) {
        ivec2 pixel = ivec2(gl_FragCoord.xy);
        vec4 surface = texelFetch(colortex7, pixel, 0);
        if (surface.a > 0.0 && int(surface.b * 255.0 + 0.5) == MAT_WATER) {
            float submerged = texelFetch(colortex15, pixel, 0).r - surface.a;
            overlay *= exp(-max(submerged - 0.05, 0.0) * 0.65);
        }
    }
#endif
    // Preserve the player/shadow rejection mask in scene alpha. Lightning
    // contributes even if it is the only effect and coverage is zero.
    outColor.rgb = outColor.rgb * (1.0 - saturate(overlay.a)) + overlay.rgb;
}
