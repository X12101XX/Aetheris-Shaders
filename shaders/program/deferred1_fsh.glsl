// ==============================================================================
// Aetheris Shaders — Deferred Pass 1 FSH
// Renders Atmospheric Sky + Coexisting 3D Volumetric & Planar Clouds,
// Bilateral-Filtered GTAO, PCSS Soft Shadows + Caustics, World-Space RSM Colored
// Diffuse GI, Rain Puddles, Specular-AA GGX PBR, SSS, Blocklight, Fire & Lightning!
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/atmosphere/clouds.glsl"
#include "/lib/lighting/pbr.glsl"
#include "/lib/lighting/shadows.glsl"
#include "/lib/lighting/shadow_history.glsl"
#include "/lib/lighting/raytrace.glsl"

uniform sampler2D colortex0;
uniform sampler2D colortex1;
uniform sampler2D colortex2;
uniform sampler2D colortex3;
uniform sampler2D colortex5;
uniform sampler2D depthtex0;
uniform sampler2D shadowtex0;
uniform sampler2D shadowtex1;
uniform sampler2D shadowcolor0;
uniform sampler2D shadowcolor1;

uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
uniform mat4 shadowModelView;
uniform mat4 shadowModelViewInverse;
uniform mat4 shadowProjection;
uniform mat4 shadowProjectionInverse;

uniform vec3 cameraPosition;
uniform vec3 sunPosition;
uniform vec3 moonPosition;
uniform vec3 shadowLightPosition;
uniform vec3 fogColor;
uniform vec4 lightningBoltPosition;
uniform float frameTimeCounter;
uniform float rainStrength;
uniform float thunderStrength;
uniform float wetness;
uniform float nightVision;
uniform float darknessFactor;
uniform float viewWidth;
uniform float viewHeight;
uniform int frameCounter;
uniform int moonPhase;
uniform int heldBlockLightValue;
uniform int heldBlockLightValue2;

in vec2 texcoord;

layout(location = 0) out vec4 outHDRColor;
layout(location = 1) out vec4 outUpdatedNormals;
layout(location = 2) out vec4 outUpdatedPBR;

// 3x3 Relative-Depth-Aware Bilateral Blur for Noise-Free GTAO & Contact Shadows
vec2 bilateralFilterAO(vec2 uv, float centerDepth) {
    vec2 texel = 1.0 / vec2(max(viewWidth, 1.0), max(viewHeight, 1.0));
    vec2 centerVal = texture(colortex5, uv).rg;
    vec2 accum = centerVal * 2.0;
    float weightSum = 2.0;
    float invOneMinusD = 1.0 / max(1.0 - centerDepth, 0.0015);

    for (int x = -1; x <= 1; x++) {
        for (int y = -1; y <= 1; y++) {
            if (x == 0 && y == 0) continue;
            vec2 offUV = clamp(uv + vec2(float(x), float(y)) * texel * 1.35, vec2(0.001), vec2(0.999));
            float sd = texture(depthtex0, offUV).r;
            if (sd >= 0.9998 || isHandDepth(sd)) continue;
            float relDepthDiff = abs(sd - centerDepth) * invOneMinusD;
            float depthWeight = exp(-relDepthDiff * 18.0);
            float spatial = (x == 0 || y == 0) ? 1.0 : 0.65;
            float w = depthWeight * spatial;
            accum += texture(colortex5, offUV).rg * w;
            weightSum += w;
        }
    }
    return accum / max(weightSum, 1e-4);
}

