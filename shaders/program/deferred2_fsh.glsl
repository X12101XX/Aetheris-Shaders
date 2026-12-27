// ==============================================================================
// Aetheris Shaders — Deferred Pass 2 FSH
// Renders Atmospheric Sky + Coexisting 3D Volumetric & Planar Clouds,
// Bilateral-Filtered GTAO, Bilateral-Filtered True 3D Colored Light Field,
// PCSS Soft Shadows + Caustics, World-Space RSM Colored Diffuse GI, Rain Puddles,
// Specular-AA GGX PBR, SSS, Border-Free Colored Blocklight, Fire & Lightning!
// ==============================================================================

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"
#include "/lib/lighting/pbr.glsl"
#ifndef DIMENSION_NETHER
#include "/lib/atmosphere/clouds.glsl"
#include "/lib/lighting/shadows.glsl"
#include "/lib/lighting/shadow_history.glsl"
#include "/lib/lighting/raytrace.glsl"
#endif

uniform sampler2D colortex0;
uniform sampler2D colortex1;
uniform sampler2D colortex2;
uniform sampler2D colortex3;
uniform sampler2D colortex5;
uniform sampler2D colortex6;
uniform sampler2D depthtex0;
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
uniform mat4 shadowModelViewInverse;
uniform mat4 shadowProjection;
uniform mat4 shadowProjectionInverse;
#endif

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
layout(location = 3) out vec4 outAlbedoAO;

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

// Wide 9-Tap Depth- & Normal-Aware Bilateral Filter for the 3D Colored Light Field
// Combines 9 spatial neighbors x 24 rotated 3D Vogel taps = 216 effective 3D taps per
// single frame (noise-free even without TAA, while preserving crisp 3D depth & corner edges!).
vec4 bilateralFilterColoredLight(vec2 uv, float centerDepth, vec3 centerViewGeoN) {
    vec2 texel = 1.0 / vec2(max(viewWidth, 1.0), max(viewHeight, 1.0));
    vec4 centerVal = max(textureLod(colortex6, uv, 0.0), vec4(0.0));
    vec4 accum = centerVal * 2.0;
    float weightSum = 2.0;
    float invOneMinusD = 1.0 / max(1.0 - centerDepth, 0.0015);

    for (int x = -1; x <= 1; x++) {
        for (int y = -1; y <= 1; y++) {
            if (x == 0 && y == 0) continue;
            vec2 offUV = clamp(uv + vec2(float(x), float(y)) * texel * 2.0, vec2(0.001), vec2(0.999));
            float sd = texture(depthtex0, offUV).r;
            if (sd >= 0.9998 || isHandDepth(sd)) continue;

            float relDepthDiff = abs(sd - centerDepth) * invOneMinusD;
            float depthWeight = exp(-relDepthDiff * 16.0);
            vec3 sampleGeoN = decodeNormal(texture(colortex1, offUV).zw);
            float normWeight = pow4(max(dot(centerViewGeoN, sampleGeoN), 0.0));
            float spatial = (x == 0 || y == 0) ? 1.0 : 0.70;
            float w = spatial * depthWeight * (0.08 + 0.92 * normWeight);

            accum += max(textureLod(colortex6, offUV, 0.0), vec4(0.0)) * w;
            weightSum += w;
        }
    }
    return max(accum / max(weightSum, 1e-4), vec4(0.0));
}

