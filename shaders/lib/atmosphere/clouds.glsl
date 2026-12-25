// ==============================================================================
// Aetheris Shaders — Coexisting 3D Volumetric Cumulus Clouds & Planar Cloud Layer
// Both VOLUMETRIC_CLOUDS (3D raymarched) and PLANAR_CLOUDS (high-altitude flat
// cirrus/stratus) are independently toggleable and enabled by default!
// ==============================================================================
#ifndef AETHERIS_CLOUDS_GLSL
#define AETHERIS_CLOUDS_GLSL

#include "/lib/settings.glsl"
#include "/lib/util/math.glsl"
#include "/lib/atmosphere/sky.glsl"

// Sculpted 3D towering cumulus density field (multi-scale billowy domes + flat bases)
float sampleCloudDensity(vec3 pos, float heightFrac, float time, float coverage, int octaves) {
    vec3 wind = vec3(time * 2.6, 0.0, time * 1.3);
    vec3 p = (pos + wind) * 0.0021;

    // Macro cumulus weather cells + medium billow clusters (crisp distinct clouds, zero smear)
    float macroShape = fbm2D(p.xz, 3);
    float cellShape  = fbm2D(p.xz * 2.45 + vec2(5.2, 1.3), 2);
    float baseShape  = mix(macroShape, cellShape, 0.28);

    // Classic cumulus vertical profile: crisp flat base, rounded cauliflower towers
    // Tall clouds rise higher in the core of each patch while edges stay thinner
    float localTop   = mix(0.52, 1.0, smoothstep(0.42, 0.78, macroShape));
    float bottomFade = smoothstep(0.0, 0.16, heightFrac);
    float topFade    = smoothstep(localTop, max(localTop - 0.52, 0.18), heightFrac);
    float heightMask = bottomFade * topFade;

    float d = baseShape * heightMask;

    // Coverage threshold remapping
    float threshold = mix(0.66, 0.22, saturate(coverage));
    d = smoothstep(threshold, threshold + 0.24, d);

    if (d <= 0.001) return 0.0;

    // 3D volumetric billow erosion carves authentic cauliflower puffs & crevices
    if (octaves >= 2) {
        vec3 dp = (pos + wind * 1.30) * 0.0082;
        float detail1 = fbm3D(dp, octaves);
        // Secondary fine wispy turbulence along upper cloud domes
        float billow = 1.0 - abs(detail1 * 2.0 - 1.0);
        float detailMix = mix(detail1, billow, 0.32 * heightFrac);
        float erodeAmt = mix(0.46, 0.24, heightFrac);
        d = saturate(d - (1.0 - detailMix) * erodeAmt * (1.0 - d * 0.52));
    }

    return d;
}

// Fast cloud shadow projection onto terrain & water (works with either or both layers!)
float getCloudShadow(vec3 worldPos, vec3 lightDir, float time, float rainStrength) {
#if defined(DIMENSION_NETHER) || defined(DIMENSION_END)
    return 1.0;
#else
    if (lightDir.y < 0.08) return 1.0;
    float shadow = 1.0;
#ifdef VOLUMETRIC_CLOUDS
    {
        float t = (CLOUD_ALTITUDE + 36.0 - worldPos.y) / max(lightDir.y, 0.18);
        if (t >= 0.0 && t <= 1900.0) {
            vec3 p = worldPos + lightDir * t;
            float cov = mix(CLOUD_COVERAGE, 0.85, rainStrength);
            float d = sampleCloudDensity(p, 0.34, time, cov, 1);
            shadow = min(shadow, mix(1.0, 0.42, saturate(d * 1.40)));
        }
    }
#endif
#ifdef PLANAR_CLOUDS
    {
        float tP = (CLOUD_ALTITUDE + 340.0 - worldPos.y) / max(lightDir.y, 0.20);
        if (tP >= 0.0 && tP <= 3200.0) {
            vec2 pp = (worldPos.xz + lightDir.xz * tP) * 0.00052 + vec2(time * 0.0038, time * 0.0016);
            float str = fbm2D(pp * 1.65, 2);
            float pShad = mix(1.0, 0.86, smoothstep(0.56, 0.88, str) * (1.0 - rainStrength * 0.7));
            shadow *= pShad;
        }
    }
#endif
    return shadow;
#endif
}

