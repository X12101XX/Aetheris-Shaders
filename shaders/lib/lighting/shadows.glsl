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
// Preserve the plane across the entire filter. Clipping individual tap depths
// turns the near half of a grazing receiver into its own occluder.
vec2 shadowReceiverGradient(vec3 worldGeoNormal, vec2 uv, float distortFactor,
                            mat4 shadowMV, mat4 shadowProj) {
    vec3 n = mat3(shadowMV) * worldGeoNormal;
    vec2 slope = -0.5 * shadowProj[2][2] * n.xy
               / (vec2(shadowProj[0][0], shadowProj[1][1]) * max(abs(n.z), 0.025)) * sign(n.z);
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
    vec3 sc = feetToShadowScreen(feetPos, shadowMV, shadowProj, distortion);
    if (sc.z <= 0.0 || sc.z >= 1.0) return vec3(1.0);
    ivec2 size = textureSize(opaqueDepth, 0);

    float depthPerBlock = 0.25 * abs(shadowProj[2][2]);
    float jacobian = getShadowDistortionJacobian(distortion);
    float texelWidth = 2.0 * jacobian / (float(size.x) * abs(shadowProj[0][0]));
    vec2 p = sc.xy * vec2(size);
    ivec2 center = ivec2(floor(p));
    if (any(lessThan(center, ivec2(0))) || any(greaterThanEqual(center, size))) return vec3(1.0);

    // Bias only along the light ray. Moving the UV along the normal can
    // move a wall receiver past the edge of its ceiling.
    float z = sc.z - depthPerBlock * clamp(texelWidth * 0.55, 0.012, 0.085);
    vec2 phase = p - (vec2(center) + 0.5);
    vec2 slope = shadowReceiverGradient(geoN, sc.xy, distortion, shadowMV, shadowProj) / vec2(size);
#if SHADOW_QUALITY == 0
    // One comparison per grid. Do not count the snapped player twice, and never
    // leak light when a player texel overlaps a blocked terrain shadow.
    bool terrainAtPlayer = false;
    if (grid.z > 0.0) {
        ivec2 q = clamp(ivec2(floor(p + grid.xy)), ivec2(0), size - 1);
        float playerZ = z + dot(slope, vec2(q - center) - phase - grid.xy);
        if (texelFetch(opaqueDepth, q, 0).r < playerZ) {
            if (texelFetch(casterData, q, 0).a < 0.5) {
                playerOcclusion = 1.0;
                return vec3(0.0);
            }
            terrainAtPlayer = true;
        }
    }
    z -= dot(slope, phase);
    if (texelFetch(opaqueDepth, center, 0).r < z) {
        // A player at the terrain centre was already tested on its own grid.
        // Its opaque depth must not be interpreted as tinted glass.
        if (grid.z > 0.0 && texelFetch(casterData, center, 0).a < 0.5)
            return terrainAtPlayer ? vec3(0.0) : vec3(1.0);
        return vec3(0.0);
    }
    if (receiveTint) return shadowTransmission(depthAll, tint, center, z, waterHit);
    return vec3(1.0);
#else
    const int RADIUS = SHADOW_QUALITY + 1;
    // The player centre can move by half a texel. Include both footprints
    // through their zero-weight boundaries so rounding never drops a tap.
    // Keep the static kernel independent of the player's position. Span enough
    // texels at 2048px+ so 35-degree sun-angle shadow edges blend cleanly
    // without staircase scallops while staying bounded by RADIUS.
    float radius = min(float(RADIUS), max(2.5, 0.132 / texelWidth));
    float invRadius2 = 1.0 / sq(radius);
    int extent = min(RADIUS, int(ceil(radius - 0.5 + 0.5 * grid.z)));

    vec2 radial = sc.xy - 0.5;
    radial *= inversesqrt(max(dot(radial, radial), 1e-10));
    vec2 invSize2 = 2.0 / vec2(size);
    vec2 invProjXY = 1.0 / vec2(shadowProj[0][0], shadowProj[1][1]);
    float invDepthScale = 1.0 / (0.25 * shadowProj[2][2]);

    vec2 totalWeight = vec2(0.0), playerWeight = vec2(0.0);
    vec2 unionBlocked = vec2(0.0), playerUnionBlocked = vec2(0.0), playerMaskBlocked = vec2(0.0);
    float unionDepth = 0.0, playerUnionDepth = 0.0, playerMaskDepth = 0.0;
    float terrainAnyBlocked = 0.0, unblockedWeight = 0.0;
    vec4 tintLoss = vec4(0.0);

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
            float playerZ = z + dot(slope, dPlayer);
            vec2 w = 1.0 - smoothstep(vec2(0.0), vec2(0.64, 1.0), vec2(r2));
            totalWeight += w;
            vec2 wp = vec2(0.0);
            if (grid.z > 0.0) {
                wp = 1.0 - smoothstep(vec2(0.0), vec2(0.64, 1.0), vec2(rp2));
                playerWeight += wp;
            }

            bool candTerrain = receiver > depth;
            bool candPlayer = (grid.z > 0.0) && (playerZ > depth);
            bool needCaster = (grid.z > 0.0 && (candTerrain || candPlayer)) || (candTerrain && depth > z);
            vec4 casterRaw = needCaster ? texelFetch(casterData, pixel, 0) : vec4(0.0, 0.0, 0.0, 1.0);
            bool isPlayer = (grid.z > 0.0) && (casterRaw.a < 0.5);

            if (isPlayer) {
                if (candPlayer) {
                    float sep = playerZ - depth;
                    playerMaskBlocked += wp;
                    playerMaskDepth += wp.y * sep;
                    playerUnionBlocked += wp;
                    playerUnionDepth += wp.y * sep;
                    unionBlocked += w;
                    unionDepth += w.y * sep;
                }
                continue;
            }

            // Dual caster-plane rejection: when receiver-plane extrapolation tests
            // an opaque caster farther from the sun than the receiver (depth > z),
            // verify the receiver is actually behind that caster's plane. A sunlit
            // face next to a perpendicular floor lies strictly in front of the floor
            // (behindCaster <= 0) and must not self-shadow along the shared edge.
            if (candTerrain && depth > z && casterRaw.b > 0.5) {
                vec3 casterN = decodeNormal(casterRaw.rg);
                vec3 nc = mat3(shadowMV) * casterN;
                if (nc.z > 0.05 && dot(geoN, casterN) < 0.85) {
                    vec2 dDist = delta * invSize2;
                    vec2 dClip = dDist * distortion + radial * dot(dDist, radial) * (jacobian - distortion);
                    vec2 dLight = dClip * invProjXY;
                    float behindCaster = dot(nc.xy, dLight) + nc.z * ((depth - sc.z) * invDepthScale);
                    if (behindCaster <= 0.0) candTerrain = false;
                }
            }

            if (candTerrain) {
                float sep = receiver - depth;
                unionBlocked += w;
                unionDepth += w.y * sep;
                if (grid.z > 0.0) {
                    playerUnionBlocked += wp;
                    playerUnionDepth += wp.y * sep;
                    terrainAnyBlocked += max(w.y, wp.y);
                }
            } else if (receiveTint && w.y > 0.0) {
                unblockedWeight += w.y;
                float water = 0.0;
                vec3 trans = shadowTransmission(depthAll, tint, pixel, receiver, water);
                tintLoss += w.y * vec4(1.0 - trans, water);
            }
        }
    }

    // Integrate unified terrain + player coverage without hole-punching either
    // footprint so merged shadows never produce bright interior halos or seams.
    float softW = 1.0;
