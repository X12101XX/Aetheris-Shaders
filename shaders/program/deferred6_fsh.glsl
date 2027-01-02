// ==============================================================================
// Aetheris Shaders — Deferred Pass 6 FSH (High-Contrast PBR + Pure RT Lighting)
// Combines:
//   - HDR Atmospheric Sky + Dual-Layer Clouds
//   - High-contrast Direct Sun/Moon PCSS + Contact Shadows + Cloud Shadows
//   - Pure SVGF-denoised 3D Voxel Ray-Traced Colored Blocklight & Multi-Bounce GI
//     (zero legacy vanilla warm-yellow blocklight!)
//   - Calibrated HDR Emissives (Lava, Fire, Soul Fire, Amethyst, Cool/Warm)
//   - Specular-AA GGX PBR, Rain Puddles & Lightning Flash
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/lighting/pbr.glsl"
#include "/lib/lighting/voxel.glsl"
#ifndef DIMENSION_NETHER
#include "/lib/util/shadow_grid.glsl"
#include "/lib/atmosphere/clouds.glsl"
#include "/lib/lighting/shadows.glsl"
#include "/lib/lighting/shadow_history.glsl"
#endif

uniform sampler2D colortex0;  // Albedo
uniform sampler2D colortex1;  // Encoded view surface & geometric normals
uniform sampler2D colortex2;  // blockLight, skyLight, matId/255, vanillaAO
uniform sampler2D colortex3;  // smoothness, f0, poroSSS, emission
uniform sampler2D colortex5;  // GTAO + Contact Shadow
uniform sampler2D colortex9;  // Temporally filtered skyRTVis in A from deferred2
uniform sampler2D colortex11; // SVGF-denoised RT colored irradiance RGB from deferred5
uniform sampler2D depthtex0;

uniform sampler3D voxelEmitTex;
uniform sampler3D voxelIrradATex;
uniform sampler3D voxelIrradBTex;

#ifndef DIMENSION_NETHER
uniform sampler2D shadowtex0;
uniform sampler2D shadowtex1;
uniform sampler2D shadowcolor0;
uniform sampler2D shadowcolor1;
#endif

uniform mat4 gbufferProjectionInverse;
uniform mat4 gbufferModelView;
uniform mat4 gbufferModelViewInverse;
#ifndef DIMENSION_NETHER
uniform mat4 shadowModelView;
uniform mat4 shadowProjection;
#endif

uniform vec3 cameraPosition;
uniform vec3 sunPosition;
uniform vec3 moonPosition;
uniform vec3 shadowLightPosition;
uniform vec3 fogColor;
uniform vec4 lightningBoltPosition;
#ifdef DIMENSION_END
uniform vec3 endFlashPosition;
uniform float endFlashIntensity;
uniform float previousEndFlashIntensity;
#endif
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
uniform int heldItemId;
uniform int heldItemId2;
uniform int heldBlockLightValue;
uniform int heldBlockLightValue2;

in vec2 texcoord;

layout(location = 0) out vec4 outHDRColor;
layout(location = 1) out vec4 outUpdatedNormals;
layout(location = 2) out vec4 outUpdatedPBR;
layout(location = 3) out vec4 outAlbedoAO;

