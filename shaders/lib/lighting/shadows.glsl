// ==============================================================================
// Aetheris Shaders — PCSS Variable-Penumbra Shadows, Stained Glass & Caustics
// ==============================================================================
#ifndef AETHERIS_SHADOWS_GLSL
#define AETHERIS_SHADOWS_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"

// Single-channel caustic wave interference helper
float evaluateCausticWeb(vec2 uv, float time) {
    vec2 p1 = uv * 0.68 + vec2(time * 0.28, -time * 0.21);
    vec2 p2 = uv * 0.92 * mat2(0.76, -0.65, 0.65, 0.76) + vec2(-time * 0.24, time * 0.31);

    float w1 = sin(p1.x * 2.4 + sin(p1.y * 2.1 + time * 0.9) * 1.3)
             + sin(p1.y * 2.6 + cos(p1.x * 2.3 - time * 0.8) * 1.3);
    float w2 = sin(p2.x * 2.9 + cos(p2.y * 2.5 - time * 1.1) * 1.2)
             + sin(p2.y * 2.7 + sin(p2.x * 2.2 + time * 1.0) * 1.2);

    float ridge1 = 1.0 - abs(w1) * 0.45;
    float ridge2 = 1.0 - abs(w2) * 0.45;
    return safePow(saturate(ridge1 * ridge2 * 1.16), 3.4);
}

// Animated Dual-Layer Refracted Water Caustics (scalar backward-compatible helper)
float computeWaterCaustics(vec3 worldPos, vec3 lightDir, float time) {
#ifndef WATER_CAUSTICS
    return 0.0;
#endif
    vec2 uv = worldPos.xz - worldPos.y * (lightDir.xz / max(lightDir.y, 0.25));
    float elevFade = smoothstep(0.06, 0.32, lightDir.y);
    return evaluateCausticWeb(uv, time) * 1.65 * elevFade;
}

// Prismatic RGB-Dispersed Underwater Sunlight Caustics (#ifdef CHROMATIC_CAUSTICS)
vec3 computeWaterCausticsRGB(vec3 worldPos, vec3 lightDir, float time) {
#ifndef WATER_CAUSTICS
    return vec3(0.0);
#endif
    float elevFade = smoothstep(0.06, 0.32, lightDir.y);
    if (elevFade <= 0.001) return vec3(0.0);

    vec2 uv = worldPos.xz - worldPos.y * (lightDir.xz / max(lightDir.y, 0.25));

#ifdef CHROMATIC_CAUSTICS
    // Physical wavelength dispersion: red bends slightly less than blue across water ripples
    vec2 dispDir = vec2(0.048, -0.034);
    float cR = evaluateCausticWeb(uv - dispDir, time);
    float cG = evaluateCausticWeb(uv,           time);
    float cB = evaluateCausticWeb(uv + dispDir, time);
    // Warm golden-amber red fringe, crisp turquoise core, electric sapphire-violet edge
    vec3 prism = vec3(cR * 0.92, cG * 1.18, cB * 1.38);
    return prism * (1.42 * elevFade);
#else
    float c = evaluateCausticWeb(uv, time) * 1.60 * elevFade;
    return vec3(0.48, 0.85, 1.0) * c;
#endif
}

// Depth change per shadow UV on the geometric receiver plane. The inverse
// radial distortion has different scales along and across the radius.
vec2 shadowReceiverGradient(vec3 worldGeoNormal, vec2 uv, float distortFactor,
                            mat4 shadowMV, mat4 shadowProj) {
    vec3 n = mat3(shadowMV) * worldGeoNormal;
    vec2 slope = -0.5 * shadowProj[2][2] * n.xy
               / (vec2(shadowProj[0][0], shadowProj[1][1]) * max(abs(n.z), 0.12)) * sign(n.z);
    vec2 radial = uv - 0.5;
    radial *= inversesqrt(max(dot(radial, radial), 1e-10));
    return slope * distortFactor + radial * dot(slope, radial)
                  * (getShadowDistortionJacobian(distortFactor) - distortFactor);
}

