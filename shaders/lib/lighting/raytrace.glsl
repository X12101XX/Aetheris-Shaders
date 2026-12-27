// ==============================================================================
// Aetheris Shaders — World-Space Hybrid Ray Tracing (RSM Colored Diffuse GI
// & Geometrically-Verified 3D Shadow-Volume Ray-Traced Reflections)
// Fully compatible with OpenGL & Vulkan (Iris 1.7 - 1.12.5+ / MC 1.20.1 - 26.4.1+)
// ==============================================================================
#ifndef AETHERIS_RAYTRACE_GLSL
#define AETHERIS_RAYTRACE_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/util/space.glsl"
#include "/lib/atmosphere/sky.glsl"

// ------------------------------------------------------------------------------
// 1. World-Space Reflective Shadow Map (RSM) Colored Diffuse Bounce GI
// When strong direct sunlight strikes a colored block (red wool, gold, grass,
// sandstone, lapis, terracotta), this gathers off-screen & on-screen sunlit VPLs
// from the 3D Reflective Shadow Map and bounces that block's real color onto
// nearby walls, ceilings, overhangs, and floors!
// ------------------------------------------------------------------------------
vec3 evaluateRSMDiffuseGI(
    sampler2D shadowTex1,
    sampler2D shadowCol0,
    sampler2D shadowCol1,
    vec3 feetPos,
    vec3 worldSurfN,
    vec3 lightDir,
    vec3 directColor,
    mat4 shadowMV,
    mat4 shadowProj,
    mat4 shadowProjInv,
    mat4 shadowMVInv,
    float dither
) {
#ifndef RT_GI
    return vec3(0.0);
#else
#ifdef DIMENSION_NETHER
    return vec3(0.0);
#else
    if (lightDir.y < 0.06 || maxOf(directColor) < 0.05) return vec3(0.0);

    float distSq = dot(feetPos.xz, feetPos.xz);
    float maxRsmDist = min(shadowDistance * 0.72, 110.0);
    float distFade = 1.0 - smoothstep(maxRsmDist * maxRsmDist * 0.55, maxRsmDist * maxRsmDist, distSq);
    if (distFade <= 0.002) return vec3(0.0);

    float distortFactor = 1.0;
    vec3 centerSC = feetToShadowScreen(feetPos, shadowMV, shadowProj, distortFactor);
    if (centerSC.x <= 0.02 || centerSC.x >= 0.98 || centerSC.y <= 0.02 || centerSC.y >= 0.98) {
        return vec3(0.0);
    }

    float jacobian = max(getShadowDistortionJacobian(distortFactor), 0.16);
    float worldSpan = shadowDistance * 2.0;
    float uvRadius = clamp((8.5 / max(worldSpan, 16.0)) / sqrt(jacobian), 0.012, 0.085);

    const int RSM_TAPS = 10;
    float rot = dither * TAU;
    vec3 bounceAccum = vec3(0.0);
    float totalDiskWeight = 0.0;

    for (int i = 0; i < RSM_TAPS; i++) {
        vec2 disk = vogelDiskSample(i, RSM_TAPS, rot);
        float r = length(disk);
        float areaWeight = 0.35 + 1.45 * r;
        totalDiskWeight += areaWeight;

        vec2 tapUV = centerSC.xy + disk * uvRadius;
        if (tapUV.x <= 0.003 || tapUV.x >= 0.997 || tapUV.y <= 0.003 || tapUV.y >= 0.997) continue;

        float tapDepth = texture(shadowTex1, tapUV).r;
        if (tapDepth >= 0.9995 || tapDepth <= 0.0005) continue;

        vec4 tapCol1 = texture(shadowCol1, tapUV);
        if (tapCol1.b < 0.5) continue;

        vec3 vplFeet = shadowScreenToFeet(vec3(tapUV, tapDepth), shadowProjInv, shadowMVInv);
        vec3 toVPL = vplFeet - feetPos;
        float d2 = dot(toVPL, toVPL);
        if (d2 < 0.12 || d2 > 144.0) continue;

        float invD = inversesqrt(d2);
        vec3 dirToVPL = toVPL * invD;

        float cosRecv = max(dot(worldSurfN, dirToVPL), 0.0);
        if (cosRecv <= 0.02) continue;

        vec3 vplN = decodeNormal(tapCol1.xy);
        float cosSun  = max(dot(vplN, lightDir), 0.0);
        float cosEmit = max(dot(vplN, -dirToVPL), 0.0);
        if (cosSun <= 0.02 || cosEmit <= 0.02) continue;

        vec3 vplSrgb = texture(shadowCol0, tapUV).rgb;
        vec3 vplAlb  = srgbToLinear(vplSrgb);
        float vLum = luminance(vplAlb);
        vplAlb = max(mix(vec3(vLum), vplAlb, 1.28), vec3(0.0));

        float geom = (cosRecv * cosEmit * cosSun) / (d2 + 1.15);
        bounceAccum += vplAlb * (geom * areaWeight);
    }

    if (totalDiskWeight <= 1e-4) return vec3(0.0);
    vec3 indirectIrrad = (bounceAccum / totalDiskWeight) * directColor * (6.2 * float(RT_GI_STRENGTH) * distFade);
    return min(indirectIrrad, directColor * 0.85);
#endif
#endif
}