// ------------------------------------------------------------------------------
// High-Altitude Planar Cloud Layer (Wispy Cirrus + Soft Stratus Veil)
// Independently controlled by #ifdef PLANAR_CLOUDS (default ON, coexists with 3D!)
// ------------------------------------------------------------------------------
vec4 evaluatePlanarClouds(vec3 dir, vec3 camPos, AtmosphereParams a, float time) {
#ifndef PLANAR_CLOUDS
    return vec4(0.0);
#else
    if (dir.y < 0.025) return vec4(0.0);
    float planarAlt = CLOUD_ALTITUDE + 360.0;
    float dist = (planarAlt - camPos.y) / max(dir.y, 0.045);
    if (dist < 0.0 || dist > 18000.0) return vec4(0.0);

    vec2 p = (camPos.xz + dir.xz * dist) * 0.00046 + vec2(time * 0.0035, time * 0.0015);
    // Graceful wind-swept high-altitude cirrus filaments + soft stratus patches
    float warp    = fbm2D(p * 1.55, 3);
    float cirrus  = fbm2D(vec2(p.x * 1.75 + warp * 1.15, p.y * 1.25 - warp * 0.55), 4);
    float stratus = fbm2D(p * 0.95 + vec2(-time * 0.0012, time * 0.0018), 3);

    float cAlpha = smoothstep(0.57, 0.88, cirrus) * 0.24
                 + smoothstep(0.54, 0.84, stratus) * 0.14;
    float horizFade = smoothstep(0.025, 0.20, dir.y) * exp(-dist * 0.00008);
    float alpha = saturate(cAlpha) * horizFade * (1.0 - a.rainFactor * 0.75);
    if (alpha <= 0.002) return vec4(0.0);

    float cosTheta = dot(dir, a.lightDir);
    float forward = 0.52 + 1.05 * phaseHG(cosTheta, 0.62);
    vec3 col = a.directColor * 0.13 * forward
             + mix(a.skyHorizon, a.skyZenith, 0.25) * 0.68
             + a.skySunsetTint * 0.54;
    return vec4(max(col, vec3(0.0)), alpha);
#endif
}