// 3x3 relative-depth- and normal-aware bilateral blur for GTAO, Contact Shadow & skyRTVis
vec3 bilateralFilterAOSky(vec2 uv, float centerDepth, vec3 centerViewGeoN) {
    vec2 texel = 1.0 / vec2(max(viewWidth, 1.0), max(viewHeight, 1.0));
    vec2 centerAO = texture(colortex5, uv).rg;
    float centerSky = texture(colortex9, uv).a;
    vec3 accum = vec3(centerAO, centerSky) * 2.0;
    float weightSum = 2.0;
    float invOneMinusD = 1.0 / max(1.0 - centerDepth, 0.0015);

    for (int x = -1; x <= 1; x++) {
        for (int y = -1; y <= 1; y++) {
            if (x == 0 && y == 0) continue;
            vec2 offUV = clamp(uv + vec2(float(x), float(y)) * texel * 1.35, vec2(0.001), vec2(0.999));
            float sd = texture(depthtex0, offUV).r;
            if (sd >= 0.9998 || isHandPixel(colortex2, offUV)) continue;
            float ndot = saturate(dot(centerViewGeoN, decodeNormal(texture(colortex1, offUV).zw)));
            if (ndot < 0.80) continue;
            float relDepthDiff = abs(sd - centerDepth) * invOneMinusD;
            float depthWeight = exp(-relDepthDiff * 18.0);
            float spatial = (x == 0 || y == 0) ? 1.0 : 0.65;
            float w = depthWeight * spatial * sq(ndot);
            accum += vec3(texture(colortex5, offUV).rg, texture(colortex9, offUV).a) * w;
            weightSum += w;
        }
    }
    return accum / max(weightSum, 1e-4);
}