// Called only after the opaque depth test, including for near receivers.
vec3 shadowTransmission(sampler2D shadowTex0, sampler2D shadowCol0,
                        vec2 sampleUV, float receiverDepth, inout float waterHit) {
    bool checkTranslucent = false;
#ifdef COLORED_SHADOWS
    checkTranslucent = true;
#endif
#ifdef WATER_CAUSTICS
    checkTranslucent = true;
#endif

    if (checkTranslucent) {
        float dAll = texture(shadowTex0, sampleUV).r;
        if (receiverDepth > dAll + 0.0002) {
            vec4 sc = texture(shadowCol0, sampleUV);
            // Water is flagged in shadow.fsh via low alpha (~0.05) with cyan-white marker
            if (sc.a < 0.12) {
                waterHit += 1.0;
                return vec3(0.76, 0.92, 1.0);
            }
#ifdef COLORED_SHADOWS
            // Stained glass colored shadow transmission (clamped <= 0.96 so white glass never amplifies sun!)
            vec3 tintLin = srgbToLinear(sc.rgb);
            vec3 boostedTint = min(tintLin * 1.38, vec3(0.96));
            return mix(vec3(1.0), boostedTint, clamp(sc.a * 1.18, 0.22, 0.90));
#endif
        }
    }

    return vec3(1.0);
}

// Evaluate single shadow tap (opaque depth + independent stained-glass / water-caustics translucency)
vec3 evaluateShadowTap(
    sampler2D shadowTex0,
    sampler2D shadowTex1,
    sampler2D shadowCol0,
    vec2 sampleUV,
    float receiverDepth,
    inout float waterHit
) {
    float dOpaque = texture(shadowTex1, sampleUV).r;
    if (receiverDepth > dOpaque) {
        return vec3(0.0);
    }

    return shadowTransmission(shadowTex0, shadowCol0, sampleUV, receiverDepth, waterHit);
}

