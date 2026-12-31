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
// Clamp grazing slopes so receiver-plane extrapolation never pierces thin
// doors, slabs or 90-degree corners.
vec2 shadowReceiverGradient(vec3 worldGeoNormal, vec2 uv, float distortFactor,
                            mat4 shadowMV, mat4 shadowProj) {
    vec3 n = mat3(shadowMV) * worldGeoNormal;
    vec2 slope = -0.5 * shadowProj[2][2] * n.xy
               / (vec2(shadowProj[0][0], shadowProj[1][1]) * max(abs(n.z), 0.35)) * sign(n.z);
    vec2 radial = uv - 0.5;
    radial *= inversesqrt(max(dot(radial, radial), 1e-10));
    return slope * distortFactor + radial * dot(slope, radial)
                  * (getShadowDistortionJacobian(distortFactor) - distortFactor);
}

// Only sample transmission at unblocked opaque-depth taps.
vec3 shadowTransmission(sampler2D shadowTex0, sampler2D shadowCol0,
                        ivec2 pixel, float receiverDepth, inout float waterHit) {
    float dAll = texelFetch(shadowTex0, pixel, 0).r;
    if (receiverDepth > dAll + 0.0002) {
        vec4 sc = texelFetch(shadowCol0, pixel, 0);
        // Opaque-to-light translucent casters such as tinted glass block all direct light.
        if (sc.a >= 0.98) {
            return vec3(0.0);
        }
        bool checkTranslucent = false;
#ifdef COLORED_SHADOWS
        checkTranslucent = true;
#endif
#ifdef WATER_CAUSTICS
        checkTranslucent = true;
#endif
        if (checkTranslucent) {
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

// One continuous receiver-plane filter for opaque and translucent surfaces.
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
    vec3 scRaw = feetToShadowScreen(feetPos, shadowMV, shadowProj, distortion);
    if (scRaw.z <= 0.0 || scRaw.z >= 1.0) return vec3(1.0);
    ivec2 size = textureSize(opaqueDepth, 0);

    float depthPerBlock = 0.25 * abs(shadowProj[2][2]);
    float texelWidth = 2.0 * getShadowDistortionJacobian(distortion)
                     / (float(size.x) * abs(shadowProj[0][0]));
    vec3 nShadow = mat3(shadowMV) * geoN;
    // Offset along the geometric normal so sunlit grazing surfaces never
    // self-shadow while shaded corners and thin doors stay behind occluders.
    float normalBias = clamp(texelWidth * (0.14 + 0.64 * length(nShadow.xy)), 0.008, 0.105);
    vec3 sc = feetToShadowScreen(feetPos + geoN * normalBias, shadowMV, shadowProj, distortion);
    if (sc.z <= 0.0 || sc.z >= 1.0) return vec3(1.0);
    texelWidth = 2.0 * getShadowDistortionJacobian(distortion)
               / (float(size.x) * abs(shadowProj[0][0]));
    vec2 p = sc.xy * vec2(size);
    ivec2 center = ivec2(floor(p));
    if (any(lessThan(center, ivec2(0))) || any(greaterThanEqual(center, size))) return vec3(1.0);

    float z = sc.z - depthPerBlock * clamp(texelWidth * 0.10, 0.003, 0.020);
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
    if (receiveTint) return shadowTransmission(depthAll, tint, center, z, waterHit);
    return vec3(1.0);
#else
    const int RADIUS = SHADOW_QUALITY + 1;
    // The player centre can move by half a texel. Include both footprints
    // through their zero-weight boundaries so rounding never drops a tap.
    // Keep the static kernel independent of the player's position. At lower
    // map densities retain enough neighbours to resolve cutout silhouettes.
    float baseRadius = min(float(RADIUS), max(2.5, 0.095 / texelWidth));
    // Tighten the PCF kernel on grazing surfaces so shadow texels stretched
    // across a corner or thin door do not sample sunlit space past the blocker.
    float radius = mix(0.85, baseRadius, smoothstep(0.06, 0.42, abs(nShadow.z)));
    vec2 phase = p - (vec2(center) + 0.5);
    vec2 slope = shadowReceiverGradient(geoN, sc.xy, distortion, shadowMV, shadowProj) / vec2(size);
    float maxSlopeShift = depthPerBlock * clamp(texelWidth * 1.35, 0.035, 0.14);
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
            float receiver = z + clamp(dot(slope, delta), -maxSlopeShift, maxSlopeShift);
            vec2 w = 1.0 - smoothstep(vec2(0.0), vec2(0.48, 1.0), vec2(r2));
            float playerZ = z + clamp(dot(slope, dPlayer), -maxSlopeShift, maxSlopeShift);
            float caster = 1.0;
            if (max(receiver, playerZ) > depth)
                caster = texelFetch(casterData, pixel, 0).a;
            if (grid.z > 0.0) {
                vec2 wp = 1.0 - smoothstep(vec2(0.0), vec2(0.48, 1.0), vec2(rp2));
                playerWeight += wp;
                if (caster < 0.5) {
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
                // Outside the local footprint a player still casts a full shadow.
                float coverage = caster < 0.5 ? 1.0 : saturate(2.0 * caster - 1.0);
                terrainBlocked += w * coverage;
                terrainDepth += w.y * coverage * (receiver - depth);
            } else if (receiveTint) {
                float water = 0.0;
                vec3 trans = shadowTransmission(depthAll, tint, pixel, receiver, water);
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

// Blocker separation and transmission are integrated over the same taps.
// Neither the noise phase nor a material switch changes the sample locations.
vec3 sampleShadowMap(
    sampler2D shadowTex0, sampler2D shadowTex1, sampler2D shadowCol0, sampler2D casterData,
    vec3 feetPos, vec3 worldGeoNormal, vec3 lightDir, mat4 shadowMV, mat4 shadowProj,
    float time, vec3 camPos, bool receiveTint, out float playerOcclusion
) {
    playerOcclusion = 0.0;
#ifdef DIMENSION_NETHER
    return vec3(0.0);
#else
    float distSq = dot(feetPos.xz, feetPos.xz);
    float fade = 1.0 - smoothstep(sq(shadowDistance * 0.82), sq(shadowDistance), distSq);
    if (fade <= 0.001) return vec3(1.0);

    vec3 grid = playerShadowGrid(feetPos, shadowMV, shadowProj, vec2(textureSize(shadowTex1, 0)));
    float water;
    vec3 result = sampleSurfaceShadow(shadowTex0, shadowTex1, shadowCol0, casterData,
                                      feetPos, worldGeoNormal, shadowMV, shadowProj, grid,
                                      receiveTint, playerOcclusion, water);
    playerOcclusion *= fade * grid.z;
#ifdef WATER_CAUSTICS
    if (receiveTint && water > 0.0)
        result += computeWaterCausticsRGB(feetPos + camPos, lightDir, time) * water;
#endif
    return mix(vec3(1.0), result, fade);
#endif
}

// Water, ice and glass must never sample their own translucent depth.
float sampleTranslucentShadow(sampler2D opaqueDepth, sampler2D casterData,
                              vec3 feetPos, vec3 geoN, mat4 shadowMV, mat4 shadowProj,
                              out float playerOcclusion) {
    return sampleShadowMap(opaqueDepth, opaqueDepth, casterData, casterData,
                           feetPos, geoN, vec3(0.0), shadowMV, shadowProj,
                           0.0, vec3(0.0), false, playerOcclusion).r;
}

// ------------------------------------------------------------------------------
// Fast Screen-Space Contact Shadows (for crisp micro-shadows on grass & bricks)
// ------------------------------------------------------------------------------
float computeContactShadow(
    sampler2D depthTex,
    sampler2D materialTex,
    vec3 viewPos,
    vec3 viewLightDir,
    mat4 proj,
    mat4 projInv,
    vec2 jitterUV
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

    vec3 rayPos = viewPos + viewLightDir * (stepSize * 0.825);
    float minZDiff  = max(0.025, stepSize * 0.58);
    float thickness = clamp(dist * 0.016, max(minZDiff * 2.5, 0.075), 0.30);

    float shadow = 1.0;
    for (int i = 0; i < STEPS; i++) {
        if (rayPos.z >= -0.05) break;
        vec3 sc = viewToScreen(rayPos, proj);
        sc.xy += jitterUV;
        if (sc.x <= 0.002 || sc.x >= 0.998 || sc.y <= 0.002 || sc.y >= 0.998 || sc.z <= 0.0 || sc.z >= 1.0) break;

        float sampledDepth = texture(depthTex, sc.xy).r;
        if (sampledDepth < 0.9998 && !isHandPixel(materialTex, sc.xy)) { // Ignore sky & hand
            vec3 sceneView = screenToView(vec3(sc.xy - jitterUV, sampledDepth), projInv);
            float zDiff = sceneView.z - rayPos.z;
            if (zDiff > minZDiff && zDiff < thickness) {
                vec2 edge = smoothstep(vec2(0.0), vec2(0.04), sc.xy)
                          * (1.0 - smoothstep(vec2(0.96), vec2(1.0), sc.xy));
                float hitWeight = edge.x * edge.y * smoothstep(minZDiff, 1.5 * minZDiff, zDiff)
                                * (1.0 - smoothstep(thickness * 0.65, thickness, zDiff));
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