void main() {
    float depth = texture(depthtex0, texcoord).r;
    vec4 normData = texture(colortex1, texcoord);
    vec4 matLight = texture(colortex2, texcoord);
    vec4 pbrRaw   = texture(colortex3, texcoord);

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
    EndFlashState endFlash = computeEndFlashState(
        endFlashPosition, endFlashIntensity, previousEndFlashIntensity, gbufferModelViewInverse
    );
#else
    vec3 sunDir  = viewDirToWorld(safeNormalize(sunPosition), gbufferModelViewInverse);
#endif
    vec3 moonDir = viewDirToWorld(safeNormalize(moonPosition), gbufferModelViewInverse);
    AtmosphereParams atm = computeAtmosphereParams(sunDir, moonDir, rainStrength, thunderStrength);
    atm = applyNetherBiomeMood(atm, fogColor);

    float dither = ignTemporal(gl_FragCoord.xy, frameCounter);

    int matId = int(floor(matLight.b * 255.0 + 0.5));
    if (matId == MAT_BEACON) {
        vec3 beam = textureLod(colortex0, texcoord, 0.0).rgb;
        outHDRColor = vec4(beam * (1.0 - darknessFactor * 0.65), 1.0);
        outUpdatedNormals = normData;
        outUpdatedPBR = pbrRaw;
        outAlbedoAO = vec4(beam, 1.0);
        return;
    }

    // --------------------------------------------------------------------------
    // 1. Sky Pixels: Full HDR Atmospheric Sky + Dual-Layer Clouds
    // --------------------------------------------------------------------------
    if (depth >= 0.9999) {
        vec3 viewRay  = safeNormalize(screenToView(vec3(texcoord, 1.0), gbufferProjectionInverse));
        vec3 worldRay = viewDirToWorld(viewRay, gbufferModelViewInverse);

        vec3 skyCol = computeSkyColor(worldRay, atm, frameTimeCounter, moonPhase, true);
#ifdef DIMENSION_END
        skyCol += computeEndFlashSky(worldRay, endFlash, frameTimeCounter, false);
#endif
#ifdef DIMENSION_NETHER
        vec3 finalSky = skyCol;
#else
#ifdef DIMENSION_END
        vec3 skyHaze = vec3(0.0);
#else
        vec3 skyHaze = computeSkyColor(worldRay, atm, frameTimeCounter, moonPhase, false);
#endif
        vec4 clouds = renderVolumetricClouds(worldRay, cameraPosition, atm, frameTimeCounter, dither, 4000.0, lightningBoltPosition, skyHaze);
        vec3 finalSky = skyCol * (1.0 - clouds.a) + clouds.rgb;
#endif
        outHDRColor       = vec4(finalSky, 1.0);
        outUpdatedNormals = normData;
        outUpdatedPBR     = pbrRaw;
        outAlbedoAO       = vec4(0.0);
        return;
    }

    // --------------------------------------------------------------------------
    // 2. Opaque Geometry: Reconstruct Positions, Normals & Material
    // --------------------------------------------------------------------------
    vec3 albedoLinear = texture(colortex0, texcoord).rgb;
    float skyLight    = matLight.g;
    if (matId == MAT_PLAYER) matId = MAT_ENTITY; // Keep normal entity lighting.
    bool  isHand      = isHandMaterial(matId);

#if defined(DIMENSION_NETHER) || defined(DIMENSION_END)
    float vanillaAO   = mix(0.24, 1.0, matLight.a);
#else
    float vanillaAO   = mix(0.22, 1.0, matLight.a);
#endif

    vec2 jitterUV = isHand ? vec2(0.0) : rasterJitterUV(frameCounter, textureSize(depthtex0, 0));
    vec3 viewPos  = screenToView(vec3(texcoord - jitterUV, depth), gbufferProjectionInverse);
    vec3 feetPos  = viewToFeet(viewPos, gbufferModelViewInverse);
    vec3 worldPos = feetPos + cameraPosition;
    float viewDist = length(feetPos);

    vec3 V = safeNormalize(-feetPos);
    MaterialPBR mat = unpackMaterial(albedoLinear, pbrRaw, matId);

    // --------------------------------------------------------------------------
    // 2B. Calibrated Blackbody Plasma Fire, Soul Fire & Electric Plasma Lightning
    // --------------------------------------------------------------------------
    if (matId == MAT_FIRE || matId == MAT_SOUL_FIRE) {
        vec3 shapedFire = safePow(max(mat.albedo, vec3(0.0)), vec3(1.12));
        float coreHeat  = smoothstep(0.14, 0.86, luminance(mat.albedo));
        float emScale   = 0.65 + 0.35 * EMISSIVE_INTENSITY;
#ifdef FIRE_EFFECTS
        float flamePulse = 0.94 + 0.08 * sin(frameTimeCounter * 14.5 + worldPos.x * 3.1 + worldPos.z * 2.7)
                                       * cos(frameTimeCounter * 9.3 - worldPos.y * 4.2);
        float fireGain = mix(1.35, 3.65, safePow(coreHeat, 1.35)) * flamePulse * emScale;
#else
        float fireGain = mix(1.25, 3.10, safePow(coreHeat, 1.35)) * emScale;
#endif
        vec3 fireRadiance = shapedFire * fireGain;
        fireRadiance *= (1.0 - darknessFactor * 0.65);
        outHDRColor       = vec4(max(fireRadiance, vec3(0.0)), 1.0);
        outUpdatedNormals = normData;
        outUpdatedPBR     = pbrRaw;
        outAlbedoAO       = vec4(mat.albedo, 1.0);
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
        outAlbedoAO       = vec4(mat.albedo, 1.0);
        return;
    }

    // --------------------------------------------------------------------------
    // 2C. Authentic Vanilla Lava (Calibrated Rich Molten Texture Across Auto-Exposure)
    // --------------------------------------------------------------------------
    if (matId == MAT_LAVA) {
        vec3 shapedAlb = safePow(max(mat.albedo, vec3(0.0)), vec3(1.18));
        float lavaLum  = luminance(mat.albedo);
        float lavaHeat = smoothstep(0.06, 0.68, lavaLum);
        float pulse    = 0.96 + 0.04 * sin(frameTimeCounter * 2.2 + worldPos.x * 0.55 + worldPos.z * 0.48);
        float emScale  = 0.65 + 0.35 * EMISSIVE_INTENSITY;
        float lavaGain = mix(1.05, 3.85, safePow(lavaHeat, 1.25)) * emScale * pulse;
        vec3 lavaRad   = shapedAlb * vec3(1.28, 0.90, 0.46) * lavaGain;
        lavaRad *= (1.0 - darknessFactor * 0.65);
        outHDRColor       = vec4(max(lavaRad, vec3(0.0)), 1.0);
        outUpdatedNormals = normData;
        outUpdatedPBR     = pbrRaw;
        outAlbedoAO       = vec4(mat.albedo, 1.0);
        return;
    }

    if (!isHand) {
        applyRainPuddles(mat, worldSurfN, worldGeoN, worldPos, skyLight, wetness, rainStrength, frameTimeCounter, matId);
        mat.roughness = applySpecularAAFromVariance(mat.roughness, surfNormalVar, viewDist);
    }

    vec3 aoContactSky = isHand ? vec3(1.0, 1.0, skyLight) : bilateralFilterAOSky(texcoord, depth, viewGeoN);
    float combinedAO = vanillaAO * aoContactSky.r;
    float skyRTVis = saturate(aoContactSky.b);

    // --------------------------------------------------------------------------
    // 3. Direct Sun / Moon Lighting (Overworld) OR Subtle Cavern Relief (Nether)
    // --------------------------------------------------------------------------
    float shadowMask = 1.0;
    vec3 directLight = vec3(0.0);
#ifndef DIMENSION_NETHER
#ifdef DIMENSION_END
    float skyGate = 1.0;
#else
    float skyGate = smoothstep(0.03, 0.25, skyLight);
#endif
    vec3 shadowTrans = vec3(1.0);
    if (!isHand && skyGate > 0.0) {
        mat4 shadowView = resolveStableShadowView(shadowModelView, shadowProjection, cameraPosition,
                                                  float(shadowMapResolution));
        float playerOcclusion;
#ifdef DIMENSION_END
        vec3 shadowLightDir = sunDir;
#else
        vec3 shadowLightDir = atm.lightDir;
#endif
        // Thin two-sided grass/leaf quads stay sunlit on their backlit side;
        // solid blocks retain their true outward geometric normal.
        vec3 shadowGeoN = ((matId == MAT_FOLIAGE || matId == MAT_LEAVES) && dot(worldGeoN, shadowLightDir) < 0.0)
                        ? -worldGeoN : worldGeoN;
        shadowTrans = sampleShadowMap(
            shadowtex0, shadowtex1, shadowcolor0, shadowcolor1,
            feetPos, shadowGeoN, shadowLightDir,
            shadowView, shadowProjection,
            frameTimeCounter, cameraPosition, true, playerOcclusion
        );
        shadowMask = 1.0 - playerOcclusion;
        // Near alpha carries player visibility. Values in [2,3] transport
        // static shadow visibility through deferred7 until composite saves it.
        float historyWeight = (matId == MAT_ENTITY)
            ? 0.0
            : shadowHistoryWeight(feetPos, shadowView, shadowProjection, playerOcclusion);
#ifdef DIMENSION_END
        if (endFlash.transient > 0.08) {
            historyWeight = 0.0;
        }
#endif
        if (historyWeight > 0.0 && shadowTrans.r == shadowTrans.g && shadowTrans.g == shadowTrans.b) {
            float vis = resolveObjectShadow(shadowTrans.r, feetPos, cameraPosition - previousCameraPosition,
                                            1.0, historyWeight, frameCounter);
            shadowTrans = vec3(vis);
            shadowMask = 2.0 + vis;
        }
        if (matId != MAT_FOLIAGE && matId != MAT_LEAVES) {
            shadowTrans *= mix(1.0, aoContactSky.g, 0.85);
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
    // Smoothly bridge steady starlight shadows across shadowModelView basis handovers
    float basisSettle = shadowBasisSettle();
    vec3 steadyShadow = mix(vec3(0.68), shadowTrans, mix(basisSettle, 1.0, smoothstep(0.02, 0.14, endFlash.rawIntensity)));
    vec3 steadyDirectCol = atm.directColor * mix(1.0, 0.68, endFlash.burst);
    directLight = evaluateDirectPBR(mat, worldSurfN, worldGeoN, V, atm.lightDir, steadyDirectCol, steadyShadow * skyGate, matId);

    if (endFlash.isActive) {
        bool flashShadowSynced = !isHand && endFlash.hasDir && (dot(sunDir, endFlash.dir) > 0.985);
        float openFlashSky = isHand ? 0.82 : mix(0.20, 1.0, skyRTVis);
        vec3 flashShadow = flashShadowSynced
            ? shadowTrans
            : vec3(mix(0.42, 1.0, aoContactSky.g) * openFlashSky);
        vec3 flashRad = getEndFlashDirectRadiance(endFlash);
        directLight += evaluateDirectPBR(mat, worldSurfN, worldGeoN, V, endFlash.dir, flashRad, flashShadow, matId);
    }
#else
    directLight = evaluateDirectPBR(mat, worldSurfN, worldGeoN, V, atm.lightDir, atm.directColor, shadowTrans * skyGate, matId);
#endif
#else
    // Deep, moody volcanic cavern relief: intentionally low so true RT lava/fire/soul/portal light dominates!
    float lavaProximity = exp(-max(worldPos.y - 31.0, 0.0) * 0.038) * smoothstep(130.0, 118.0, worldPos.y);
    float lavaShimmer   = 0.94 + 0.06 * sin(frameTimeCounter * 2.35 + worldPos.x * 0.36 - worldPos.z * 0.32);

    vec3 cavernKeyDir = atm.lightDir;
    vec3 cavernRimDir = safeNormalize(vec3(-0.62, 0.36, -0.70));
    vec3 lavaUpDir    = vec3(0.0, -1.0, 0.0);

    float ndKey  = saturate(dot(worldSurfN, cavernKeyDir) * 0.86 + 0.14);
    float ndRim  = saturate(dot(worldSurfN, cavernRimDir) * 0.76 + 0.24);
    float ndLava = saturate(dot(worldSurfN, lavaUpDir) * 0.78 + 0.22);

    float entityGround = (matId == MAT_ENTITY) ? 0.88 : 1.0;
    vec3 kDNether = (1.0 - mat.metallic * 0.85) * mat.albedo * INV_PI;
    vec3 lavaBounceIrrad = atm.netherLavaGlow * (0.04 + 0.16 * lavaProximity) * lavaShimmer;

    directLight = kDNether * (
        atm.netherKeyCol * 0.28 * ndKey
      + atm.netherRimCol * 0.14 * ndRim
      + lavaBounceIrrad * ndLava
    ) * (combinedAO * entityGround);

    if (mat.smoothness > 0.22) {
        float nNdotV = max(dot(worldSurfN, V), 1e-4);
        vec3 nF0 = computeF0(mat);
        float roughN = max(mat.roughness, 0.14);

        float nNdotLKey = max(dot(worldSurfN, cavernKeyDir), 0.0);
        if (nNdotLKey > 0.001) {
            vec3 Hk = safeNormalize(V + cavernKeyDir);
            float Dk = distributionGGX(max(dot(worldSurfN, Hk), 0.0), roughN);
            float Gk = geometrySmith(nNdotV, nNdotLKey, roughN);
            vec3  Fk = fresnelSchlick(max(dot(Hk, V), 0.0), nF0);
            vec3 specK = min((Dk * Gk * Fk) / max(4.0 * nNdotV * nNdotLKey, 1e-4), vec3(5.0));
            directLight += specK * atm.netherKeyCol * (0.28 * nNdotLKey * combinedAO);
        }
    }

    if (matId == MAT_FOLIAGE) {
        directLight += mat.albedo * (atm.netherKeyCol * 0.14 + lavaBounceIrrad * 0.12) * (INV_PI * combinedAO);
#ifdef NETHER_BIOLUMINESCENCE
        float floraMax = maxOf(mat.albedo);
        float floraChr = floraMax - minOf(mat.albedo);
        float floraTip = smoothstep(0.08, 0.34, floraChr) * smoothstep(0.14, 0.45, floraMax);
        directLight += mat.albedo * (floraTip * 0.58 * EMISSIVE_INTENSITY);
#endif
    }

    if (!isHand) {
        float rimView = pow5(saturate(1.0 - max(dot(worldSurfN, V), 0.0)));
        float rimDist = smoothstep(14.0, 58.0, viewDist);
        directLight += mix(atm.netherMistCol, atm.netherRimCol * 0.35, 0.45) * (rimView * rimDist * 0.14 * combinedAO);
    }
#endif

    // --------------------------------------------------------------------------
    // 4. Hemispherical Sky Ambient (Gated by Ray-Traced Sky Visibility in Caves!)
    // --------------------------------------------------------------------------
#if defined(DIMENSION_NETHER) || defined(DIMENSION_END)
    float skyVis = 1.0;
#else
    // Blend vanilla skyLight with RT sky visibility so sealed caves & geodes stay truly dark
    float skyVisVanilla = safePow(skyLight, 1.48);
    float skyVis = isHand ? skyVisVanilla : (skyVisVanilla * mix(0.25, 1.0, skyRTVis));
#endif
    float hemiUp = worldSurfN.y * 0.5 + 0.5;
#ifdef DIMENSION_NETHER
    float aboveRoof = smoothstep(125.0, 130.0, worldPos.y);
    vec3 effGround  = mix(atm.ambientGround * mix(0.45, 0.90, lavaProximity), atm.ambientGround * 0.38, aboveRoof);
    vec3 effSky     = mix(atm.ambientSky, atm.ambientSky * 0.95, aboveRoof);
    vec3 skyBounce  = mix(effGround, effSky, hemiUp);
#else
    vec3 skyBounce  = mix(atm.ambientGround, atm.ambientSky, hemiUp);
#endif

#ifdef DIMENSION_END
    float bounceDirFactor = saturate(dot(worldSurfN, -atm.lightDir) * 0.5 + 0.5);
    vec3 bounceFill = atm.directColor * 0.042 * bounceDirFactor;
#else
    float bounceDirFactor = saturate(dot(worldSurfN, -atm.lightDir) * 0.5 + 0.5) * atm.dayFactor;
    vec3 bounceFill = atm.directColor * 0.014 * bounceDirFactor * skyVis;
#endif

#ifdef DIMENSION_NETHER
    vec3 minAmbient = vec3(0.004, 0.002, 0.003) * float(NETHER_BRIGHTNESS);
#elif defined(DIMENSION_END)
    vec3 minAmbient = vec3(0.022, 0.018, 0.042) * float(END_BRIGHTNESS);
#else
    vec3 minAmbient = vec3(0.0022, 0.0030, 0.0052) * (1.0 - skyVis * 0.85);
#endif

    vec3 kDAmbient = (1.0 - mat.metallic * 0.85) * mat.albedo * INV_PI;
    vec3 ambientLight = kDAmbient * ((skyBounce + bounceFill) * skyVis + minAmbient) * combinedAO;

    float NdotV = max(dot(worldSurfN, V), 0.001);
    vec3 F0 = computeF0(mat);
    vec3 ambSpecF = fresnelSchlickRoughness(NdotV, F0, mat.roughness);
    ambientLight += ambSpecF * (atm.ambientSky * skyVis + minAmbient) * (0.20 * INV_PI * combinedAO);
#ifdef DIMENSION_END
    if (endFlash.isActive) {
        float openFlashSky = isHand ? 0.65 : mix(0.20, 1.0, skyRTVis);
        vec3 flashAmbBounce = computeEndFlashDirectionalBounce(worldSurfN, openFlashSky, combinedAO, endFlash);
        ambientLight += kDAmbient * flashAmbBounce;
        ambientLight += ambSpecF * flashAmbBounce * (0.35 * INV_PI);
        if (!isHand && matId == MAT_POLISHED && luminance(mat.albedo) < 0.08) {
            ambientLight += computeEndFlashObsidianRim(worldSurfN, V, openFlashSky, combinedAO, endFlash);
        }
    }
#endif

    // --------------------------------------------------------------------------
    // 5. Pure Ray-Traced True-Colored Blocklight & Multi-Bounce Diffuse GI
    //    (Zero legacy vanilla warm-yellow blocklight!)
    // --------------------------------------------------------------------------
    vec3 rtIrrad = vec3(0.0);
    if (!isHand) {
        rtIrrad = max(texture(colortex11, texcoord).rgb, vec3(0.0));
        if (any(isnan(rtIrrad)) || any(isinf(rtIrrad))) rtIrrad = vec3(0.0);
    } else {
        rtIrrad = ((frameCounter & 1) == 0)
            ? sampleVoxelColoredProbe(voxelEmitTex, voxelIrradATex, vec3(0.0), cameraPosition)
            : sampleVoxelColoredProbe(voxelEmitTex, voxelIrradBTex, vec3(0.0), cameraPosition);
#ifdef HANDHELD_LIGHT
        int effHeld = max(heldBlockLightValue, heldBlockLightValue2);
        if (effHeld > 0) {
            rtIrrad += heldLightColor(heldItemId, heldBlockLightValue, heldItemId2, heldBlockLightValue2)
                     * (float(effHeld) / 15.0) * 0.55;
        }
#endif
    }

    float rtAO = mix(0.62, 1.0, combinedAO);
    vec3 rtBlockLight = kDAmbient * rtIrrad * rtAO;

    // Subtle colored GGX specular sheen from true ray-traced colored light
    if (maxOf(rtIrrad) > 0.002) {
        vec3 Lrt = safeNormalize(worldSurfN * 0.55 + reflect(-V, worldSurfN) * 0.45 + vec3(0.0, 0.25, 0.0));
        vec3 Hrt = safeNormalize(V + Lrt);
        float roughRT = max(mat.roughness, 0.16);
        float Drt = distributionGGX(max(dot(worldSurfN, Hrt), 0.0), roughRT);
        vec3  Frt = fresnelSchlickRoughness(NdotV, F0, mat.roughness);
        float specMask = smoothstep(0.18, 0.92, mat.smoothness);
        vec3 rtSpec = (Frt * (0.22 + min(Drt * 0.14, 1.6) * specMask)) * rtIrrad * (INV_PI * 0.52 * rtAO);
        rtBlockLight += rtSpec * (isHand ? 0.30 : 1.0);
    }

#ifdef LIGHTNING_EFFECTS
    if (lightningBoltPosition.w > 0.5 && !isHand) {
        vec3 boltOrigin = lightningBoltPosition.xyz + vec3(0.0, 14.0, 0.0);
        vec3 toBolt = boltOrigin - feetPos;
        float boltDist = length(toBolt);
        if (boltDist < 150.0) {
            vec3 Lb = toBolt / max(boltDist, 1e-4);
            float boltAtten = 1.0 / (1.0 + boltDist * boltDist * 0.0036);
            float outdoorMask = smoothstep(0.08, 0.55, skyLight);
            float ndlBolt = saturate(dot(worldSurfN, Lb) * 0.85 + 0.15);
            vec3 boltLightCol = vec3(0.46, 0.72, 1.42) * 3.8 * boltAtten * outdoorMask;
            rtBlockLight += kDAmbient * boltLightCol * ndlBolt * combinedAO;

            float NdotLb = max(dot(worldSurfN, Lb), 0.0);
            if (NdotLb > 0.001 && mat.smoothness > 0.25) {
                vec3 Hb = safeNormalize(V + Lb);
                float roughB = max(mat.roughness, 0.10);
                float Db = distributionGGX(max(dot(worldSurfN, Hb), 0.0), roughB);
                float Gb = geometrySmith(NdotV, NdotLb, roughB);
                vec3  Fb = fresnelSchlick(max(dot(Hb, V), 0.0), F0);
                vec3 specB = min((Db * Gb * Fb) / max(4.0 * NdotV * NdotLb, 1e-4), vec3(7.0));
                rtBlockLight += specB * boltLightCol * NdotLb * 0.55;
            }
        }
    }
#endif

    // --------------------------------------------------------------------------
    // 6. Emissives, Night Vision & Darkness Effects
    // --------------------------------------------------------------------------
    vec3 emissiveLight = vec3(0.0);
    float emScale = 0.65 + 0.35 * EMISSIVE_INTENSITY;
    if (mat.emission > 0.005) {
        if (isHand) {
            emissiveLight = mat.albedo * (mat.emission * 1.95) * emScale;
        } else if (mat.authored) {
            // The pack supplies both the emission mask and the colour.
            emissiveLight = mat.albedo * (mat.emission * 1.85 + sq(mat.emission) * 2.05) * emScale;
        } else if (matId == MAT_NETHER_VEINS) {
            float veinPulse = 0.78 + 0.22 * sin(frameTimeCounter * 1.85 + worldPos.y * 0.72 + worldPos.x * 0.34 + worldPos.z * 0.34);
            float vL = luminance(mat.albedo);
            vec3 veinTint = max(mix(vec3(vL), mat.albedo, 1.28), vec3(0.0));
            emissiveLight = veinTint * (mat.emission * 2.65 * veinPulse) * emScale;
        } else {
            vec3 shapedEmit = safePow(max(mat.albedo, vec3(0.0)), vec3(1.12));
            vec3 emitTint = shapedEmit;
            if (matId == MAT_EMISSIVE_WARM)       emitTint *= vec3(1.18, 0.86, 0.50);
            else if (matId == MAT_EMISSIVE_COOL)  emitTint *= vec3(0.72, 1.08, 1.24);
            else if (matId == MAT_EMISSIVE_MAGIC) emitTint *= vec3(1.14, 0.78, 1.36);
            // Calibrated spectral body + luminous core without blowing out into white under high auto-exposure
            emissiveLight = emitTint * (mat.emission * 1.25 + sq(mat.emission) * 1.35) * emScale;
        }
    }

    // Emitter blocks sit inside their own voxel emitter cell; softly cap extreme
    // self-irradiance on the emitter's own surface (frames, wood handles, crevices)
    // and fade incident light on actively glowing texels so emission is not double-counted.
    // Surrounding non-emissive terrain retains 100% of 3D voxel RT colored lighting.
    vec3 effRTBlockLight = rtBlockLight;
    if (!isHand && (matId == MAT_EMISSIVE_WARM || matId == MAT_EMISSIVE_COOL || matId == MAT_EMISSIVE_MAGIC)) {
        float rtPeak = maxOf(effRTBlockLight);
        if (rtPeak > 0.60) {
            float compressedPeak = 0.60 + (rtPeak - 0.60) / (1.0 + (rtPeak - 0.60) * 1.35);
            effRTBlockLight *= compressedPeak / rtPeak;
        }
    }
    float selfEmitMask = (!isHand && mat.emission > 0.005) ? smoothstep(0.05, 0.55, mat.emission) : 0.0;
    vec3 incidentLight = (directLight + ambientLight) * mix(1.0, 0.25, selfEmitMask)
                       + effRTBlockLight * mix(1.0, 0.10, selfEmitMask);
    vec3 totalRadiance = incidentLight + emissiveLight;

    if (isHand && mat.emission < 0.05) {
        totalRadiance = totalRadiance / (1.0 + maxOf(totalRadiance) * 0.42);
    }
    if (nightVision > 0.001) {
        totalRadiance = max(totalRadiance, mat.albedo * vec3(0.45, 0.50, 0.58) * nightVision);
    }
    totalRadiance *= (1.0 - darknessFactor * 0.75);

    vec3 updatedViewN = worldDirToView(worldSurfN, gbufferModelView);
    outHDRColor       = vec4(max(totalRadiance, vec3(0.0)), shadowMask);
    outUpdatedNormals = vec4(encodeNormal(updatedViewN), normData.zw);
    outUpdatedPBR     = vec4(mat.smoothness, mat.f0, pbrRaw.b, mat.emission);
    outAlbedoAO       = vec4(max(mat.albedo, vec3(0.0)), combinedAO);
}