// ------------------------------------------------------------------------------
// 2. Geometrically-Verified World-Space 3D Ray-Traced Reflections
// Marches a true 3D reflection ray in world space through (shadowtex1, shadowcolor0,
// shadowcolor1) to capture OFF-SCREEN walls, trees, mountains, houses & colored floors!
// Never filter across a silhouette: mixing the depth of a player and the
// ground behind them produces a fictitious surface along the light direction.
float reflectionDepth(sampler2D depthMap, vec2 uv) {
    return texelFetch(depthMap, ivec2(uv * vec2(textureSize(depthMap, 0))), 0).r;
}

vec4 traceWorldShadowReflection(
    sampler2D shadowTex1,
    sampler2D shadowCol0,
    sampler2D shadowCol1,
    vec3 originFeet,
    vec3 worldGeoN,
    vec3 worldRefl,
    AtmosphereParams atm,
    mat4 shadowMV,
    mat4 shadowProj,
    mat4 shadowProjInv,
    mat4 shadowMVInv,
    float dither
) {
#ifndef RT_REFLECTIONS
    return vec4(0.0);
#else
#ifdef DIMENSION_NETHER
    return vec4(0.0);
#else
    // Shadow-map heightfield is only valid when the celestial caster is reasonably elevated
    // and weather isn't heavily overcast (smooth fade prevents popping when rain starts!)
    float sunHeightFade = smoothstep(0.10, 0.28, atm.lightDir.y);
    float weatherFade   = 1.0 - smoothstep(0.45, 0.82, atm.rainFactor);
    float envValid      = sunHeightFade * weatherFade;
    if (envValid <= 0.01) return vec4(0.0);

    float originDist = length(originFeet.xz);
    float maxRange = min(shadowDistance * 0.84, 130.0);
    if (originDist > maxRange) return vec4(0.0);

#if SSR_QUALITY == 1
    const int RT_STEPS = 16;
    const int RT_REFINE = 3;
    const float GROWTH = 1.24;
#elif SSR_QUALITY == 2
    const int RT_STEPS = 24;
    const int RT_REFINE = 4;
    const float GROWTH = 1.18;
#else
    const int RT_STEPS = 32;
    const int RT_REFINE = 4;
    const float GROWTH = 1.14;
#endif

    // Offset cleanly along geometric normal to avoid self-intersection on flat Obsidian/floor blocks
    vec3 startFeet = originFeet + worldGeoN * 0.015;

    // Convert a small world-space bias to distorted orthographic shadow depth.
    float bias = 0.003 * abs(shadowProj[2][2]) * 0.25;
    vec2 mapSize = vec2(textureSize(shadowTex1, 0));

    // Restrict fine steps to rays passing through the local player's vicinity.
    // Feet-space positions are camera-relative, with the eye near y = 0.
    vec3 toBody = vec3(0.0, -0.70, 0.0) - startFeet;
    float closest = dot(toBody, worldRefl);
    float chord2 = sq(1.25) - dot(toBody, toBody) + closest * closest;
    float halfChord = sqrt(max(chord2, 0.0));
    float enter = max(closest - halfChord, 0.0);
    float leave = closest + halfChord;
    const float fineStep = 0.10;

    // Test whether the ray origin itself starts in open sunlit space or inside a shadow volume!
    // Never assume wasAbove = true when starting inside a shaded wall's own shadow!
    float startDF = 1.0;
    vec3 startSC = feetToShadowScreen(startFeet, shadowMV, shadowProj, startDF);
    bool wasAbove = false;
    if (startSC.x > 0.004 && startSC.x < 0.996 && startSC.y > 0.004 && startSC.y < 0.996
        && startSC.z > 0.001 && startSC.z < 0.999) {
        float startMapZ = reflectionDepth(shadowTex1, startSC.xy);
        wasAbove = (startSC.z <= startMapZ + bias);
    }

    float stepLen = 0.28;
    float t = stepLen * (0.40 + 0.60 * dither);
    float prevT = 0.0;

    bool hit = false;
    vec3 hitSC = vec3(0.0);
    ivec2 hitPixel = ivec2(0);
    float hitT = 0.0;

    int coarseSteps = 0;
    for (int i = 0; i < RT_STEPS + 27; i++) {
        if (coarseSteps >= RT_STEPS) break;
        bool fine = chord2 > 0.0 && prevT < leave && t > enter;
        if (fine) {
            // Land at the interval boundary before switching to fixed steps.
            t = prevT < enter ? enter : prevT + fineStep;
        } else {
            coarseSteps++;
        }
        vec3 sampleFeet = startFeet + worldRefl * t;
        if (length(sampleFeet.xz) > maxRange) break;

        float df = 1.0;
        vec3 sc = feetToShadowScreen(sampleFeet, shadowMV, shadowProj, df);
        if (sc.x <= 0.004 || sc.x >= 0.996 || sc.y <= 0.004 || sc.y >= 0.996 || sc.z <= 0.001 || sc.z >= 0.999) {
            break;
        }

        float mapZ = reflectionDepth(shadowTex1, sc.xy);
        float dz = sc.z - mapZ;

        // STRICT crossing test: ray MUST have been in open sunlit space (wasAbove == true)
        // on the immediately preceding step before entering the surface!
        if (wasAbove && dz > bias) {
            // Refine exact crossing via binary search
            float lo = prevT;
            float hi = t;
            vec3 bestSC = sc;
            float bestT = t;
            for (int r = 0; r < RT_REFINE; r++) {
                float mid = 0.5 * (lo + hi);
                float mdf = 1.0;
                vec3 msc = feetToShadowScreen(startFeet + worldRefl * mid, shadowMV, shadowProj, mdf);
                if (msc.x <= 0.003 || msc.x >= 0.997 || msc.y <= 0.003 || msc.y >= 0.997) break;
                float mz = reflectionDepth(shadowTex1, msc.xy);
                if (msc.z > mz + bias) {
                    hi = mid;
                    bestSC = msc;
                    bestT = mid;
                } else {
                    lo = mid;
                }
            }

            // Intersect the ray with the plane at the actual texel center.
            // Reproject to verify that the surface extends to that point.
            ivec2 pixel = ivec2(bestSC.xy * mapSize);
            vec2 center = (vec2(pixel) + 0.5) / mapSize;
            float refinedMapZ = texelFetch(shadowTex1, pixel, 0).r;
            vec3 mapFeet = shadowScreenToFeet(vec3(center, refinedMapZ), shadowProjInv, shadowMVInv);
            vec3 rayHitFeet = startFeet + worldRefl * bestT;
            // Only allow for texel quantization and the remaining bisection
            // interval. A long coarse step must not extrude a thin object.
            float texelWidth = 2.0 * getShadowDistortionJacobian(df)
                             / (mapSize.x * abs(shadowProj[0][0]));
            float maxMiss = clamp(1.4 * texelWidth + (hi - lo) + 0.015, 0.05, 0.25);
            vec4 surface = texelFetch(shadowCol1, pixel, 0);
            vec3 normal = decodeNormal(surface.xy);
            float facing = -dot(normal, worldRefl);
            float dt = dot(rayHitFeet - mapFeet, normal) / max(facing, 0.015);
            vec3 onPlane = rayHitFeet + worldRefl * dt;
            if (bestT + dt > 0.10 && surface.b > 0.5 && facing > 0.015
                && abs(dt) < maxMiss && distance(mapFeet, onPlane) < maxMiss * 2.0) {
                float planeDF;
                vec3 planeSC = feetToShadowScreen(onPlane, shadowMV, shadowProj, planeDF);
                ivec2 planePixel = ivec2(planeSC.xy * mapSize);
                if (all(greaterThanEqual(planeSC.xy, vec2(0.0))) && all(lessThan(planeSC.xy, vec2(1.0)))) {
                    vec4 checkN = texelFetch(shadowCol1, planePixel, 0);
                    float depth = texelFetch(shadowTex1, planePixel, 0).r;
                    vec2 uv = (vec2(planePixel) + 0.5) / mapSize;
                    vec3 checkPos = shadowScreenToFeet(vec3(uv, depth), shadowProjInv, shadowMVInv);
                    float planeError = abs(dot(checkPos - onPlane, normal));
                    if (checkN.b > 0.5 && dot(decodeNormal(checkN.xy), normal) > 0.90
                        && planeError < maxMiss) {
                        hit = true;
                        hitSC = planeSC;
                        hitPixel = planePixel;
                        hitT = bestT + dt;
                        break;
                    }
                }
            }
            // If rejected (ray merely stepped into a shadow edge behind a distant cliff/canopy),
            // mark as inside shadow so it keeps marching until it exits into sunlit space again!
            wasAbove = false;
        } else {
            wasAbove = (dz <= bias);
        }

        prevT = t;
        t += stepLen;
        if (!fine) stepLen *= GROWTH;
    }

    if (!hit) return vec4(0.0);

    vec4 col0 = texelFetch(shadowCol0, hitPixel, 0);
    vec4 col1 = texelFetch(shadowCol1, hitPixel, 0);
    vec3 hitAlbedo = srgbToLinear(col0.rgb);
    vec3 hitNormal = decodeNormal(col1.xy);

    // Shade the world-space ray-traced hit point physically (direct sun + hemispherical ambient)
    float hitNdotL = max(dot(hitNormal, atm.lightDir), 0.0);
    float hemiUp   = hitNormal.y * 0.5 + 0.5;
    vec3 hitAmb    = mix(atm.ambientGround, atm.ambientSky, hemiUp);
    vec3 hitRad    = hitAlbedo * INV_PI * (atm.directColor * hitNdotL * 0.92 + hitAmb * 1.05 + vec3(0.06));

    // Distance fog blend on far ray-traced hits so reflections match aerial perspective
    float hitFog = 1.0 - exp(-hitT * 0.0032 * max(FOG_DENSITY, 0.25));
    hitRad = mix(hitRad, atm.fogColor, saturate(hitFog * 0.65));

    // Smooth confidence falloff near shadow frustum edges & distance bounds
    vec2 edge = smoothstep(vec2(0.005), vec2(0.06), hitSC.xy)
              * smoothstep(vec2(0.995), vec2(0.94), hitSC.xy);
    float distFade = 1.0 - smoothstep(maxRange * 0.72, maxRange, hitT + originDist * 0.35);
    float conf = saturate(edge.x * edge.y * distFade * envValid * 0.92);

    return vec4(clamp(hitRad, vec3(0.0), vec3(25.0)), conf);
#endif
#endif
}

#endif