// Fixed, continuous filter for near receivers and translucent surfaces.
// Player taps use the same sub-texel correction as shadow.vsh. Terrain and
// coloured transmission use the original centre, even in overlapping shadows.
vec3 sampleSurfaceShadow(
    sampler2D depthAll, sampler2D opaqueDepth, sampler2D tint, sampler2D casterData,
    vec3 feetPos, vec3 geoN, mat4 shadowMV, mat4 shadowProj, vec3 grid,
    bool receiveTint, out float playerOcclusion, out float waterHit
) {
    playerOcclusion = 0.0;
    waterHit = 0.0;
    float distortion;
    vec3 sc = feetToShadowScreen(feetPos, shadowMV, shadowProj, distortion);
    if (sc.z <= 0.0 || sc.z >= 1.0) return vec3(1.0);
    ivec2 size = textureSize(opaqueDepth, 0);
    vec2 p = sc.xy * vec2(size);
    ivec2 center = ivec2(floor(p));
    if (any(lessThan(center, ivec2(0))) || any(greaterThanEqual(center, size))) return vec3(1.0);

    float depthPerBlock = 0.25 * abs(shadowProj[2][2]);
    float texelWidth = 2.0 * getShadowDistortionJacobian(distortion)
                     / (float(size.x) * abs(shadowProj[0][0]));
    float z = sc.z - depthPerBlock * clamp(texelWidth * 0.55, 0.012, 0.12);
#if SHADOW_QUALITY == 0
    // One comparison per grid. Do not count the snapped player twice.
    if (grid.z > 0.0) {
        ivec2 q = clamp(ivec2(floor(p + grid.xy)), ivec2(0), size - 1);
        if (texelFetch(opaqueDepth, q, 0).r < z && texelFetch(casterData, q, 0).a < 0.5) {
            playerOcclusion = 1.0;
            return vec3(0.0);
        }
    }
    if (texelFetch(opaqueDepth, center, 0).r < z) {
        // A player at the terrain centre was already tested on its own grid.
        // Its opaque depth must not be interpreted as tinted glass.
        if (grid.z > 0.0 && texelFetch(casterData, center, 0).a < 0.5) return vec3(1.0);
        return vec3(0.0);
    }
    if (receiveTint) return shadowTransmission(depthAll, tint, (vec2(center)+0.5)/vec2(size), z, waterHit);
    return vec3(1.0);
#else
    const int RADIUS = SHADOW_QUALITY + 1;
    // The player centre can move by half a texel. Include both footprints
    // through their zero-weight boundaries so rounding never drops a tap.
    float radius = min(float(RADIUS) + 0.5 * (1.0 - grid.z), max(1.5, 0.095 / texelWidth));
    vec2 phase = p - (vec2(center) + 0.5);
    vec2 slope = shadowReceiverGradient(geoN, sc.xy, distortion, shadowMV, shadowProj) / vec2(size);
    float invRadius2 = 1.0 / sq(radius);
    int extent = min(RADIUS, int(ceil(radius - 0.5 + 0.5 * grid.z)));
    vec2 playerWeight = vec2(0.0), playerBlocked = vec2(0.0);
    vec2 terrainWeight = vec2(0.0), terrainBlocked = vec2(0.0);
    vec4 tintLoss = vec4(0.0);
    float playerDepth = 0.0, terrainDepth = 0.0;
    for (int y = -extent; y <= extent; ++y) {
        for (int x = -extent; x <= extent; ++x) {
            ivec2 offset = ivec2(x, y);
            vec2 delta = vec2(offset) - phase;
            vec2 dPlayer = delta - grid.xy;
            float r2 = dot(delta, delta) * invRadius2;
            float rp2 = dot(dPlayer, dPlayer) * invRadius2;
            if (min(r2, rp2) >= 1.0) continue;
            ivec2 pixel = clamp(center + offset, ivec2(0), size - 1);
            float depth = texelFetch(opaqueDepth, pixel, 0).r;
            float receiver = z + dot(slope, delta);
            vec2 w = 1.0 - smoothstep(vec2(0.0), vec2(0.48, 1.0), vec2(r2));
            if (grid.z > 0.0) {
                vec2 wp = 1.0 - smoothstep(vec2(0.0), vec2(0.48, 1.0), vec2(rp2));
                playerWeight += wp;
                float playerZ = z + dot(slope, dPlayer);
                if (max(playerZ, receiver) > depth && texelFetch(casterData, pixel, 0).a < 0.5) {
                    if (playerZ > depth) {
                        playerBlocked += wp;
                        playerDepth += wp.y * (playerZ - depth);
                    } else {
                        terrainWeight += w;
                    }
                    continue;
                }
            }
            terrainWeight += w;
            if (receiver > depth) {
                terrainBlocked += w;
                terrainDepth += w.y * (receiver - depth);
            } else if (receiveTint) {
                float water = 0.0;
                vec3 trans = shadowTransmission(depthAll, tint, (vec2(pixel)+0.5)/vec2(size), receiver, water);
                tintLoss += w.y * vec4(1.0 - trans, water);
            }
        }
    }
    // Composite the player over the non-player samples. A fully covered
    // footprint stays dark when the player crosses a static shadow.
    vec2 softness = vec2(1.0);
#if SHADOW_QUALITY >= 2
    vec2 separation = vec2(playerDepth, terrainDepth)
                    / (max(vec2(playerBlocked.y, terrainBlocked.y), vec2(1e-5)) * depthPerBlock);
    softness = smoothstep(vec2(0.02), vec2(0.85), separation);
#endif
    vec2 pc = playerBlocked / max(playerWeight, vec2(1e-6));
    playerOcclusion = mix(pc.x, pc.y, softness.x);
    vec2 tc = terrainBlocked / max(terrainWeight, vec2(1e-6));
    // The tight kernel may contain only the player, even when the wider
    // kernel sees terrain. Fall back to that terrain instead of leaking light.
    if (terrainWeight.x < 1e-6) tc.x = tc.y;
    float terrainVis = 1.0 - mix(tc.x, tc.y, softness.y);
    tintLoss /= max(terrainWeight.y - terrainBlocked.y, 1e-6);
    float vis = (1.0 - playerOcclusion) * terrainVis;
    waterHit = vis * tintLoss.a;
    return vis * saturate(1.0 - tintLoss.rgb);
#endif
}

// Water, ice and glass must never sample their own translucent depth.
float sampleTranslucentShadow(sampler2D opaqueDepth, sampler2D casterData,
                              vec3 feetPos, vec3 geoN, mat4 shadowMV, mat4 shadowProj,
                              out float playerOcclusion) {
    playerOcclusion = 0.0;
#ifdef DIMENSION_NETHER
    return 0.0;
#else
    float distSq = dot(feetPos.xz, feetPos.xz);
    float fade = 1.0 - smoothstep(sq(shadowDistance * 0.82), sq(shadowDistance), distSq);
    if (fade <= 0.001) return 1.0;
    vec3 grid = playerShadowGrid(feetPos, shadowMV, shadowProj, vec2(textureSize(opaqueDepth, 0)));
    float water;
    float vis = sampleSurfaceShadow(opaqueDepth, opaqueDepth, casterData, casterData,
                                    feetPos, geoN, shadowMV, shadowProj, grid,
                                    false, playerOcclusion, water).r;
    playerOcclusion *= fade * grid.z;
    return mix(1.0, vis, fade);
#endif
}