// ------------------------------------------------------------------------------
// Main Dual-Layer Cloud Renderer:
// Renders true 3D Volumetric Cumulus Clouds (VOLUMETRIC_CLOUDS) in front of the
// High-Altitude Planar Cloud Layer (PLANAR_CLOUDS), plus Thunderstorm Flash Glow!
// ------------------------------------------------------------------------------
vec4 renderVolumetricClouds(
    vec3 worldDir,
    vec3 camPos,
    AtmosphereParams a,
    float time,
    float dither,
    float maxDist,
    vec4 lightningBoltPos
) {
#if defined(DIMENSION_NETHER) || defined(DIMENSION_END)
    return vec4(0.0);
#else
    vec3 dir = safeNormalize(worldDir);
    // High-altitude planar cloud backdrop (runs whenever PLANAR_CLOUDS is enabled)
    vec4 planar = evaluatePlanarClouds(dir, camPos, a, time);

#ifndef VOLUMETRIC_CLOUDS
    return vec4(planar.rgb * planar.a, planar.a);
#else
    if (dir.y < 0.006 && camPos.y < CLOUD_ALTITUDE) {
        return vec4(planar.rgb * planar.a, planar.a);
    }

    float cloudBase = CLOUD_ALTITUDE;
    // Tall sculpted 3D cumulus deck (115 blocks clear -> 165 blocks stormy thunderheads!)
    float cloudThickness = mix(115.0, 165.0, a.rainFactor);
    float cloudTop = cloudBase + cloudThickness;

    // Exact cancellation-free spherical-shell ray intersection (R = 31250 -> gentle Earth curvature
    // k = 1/(2R) = 1.6e-5) so clouds curve naturally down toward the horizon without slicing tops
    // or popping out when flying near cloudTop!
    const float EARTH_R = 31250.0;
    float rEye = EARTH_R + camPos.y;
    float b = rEye * dir.y;
    float cBase = (camPos.y - cloudBase) * (2.0 * EARTH_R + camPos.y + cloudBase);
    float cTop  = (camPos.y - cloudTop)  * (2.0 * EARTH_R + camPos.y + cloudTop);
    float discBase = b * b - cBase;
    float discTop  = b * b - cTop;

    float tStart = 0.0;
    float tEnd   = 0.0;
    if (camPos.y < cloudBase) {
        if (discBase < 0.0 || discTop < 0.0) return vec4(planar.rgb * planar.a, planar.a);
        tStart = max(-b + sqrt(discBase), 0.0);
        tEnd   = max(-b + sqrt(discTop),  0.0);
    } else if (camPos.y <= cloudTop) {
        tStart = 4.0;
        if (dir.y < 0.0 && discBase >= 0.0) {
            float tHitBase = -b - sqrt(discBase);
            tEnd = tHitBase > tStart ? tHitBase : max(-b + sqrt(max(discTop, 0.0)), tStart);
        } else {
            tEnd = max(-b + sqrt(max(discTop, 0.0)), tStart);
        }
    } else {
        if (dir.y >= 0.0 || discTop < 0.0) return vec4(planar.rgb * planar.a, planar.a);
        float sqrtTop = sqrt(discTop);
        tStart = max(-b - sqrtTop, 0.0);
        if (discBase >= 0.0) {
            tEnd = max(-b - sqrt(discBase), tStart);
        } else {
            tEnd = max(-b + sqrtTop, tStart);
        }
    }

    tEnd = min(tEnd, min(maxDist, 3600.0));
    if (tEnd <= tStart + 1.0) return vec4(planar.rgb * planar.a, planar.a);

#if CLOUD_QUALITY == 1
    const int STEPS = 18;
    const int LIGHT_STEPS = 3;
    const int OCTAVES = 2;
#elif CLOUD_QUALITY == 2
    const int STEPS = 28;
    const int LIGHT_STEPS = 4;
    const int OCTAVES = 3;
#else
    const int STEPS = 42;
    const int LIGHT_STEPS = 5;
    const int OCTAVES = 3;
#endif

    float stepSize = (tEnd - tStart) / float(STEPS);
    float coverage = mix(CLOUD_COVERAGE, 0.86, a.rainFactor);

    // Dual-lobe Henyey-Greenstein phase (bright Mie silver lining + soft back-scatter)
    float cosTheta = dot(dir, a.lightDir);
    float phase = mix(phaseHG(cosTheta, 0.74), phaseHG(cosTheta, -0.25), 0.28);
    float silverLining = safePow(saturate(cosTheta), 10.0) * 0.48 * (1.0 - a.rainFactor * 0.65);

    vec3 sunCol = a.directColor * mix(0.96, 0.46, a.rainFactor);
    vec3 ambTop = mix(a.skyZenith, a.skyHorizon, 0.48) * 1.18;
    vec3 ambBot = mix(a.ambientSky * 0.64, a.skyHorizon * 0.42, 0.50);

    vec3 accumLight = vec3(0.0);
    float transmittance = 1.0;

    float t = tStart + dither * stepSize;
    for (int i = 0; i < STEPS; i++) {
        if (transmittance < 0.015) break;
        vec3 pos = camPos + dir * t;
        // Exact altitude above the curved cloud shell (matches spherical intersection!)
        float horizDist = length(pos.xz - camPos.xz);
        float curvedAlt = pos.y + (horizDist * horizDist) / (2.0 * EARTH_R);
        float hFrac = saturate((curvedAlt - cloudBase) / cloudThickness);

        float density = sampleCloudDensity(pos, hFrac, time, coverage, OCTAVES);
        if (density > 0.002) {
            // Directional sun/moon self-shadow march
            float lightTau = 0.0;
            float lStep = cloudThickness * 0.14;
            vec3 lDir = a.lightDir;
            lDir.y = max(lDir.y, 0.16);
            lDir = safeNormalize(lDir);

            for (int j = 0; j < LIGHT_STEPS; j++) {
                vec3 lPos = pos + lDir * (lStep * (float(j) + 0.5));
                float lHoriz = length(lPos.xz - camPos.xz);
                float lAlt = lPos.y + (lHoriz * lHoriz) / (2.0 * EARTH_R);
                float lh = saturate((lAlt - cloudBase) / cloudThickness);
                lightTau += sampleCloudDensity(lPos, lh, time, coverage, j == 0 ? 2 : 1) * lStep * 0.040;
            }

            // Two-octave Beer-Powder multi-scattering (sculpted dark storm bases + luminous puffy tops)
            float directAtten = mix(exp(-lightTau), exp(-lightTau * 0.26) * 0.58, 0.42);
            float powder = 1.0 - 0.58 * exp(-density * stepSize * 0.085);

            vec3 directScatter = sunCol * directAtten * (phase * 4.0 + silverLining * 1.2) * powder;
            // Warm golden-rose sunset under-lighting across cloud bellies & sculpted rims
            vec3 sunsetBelly = mix(a.skySunsetTint * vec3(1.18, 0.72, 0.52), a.skySunsetTint * 1.25, hFrac);
            directScatter += sunsetBelly * (0.24 + 0.76 * directAtten) * (0.58 + 0.42 * (1.0 - hFrac)) * 0.94;

            vec3 ambientScatter = mix(ambBot, ambTop, smoothstep(0.0, 0.85, hFrac));
            // Subtle interior height occlusion gives cumulus bottoms authentic 3D depth
            ambientScatter *= mix(0.68, 1.12, smoothstep(0.0, 0.72, hFrac));

#ifdef LIGHTNING_EFFECTS
            // Electrifying thunderstorm internal cloud illumination when a lightning bolt strikes!
            if (lightningBoltPos.w > 0.5) {
                vec3 toBolt = (camPos + lightningBoltPos.xyz) - pos;
                float boltHorizD2 = dot(toBolt.xz, toBolt.xz) + 1800.0;
                float boltFlash = 14000.0 / boltHorizD2;
                ambientScatter += vec3(0.55, 0.76, 1.35) * min(boltFlash, 4.5) * (1.15 - 0.55 * hFrac);
            }
#endif

            vec3 stepRadiance = directScatter + ambientScatter;

            float sigma = density * stepSize * 0.038;
            float stepTrans = exp(-sigma);
            accumLight += transmittance * stepRadiance * (1.0 - stepTrans);
            transmittance *= stepTrans;
        }
        t += stepSize;
    }

    float cloudAlpha = 1.0 - transmittance;
    // Distance aerial perspective blend into horizon sky
    float distFade = exp(-max(tStart, 0.0) * 0.00044) * smoothstep(0.006, 0.10, abs(dir.y));
    cloudAlpha *= distFade;
    accumLight *= distFade;

    // Composite 3D volumetric cumulus smoothly IN FRONT OF high-altitude planar cloud layer!
    vec3 finalCol = accumLight + planar.rgb * planar.a * (1.0 - cloudAlpha);
    float finalAlpha = saturate(cloudAlpha + planar.a * (1.0 - cloudAlpha));
    return vec4(max(finalCol, vec3(0.0)), finalAlpha);
#endif
#endif
}