void main() {
#ifndef DIMENSION_NETHER
    mat4 shadowView = stableShadowView(shadowModelView, shadowProjection, cameraPosition,
                                       float(shadowMapResolution));
    mat4 shadowInv = stableShadowInverse(shadowModelView, shadowView, shadowModelViewInverse);
#endif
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
    float blockLight  = matLight.r;
    float skyLight    = matLight.g;
    int   matId       = int(floor(matLight.b * 255.0 + 0.5));
    if (matId == MAT_PLAYER) matId = MAT_ENTITY; // Keep normal entity lighting.
    bool  isHand      = (matId == MAT_HAND) || isHandDepth(depth);

#if defined(DIMENSION_NETHER) || defined(DIMENSION_END)
    float vanillaAO   = mix(0.28, 1.0, matLight.a);
#else
    float vanillaAO   = mix(0.24, 1.0, matLight.a);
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
    // 2C. Glowing Authentic Vanilla Lava (Crisp MC 16x16 Texture + Fiery HDR Bloom)
    // Preserves deep crimson crust & vivid volcanic orange while pushing bright
    // molten vanilla lava pixels into luminous golden HDR bloom & film halation!
    // --------------------------------------------------------------------------
    if (matId == MAT_LAVA) {
        vec3 shapedAlb = safePow(max(mat.albedo, vec3(0.0)), vec3(1.25));
        float lavaLum  = luminance(mat.albedo);
        float lavaHeat = smoothstep(0.08, 0.66, lavaLum);
        float pulse    = 0.95 + 0.05 * sin(frameTimeCounter * 2.3 + worldPos.x * 0.55 + worldPos.z * 0.48);
        float emScale  = 0.65 + 0.35 * EMISSIVE_INTENSITY;
        float lavaGain = mix(1.15, 3.65, safePow(lavaHeat, 1.35)) * emScale * pulse;
        vec3 lavaRad   = shapedAlb * vec3(1.32, 0.92, 0.48) * lavaGain;
        lavaRad *= (1.0 - darknessFactor * 0.65);
        outHDRColor       = vec4(max(lavaRad, vec3(0.0)), 1.0);
        outUpdatedNormals = normData;
        outUpdatedPBR     = pbrRaw;
        outAlbedoAO       = vec4(mat.albedo, 1.0);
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
    // Sculptural Tri-Directional Fantasy Nether Lighting (deep moody caverns so colored lights pop!):
    //   1) Primary biome cavern key light (crisp directional relief across stone & bastions)
    //   2) Complementary cool/mystic rim fill for high-fantasy warm-vs-cool contrast
    //   3) Localized altitude-aware molten lava-sea upward bounce (strong near Y=31, fades upward)
    float lavaProximity = exp(-max(worldPos.y - 31.0, 0.0) * 0.034) * smoothstep(130.0, 118.0, worldPos.y);
    float lavaShimmer   = 0.94 + 0.06 * sin(frameTimeCounter * 2.35 + worldPos.x * 0.36 - worldPos.z * 0.32);

    vec3 cavernKeyDir = atm.lightDir;
    vec3 cavernRimDir = safeNormalize(vec3(-0.62, 0.36, -0.70));
    vec3 lavaUpDir    = vec3(0.0, -1.0, 0.0);

    float ndKey  = saturate(dot(worldSurfN, cavernKeyDir) * 0.86 + 0.14);
    float ndRim  = saturate(dot(worldSurfN, cavernRimDir) * 0.76 + 0.24);
    float ndLava = saturate(dot(worldSurfN, lavaUpDir) * 0.78 + 0.22);

    float entityGround = (matId == MAT_ENTITY) ? 0.88 : 1.0;
    vec3 kDNether = (1.0 - mat.metallic * 0.85) * mat.albedo * INV_PI;
    vec3 lavaBounceIrrad = atm.netherLavaGlow * (0.10 + 0.44 * lavaProximity) * lavaShimmer;

    directLight = kDNether * (
        atm.netherKeyCol * 0.68 * ndKey
      + atm.netherRimCol * 0.34 * ndRim
      + lavaBounceIrrad * ndLava
    ) * (combinedAO * entityGround);

    // Sculptural GGX micro-specular from cavern vault & molten lava sea on metals, gold, obsidian & basalt!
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
            directLight += specK * atm.netherKeyCol * (0.46 * nNdotLKey * combinedAO);
        }

        float nNdotLLava = max(dot(worldSurfN, lavaUpDir), 0.0);
        if (nNdotLLava > 0.001 && lavaProximity > 0.04) {
            vec3 Hl = safeNormalize(V + lavaUpDir);
            float Dl = distributionGGX(max(dot(worldSurfN, Hl), 0.0), max(roughN, 0.20));
            float Gl = geometrySmith(nNdotV, nNdotLLava, max(roughN, 0.20));
            vec3  Fl = fresnelSchlick(max(dot(Hl, V), 0.0), nF0);
            vec3 specL = min((Dl * Gl * Fl) / max(4.0 * nNdotV * nNdotLLava, 1e-4), vec3(4.5));
            directLight += specL * lavaBounceIrrad * (0.48 * nNdotLLava * combinedAO);
        }
    }

    // Translucent fungal subsurface rim + gentle bioluminescent tip glow on Crimson/Warped flora & vines
    if (matId == MAT_FOLIAGE) {
        directLight += mat.albedo * (atm.netherKeyCol * 0.26 + lavaBounceIrrad * 0.22) * (INV_PI * combinedAO);
#ifdef NETHER_BIOLUMINESCENCE
        float floraMax = maxOf(mat.albedo);
        float floraChr = floraMax - minOf(mat.albedo);
        float floraTip = smoothstep(0.08, 0.34, floraChr) * smoothstep(0.14, 0.45, floraMax);
        directLight += mat.albedo * (floraTip * 0.72 * EMISSIVE_INTENSITY);
#endif
    }

    // Subtle atmospheric silhouette rim separates dark basalt pillars & fortress arches against cavern mist
    if (!isHand) {
        float rimView = pow5(saturate(1.0 - max(dot(worldSurfN, V), 0.0)));
        float rimDist = smoothstep(10.0, 52.0, viewDist);
        directLight += mix(atm.netherMistCol, atm.netherRimCol * 0.45, 0.45) * (rimView * rimDist * 0.24 * combinedAO);
    }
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
#ifdef DIMENSION_NETHER
    float aboveRoof = smoothstep(125.0, 130.0, worldPos.y);
    vec3 effGround  = mix(atm.ambientGround * mix(0.68, 1.12, lavaProximity), atm.ambientGround * 0.52, aboveRoof);
    vec3 effSky     = mix(atm.ambientSky, atm.ambientSky * 1.18, aboveRoof);
    vec3 skyBounce  = mix(effGround, effSky, hemiUp);