void main() {
    mat4 shadowView = stableShadowView(shadowModelView, shadowProjection, cameraPosition,
                                       float(shadowMapResolution));
    mat4 shadowInv = stableShadowInverse(shadowModelView, shadowView, shadowModelViewInverse);
    float depth = texture(depthtex0, texcoord).r;
    vec4 normData = texture(colortex1, texcoord);
    vec4 matLight = texture(colortex2, texcoord);
    vec4 pbrRaw   = texture(colortex3, texcoord);

    // Precompute world-space normal derivatives in uniform control flow (before any early return)
    // so Specular AA is 100% free of Vulkan/OpenGL silhouette derivative UB!
    vec3 viewSurfN  = decodeNormal(normData.xy);
    vec3 viewGeoN   = decodeNormal(normData.zw);
    vec3 worldSurfN = viewDirToWorld(viewSurfN, gbufferModelViewInverse);
    vec3 worldGeoN  = viewDirToWorld(viewGeoN, gbufferModelViewInverse);
    vec3 dSurfNdx = dFdx(worldSurfN);
    vec3 dSurfNdy = dFdy(worldSurfN);
    float surfNormalVar = dot(dSurfNdx, dSurfNdx) + dot(dSurfNdy, dSurfNdy);

#ifdef DIMENSION_END
    vec3 endLightView = dot(shadowLightPosition, shadowLightPosition) > 0.01 ? shadowLightPosition : sunPosition;
    vec3 sunDir  = viewDirToWorld(safeNormalize(endLightView), gbufferModelViewInverse);
#else
    vec3 sunDir  = viewDirToWorld(safeNormalize(sunPosition), gbufferModelViewInverse);
#endif
    vec3 moonDir = viewDirToWorld(safeNormalize(moonPosition), gbufferModelViewInverse);
    AtmosphereParams atm = computeAtmosphereParams(sunDir, moonDir, rainStrength, thunderStrength);
    atm = applyNetherBiomeMood(atm, fogColor);

    float dither = ignTemporal(gl_FragCoord.xy, frameCounter);

    // --------------------------------------------------------------------------
    // 1. Sky Pixels: Full HDR Atmospheric Sky + Stars + Aurora + Dual-Layer Clouds
    // --------------------------------------------------------------------------
    if (depth >= 0.9999) {
        vec3 viewRay  = safeNormalize(screenToView(vec3(texcoord, 1.0), gbufferProjectionInverse));
        vec3 worldRay = viewDirToWorld(viewRay, gbufferModelViewInverse);

        vec3 skyCol = computeSkyColor(worldRay, atm, frameTimeCounter, moonPhase, true);
#if defined(DIMENSION_NETHER) || defined(DIMENSION_END)
        vec3 skyHaze = vec3(0.0);
#else
        vec3 skyHaze = computeSkyColor(worldRay, atm, frameTimeCounter, moonPhase, false);
#endif
        vec4 clouds = renderVolumetricClouds(worldRay, cameraPosition, atm, frameTimeCounter, dither, 4000.0, lightningBoltPosition, skyHaze);
        vec3 finalSky = skyCol * (1.0 - clouds.a) + clouds.rgb;

        outHDRColor       = vec4(finalSky, 1.0);
        outUpdatedNormals = normData;
        outUpdatedPBR     = pbrRaw;
        return;
    }

    // --------------------------------------------------------------------------
    // 2. Opaque Geometry: Reconstruct Positions, Normals & Material
    // --------------------------------------------------------------------------
    vec3 albedoLinear = texture(colortex0, texcoord).rgb;
    float blockLight  = matLight.r;
    float skyLight    = matLight.g;
    int   matId       = int(floor(matLight.b * 255.0 + 0.5));
    if (matId == MAT_PLAYER) matId = MAT_ENTITY; // Keep normal entity lighting.
    bool  isHand      = (matId == MAT_HAND) || isHandDepth(depth);

#if defined(DIMENSION_NETHER) || defined(DIMENSION_END)
    float vanillaAO   = mix(0.44, 1.0, matLight.a);
#else
    float vanillaAO   = mix(0.36, 1.0, matLight.a);
#endif

    vec2 jitterUV = isHand ? vec2(0.0) : rasterJitterUV(frameCounter, textureSize(depthtex0, 0));
    vec3 viewPos  = screenToView(vec3(texcoord - jitterUV, depth), gbufferProjectionInverse);
    vec3 feetPos  = viewToFeet(viewPos, gbufferModelViewInverse);
    vec3 worldPos = feetPos + cameraPosition;
    float viewDist = length(feetPos);

    vec3 V = safeNormalize(-feetPos);
    MaterialPBR mat = unpackMaterial(albedoLinear, pbrRaw, matId);

    // --------------------------------------------------------------------------
    // 2B. Blazing Blackbody Plasma Fire, Soul Fire & Electric Plasma Lightning
    // --------------------------------------------------------------------------
    if (matId == MAT_FIRE || matId == MAT_SOUL_FIRE) {
#ifdef FIRE_EFFECTS
        float coreHeat = smoothstep(0.18, 1.15, luminance(mat.albedo));
        float flamePulse = 0.90 + 0.14 * sin(frameTimeCounter * 14.5 + worldPos.x * 3.1 + worldPos.z * 2.7)
                                       * cos(frameTimeCounter * 9.3 - worldPos.y * 4.2);
        float fireGain = mix(4.2, 10.8, coreHeat) * flamePulse * EMISSIVE_INTENSITY;
        vec3 fireRadiance = mat.albedo * fireGain;
#else
        vec3 fireRadiance = mat.albedo * (5.2 * EMISSIVE_INTENSITY);
#endif
        fireRadiance *= (1.0 - darknessFactor * 0.65);
        outHDRColor       = vec4(max(fireRadiance, vec3(0.0)), 1.0);
        outUpdatedNormals = normData;
        outUpdatedPBR     = pbrRaw;
        return;
    }

    if (matId == MAT_LIGHTNING) {
#ifdef LIGHTNING_EFFECTS
        float coreHeat = smoothstep(0.35, 1.20, luminance(mat.albedo));
        float arcPulse = 0.88 + 0.22 * sin(frameTimeCounter * 44.0 + worldPos.y * 2.8);
        float boltGain = mix(6.5, 16.0, coreHeat) * arcPulse * EMISSIVE_INTENSITY;
        vec3 boltRad = mat.albedo * boltGain;
#else
        vec3 boltRad = mat.albedo * (6.0 * EMISSIVE_INTENSITY);
#endif
        outHDRColor       = vec4(max(boltRad, vec3(0.0)), 1.0);
        outUpdatedNormals = normData;
        outUpdatedPBR     = pbrRaw;
        return;
    }

    // Dynamic rain wetness, puddles & expanding raindrop ripples (skip hand)
    if (!isHand) {
        applyRainPuddles(mat, worldSurfN, worldGeoN, worldPos, skyLight, wetness, rainStrength, frameTimeCounter, matId);
        // Apply Geometric Specular Anti-Aliasing (uses uniform-control-flow precomputed normal variance)
        mat.roughness = applySpecularAAFromVariance(mat.roughness, surfNormalVar, viewDist);
    }

    // Bilateral-filtered GTAO + Screen-Space Contact Shadows
    vec2 aoContact = isHand ? vec2(1.0) : bilateralFilterAO(texcoord, depth);
    float combinedAO = vanillaAO * aoContact.r;

    // --------------------------------------------------------------------------
    // 3. Direct Sun / Moon / End Eclipse Lighting & Nether Volcanic Relief
    // --------------------------------------------------------------------------
    float shadowMask = 1.0;
    vec3 directLight = vec3(0.0);
#ifndef DIMENSION_NETHER
    vec3 shadowTrans = vec3(1.0);
    if (!isHand) {
        float playerOcclusion;
        shadowTrans = sampleShadowMap(
            shadowtex0, shadowtex1, shadowcolor0, shadowcolor1,
            feetPos, worldGeoN, atm.lightDir,
            shadowView, shadowProjection,
            frameTimeCounter, cameraPosition, true, playerOcclusion
        );
        shadowMask = 1.0 - playerOcclusion;
        // Near alpha carries player visibility. Values in [2,3] transport
        // distant visibility through deferred2 until composite saves it.
        float historyWeight = distantShadowWeight(feetPos, shadowView, shadowProjection);
        if (historyWeight > 0.0 && shadowTrans.r == shadowTrans.g && shadowTrans.g == shadowTrans.b) {
            float vis = resolveObjectShadow(shadowTrans.r, feetPos, cameraPosition - previousCameraPosition,
                                            1.0, historyWeight, frameCounter);
            shadowTrans = vec3(vis);
            shadowMask = 2.0 + vis;
        }
        if (matId != MAT_FOLIAGE && matId != MAT_LEAVES) {
            shadowTrans *= mix(1.0, aoContact.g, 0.82);
        }
#ifndef DIMENSION_END
        float cloudShad = getCloudShadow(worldPos, atm.lightDir, frameTimeCounter, rainStrength);
        shadowTrans *= cloudShad;
#endif
    } else {
#ifdef DIMENSION_END
        shadowTrans = vec3(0.90);
#else
        shadowTrans = vec3(smoothstep(0.15, 0.85, skyLight));
#endif
    }

#ifdef DIMENSION_END
    float skyGate = 1.0;
#else
    float skyGate = smoothstep(0.03, 0.25, skyLight);
#endif
    directLight = evaluateDirectPBR(mat, worldSurfN, V, atm.lightDir, atm.directColor, shadowTrans * skyGate);
#else
    vec3 cavernKeyDir = atm.lightDir;
    vec3 magmaUpDir   = safeNormalize(vec3(-0.42, -0.78, -0.46));

    float ndKey = saturate(dot(worldSurfN, cavernKeyDir) * 0.72 + 0.28);
    float ndMag = saturate(dot(worldSurfN, magmaUpDir) * 0.55 + 0.45);
    float entityGround = (matId == MAT_ENTITY) ? 0.80 : 1.0;
    vec3 kDNether = (1.0 - mat.metallic * 0.85) * mat.albedo * INV_PI;
    directLight = kDNether * (atm.ambientSky * 0.84 * ndKey + atm.ambientGround * 0.24 * ndMag) * (combinedAO * entityGround);
#endif

    // --------------------------------------------------------------------------
    // 4. Hemispherical Sky Ambient + World-Space RSM Colored Diffuse Bounce GI!
    // --------------------------------------------------------------------------
#if defined(DIMENSION_NETHER) || defined(DIMENSION_END)
    float skyVis = 1.0;
#else
    float skyVis = safePow(skyLight, 1.38);
#endif
    float hemiUp = worldSurfN.y * 0.5 + 0.5;
    vec3 skyBounce = mix(atm.ambientGround, atm.ambientSky, hemiUp);

#ifdef DIMENSION_END
    float bounceDirFactor = saturate(dot(worldSurfN, -atm.lightDir) * 0.5 + 0.5);
    vec3 bounceFill = atm.directColor * 0.048 * bounceDirFactor;
#else
    float bounceDirFactor = saturate(dot(worldSurfN, -atm.lightDir) * 0.5 + 0.5) * atm.dayFactor;
    vec3 bounceFill = atm.directColor * 0.046 * bounceDirFactor * skyVis;
#endif

#ifdef DIMENSION_NETHER
    vec3 minAmbient = vec3(0.11, 0.08, 0.07) * float(NETHER_BRIGHTNESS);
#elif defined(DIMENSION_END)
    vec3 minAmbient = vec3(0.068, 0.060, 0.115) * float(END_BRIGHTNESS);
#else
    vec3 minAmbient = vec3(0.12, 0.14, 0.18) * (1.0 - skyVis * 0.75);
#endif

    vec3 kDAmbient = (1.0 - mat.metallic * 0.85) * mat.albedo * INV_PI;
    vec3 ambientLight = kDAmbient * ((skyBounce + bounceFill) * skyVis + minAmbient) * combinedAO;

    // World-Space Reflective Shadow Map (RSM) Colored Diffuse Bounce GI!
    // Strong direct sunlight hitting a colored block bounces that block's real color onto nearby walls & floors!
#ifndef DIMENSION_NETHER
#ifndef DIMENSION_END
    if (!isHand && matId != MAT_FOLIAGE) {
        vec3 rsmIrrad = evaluateRSMDiffuseGI(
            shadowtex1, shadowcolor0, shadowcolor1,
            feetPos, worldSurfN, atm.lightDir, atm.directColor,
            shadowView, shadowProjection, shadowProjectionInverse, shadowInv,
            matId == MAT_SNOW ? 0.5 : dither
        );
        // Modulate slightly by outdoor/room skylight proximity so sealed deep caves don't falsely receive sun bounce
        float rsmGate = smoothstep(0.02, 0.35, skyLight);
        ambientLight += kDAmbient * rsmIrrad * rsmGate * mix(0.55, 1.0, combinedAO);
    }
#endif
#endif

    float NdotV = max(dot(worldSurfN, V), 0.001);
    vec3 F0 = computeF0(mat);
    vec3 ambSpecF = fresnelSchlickRoughness(NdotV, F0, mat.roughness);
    ambientLight += ambSpecF * (atm.ambientSky * skyVis + minAmbient * 1.1) * (0.35 * INV_PI * combinedAO);

    // --------------------------------------------------------------------------
    // 5. Physical Blocklight, Dual-Hand Light & Dynamic Thunderstorm Lightning Flash!
    // --------------------------------------------------------------------------
    float blCurve = safePow(blockLight, 2.30) * 3.0 + safePow(blockLight, 5.2) * 4.6;
    float flicker = 0.95 + 0.05 * sin(frameTimeCounter * 7.6 + worldPos.x * 0.55) * cos(frameTimeCounter * 5.1 - worldPos.z * 0.55);
    vec3 torchBase = mix(vec3(1.00, 0.76, 0.48), vec3(1.00, 0.50, 0.16), clamp(BLOCKLIGHT_WARMTH * 0.68, 0.0, 1.0));
    float dayMask = mix(1.0, 0.56, atm.dayFactor * skyVis * (1.0 - rainStrength * 0.6));
    float blAO = mix(0.45, 1.0, combinedAO);
    vec3 blockLighting = kDAmbient * torchBase * blCurve * flicker * dayMask * blAO;

    if (blockLight > 0.04) {
        vec3 Lbl = safeNormalize(vec3(0.0, 0.62, 0.0) + worldSurfN * 0.55 + reflect(-V, worldSurfN) * 0.25);
        vec3 Hbl = safeNormalize(V + Lbl);
        float NdotHbl = max(dot(worldSurfN, Hbl), 0.0);
        float roughBL = max(mat.roughness, 0.18);
        float Dbl = distributionGGX(NdotHbl, roughBL);
        vec3  Fbl = fresnelSchlickRoughness(NdotV, F0, mat.roughness);
        float specMask = smoothstep(0.18, 0.92, mat.smoothness);
        vec3 blSpec = (Fbl * (0.28 + min(Dbl * 0.16, 1.8) * specMask)) * torchBase * blCurve * (INV_PI * 0.58) * flicker * dayMask * blAO;
        blockLighting += blSpec;
    }

#ifdef HANDHELD_LIGHT
    float heldMain = float(heldBlockLightValue);
    float heldOff  = float(heldBlockLightValue2);
    float effHeld  = clamp(max(heldMain, heldOff) + 0.25 * min(heldMain, heldOff), 0.0, 15.0);
    if (effHeld > 0.5 && !isHand) {
        vec3 handOffset = vec3(0.0, -0.15, 0.0);
        vec3 toHand = handOffset - feetPos;
        float distHand = length(toHand);
        float radius = effHeld * 1.10;
        if (distHand < radius) {
            vec3 Lh = toHand / max(distHand, 1e-4);
            float atten = sq(saturate(1.0 - distHand / radius)) / (1.0 + distHand * distHand * 0.16);
            float ndlHand = saturate(dot(worldSurfN, Lh) * 0.78 + 0.22);
            vec3 handRad = torchBase * (effHeld / 15.0) * atten * 6.8 * flicker;
            blockLighting += kDAmbient * handRad * ndlHand;

            float NdotLh = max(dot(worldSurfN, Lh), 0.0);
            if (NdotLh > 0.001) {
                vec3 Hh = safeNormalize(V + Lh);
                float roughH = max(mat.roughness, 0.12);
                float Dh = distributionGGX(max(dot(worldSurfN, Hh), 0.0), roughH);
                float Gh = geometrySmith(NdotV, NdotLh, roughH);
                vec3  Fh = fresnelSchlick(max(dot(Hh, V), 0.0), F0);
                vec3 specH = min((Dh * Gh * Fh) / max(4.0 * NdotV * NdotLh, 1e-4), vec3(6.0));
                blockLighting += specH * handRad * NdotLh * 0.42;
            }
        }
    }
#endif

#ifdef LIGHTNING_EFFECTS
    // Real-time Dynamic Lightning Strike Illumination + Wet Puddle Electric Specular Flash!
    if (lightningBoltPosition.w > 0.5 && !isHand) {
        vec3 boltOrigin = lightningBoltPosition.xyz + vec3(0.0, 14.0, 0.0);
        vec3 toBolt = boltOrigin - feetPos;
        float boltDist = length(toBolt);
        if (boltDist < 150.0) {
            vec3 Lb = toBolt / max(boltDist, 1e-4);
            float boltAtten = 1.0 / (1.0 + boltDist * boltDist * 0.0036);
            float outdoorMask = smoothstep(0.08, 0.55, skyLight);
            float ndlBolt = saturate(dot(worldSurfN, Lb) * 0.85 + 0.15);
            vec3 boltLightCol = vec3(0.46, 0.72, 1.42) * 3.4 * boltAtten * outdoorMask;
            blockLighting += kDAmbient * boltLightCol * ndlBolt * combinedAO;

            float NdotLb = max(dot(worldSurfN, Lb), 0.0);
            if (NdotLb > 0.001 && mat.smoothness > 0.25) {
                vec3 Hb = safeNormalize(V + Lb);
                float roughB = max(mat.roughness, 0.10);
                float Db = distributionGGX(max(dot(worldSurfN, Hb), 0.0), roughB);
                float Gb = geometrySmith(NdotV, NdotLb, roughB);
                vec3  Fb = fresnelSchlick(max(dot(Hb, V), 0.0), F0);
                vec3 specB = min((Db * Gb * Fb) / max(4.0 * NdotV * NdotLb, 1e-4), vec3(7.0));
                blockLighting += specB * boltLightCol * NdotLb * 0.55;
            }
        }
    }
#endif

    // --------------------------------------------------------------------------
    // 6. Emissives, Night Vision & Darkness Effects
    // --------------------------------------------------------------------------
    vec3 emissiveLight = vec3(0.0);
    if (mat.emission > 0.005) {
        vec3 emitTint = mat.albedo;
        if (matId == MAT_EMISSIVE_WARM)       emitTint *= vec3(1.26, 0.96, 0.74);
        else if (matId == MAT_EMISSIVE_COOL)  emitTint *= vec3(0.80, 1.15, 1.28);
        else if (matId == MAT_EMISSIVE_MAGIC) emitTint *= vec3(1.18, 0.86, 1.38);
        emissiveLight = emitTint * (mat.emission * 4.8 + sq(mat.emission) * 5.6) * EMISSIVE_INTENSITY;
    }

    vec3 totalRadiance = directLight + ambientLight + blockLighting + emissiveLight;

    if (nightVision > 0.001) {
        totalRadiance = max(totalRadiance, mat.albedo * vec3(0.45, 0.50, 0.58) * nightVision);
    }
    totalRadiance *= (1.0 - darknessFactor * 0.75);

    vec3 updatedViewN = worldDirToView(worldSurfN, gbufferModelView);
    outHDRColor       = vec4(max(totalRadiance, vec3(0.0)), shadowMask);
    outUpdatedNormals = vec4(encodeNormal(updatedViewN), normData.zw);
    outUpdatedPBR     = vec4(mat.smoothness, mat.f0, pbrRaw.b, mat.emission);
}