#if SHADOW_QUALITY >= 2
    float sepW = unionDepth / (max(unionBlocked.y, 1e-5) * depthPerBlock);
    softW = smoothstep(0.02, 0.85, sepW);
#endif
    vec2 uw = unionBlocked / max(totalWeight, vec2(1e-6));
    float occ = mix(uw.x, uw.y, softW);

    if (grid.z > 0.0) {
        if (terrainAnyBlocked <= 0.0) {
            // Pure player shadow (no terrain blockers in kernel): strictly use the
            // snapped player footprint so playerOcclusion == 1 - vis identically.
            float softPM = 1.0;
#if SHADOW_QUALITY >= 2
            float sepPM = playerMaskDepth / (max(playerMaskBlocked.y, 1e-5) * depthPerBlock);
            softPM = smoothstep(0.02, 0.85, sepPM);
#endif
            vec2 pm = playerMaskBlocked / max(playerWeight, vec2(1e-6));
            playerOcclusion = mix(pm.x, pm.y, softPM);
            occ = playerOcclusion;
        } else if (playerMaskBlocked.y > 0.0) {
            float softPU = 1.0, softPM = 1.0;
#if SHADOW_QUALITY >= 2
            float sepPU = playerUnionDepth / (max(playerUnionBlocked.y, 1e-5) * depthPerBlock);
            float sepPM = playerMaskDepth / (max(playerMaskBlocked.y, 1e-5) * depthPerBlock);
            softPU = smoothstep(0.02, 0.85, sepPU);
            softPM = smoothstep(0.02, 0.85, sepPM);
#endif
            vec2 pu = playerUnionBlocked / max(playerWeight, vec2(1e-6));
            vec2 pm = playerMaskBlocked / max(playerWeight, vec2(1e-6));
            float occPU = mix(pu.x, pu.y, softPU);
            playerOcclusion = mix(pm.x, pm.y, softPM);

            float pFrac = playerMaskBlocked.y / max(playerWeight.y, 1e-6);
            float tFrac = terrainAnyBlocked / max(max(totalWeight.y, playerWeight.y), 1e-6);
            float alpha = smoothstep(0.0, 1.0, pFrac / max(pFrac + tFrac, 1e-6));
            float both = smoothstep(0.0, 0.15, min(pFrac, tFrac));
            occ = mix(mix(occ, occPU, alpha), max(occ, occPU), both);
        }
    }

    tintLoss /= max(unblockedWeight, 1e-6);
    float vis = 1.0 - occ;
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