#else
    vec3 skyBounce  = mix(atm.ambientGround, atm.ambientSky, hemiUp);
#endif

#ifdef DIMENSION_END
    float bounceDirFactor = saturate(dot(worldSurfN, -atm.lightDir) * 0.5 + 0.5);
    vec3 bounceFill = atm.directColor * 0.042 * bounceDirFactor;
#else
    float bounceDirFactor = saturate(dot(worldSurfN, -atm.lightDir) * 0.5 + 0.5) * atm.dayFactor;
    vec3 bounceFill = atm.directColor * 0.022 * bounceDirFactor * skyVis;
#endif

#ifdef DIMENSION_NETHER
    vec3 minAmbient = mix(vec3(0.024, 0.018, 0.026) * float(NETHER_BRIGHTNESS), atm.netherMistCol * 0.26 + vec3(0.018) * float(NETHER_BRIGHTNESS), 0.50);
#elif defined(DIMENSION_END)
    vec3 minAmbient = vec3(0.042, 0.036, 0.078) * float(END_BRIGHTNESS);
#else
    vec3 minAmbient = vec3(0.026, 0.033, 0.050) * (1.0 - skyVis * 0.80);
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
    ambientLight += ambSpecF * (atm.ambientSky * skyVis + minAmbient * 0.85) * (0.24 * INV_PI * combinedAO);

    // --------------------------------------------------------------------------
    // 5. Border-Free True 3D Colored Blocklight, Dual-Hand Light & Lightning Flash!
    // --------------------------------------------------------------------------
    float blCurve = isHand
        ? (safePow(blockLight, 2.2) * 1.95)
        : (safePow(blockLight, 2.05) * 2.65 + safePow(blockLight, 4.6) * 2.85);
    float flicker = 0.95 + 0.05 * sin(frameTimeCounter * 7.6 + worldPos.x * 0.55) * cos(frameTimeCounter * 5.1 - worldPos.z * 0.55);
    vec3 baseWarm = mix(vec3(1.00, 0.76, 0.48), vec3(1.00, 0.50, 0.16), clamp(BLOCKLIGHT_WARMTH * 0.68, 0.0, 1.0));

    // Fetch bilateral-filtered True 3D Colored Light Field (zero mipmap boxes, zero threshold borders!)
    vec4 clf = vec4(0.0);
    if (!isHand) {
        clf = bilateralFilterColoredLight(texcoord, depth, viewGeoN);
    } else if (!isHandDepth(texture(depthtex0, vec2(0.5, 0.5)).r) && texture(depthtex0, vec2(0.5, 0.5)).r < 0.999) {
        clf = max(textureLod(colortex6, vec2(0.5, 0.5), 0.0), vec4(0.0)) * 0.35;
    }

    // Pure linear radiometric superposition with baseline warm weight:
    // Eliminates both step-function threshold borders AND complementary-color white ridges!
    const float wBase = 0.032;
    vec3 torchBase = (baseWarm * wBase + clf.rgb) / (wBase + clf.a);

    // Direct 3D colored emissive irradiance provides silky per-pixel radial falloff while
    // smoothly respecting wall occlusion (sealed pitch-black rooms don't leak through walls)
    float wallGate = isHand ? 0.0 : mix(0.16, 1.0, smoothstep(0.0, 0.22, blockLight));
    vec3 colIrrad = (mat.emission > 0.35)
        ? vec3(0.0)
        : clf.rgb * ((3.15 * EMISSIVE_INTENSITY * wallGate) / (1.0 + clf.a * 2.2));

    float dayMask = mix(1.0, 0.65, atm.dayFactor * skyVis * (1.0 - rainStrength * 0.6));
    float blAO = mix(0.45, 1.0, combinedAO);

    // Gentle continuous dielectric micro-scatter lets saturated cool lights (e.g. blue Soul Fire
    // on deep red Netherrack) read vividly without any washed-out sticker or patch boundary
    float coolChrom = saturate((max(torchBase.b, torchBase.g * 0.78) - torchBase.r * 0.45) * (clf.a / (clf.a + 0.045)));
    float albEnergy = mix(luminance(mat.albedo), maxOf(mat.albedo), 0.45);
    vec3 blockReceiverAlb = mix(mat.albedo, vec3(albEnergy), coolChrom * 0.18);
    vec3 kDBlock = (1.0 - mat.metallic * 0.85) * blockReceiverAlb * INV_PI;

    vec3 totalBlockIrrad = torchBase * blCurve * flicker + colIrrad;
    vec3 blockLighting = kDBlock * totalBlockIrrad * (dayMask * blAO);

    if (maxOf(totalBlockIrrad) > 0.001) {
        vec3 Lbl = safeNormalize(vec3(0.0, 0.62, 0.0) + worldSurfN * 0.55 + reflect(-V, worldSurfN) * 0.25);
        vec3 Hbl = safeNormalize(V + Lbl);
        float NdotHbl = max(dot(worldSurfN, Hbl), 0.0);
        float roughBL = max(mat.roughness, 0.18);
        float Dbl = distributionGGX(NdotHbl, roughBL);
        vec3  Fbl = fresnelSchlickRoughness(NdotV, F0, mat.roughness);
        float specMask = smoothstep(0.18, 0.92, mat.smoothness);
        vec3 blSpec = (Fbl * (0.28 + min(Dbl * 0.16, 1.8) * specMask)) * totalBlockIrrad * (INV_PI * 0.58 * dayMask * blAO);
        blockLighting += blSpec * (isHand ? 0.32 : 1.0);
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
        if (isHand) {
            emissiveLight = mat.albedo * (mat.emission * 2.2) * EMISSIVE_INTENSITY;
        } else if (matId == MAT_NETHER_VEINS) {
            float veinPulse = 0.78 + 0.22 * sin(frameTimeCounter * 1.85 + worldPos.y * 0.72 + worldPos.x * 0.34 + worldPos.z * 0.34);
            float vL = luminance(mat.albedo);
            vec3 veinTint = max(mix(vec3(vL), mat.albedo, 1.24), vec3(0.0));
            emissiveLight = veinTint * (mat.emission * 3.15 * veinPulse) * EMISSIVE_INTENSITY;
        } else {
            vec3 emitTint = mat.albedo;
            if (matId == MAT_EMISSIVE_WARM)       emitTint *= vec3(1.26, 0.96, 0.74);
            else if (matId == MAT_EMISSIVE_COOL)  emitTint *= vec3(0.80, 1.15, 1.28);
            else if (matId == MAT_EMISSIVE_MAGIC) emitTint *= vec3(1.18, 0.86, 1.38);
            emissiveLight = emitTint * (mat.emission * 4.8 + sq(mat.emission) * 5.6) * EMISSIVE_INTENSITY;
        }
    }

    vec3 totalRadiance = directLight + ambientLight + blockLighting + emissiveLight;

    // Soft highlight knee on non-emissive first-person hand/tools so bright steel/blocks
    // never cross bloom threshold into glowing blobs when standing next to lava or fire!
    if (isHand && mat.emission < 0.05) {
        totalRadiance = totalRadiance / (1.0 + maxOf(totalRadiance) * 0.48);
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