// ------------------------------------------------------------------------------
// Variable-Penumbra PCSS + Colored Stained-Glass Shadows + Underwater Caustics
// ------------------------------------------------------------------------------
vec3 sampleShadowMap(
    sampler2D shadowTex0,
    sampler2D shadowTex1,
    sampler2D shadowCol0,
    sampler2D casterData,
    vec3 feetPos,
    vec3 worldGeoNormal,
    vec3 lightDir,
    mat4 shadowMV,
    mat4 shadowProj,
    float dither,
    bool snow,
    float time,
    vec3 camPos,
    out float isUnderWaterShadow,
    out float playerOcclusion
) {
    playerOcclusion = 0.0;
    isUnderWaterShadow = 0.0;

#ifdef DIMENSION_NETHER
    return vec3(0.0);
#endif

    // Smooth fade out near shadowDistance boundary
    float distSq = dot(feetPos.xz, feetPos.xz);
    float fadeStart = shadowDistance * 0.82;
    float distFade = 1.0 - smoothstep(fadeStart * fadeStart, shadowDistance * shadowDistance, distSq);
    if (distFade <= 0.001) return vec3(1.0);

    // Keep the stochastic PCSS search out of the player footprint. Blend
    // back to the regular material filter outside the local silhouette.
    vec3 grid = playerShadowGrid(feetPos, shadowMV, shadowProj, vec2(textureSize(shadowTex1, 0)));
    vec3 localShadow = vec3(1.0);
    float localWater = 0.0;
    if (grid.z > 0.0) {
        localShadow = sampleSurfaceShadow(shadowTex0, shadowTex1, shadowCol0, casterData,
                                         feetPos, worldGeoNormal, shadowMV, shadowProj, grid,
                                         true, playerOcclusion, localWater);
        playerOcclusion *= distFade * grid.z;
#ifdef WATER_CAUSTICS
        if (localWater > 0.05)
            localShadow += computeWaterCausticsRGB(feetPos + camPos, lightDir, time) * localWater;
#endif
        if (grid.z >= 1.0) {
            isUnderWaterShadow = localWater;
            return mix(vec3(1.0), localShadow, distFade);
        }
    }

    // Compute shadow space coordinates & distortion factor for adaptive normal bias
    float distortFactor = 1.0;
    feetToShadowScreen(feetPos, shadowMV, shadowProj, distortFactor);

    // Adaptive normal-offset bias using true distortion Jacobian eliminates distant sky-view acne & shimmer
    float jacobian = getShadowDistortionJacobian(distortFactor);
    float baseTexelWorld = shadowDistance * 2.0 / float(shadowMapResolution);
    float texelWorldSize = baseTexelWorld * clamp(jacobian, 0.18, 4.5);
    float NdotL = max(dot(worldGeoNormal, lightDir), 0.0);
    float slopeBias = mix(1.65, 0.52, NdotL);
    float viewDistBias = 1.0 + smoothstep(32.0, 130.0, length(feetPos)) * 0.65;
    vec3 biasedFeet = feetPos + worldGeoNormal * (texelWorldSize * slopeBias * 0.72 * viewDistBias) + lightDir * (texelWorldSize * 0.22);

    vec3 shadowCoord = feetToShadowScreen(biasedFeet, shadowMV, shadowProj, distortFactor);

    // Out of shadow frustum check
    if (shadowCoord.x <= 0.002 || shadowCoord.x >= 0.998 ||
        shadowCoord.y <= 0.002 || shadowCoord.y >= 0.998 ||
        shadowCoord.z <= 0.0001 || shadowCoord.z >= 0.9999) {
        return vec3(1.0);
    }

    float receiverDepth = shadowCoord.z - 0.00034 * clamp(jacobian, 0.20, 4.0);
    float invRes = 1.0 / float(shadowMapResolution);
    float rotAngle = dither * TAU;

#if SHADOW_QUALITY > 0
    // Thin snow layers need a continuous footprint. A changing blocker count
    // or rotating tap pattern makes high-contrast canopy edges jump each frame.
    if (snow) {
        vec2 size = vec2(textureSize(shadowTex1, 0));
        vec2 center = floor(shadowCoord.xy * size) + 0.5;
        vec2 phase = shadowCoord.xy * size - center;
        // Quadratic B-spline weights. The two axes each sum to one.
        vec2 left = 0.5 * (0.5 - phase) * (0.5 - phase);
        vec2 right = 0.5 * (0.5 + phase) * (0.5 + phase);
        vec2 middle = 1.0 - left - right;
        vec3 wx = vec3(left.x, middle.x, right.x);
        vec3 wy = vec3(left.y, middle.y, right.y);

        vec2 gradient = shadowReceiverGradient(worldGeoNormal, shadowCoord.xy, distortFactor,
                                               shadowMV, shadowProj);
        vec3 filtered = vec3(0.0);
        for (int y = 0; y < 3; ++y) {
            for (int x = 0; x < 3; ++x) {
                vec2 uv = (center + vec2(x - 1, y - 1)) / size;
                float z = receiverDepth + dot(gradient, uv - shadowCoord.xy);
                float water = 0.0;
                float w = wx[x] * wy[y];
                filtered += w * evaluateShadowTap(shadowTex0, shadowTex1, shadowCol0, uv, z, water);
                isUnderWaterShadow += w * water;
            }
        }
#ifdef WATER_CAUSTICS
        if (isUnderWaterShadow > 0.05) {
            filtered += computeWaterCausticsRGB(feetPos + camPos, lightDir, time) * isUnderWaterShadow;
        }
#endif
        isUnderWaterShadow = mix(isUnderWaterShadow, localWater, grid.z);
        return mix(vec3(1.0), mix(filtered, localShadow, grid.z), distFade);
    }
#endif

#if SHADOW_QUALITY == 0
    // Hard Shadow (still supports colored stained-glass shadows and underwater caustics!)
    float waterHit = 0.0;
    vec3 result = evaluateShadowTap(shadowTex0, shadowTex1, shadowCol0, shadowCoord.xy, receiverDepth, waterHit);
    isUnderWaterShadow = waterHit;
#else

    // Determine PCF filter radius (fixed for PCF, blocker-distance scaled for PCSS!)
    float filterRadius = invRes * 1.45 / max(distortFactor, 0.20);
    bool fastDeepShadow = false;

#if SHADOW_QUALITY >= 2
    // --- PCSS Blocker Search with True Unoccluded Early-Out ---
    const int BLOCKER_SAMPLES = 6;
    float searchRadius = invRes * 7.5 / max(distortFactor, 0.20);
    float avgBlockerDepth = 0.0;
    float blockerCount = 0.0;
    bool hasTranslucentBlocker = false;
    bool needTranslucentCheck = false;
#ifdef COLORED_SHADOWS
    needTranslucentCheck = true;
#endif
#ifdef WATER_CAUSTICS
    needTranslucentCheck = true;
#endif

    float dCenterOpaque = texture(shadowTex1, shadowCoord.xy).r;
    if (dCenterOpaque < receiverDepth) {
        avgBlockerDepth += dCenterOpaque;
        blockerCount += 1.0;
    }
    if (needTranslucentCheck && receiverDepth > texture(shadowTex0, shadowCoord.xy).r + 0.0002) {
        hasTranslucentBlocker = true;
    }

    for (int i = 0; i < BLOCKER_SAMPLES; i++) {
        vec2 off = vogelDiskSample(i, BLOCKER_SAMPLES, rotAngle) * searchRadius;
        vec2 suv = clamp(shadowCoord.xy + off, vec2(0.001), vec2(0.999));
        float sd = texture(shadowTex1, suv).r;
        if (sd < receiverDepth) {
            avgBlockerDepth += sd;
            blockerCount += 1.0;
        }
        if (needTranslucentCheck && !hasTranslucentBlocker && receiverDepth > texture(shadowTex0, suv).r + 0.0002) {
            hasTranslucentBlocker = true;
        }
    }

    // True early-out when completely unoccluded in both opaque & translucent shadow maps
    if (blockerCount < 0.5 && !hasTranslucentBlocker) {
        isUnderWaterShadow = localWater * grid.z;
        return mix(vec3(1.0), localShadow, distFade * grid.z);
    }

    if (blockerCount > 0.5) {
        avgBlockerDepth /= blockerCount;
        float blockerDist = max(receiverDepth - avgBlockerDepth, 0.0);
        // Scale penumbra smoothly from crisp contact to soft distant canopy shadow
        float penumbra = clamp(blockerDist * 260.0, 0.85, 7.2);
        filterRadius = invRes * penumbra / max(distortFactor, 0.20);
        if (blockerCount >= float(BLOCKER_SAMPLES) + 0.5 && !hasTranslucentBlocker) {
            fastDeepShadow = true;
        }
    } else {
        // Only translucent blockers (stained glass / water) nearby
        filterRadius = invRes * 1.15 / max(distortFactor, 0.20);
    }
#endif

#if SHADOW_QUALITY == 1
    const int PCF_SAMPLES = 6;
#elif SHADOW_QUALITY == 2
    const int PCF_SAMPLES = 12;
#else
    const int PCF_SAMPLES = 20;
#endif

    int sampleCount = fastDeepShadow ? 4 : PCF_SAMPLES;
    vec3 shadowAccum = vec3(0.0);
    float waterHit = 0.0;

    for (int i = 0; i < sampleCount; i++) {
        vec2 offset = vogelDiskSample(i, sampleCount, rotAngle) * filterRadius;
        vec2 sampleUV = clamp(shadowCoord.xy + offset, vec2(0.001), vec2(0.999));
        shadowAccum += evaluateShadowTap(shadowTex0, shadowTex1, shadowCol0, sampleUV, receiverDepth, waterHit);
    }

    vec3 result = shadowAccum / float(sampleCount);
    isUnderWaterShadow = waterHit / float(sampleCount);

#endif // SHADOW_QUALITY

#ifdef WATER_CAUSTICS
    if (isUnderWaterShadow > 0.05) {
        vec3 worldPos = feetPos + camPos;
        vec3 caustRGB = computeWaterCausticsRGB(worldPos, lightDir, time);
        result += caustRGB * isUnderWaterShadow;
    }
#endif

    isUnderWaterShadow = mix(isUnderWaterShadow, localWater, grid.z);
    return mix(vec3(1.0), mix(result, localShadow, grid.z), distFade);
}