// Backward-compatible 6-argument overload
vec4 renderVolumetricClouds(vec3 worldDir, vec3 camPos, AtmosphereParams a, float time, float dither, float maxDist) {
    return renderVolumetricClouds(worldDir, camPos, a, time, dither, maxDist, vec4(0.0));
}

// ------------------------------------------------------------------------------
// Fast Analytic Single-Plane Cloud Reflection (for Water & Glossy Reflections)
// Respects both VOLUMETRIC_CLOUDS and PLANAR_CLOUDS cleanly!
// ------------------------------------------------------------------------------
vec4 renderFastCloudReflection(vec3 worldDir, vec3 camPos, AtmosphereParams a, float time) {
#if defined(DIMENSION_NETHER) || defined(DIMENSION_END)
    return vec4(0.0);
#else
    vec3 dir = safeNormalize(worldDir);
    if (dir.y < 0.015) return vec4(0.0);

    vec3 finalCol = vec3(0.0);
    float finalAlpha = 0.0;

#ifdef VOLUMETRIC_CLOUDS
    {
        float planeAlt = CLOUD_ALTITUDE + 30.0;
        float deltaY = planeAlt - camPos.y;
        if (deltaY > 1.0) {
            float dist = deltaY / (dir.y + 0.055);
            if (dist <= 3600.0) {
                vec3 hitPos = camPos + dir * dist;
                float coverage = mix(CLOUD_COVERAGE, 0.86, a.rainFactor);

                vec2 wind = vec2(time * 2.6, time * 1.3);
                vec2 p = (hitPos.xz + wind) * 0.0021;
                float base = mix(fbm2D(p, 3), fbm2D(p * 2.45 + vec2(5.2, 1.3), 2), 0.28);
                float threshold = mix(0.66, 0.22, saturate(coverage));
                float d = smoothstep(threshold, threshold + 0.24, base);

                vec3 lDir = a.lightDir;
                lDir.y = max(lDir.y, 0.22);
                vec2 sunShift = (lDir.xz / lDir.y) * 38.0 * 0.0021;
                float dSun = smoothstep(threshold, threshold + 0.24, fbm2D(p + sunShift, 2));
                float litFactor = exp(-dSun * 1.70);

                float cosTheta = dot(dir, a.lightDir);
                float phase = mix(phaseHG(cosTheta, 0.68), phaseHG(cosTheta, -0.22), 0.28);
                float silver = safePow(saturate(cosTheta), 8.0) * 0.38 * (1.0 - a.rainFactor * 0.65);

                vec3 sunCol = a.directColor * mix(0.90, 0.45, a.rainFactor);
                vec3 ambCol = mix(a.ambientSky * 0.80, a.skyHorizon * 0.92, 0.45);
                vec3 cloudCol = sunCol * litFactor * (phase * 3.1 + silver * 1.1)
                              + a.skySunsetTint * mix(0.35, 1.0, litFactor) * 0.78
                              + ambCol;

                float distFade = exp(-dist * 0.00050) * smoothstep(0.015, 0.14, dir.y);
                float alpha = saturate(d * 0.90) * distFade;
                finalCol = cloudCol * alpha;
                finalAlpha = alpha;
            }
        }
    }
#endif

    // Blend planar cirrus/stratus layer behind cumulus reflection
    if (finalAlpha < 0.92) {
        vec4 planar = evaluatePlanarClouds(dir, camPos, a, time);
        finalCol += planar.rgb * planar.a * (1.0 - finalAlpha);
        finalAlpha = saturate(finalAlpha + planar.a * (1.0 - finalAlpha));
    }

    return vec4(max(finalCol, vec3(0.0)), finalAlpha);
#endif
}

#endif