// ------------------------------------------------------------------------------
// Fast Screen-Space Contact Shadows (for crisp micro-shadows on grass & bricks)
// ------------------------------------------------------------------------------
float computeContactShadow(
    sampler2D depthTex,
    vec3 viewPos,
    vec3 viewLightDir,
    mat4 proj,
    mat4 projInv,
    vec2 jitterUV,
    float dither
) {
#ifndef CONTACT_SHADOWS
    return 1.0;
#endif
    float dist = length(viewPos);
    if (dist > 38.0 || dist < 0.50) return 1.0;

    // Smooth near & far fade prevents any circular cutoff cliff when standing close to a wall
    // and eliminates distant sky-view screen-space flicker
    float nearFade = smoothstep(0.55, 1.50, dist);
    if (nearFade <= 0.001) return 1.0;

    const int STEPS = 8;
    // Scale rayLen strictly proportionally at close range so flat close walls never self-shadow
    float rayLen = clamp(dist * 0.032, 0.02, 0.65);
    float stepSize = rayLen / float(STEPS);

    vec3 rayPos = viewPos + viewLightDir * (stepSize * (0.55 + dither * 0.55));
    float minZDiff  = max(0.025, stepSize * 0.58);
    float thickness = clamp(dist * 0.016, max(minZDiff * 2.5, 0.075), 0.30);

    float shadow = 1.0;
    for (int i = 0; i < STEPS; i++) {
        if (rayPos.z >= -0.05) break;
        vec3 sc = viewToScreen(rayPos, proj);
        sc.xy += jitterUV;
        if (sc.x <= 0.002 || sc.x >= 0.998 || sc.y <= 0.002 || sc.y >= 0.998 || sc.z <= 0.0 || sc.z >= 1.0) break;

        float sampledDepth = texture(depthTex, sc.xy).r;
        if (sampledDepth < 0.9998 && !isHandDepth(sampledDepth)) { // Ignore sky & hand
            vec3 sceneView = screenToView(vec3(sc.xy - jitterUV, sampledDepth), projInv);
            float zDiff = sceneView.z - rayPos.z;
            if (zDiff > minZDiff && zDiff < thickness) {
                vec2 edge = smoothstep(vec2(0.0), vec2(0.04), sc.xy)
                          * smoothstep(vec2(1.0), vec2(0.96), sc.xy);
                float hitWeight = edge.x * edge.y * smoothstep(thickness, thickness * 0.65, zDiff);
                shadow = min(shadow, 1.0 - hitWeight);
                if (shadow < 0.05) break;
            }
        }
        rayPos += viewLightDir * stepSize;
    }

    float farFade = 1.0 - smoothstep(18.0, 38.0, dist);
    return mix(1.0, shadow, nearFade * farFade * 0.80);
}

#endif
